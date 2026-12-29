# SPDX-License-Identifier: GPL-2.0-or-later
"""Fast (< 5 ms), zero-VRAM offline predictive tap and glide/swipe engine."""
from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass
import gzip
import json
import math
import os
from pathlib import Path
import re
import tempfile
import threading
import time
from typing import Iterable

RESAMPLE_N = 24
MIN_SWIPE_LEN = 0.11
SIGMA_X = 0.055
SIGMA_Y = 0.085
DEFAULT_ASPELL_CWL = Path('/usr/share/aspell/en-common.cwl.gz')
DEFAULT_LEXICON = Path(__file__).with_name('osk_lexicon.tsv')
MAX_USER_WORDS = 500
MERGE_WORDS = 250
_ALPHA_RE = re.compile(r"^[a-zA-Z][a-zA-Z'-]{0,24}$")

LAYOUT_ROWS: dict[str, tuple[str, str, str]] = {
    'us': ('qwertyuiop', 'asdfghjkl', 'zxcvbnm'),
    'gb': ('qwertyuiop', 'asdfghjkl', 'zxcvbnm'),
    'ca': ('qwertyuiop', 'asdfghjkl', 'zxcvbnm'),
    'au': ('qwertyuiop', 'asdfghjkl', 'zxcvbnm'),
    'de': ('qwertzuiop', 'asdfghjkl', 'yxcvbnm'),
    'fr': ('azertyuiop', 'qsdfghjklm', 'wxcvbn'),
    'es': ('qwertyuiop', 'asdfghjkl', 'zxcvbnm'),
}


def build_key_geometry(layout: str = 'us') -> tuple[dict[str, tuple[float, float]], dict[str, set[str]]]:
    code = (layout or 'us').split(',', 1)[0].split('_', 1)[0].lower()
    rows = LAYOUT_ROWS.get(code, LAYOUT_ROWS['us'])
    coords: dict[str, tuple[float, float]] = {}
    row_offsets = (0.0, 0.35, 0.85)
    row_ys = (0.18, 0.50, 0.82)
    for r_idx, row in enumerate(rows):
        off = row_offsets[r_idx]
        y = row_ys[r_idx]
        for c_idx, ch in enumerate(row):
            x = (c_idx + 0.5 + off) / 10.0
            coords[ch] = (min(0.98, max(0.02, x)), y)
    return coords, key_neighbors(coords)


def key_neighbors(coords: dict[str, tuple[float, float]]) -> dict[str, set[str]]:
    # Add 1-ring neighbor lookup (radius ~0.165 covers adjacent horizontal & diagonal keys).
    neighbors: dict[str, set[str]] = {}
    for ch, (x1, y1) in coords.items():
        nset = {ch}
        for other, (x2, y2) in coords.items():
            if other == ch:
                continue
            dx = (x1 - x2)
            dy = (y1 - y2) * 0.62
            if dx * dx + dy * dy <= 0.145 * 0.145:
                nset.add(other)
        neighbors[ch] = nset
    return neighbors


def _damerau_distance(a: str, b: str, limit: int = 2) -> int:
    la, lb = len(a), len(b)
    if abs(la - lb) > limit:
        return limit + 1
    if a == b:
        return 0
    dp = [[0] * (lb + 1) for _ in range(la + 1)]
    for i in range(la + 1):
        dp[i][0] = i
    for j in range(lb + 1):
        dp[0][j] = j
    for i in range(1, la + 1):
        row_min = limit + 1
        ca = a[i - 1]
        for j in range(1, lb + 1):
            cb = b[j - 1]
            cost = 0 if ca == cb else 1
            val = min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
            if i > 1 and j > 1 and ca == b[j - 2] and a[i - 2] == cb:
                val = min(val, dp[i - 2][j - 2] + 1)
            dp[i][j] = val
            if val < row_min:
                row_min = val
        if row_min > limit:
            return limit + 1
    return dp[la][lb]


def _resample_polyline(points: list[tuple[float, float]], n: int = RESAMPLE_N) -> list[tuple[float, float]]:
    if not points:
        return []
    if len(points) == 1:
        return [points[0]] * n
    cum = [0.0]
    for i in range(1, len(points)):
        dx = points[i][0] - points[i - 1][0]
        dy = points[i][1] - points[i - 1][1]
        cum.append(cum[-1] + math.hypot(dx, dy))
    total = cum[-1]
    if total < 1e-6:
        return [points[0]] * n
    out: list[tuple[float, float]] = []
    seg = 0
    for i in range(n):
        target = (total * i) / (n - 1)
        while seg + 1 < len(cum) and cum[seg + 1] < target:
            seg += 1
        if seg + 1 >= len(cum):
            out.append(points[-1])
            continue
        span = cum[seg + 1] - cum[seg]
        if span <= 1e-9:
            out.append(points[seg])
        else:
            t = (target - cum[seg]) / span
            x = points[seg][0] + (points[seg + 1][0] - points[seg][0]) * t
            y = points[seg][1] + (points[seg + 1][1] - points[seg][1]) * t
            out.append((x, y))
    return out


def _normalize_shape(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
    if not pts:
        return []
    mx = sum(p[0] for p in pts) / len(pts)
    my = sum(p[1] for p in pts) / len(pts)
    cx = [p[0] - mx for p in pts]
    cy = [p[1] - my for p in pts]
    span = max(max(abs(v) for v in cx), max(abs(v) for v in cy), 0.05)
    return [(x / span, y / span) for x, y in zip(cx, cy)]


def _polyline_length(points: list[tuple[float, float]]) -> float:
    total = 0.0
    for i in range(1, len(points)):
        total += math.hypot(points[i][0] - points[i - 1][0], points[i][1] - points[i - 1][1])
    return total


def _decode_aspell_cwl(path: Path, limit: int = 35000) -> list[str]:
    if not path.is_file():
        return []
    try:
        raw = gzip.open(path, 'rb').read()
    except OSError:
        return []
    words: list[str] = []
    prev = ''
    i = 0
    n = len(raw)
    # Skip optional prezip header byte(s) before first word.
    while i < n and raw[i] < 0x20 and raw[i] != 0:
        i += 1
    while i < n and len(words) < limit:
        pref = raw[i]
        i += 1
        if pref > 0x1F:
            # Unexpected non-control prefix byte: resync on next control byte.
            while i < n and raw[i] >= 0x20:
                i += 1
            continue
        start = i
        while i < n and raw[i] >= 0x20:
            i += 1
        suffix_bytes = raw[start:i]
        if not suffix_bytes:
            continue
        try:
            suffix = suffix_bytes.decode('ascii')
        except UnicodeDecodeError:
            continue
        word = (prev[:pref] if pref <= len(prev) else prev) + suffix
        prev = word
        if 3 <= len(word) <= 15 and word.isascii() and word.isalpha() and word.islower():
            words.append(word)
    return words


@dataclass
class _WordEntry:
    word: str
    norm: str
    freq: float
    log_freq: float
    start: str
    end: str


class OSKEngine:
    """Offline spatial tap & swipe prediction engine with zero external runtime deps."""

    def __init__(
        self,
        *,
        lexicon_path: Path | None = None,
        aspell_path: Path | None = DEFAULT_ASPELL_CWL,
        user_words_path: Path | None = None,
        personal: bool = False,
        layout: str = 'us',
        load_aspell_async: bool = True,
    ) -> None:
        self._lock = threading.RLock()
        self.personal = bool(personal)
        self.user_words_path = Path(user_words_path) if user_words_path is not None else None
        self.layout = 'us'
        self.coords: dict[str, tuple[float, float]] = {}
        self.neighbors: dict[str, set[str]] = {}
        self.words: dict[str, _WordEntry] = {}
        self.norm_map: dict[str, _WordEntry] = {}
        self.by_prefix: dict[str, list[_WordEntry]] = defaultdict(list)
        self.by_ends: dict[tuple[str, str], list[_WordEntry]] = defaultdict(list)
        self.by_len_prefix: dict[int, list[_WordEntry]] = defaultdict(list)
        self.bigrams: dict[str, list[str]] = {}
        self.contractions: dict[str, str] = {}
        self.user_words: dict[str, int] = {}
        self._template_cache: dict[tuple[str, str], tuple[list[tuple[float, float]], list[tuple[float, float]]]] = {}
        self.last_autocorrect: tuple[str, str] | None = None
        self._lexicon_path = Path(lexicon_path) if lexicon_path is not None else DEFAULT_LEXICON
        self._aspell_path = Path(aspell_path) if aspell_path is not None else None
        self._load_aspell_async = load_aspell_async
        self._loads = 0     # moves when the words are let go, so a late load is dropped
        self._loaded = False

        self.set_layout(layout)
        if self.personal and self.user_words_path is not None:
            self._read_user_words()

    def load(self) -> None:
        """Read the words, which take 16 MB. The keyboard calls this when it shows, and anything that needs them does."""
        with self._lock:
            if self._loaded:
                return
            self._loaded = True
            self._load_lexicon(self._lexicon_path)
            for word, count in self.user_words.items():
                self._add_word(word, 1500.0 + min(count, 50) * 150.0)
            self._sort_buckets()
            if self._aspell_path is None or not self._aspell_path.is_file():
                return
            if self._load_aspell_async:
                threading.Thread(target=self._merge_aspell, args=(self._aspell_path, self._loads), daemon=True).start()
            else:
                self._merge_aspell(self._aspell_path, self._loads)

    def release(self) -> None:
        """Let go of the words. The layout and what the person taught the keyboard stay."""
        with self._lock:
            self._loads += 1
            self._loaded = False
            for held in (self.words, self.norm_map, self.by_prefix, self.by_ends, self.by_len_prefix,
                         self.bigrams, self.contractions, self._template_cache):
                held.clear()

    def set_layout(self, layout: str) -> None:
        code = (layout or 'us').split(',', 1)[0].split('_', 1)[0].lower()
        code = code if code in LAYOUT_ROWS else 'us'
        with self._lock:
            if self.coords and code == self.layout:
                return
            self.layout = code
            self.coords, self.neighbors = build_key_geometry(code)
            self._template_cache.clear()

    def set_geometry(self, coords: dict[str, tuple[float, float]]) -> None:
        """Use the centers of the keys on screen, in units of ten letter keys across and three rows down."""
        with self._lock:
            self.coords, self.neighbors = dict(coords), key_neighbors(coords)
            self._template_cache.clear()

    def _add_word(self, word: str, freq: float) -> None:
        norm = ''.join(ch for ch in word.lower() if ch.isalpha())
        if not norm:
            return
        log_f = math.log(max(1.0, freq))
        existing = self.words.get(word)
        if existing is not None:
            if freq > existing.freq:
                existing.freq = freq
                existing.log_freq = log_f
            return
        entry = _WordEntry(
            word=word,
            norm=norm,
            freq=freq,
            log_freq=log_f,
            start=norm[0],
            end=norm[-1],
        )
        self.words[word] = entry
        prev_norm = self.norm_map.get(norm)
        if prev_norm is None or freq > prev_norm.freq:
            self.norm_map[norm] = entry
        if "'" in word:
            # Map stripped form (e.g. "dont" -> "don't", "im" -> "I'm") when not ambiguous "its".
            if norm not in ('its', 'were', 'well', 'ill', 'hell', 'shell', 'id', 'hed', 'wed'):
                self.contractions[norm] = word
            elif norm == 'ill':
                self.contractions.setdefault('ill', "I'll")
        for plen in range(1, min(len(norm), 5) + 1):
            bucket = self.by_prefix[norm[:plen]]
            if len(bucket) < 80:
                bucket.append(entry)
        self.by_ends[(entry.start, entry.end)].append(entry)
        self.by_len_prefix[len(norm)].append(entry)

    def _load_lexicon(self, path: Path) -> None:
        if not path.is_file():
            return
        with self._lock:
            for raw in path.read_text(encoding='utf-8').splitlines():
                line = raw.strip()
                if not line or line.startswith('#'):
                    continue
                parts = line.split('\t')
                word = parts[0].strip()
                if not word:
                    continue
                try:
                    freq = float(parts[1]) if len(parts) > 1 else 200.0
                except ValueError:
                    freq = 200.0
                self._add_word(word, freq)
                if len(parts) > 2 and parts[2].strip():
                    self.bigrams[word.lower()] = [b.strip() for b in parts[2].split(',') if b.strip()]
            self._sort_buckets()

    def _sort_buckets(self) -> None:
        for bucket in self.by_prefix.values():
            bucket.sort(key=lambda e: -e.freq)
        for bucket in self.by_ends.values():
            bucket.sort(key=lambda e: -e.freq)

    def _merge_aspell(self, path: Path, load: int) -> None:
        extra = _decode_aspell_cwl(path)
        if not extra:
            return
        # The keyboard is on screen by now, so a key waits for a few of the words at most.
        for start in range(0, len(extra), MERGE_WORDS):
            with self._lock:
                if load != self._loads:
                    return
                for w in extra[start:start + MERGE_WORDS]:
                    if w not in self.words and w not in self.norm_map:
                        self._add_word(w, 60.0)
            if self._load_aspell_async:
                time.sleep(.0005)
        with self._lock:
            self._sort_buckets()

    def _read_user_words(self) -> None:
        if not self.user_words_path or not self.user_words_path.is_file():
            return
        try:
            data = json.loads(self.user_words_path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return
        if not isinstance(data, dict):
            return
        with self._lock:
            for word, count in list(data.items())[:MAX_USER_WORDS]:
                if isinstance(word, str) and _ALPHA_RE.match(word) and isinstance(count, int) and count > 0:
                    self.user_words[word] = min(count, 1000)

    def _save_user_words(self) -> None:
        if not self.personal or self.user_words_path is None:
            return
        try:
            self.user_words_path.parent.mkdir(parents=True, exist_ok=True)
            payload = json.dumps(self.user_words, indent=2, sort_keys=True).encode('utf-8') + b'\n'
            fd, tmp = tempfile.mkstemp(prefix='.osk-words-', dir=str(self.user_words_path.parent))
            try:
                os.fchmod(fd, 0o600)
                with os.fdopen(fd, 'wb') as fh:
                    fh.write(payload)
                    fh.flush()
                os.replace(tmp, self.user_words_path)
            except Exception:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
                raise
        except OSError:
            pass

    def learned_word_count(self) -> int:
        with self._lock:
            return len(self.user_words)

    def record_user_word(self, word: str, *, sensitive: bool = False, locked: bool = False) -> bool:
        if sensitive or locked or not word:
            return False
        cleaned = word.strip()
        if not _ALPHA_RE.match(cleaned) or len(cleaned) < 2:
            return False
        with self._lock:
            if cleaned not in self.user_words and len(self.user_words) >= MAX_USER_WORDS:
                oldest = min(self.user_words.items(), key=lambda kv: kv[1])[0]
                self.user_words.pop(oldest, None)
            self.user_words[cleaned] = self.user_words.get(cleaned, 0) + 1
            if self._loaded:
                self._add_word(cleaned, 1500.0 + min(self.user_words[cleaned], 50) * 150.0)
            self._save_user_words()
        return True

    def clear_user_words(self) -> None:
        with self._lock:
            self.user_words.clear()
        if self.personal and self.user_words_path is not None:
            try:
                self.user_words_path.unlink(missing_ok=True)
            except OSError:
                pass

    def _apply_case(self, word: str, *, shifted: bool = False, caps: bool = False) -> str:
        if not word:
            return word
        if caps:
            return word.upper()
        if word == 'I' or word.startswith("I'"):
            return word
        if shifted:
            return word[0].upper() + word[1:]
        return word

    def _word_template(self, norm: str) -> tuple[list[tuple[float, float]], list[tuple[float, float]]] | None:
        key = (self.layout, norm)
        cached = self._template_cache.get(key)
        if cached is not None:
            return cached
        pts: list[tuple[float, float]] = []
        for ch in norm:
            xy = self.coords.get(ch)
            if xy is None:
                return None
            if not pts or math.hypot(xy[0] - pts[-1][0], xy[1] - pts[-1][1]) > 1e-4:
                pts.append(xy)
        res = _resample_polyline(pts, RESAMPLE_N)
        shp = _normalize_shape(res)
        if len(self._template_cache) < 8192:
            self._template_cache[key] = (res, shp)
        return res, shp

    def nearest_key(self, x: float, y: float) -> str:
        best = ''
        best_d2 = 1e9
        for ch, (kx, ky) in self.coords.items():
            dx = (x - kx) / SIGMA_X
            dy = (y - ky) / SIGMA_Y
            d2 = dx * dx + dy * dy
            if d2 < best_d2:
                best_d2 = d2
                best = ch
        return best

    def next_word_predictions(
        self,
        prev_word: str = '',
        *,
        shifted: bool = False,
        caps: bool = False,
        sensitive: bool = False,
        locked: bool = False,
    ) -> list[str]:
        if sensitive or locked:
            return []
        self.load()
        with self._lock:
            pw = (prev_word or '').strip().lower()
            raw = list(self.bigrams.get(pw, ()))
            for fallback in ('the', 'I', 'to', 'a', 'and'):
                if len(raw) >= 3:
                    break
                if fallback.lower() not in {r.lower() for r in raw}:
                    raw.append(fallback)
            return [self._apply_case(w, shifted=shifted, caps=caps) for w in raw[:3]]

    def predict_tap(
        self,
        prefix: str,
        touch_points: list[tuple[float, float]] | None = None,
        *,
        prev_word: str = '',
        shifted: bool = False,
        caps: bool = False,
        sensitive: bool = False,
        locked: bool = False,
        max_candidates: int = 3,
    ) -> tuple[list[str], bool]:
        if sensitive or locked:
            self.last_autocorrect = None
            return [], False
        lit = (prefix or '').strip()
        if not lit:
            return self.next_word_predictions(prev_word, shifted=shifted, caps=caps), False
        lower = lit.lower()
        norm = ''.join(ch for ch in lower if ch.isalpha())
        if not norm:
            return [lit], False

        self.load()
        with self._lock:
            pw = (prev_word or '').strip().lower()
            bigram_boost = {b.lower(): (len(self.bigrams[pw]) - idx) * 1.1
                            for idx, b in enumerate(self.bigrams.get(pw, ()))}
            scored: dict[str, float] = {}

            # 1. Exact contraction mapping ("dont" -> "don't", "im" -> "I'm")
            contr = self.contractions.get(norm)
            if contr is not None:
                scored[contr] = 16.0 + self.words[contr].log_freq * 0.8

            # 2. Single pronoun "i" -> "I"
            if norm == 'i':
                scored['I'] = 20.0

            # 3. Exact match & prefix completions
            exact = self.norm_map.get(norm)
            if exact is not None:
                scored[exact.word] = max(
                    scored.get(exact.word, -1e9),
                    12.5 + exact.log_freq * 0.75 + bigram_boost.get(exact.word.lower(), 0.0),
                )
            key_p = norm[:min(len(norm), 5)]
            for entry in self.by_prefix.get(key_p, ())[:40]:
                if entry.norm.startswith(norm):
                    len_pen = (len(entry.norm) - len(norm)) * 0.55
                    sc = 8.5 + entry.log_freq * 0.75 - len_pen + bigram_boost.get(entry.word.lower(), 0.0)
                    if sc > scored.get(entry.word, -1e9):
                        scored[entry.word] = sc

            # 4. Typo / transposition / spatial proximity recovery (same length or ±1)
            need_correction = (exact is None) or (len(norm) >= 2 and exact.freq < 500.0)
            if need_correction or touch_points:
                max_ed = 2 if len(norm) >= 5 else 1
                first_keys = self.neighbors.get(norm[0], {norm[0]})
                seen_candidates: list[_WordEntry] = []
                for L in range(max(1, len(norm) - 1), len(norm) + 2):
                    for e in self.by_len_prefix.get(L, ()):
                        if e.start not in first_keys and norm[0] != e.norm[1:2]:
                            continue
                        seen_candidates.append(e)
                # Keep search fast and frequency-prioritized
                if len(seen_candidates) > 650:
                    seen_candidates.sort(key=lambda e: -e.freq)
                    seen_candidates = seen_candidates[:650]
                for e in seen_candidates:
                    ed = _damerau_distance(norm, e.norm, limit=max_ed)
                    if ed > max_ed or ed == 0:
                        continue
                    spatial_bonus = 0.0
                    if ed == 1 and len(norm) == len(e.norm):
                        # Reward keyboard-adjacent substitutions ("w" vs "e", "o" vs "p")
                        for ci, (a, b) in enumerate(zip(norm, e.norm)):
                            if a != b:
                                if b in self.neighbors.get(a, ()):
                                    spatial_bonus += 1.6
                                if touch_points and ci < len(touch_points) and b in self.coords:
                                    tx, ty = touch_points[ci]
                                    kx, ky = self.coords[b]
                                    d2 = ((tx - kx) / SIGMA_X) ** 2 + ((ty - ky) / SIGMA_Y) ** 2
                                    spatial_bonus += max(0.0, 1.5 - 0.35 * d2)
                    base = 10.5 if exact is None else 7.2
                    sc = (
                        base
                        - ed * 3.1
                        + spatial_bonus
                        + e.log_freq * 0.72
                        + bigram_boost.get(e.word.lower(), 0.0)
                    )
                    if sc > scored.get(e.word, -1e9):
                        scored[e.word] = sc

            ranked = sorted(scored.items(), key=lambda kv: (-kv[1], len(kv[0])))
            primary = ''
            auto_commit = False
            if ranked:
                top_word, top_sc = ranked[0]
                if contr is not None and top_word == contr:
                    primary = top_word
                    auto_commit = True
                elif norm == 'i':
                    primary = 'I'
                    auto_commit = True
                elif exact is None and top_sc >= 9.0:
                    primary = top_word
                    auto_commit = True
                else:
                    primary = top_word
                    auto_commit = (
                        top_word.lower() != lower
                        and exact is None
                        and len(norm) >= 2
                        and top_sc >= 8.0
                    )

            # Gboard-style 3-slot ordering: [literal/secondary, primary, third]
            out: list[str] = []
            if primary:
                cased_primary = self._apply_case(primary, shifted=shifted, caps=caps)
                others = [
                    self._apply_case(w, shifted=shifted, caps=caps)
                    for w, _ in ranked
                    if self._apply_case(w, shifted=shifted, caps=caps) != cased_primary
                ]
                lit_display = lit
                if primary.lower() != lower and lit_display not in others:
                    left = lit_display
                    right = others[0] if others else ''
                else:
                    left = others[0] if others else ''
                    right = others[1] if len(others) > 1 else ''
                if max_candidates >= 3:
                    out = [left, cased_primary, right]
                    # Compact empty edges while keeping primary centered if 2+ items exist.
                    if not left and right:
                        out = [right, cased_primary, '']
                else:
                    out = [cased_primary] + others[:max(0, max_candidates - 1)]
            else:
                out = ['', lit, ''] if max_candidates >= 3 else [lit]

            return out[:max_candidates], auto_commit

    def record_autocorrect(self, literal: str, corrected: str) -> None:
        self.last_autocorrect = (literal, corrected) if literal and corrected and literal != corrected else None

    def pop_autocorrect_revert(self) -> tuple[str, str] | None:
        pair = self.last_autocorrect
        self.last_autocorrect = None
        return pair

    def decode_swipe(
        self,
        points: Iterable[tuple[float, float] | tuple[float, float, float]],
        *,
        prev_word: str = '',
        shifted: bool = False,
        caps: bool = False,
        sensitive: bool = False,
        locked: bool = False,
        max_candidates: int = 3,
    ) -> list[str]:
        if sensitive or locked:
            return []
        xy_pts = [(float(p[0]), float(p[1])) for p in points if len(p) >= 2]
        if not xy_pts:
            return []
        if _polyline_length(xy_pts) < MIN_SWIPE_LEN:
            ch = self.nearest_key(xy_pts[0][0], xy_pts[0][1])
            return [ch.upper() if (shifted or caps) else ch] if ch else []

        self.load()
        with self._lock:
            res = _resample_polyline(xy_pts, RESAMPLE_N)
            shp = _normalize_shape(res)

            start_keys = self.neighbors.get(self.nearest_key(*res[0]), set())
            end_keys = self.neighbors.get(self.nearest_key(*res[-1]), set())

            # Detect visited corner/inflection anchor keys along the swipe path.
            anchors: list[str] = []
            for i in range(2, RESAMPLE_N - 2):
                v1x, v1y = res[i][0] - res[i - 2][0], res[i][1] - res[i - 2][1]
                v2x, v2y = res[i + 2][0] - res[i][0], res[i + 2][1] - res[i][1]
                m1 = math.hypot(v1x, v1y)
                m2 = math.hypot(v2x, v2y)
                if m1 < 1e-4 or m2 < 1e-4:
                    continue
                cos_a = max(-1.0, min(1.0, (v1x * v2x + v1y * v2y) / (m1 * m2)))
                if math.degrees(math.acos(cos_a)) > 52.0:
                    ak = self.nearest_key(*res[i])
                    if ak and (not anchors or anchors[-1] != ak):
                        anchors.append(ak)

            # Gather candidates from (start ∪ neighbors) × (end ∪ neighbors).
            cand_entries: list[_WordEntry] = []
            seen_norms: set[str] = set()
            for sk in start_keys:
                for ek in end_keys:
                    for e in self.by_ends.get((sk, ek), ())[:45]:
                        if len(e.norm) < 2 or e.norm in seen_norms:
                            continue
                        seen_norms.add(e.norm)
                        cand_entries.append(e)

            if not cand_entries:
                return []

            pw = (prev_word or '').strip().lower()
            bigram_set = {b.lower(): (len(self.bigrams[pw]) - idx) * 0.28
                          for idx, b in enumerate(self.bigrams.get(pw, ()))}

            # Score template proximity (position L2) + shape L2 + anchor penalty - frequency prior.
            scored: list[tuple[float, str]] = []
            s0 = res[0]
            s1 = res[-1]
            for e in cand_entries:
                tpl = self._word_template(e.norm)
                if tpl is None:
                    continue
                t_res, t_shp = tpl
                pos_err = 0.0
                shp_err = 0.0
                for idx in range(RESAMPLE_N):
                    dx = res[idx][0] - t_res[idx][0]
                    dy = res[idx][1] - t_res[idx][1]
                    pos_err += math.hypot(dx, dy)
                    sx = shp[idx][0] - t_shp[idx][0]
                    sy = shp[idx][1] - t_shp[idx][1]
                    shp_err += math.hypot(sx, sy)
                pos_err /= RESAMPLE_N
                shp_err /= RESAMPLE_N

                end_pen = (
                    math.hypot(s0[0] - t_res[0][0], s0[1] - t_res[0][1])
                    + math.hypot(s1[0] - t_res[-1][0], s1[1] - t_res[-1][1])
                ) * 0.45

                anchor_pen = 0.0
                search_from = 0
                for ak in anchors:
                    found = -1
                    for idx in range(search_from, len(e.norm)):
                        if e.norm[idx] in self.neighbors.get(ak, {ak}):
                            found = idx
                            break
                    if found >= 0:
                        search_from = found + 1
                    else:
                        anchor_pen += 0.06

                freq_bonus = e.log_freq * 0.022
                bg_bonus = bigram_set.get(e.word.lower(), 0.0) * 0.05
                total = pos_err * 1.15 + shp_err * 0.35 + end_pen + anchor_pen - freq_bonus - bg_bonus
                scored.append((total, e.word))

            scored.sort(key=lambda kv: kv[0])
            top: list[str] = []
            for _, w in scored:
                cased = self._apply_case(w, shifted=shifted, caps=caps)
                if cased not in top:
                    top.append(cased)
                if len(top) >= max_candidates:
                    break
            return top

    def ideal_swipe_path(self, word: str, steps_per_seg: int = 4) -> list[tuple[float, float]]:
        """Synthesize a clean swipe path for tests and preview fixtures."""
        pts: list[tuple[float, float]] = []
        norm = [ch for ch in word.lower() if ch in self.coords]
        for i, ch in enumerate(norm):
            p = self.coords[ch]
            if i == 0:
                pts.append(p)
                continue
            prev = self.coords[norm[i - 1]]
            for s in range(1, steps_per_seg + 1):
                t = s / steps_per_seg
                pts.append((prev[0] + (p[0] - prev[0]) * t, prev[1] + (p[1] - prev[1]) * t))
        return pts


def default_user_words_path() -> Path:
    state_home = (os.environ.get('XDG_STATE_HOME') or '').strip()
    base = Path(state_home) if state_home.startswith('/') else Path.home() / '.local' / 'state'
    return base / 'lumenstep' / 'osk_user_words.json'
