# SPDX-License-Identifier: GPL-2.0-or-later
"""Opt-in on-device push-to-talk Voice Dictation, Rambler prose refiner & GTK floating pill."""
from __future__ import annotations

import array
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
import urllib.request
import wave

try:
    import cairo
    import gi
    gi.require_version('Atk', '1.0')
    gi.require_version('Gdk', '3.0')
    gi.require_version('Gio', '2.0')
    gi.require_version('Gtk', '3.0')
    gi.require_version('GtkLayerShell', '0.1')
    gi.require_version('Pango', '1.0')
    gi.require_version('PangoCairo', '1.0')
    from gi.repository import Atk, Gdk, Gio, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo
    from notification_ui import reduced_motion as _ui_reduced_motion
except (ImportError, ValueError):  # pragma: no cover - pure stdlib unit env
    cairo = Atk = Gdk = Gio = GLib = Gtk = Layer = Pango = PangoCairo = None
    _ui_reduced_motion = None


# ---------------------------------------------------------------------------
# Constants (strictly aligned with z16 Vulkan / 8-thread int8 Whisper rules)
# ---------------------------------------------------------------------------

MODEL_CHOICES = (
    ('small.en', 'Small English (Fast · 252 MB)'),
    ('large-v3-turbo', 'Large v3 Turbo (Accurate · 547 MB)'),
    ('distil-medium.en', 'Medium English (Detailed · 785 MB)'),
)
MODEL_KEYS = tuple(k for k, _ in MODEL_CHOICES)
MODEL_LABELS = tuple(label for _, label in MODEL_CHOICES)

VULKAN_MODEL_FILES = (
    'ggml-large-v3-turbo-q5_0.bin',
    'ggml-medium.en-q8_0.bin',
    'ggml-small.en-q8_0.bin',
)

BUNDLED_WHISPER_PATHS = (
    Path('/usr/lib/lumenstep/opt/lumen/whisper-cli'),
    Path('/opt/lumen/whisper-cli'),
)

BUNDLED_STREAM_PATHS = (
    Path('/usr/lib/lumenstep/opt/lumen/lumen-whisper-stream'),
    Path('/opt/lumen/lumen-whisper-stream'),
)

# Pinned quantized whisper.cpp model metadata for explicit personal online installs.
MODEL_CATALOG = {
    'small.en': {
        'label': 'Small English (Fast · 252 MB)',
        'filename': 'ggml-small.en-q8_0.bin',
        'url': 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en-q8_0.bin',
        'sha256': '67a179f608ea6114bd3fdb9060e762b588a3fb3bd00c4387971be4d177958067',
        'size_bytes': 264477561,
    },
    'large-v3-turbo': {
        'label': 'Large v3 Turbo (Accurate · 547 MB)',
        'filename': 'ggml-large-v3-turbo-q5_0.bin',
        'url': 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin',
        'sha256': '394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2',
        'size_bytes': 574041195,
    },
    'distil-medium.en': {
        'label': 'Medium English (Detailed · 785 MB)',
        'filename': 'ggml-medium.en-q8_0.bin',
        'url': 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.en-q8_0.bin',
        'sha256': '43fa2cd084de5a04399a896a9a7a786064e221365c01700cea4666005218f11c',
        'size_bytes': 823382461,
    },
}

FASTER_WHISPER_CPU_THREADS = 8
FASTER_WHISPER_COMPUTE_TYPE = 'int8'
FASTER_WHISPER_VAD_FILTER = True
FASTER_WHISPER_NICE = 15

SAMPLE_RATE = 16000
CHANNELS = 1
SAMPLE_WIDTH = 2
WAVEFORM_BARS = 7
PILL_CANVAS_W = 464
PILL_CANVAS_H = 108
PILL_BODY_W = 440
PILL_BODY_H = 84
PILL_BOTTOM_MARGIN = 92

SOCKET_FILENAME = 'lumen-dictation.sock'
TRIGGER_FILENAME = 'toggle-dictation'
TEST_HOOK_FILENAME = 'lumen-dictation-test.json'
PREF_FILENAME = 'lumenstep-dictation.json'
WAV_DIR_NAME = 'lumen-dictation'
SHORTCUT_LABEL = 'Alt+D / Super+D'

_MAX_SOCK_LINE = 4096
_TEST_ENVELOPE = (0.18, 0.42, 0.68, 0.85, 0.62, 0.36, 0.54, 0.78, 0.90, 0.50, 0.28, 0.64)


# ---------------------------------------------------------------------------
# Environment & Motion Helpers
# ---------------------------------------------------------------------------

def is_reduced_motion(env=None) -> bool:
    if env is None and _ui_reduced_motion is not None:
        try:
            if _ui_reduced_motion():
                return True
        except Exception:
            pass
    environ = os.environ if env is None else env
    if environ.get('LUMEN_REDUCED_MOTION', '').strip().lower() in ('yes', '1', 'true'):
        return True
    rt = environ.get('LUMEN_RUN') or environ.get('XDG_RUNTIME_DIR')
    if rt and (Path(rt) / 'lumen-reduced-motion').exists():
        return True
    return False


def default_runtime_dir(env=None) -> Path:
    environ = os.environ if env is None else env
    return Path(environ.get('LUMEN_RUN') or environ.get('XDG_RUNTIME_DIR') or '/tmp')


def default_whisper_dir(env=None) -> Path:
    environ = os.environ if env is None else env
    explicit = (environ.get('LUMEN_WHISPER_DIR') or '').strip()
    if explicit:
        return Path(explicit)
    data_home = (environ.get('XDG_DATA_HOME') or '').strip()
    if data_home:
        return Path(data_home) / 'lumenstep' / 'whisper'
    return Path.home() / '.local' / 'share' / 'lumenstep' / 'whisper'


def default_pref_path(env=None) -> Path:
    environ = os.environ if env is None else env
    cfg_home = (environ.get('XDG_CONFIG_HOME') or '').strip()
    if cfg_home:
        return Path(cfg_home) / PREF_FILENAME
    return Path.home() / '.config' / PREF_FILENAME


def test_mode_enabled(env=None) -> bool:
    environ = os.environ if env is None else env
    return environ.get('LUMEN_DICTATION_TEST', '').strip() == '1'


def load_test_fixture(runtime_dir: Path | None = None, env=None) -> dict:
    environ = os.environ if env is None else env
    if not test_mode_enabled(environ):
        return {}
    rt = runtime_dir if runtime_dir is not None else default_runtime_dir(environ)
    path = rt / TEST_HOOK_FILENAME
    if not path.is_file():
        return {}
    try:
        parsed = json.loads(path.read_text(encoding='utf-8'))
        return parsed if isinstance(parsed, dict) else {}
    except (OSError, ValueError):
        return {}


def format_elapsed(seconds: float) -> str:
    total = max(0, int(seconds))
    mins, secs = divmod(total, 60)
    return f'{mins}:{secs:02d}'


def _strip_control_chars(text: str, *, allow_newline: bool = True) -> str:
    out = []
    for ch in text:
        code = ord(ch)
        if ch == '\n' and allow_newline:
            out.append(ch)
        elif ch == '\t':
            out.append(' ')
        elif code >= 0x20 and code != 0x7f:
            out.append(ch)
    return ''.join(out)


def _atomic_write_private(path: Path, data: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix='.lumen-dict-', dir=str(path.parent))
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, 'wb') as fh:
            fh.write(data)
            fh.flush()
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


# ---------------------------------------------------------------------------
# Preferences (default Off, Clean up speech On, in-memory only in preview)
# ---------------------------------------------------------------------------

@dataclass
class DictationConfig:
    enabled: bool = False
    clean_speech: bool = True
    model: str = 'small.en'

    @classmethod
    def load(cls, path: Path | None, *, personal: bool = False) -> 'DictationConfig':
        if not personal or path is None or not path.is_file():
            return cls()
        try:
            raw = json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return cls()
        if not isinstance(raw, dict):
            return cls()
        model = raw.get('model') if raw.get('model') in MODEL_KEYS else 'small.en'
        return cls(
            enabled=bool(raw.get('enabled', False)),
            clean_speech=bool(raw.get('clean_speech', True)),
            model=model,
        )

    def save(self, path: Path | None, *, personal: bool = False) -> None:
        if not personal or path is None:
            return
        payload = json.dumps({
            'enabled': bool(self.enabled),
            'clean_speech': bool(self.clean_speech),
            'model': self.model if self.model in MODEL_KEYS else 'small.en',
        }, indent=2).encode('utf-8') + b'\n'
        _atomic_write_private(path, payload, 0o600)


# ---------------------------------------------------------------------------
# Rambler On-Device Prose Refiner
# ---------------------------------------------------------------------------

_DAYS_RE = r'(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)'
_DAY_PART_RE = r'(?:\s+(?:morning|afternoon|evening|night))?'
_MONTHS_RE = r'(?:january|february|march|april|may|june|july|august|september|october|november|december)'
_NUMBER_WORD_RE = r'(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred)'
_TIME_RE = r'(?:\d{1,2}(?::\d{2})?\s*(?:a\.?m\.?|p\.?m\.?|o\'clock)|noon|midnight)'
_DATE_RE = rf'(?:{_MONTHS_RE}\s+\d{{1,2}}(?:st|nd|rd|th)?|\d{{1,2}}(?:st|nd|rd|th))'
_QTY_RE = rf'(?:\d+(?:\.\d+)?|{_NUMBER_WORD_RE})'
_PREPS = frozenset({'on', 'at', 'to', 'in', 'for', 'with', 'by', 'from', 'until', 'about', 'after', 'before', 'around', 'via'})
_QUESTION_STARTERS = frozenset({
    'who', 'what', 'when', 'where', 'why', 'how',
    'are', 'is', 'was', 'were', 'do', 'does', 'did',
    'can', 'could', 'would', 'should', 'will', 'shall', 'have', 'has',
})

_WORD_NUMBERS = {
    'one': '1', 'two': '2', 'three': '3', 'four': '4', 'five': '5',
    'six': '6', 'seven': '7', 'eight': '8', 'nine': '9', 'ten': '10',
}

_PLAIN_RETURN_APPS = frozenset({
    'lumeneditor', 'lumenmail', 'featherpad', 'mousepad', 'gedit',
    'gnome-text-editor', 'kate', 'kwrite', 'code', 'vscodium',
    'subl', 'sublime_text', 'libreoffice', 'obsidian', 'zed',
    'emacs', 'gvim', 'neovide',
})

_STRUCTURAL_REPLACEMENTS = (
    (re.compile(r'(?:,\s*)?\b(?:new|next)\s+paragraph\b[\s,.:;]*', re.I), '\n\n'),
    (re.compile(r'(?:,\s*)?\b(?:(?:new|next)\s+line|line\s+break|(?:press|hit)\s+(?:enter|return))\b[\s,.:;]*', re.I), '\n'),
    (re.compile(r'(?:,\s*)?\bpress\s+tab\b[\s,.:;]*', re.I), '    '),
    (re.compile(r'(?:,\s*)?\b(?:action\s+item|to[- ]?do\s+item|check\s*box|task\s+item)\b(?:\s+colon)?[\s,:]*', re.I), '\n- [ ] '),
    (re.compile(r'(?:,\s*)?\b(?:bullet\s+point|(?:next|new)\s+bullet)\b(?:\s+colon)?[\s,:]*', re.I), '\n- '),
    (re.compile(r'(?:^|\n|[,.;:!?]\s*)\bbullet\s+colon[\s,:]*', re.I), '\n- '),
    (re.compile(r'(?:^|\n|[,.;:!?]\s*)\b(?:sub\s*heading|section\s+heading)\b(?:\s+colon)?[\s,:]+', re.I), '\n## '),
    (re.compile(r'(?:^|\n|[,.;:!?]\s*)\b(?:heading\s+colon|main\s+heading(?:\s+colon)?)\b[\s,:]*', re.I), '\n# '),
)

_NUMBERED_ITEM_RE = re.compile(
    r'(?:^|\n|[,.;:!?]\s*)\b(?:number|item|step)\s+'
    r'(\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten)\b'
    r'(?:\s+colon|\s*[,:])[\s,:]*',
    re.I,
)

# Context-safe bare "Enter": matches standalone "Enter" or pause-punctuated ", enter," / ". Enter."
# without turning prose verbs ("Please enter your password", "Do not enter.") into line breaks.
_STANDALONE_BREAK_RE = re.compile(
    r'^\s*(?:(?P<para>(?:new|next)\s+paragraph)'
    r'|(?P<line>(?:new|next)\s+line|line\s+break|(?:press|hit)\s+(?:enter|return)|enter|return)'
    r'|(?P<tab>press\s+tab|tab))[\s,.;:!?]*$',
    re.I,
)
_LEADING_BREAK_RE = re.compile(
    r'^\s*(?:(?:new|next)\s+paragraph|(?:new|next)\s+line|line\s+break|(?:press|hit)\s+(?:enter|return)|enter\s*[,.;:!?]+)',
    re.I,
)
_PUNCT_ENTER_CMD_RE = re.compile(
    r'(?P<lead>^|[,.;:!?\n])\s*\benter\b(?:\s*[,.;:!?]+[ \t]*|[ \t]*$)',
    re.I,
)
_ENTER_BEFORE_STRUCT_RE = re.compile(
    r'(?:,\s*|\s+)\benter\b[\s,.:;]+(?=(?:bullet\s+point|(?:next|new)\s+bullet|action\s+item|to[- ]?do\s+item|check\s*box|(?:number|item|step)\s+(?:\d|one|two|three|four|five)))',
    re.I,
)

_EXPLICIT_PUNCT = (
    (re.compile(r'\s*\b(?:ellipsis|dot\s+dot\s+dot)\b', re.I), '…'),
    (re.compile(r'\s*\bem\s+dash\b\s*', re.I), '—'),
    (re.compile(r'\s+\bhyphen\b\s+', re.I), '-'),
    (re.compile(r'\b(?:open|begin)\s+quote\b\s*', re.I), '"'),
    (re.compile(r'\s*\b(?:close|end)\s+quote\b', re.I), '"'),
    (re.compile(r'\bopen\s+paren(?:thesis)?\b\s*', re.I), '('),
    (re.compile(r'\s*\bclose\s+paren(?:thesis)?\b', re.I), ')'),
    (re.compile(r'\bopen\s+bracket\b\s*', re.I), '['),
    (re.compile(r'\s*\bclose\s+bracket\b', re.I), ']'),
    (re.compile(r'\s+\bforward\s+slash\b\s+', re.I), '/'),
    (re.compile(r'\s*\bquestion\s+mark\b', re.I), '?'),
    (re.compile(r'\s*\bexclamation\s+(?:point|mark)\b', re.I), '!'),
    (re.compile(r'\s*\bsemicolon\b', re.I), ';'),
    (re.compile(r'\s*\bcolon\b', re.I), ':'),
    (re.compile(r'\s*\bcomma\b', re.I), ','),
    (re.compile(r'\s*\b(?:period|full\s+stop)\b', re.I), '.'),
)

_SCRATCH_RE = re.compile(
    r'(?:[,.;:!?\u2014-]*\s+|\A)(?:(?:oh|no|wait)[,\s]+)?(?:scratch\s+that|never\s+mind|forget\s+that|delete\s+that|undo\s+that)\b[\s,.!?:;]*',
    re.I,
)

_INLINE_DELETE_WORD_RE = re.compile(
    r'(?:[,.;:!?]*\s+|\A)(?:delete|erase)\s+last\s+word\b[\s,.:;]*',
    re.I,
)
_INLINE_DELETE_LINE_RE = re.compile(
    r'(?:[,.;:!?]*\s+|\A)(?:(?:delete|erase)\s+last\s+line|clear\s+line)\b[\s,.:;]*',
    re.I,
)
_POLISH_CMD_CORE_RE = (
    r'(?:please\s+)?(?:'
    r'polish\s+(?:that|this|it)(?:\s+up)?'
    r'|clean\s+(?:that|this|it)\s+up'
    r'|proofread\s+(?:that|this|it)'
    r')'
)
_POLISH_TRAILING_RE = re.compile(
    rf'(?:[,.;:!?\u2014-]*\s+|\A)(?:(?:um+|uh+|er+|ah+|oh|and|so)[,\s]+)*{_POLISH_CMD_CORE_RE}\b[\s,.!?:;…]*$',
    re.I,
)
_DANGLING_POLISH_RE = re.compile(
    r'(?:[,.;:!?\u2014-]+\s*(?:(?:um+|uh+|er+|ah+)[,\s]+)*(?:please\s+)?(?:polish|clean(?:\s+(?:that|this|it))?|proofread)'
    r'|\s+please\s+(?:polish|clean(?:\s+(?:that|this|it))?|proofread)'
    r'|\A\s*(?:(?:um+|uh+|er+|ah+)[,\s]+)*(?:please\s+)?(?:polish|clean\s+(?:that|this|it)|proofread))'
    r'\s*[,.;:…]*$',
    re.I,
)
_LEADING_POLISH_ONLY_RE = re.compile(
    rf'^\s*(?:(?:oh|um+|uh+|er+|ah+)[,\s]+)*{_POLISH_CMD_CORE_RE}\b[\s,.!?:;…]*$',
    re.I,
)
_LEADING_SESSION_EDIT_RE = re.compile(
    r'^\s*(?:(?:oh|no|wait)[,\s]+)?(?:'
    r'scratch\s+that|never\s+mind|forget\s+that|delete\s+that|undo\s+that'
    r'|(?:delete|erase)\s+last\s+(?:word|line)|clear\s+line'
    rf'|{_POLISH_CMD_CORE_RE}'
    r'|no[\s,]+wait|oh[\s,]+wait|wait[\s,]+no|i\s+mean|make\s+that|actually(?=\s*[,:]|\s+\S)'
    r')\b',
    re.I,
)

_CORRECTION_MARKER_RE = re.compile(
    r'(?:[,.;:!?\u2014-]*\s+(?:no[\s,]+wait|oh[\s,]+wait|wait[\s,]+no|i\s+mean|make\s+that)\b[\s,]*'
    r'|(?:,\s*|\s+)actually\b[\s,]*)',
    re.I,
)

_DANGLING_CORRECTION_RE = re.compile(
    r'(?:[,.;:!?\u2014-]*\s+(?:no[\s,]+wait|oh[\s,]+wait|wait[\s,]+no|i\s+mean|make\s+that)'
    r'|(?:,\s*|\s+)actually)\s*[,.;:…]*$',
    re.I,
)

_NP_BOUNDARY_WORDS = frozenset({
    'and', 'or', 'but', 'some', 'any', 'the', 'a', 'an',
    'my', 'your', 'our', 'his', 'her', 'their', 'this', 'that', 'these', 'those',
})
_CLAUSE_VERBS = frozenset({
    'is', 'are', 'was', 'were', 'get', 'got', 'buy', 'grab', 'pick', 'picked',
    'need', 'want', 'have', 'had', 'make', 'take', 'bring', 'call', 'send',
    'order', 'ordered', 'up', 'out', 'off',
})
_CONTINUATION_PREPS = frozenset({
    'from', 'at', 'in', 'on', 'for', 'with', 'to', 'by', 'before', 'after',
    'until', 'under', 'over', 'into', 'near', 'around', 'about', 'via',
    'because', 'while', 'during', 'through', 'without',
})


def _strip_fillers(text: str) -> str:
    # Multi-word conversational fillers first.
    text = re.sub(r'(?:,\s*|\s+\b|\A)(?:like[,\s]+you\s+know|you\s+know[,\s]+like)\b(?:\s*,)?', ' ', text, flags=re.I)
    text = re.sub(r'(?:,\s*|\s+\b|\A)(?:you\s+know|i\s+guess|sort\s+of|kind\s+of|uh[\s-]+huh)\b(?:\s*,)?', ' ', text, flags=re.I)
    # Vocal hesitations.
    text = re.sub(r'\b(?:um+|uh+|er+|ah+|hmm+|hm+)\b[,;]*', ' ', text, flags=re.I)
    # Context-safe filler "like" surrounded by commas or clause lead-in hesitation.
    text = re.sub(r',\s*like\s*,', ',', text, flags=re.I)
    text = re.sub(r'(^|[.!?]\s+|\n(?:- (?:\[ \] )?)?)like,\s+', r'\1', text, flags=re.I)
    # Collapse filler-only punctuation artifacts.
    text = re.sub(r'(^|\n)\s*[,;]+\s*', r'\1', text)
    text = re.sub(r',\s*,+', ',', text)
    text = re.sub(r' {2,}', ' ', text)
    return text


def _collapse_stutters(text: str) -> str:
    # Collapse adjacent repeated words ("the the" -> "the", "we, we" -> "we").
    pattern = re.compile(r'\b([A-Za-z][A-Za-z\']*)\b(?:(?:\s*,\s*|\s+)\1\b)+', re.I)
    return pattern.sub(r'\1', text)


def _strip_scratch_that(text: str) -> str:
    while True:
        m = _SCRATCH_RE.search(text)
        if not m:
            break
        before = text[:m.start()]
        after = text[m.end():].lstrip(' ,;:')
        # Drop back to the previous sentence boundary or newline, keeping prior completed sentences.
        boundary = max(before.rfind('.'), before.rfind('!'), before.rfind('?'), before.rfind('\n'))
        if boundary >= 0:
            kept_prefix = before[:boundary + 1]
            # Preserve list prefix if "scratch that" cleared only the current bullet body.
            if before[boundary] == '\n':
                list_match = re.match(r'^(- (?:\[ \] )?)', before[boundary + 1:])
                if list_match and after and not after.startswith('- '):
                    kept_prefix += list_match.group(1)
            if after and kept_prefix and not kept_prefix.endswith(('\n', ' ')):
                kept_prefix += ' '
            text = kept_prefix + after
        else:
            text = after
    return text


def _split_replacement_and_continuation(repl_clause: str) -> tuple[str, str]:
    """Separate a short replacement noun phrase from a trailing prepositional/clause continuation."""
    comma_idx = repl_clause.find(',')
    if comma_idx > 0:
        head = repl_clause[:comma_idx].strip()
        rest = repl_clause[comma_idx:]
        head_words = head.split()
        rest_stripped = rest.lstrip(' ,')
        rest_first = rest_stripped.split()[0].lower().strip(',.:;!?') if rest_stripped else ''
        if 1 <= len(head_words) <= 4 and (rest_first in _CONTINUATION_PREPS or rest_first in ('and', 'but', 'so', 'then')):
            return head, rest

    words = repl_clause.split()
    if len(words) >= 3 and words[0].lower().strip(',.:;!?') not in _CONTINUATION_PREPS:
        for idx in range(1, min(4, len(words) - 1)):
            tok = words[idx].lower().strip(',.:;!?')
            if tok in _CONTINUATION_PREPS:
                return ' '.join(words[:idx]), ' ' + ' '.join(words[idx:])
    return repl_clause, ''


def _replace_span_for_correction(before: str, after: str) -> str:
    """Replace the superseded span at the end of `before` with the replacement in `after`."""
    before_s = before.rstrip(' ,;:')
    after_s = after.lstrip(' ,;:')
    if not before_s:
        return after_s
    if not after_s:
        return before_s

    # Preserve completed sentences before the active clause.
    boundary = max(before_s.rfind('.'), before_s.rfind('!'), before_s.rfind('?'), before_s.rfind('\n'))
    if boundary >= 0:
        prefix = before_s[:boundary + 1]
        clause = before_s[boundary + 1:].lstrip()
        sep = '' if before_s[boundary] == '\n' else ' '
    else:
        prefix = ''
        clause = before_s
        sep = ''

    # Keep list marker prefix out of replacement matching.
    list_prefix = ''
    lm = re.match(r'^(- (?:\[ \] )?)', clause)
    if lm:
        list_prefix = lm.group(1)
        clause = clause[len(list_prefix):]

    # Split off any trailing sentence/clause after the replacement phrase.
    tail = ''
    tail_m = re.search(r'([.!?;]\s+.*|\n.*)$', after_s)
    if tail_m:
        repl_clause = after_s[:tail_m.start()].rstrip(' ,;:')
        tail = tail_m.group(1)
    else:
        repl_clause = after_s.rstrip(' ,;:')

    # 1. Repeated 2-word anchor phrase (e.g. "meet on Tuesday, no wait, meet on Wednesday").
    repl_words = repl_clause.split()
    clause_words = clause.split()
    if len(repl_words) >= 2:
        first_two = [w.lower().strip(',.:;') for w in repl_words[:2]]
        for idx in range(len(clause_words) - 2, -1, -1):
            pair = [clause_words[idx].lower().strip(',.:;'), clause_words[idx + 1].lower().strip(',.:;')]
            if pair == first_two:
                new_clause = ' '.join(clause_words[:idx] + repl_words)
                return f'{prefix}{sep}{list_prefix}{new_clause}{tail}'

    repl_np, continuation = _split_replacement_and_continuation(repl_clause)
    np_words = repl_np.split()

    # 1b. Shared trailing head-noun replacement ("dog food, I mean cat food, from the grocery store",
    #     "dark roast coffee, no wait light roast coffee", "whole milk, actually oat milk").
    if len(np_words) >= 2 and len(clause_words) >= 2:
        head_tok = np_words[-1].lower().strip(',.:;!?')
        clause_last = clause_words[-1].lower().strip(',.:;!?')
        if head_tok and head_tok == clause_last and head_tok not in (_PREPS | _NP_BOUNDARY_WORDS):
            replace_start = len(clause_words) - 1
            max_back = min(len(np_words) - 1, 3, replace_start)
            for step in range(1, max_back + 1):
                cand_raw = clause_words[len(clause_words) - 1 - step]
                cand_clean = cand_raw.lower().strip(',.:;!?')
                if cand_raw.endswith(',') or cand_clean in (_PREPS | _NP_BOUNDARY_WORDS | _CLAUSE_VERBS):
                    break
                replace_start = len(clause_words) - 1 - step
            kept = ' '.join(clause_words[:replace_start])
            joined = f'{kept} {repl_np}'.strip() if kept else repl_np
            return f'{prefix}{sep}{list_prefix}{joined}{continuation}{tail}'

    # 1c. Repeated single structural anchor word in recent suffix ("the downtown cafe, no wait the uptown cafe").
    if np_words:
        first_tok = np_words[0].lower().strip(',.:;!?')
        if first_tok in (_NP_BOUNDARY_WORDS | _PREPS):
            search_floor = max(0, len(clause_words) - 6)
            for idx in range(len(clause_words) - 1, search_floor - 1, -1):
                if clause_words[idx].lower().strip(',.:;!?') == first_tok:
                    kept = ' '.join(clause_words[:idx])
                    joined = f'{kept} {repl_np}'.strip() if kept else repl_np
                    return f'{prefix}{sep}{list_prefix}{joined}{continuation}{tail}'

    # 2. Semantic category replacement (days, times, dates, quantities).
    first_chunk_m = re.match(r'^([^,]+)(,.*)?$', repl_clause)
    repl_head = first_chunk_m.group(1).strip() if first_chunk_m else repl_clause
    repl_rest = (first_chunk_m.group(2) or '') if first_chunk_m else ''

    # Day of week (+ optional morning/afternoon/evening/night).
    if re.match(rf'^{_DAYS_RE}{_DAY_PART_RE}\b', repl_head, re.I):
        m = re.search(rf'\b{_DAYS_RE}{_DAY_PART_RE}\b[^,]*$', clause, re.I)
        if m:
            return f'{prefix}{sep}{list_prefix}{clause[:m.start()]}{repl_head}{repl_rest}{tail}'

    # Time expression ("at 3 PM, actually 4 PM").
    if re.match(rf'^{_TIME_RE}\b', repl_head, re.I):
        m = re.search(rf'\b{_TIME_RE}\b[^,]*$', clause, re.I)
        if m:
            return f'{prefix}{sep}{list_prefix}{clause[:m.start()]}{repl_head}{repl_rest}{tail}'

    # Month / ordinal date.
    if re.match(rf'^{_DATE_RE}\b', repl_head, re.I):
        m = re.search(rf'\b{_DATE_RE}\b[^,]*$', clause, re.I)
        if m:
            return f'{prefix}{sep}{list_prefix}{clause[:m.start()]}{repl_head}{repl_rest}{tail}'

    # Quantity (+ optional shared unit noun).
    qty_after = re.match(rf'^({_QTY_RE})(?:\s+([A-Za-z]+))?$', repl_head, re.I)
    if qty_after:
        new_num, new_unit = qty_after.group(1), qty_after.group(2)
        if new_unit:
            m = re.search(rf'\b{_QTY_RE}\s+{re.escape(new_unit)}\b$', clause, re.I)
            if m:
                return f'{prefix}{sep}{list_prefix}{clause[:m.start()]}{repl_head}{repl_rest}{tail}'
        m = re.search(rf'\b{_QTY_RE}\b(?=\s+[A-Za-z]+$|$)', clause, re.I)
        if m:
            return f'{prefix}{sep}{list_prefix}{clause[:m.start()]}{new_num}{clause[m.end():]}{repl_rest}{tail}'

    # 3. Preposition / conjunction / determiner / comma-item noun-phrase replacement
    #    ("book a flight to Boston, no wait, Chicago",
    #     "bacon, eggs, and cookies, I mean crackers, from the grocery store").
    if 1 <= len(np_words) <= 4 and clause_words:
        if np_words[0].lower().strip(',.:;!?') == clause_words[0].lower().strip(',.:;!?'):
            return f'{prefix}{sep}{list_prefix}{repl_np}{continuation}{tail}'
        floor = max(0, len(clause_words) - 5)
        for idx in range(len(clause_words) - 2, floor - 1, -1):
            raw_w = clause_words[idx]
            clean_w = raw_w.lower().strip(',.:;!?')
            if raw_w.endswith(',') or clean_w in _PREPS or clean_w in _NP_BOUNDARY_WORDS:
                if clean_w in _PREPS and np_words[0].lower().strip(',.:;!?') in _PREPS:
                    kept = ' '.join(clause_words[:idx])
                else:
                    kept = ' '.join(clause_words[:idx + 1])
                joined = f'{kept} {repl_np}'.strip() if kept else repl_np
                return f'{prefix}{sep}{list_prefix}{joined}{continuation}{tail}'
        if len(clause_words) == 2 and len(np_words) <= 2:
            return f'{prefix}{sep}{list_prefix}{clause_words[0]} {repl_np}{continuation}{tail}'

    # 4. General span replacement: replace the last clause segment after a comma if present, else the whole clause.
    if ',' in clause:
        head = clause.rsplit(',', 1)[0].rstrip()
        return f'{prefix}{sep}{list_prefix}{head}, {repl_clause}{tail}'
    return f'{prefix}{sep}{list_prefix}{repl_clause}{tail}'


def _apply_self_corrections(text: str, *, streaming: bool = False) -> str:
    # First resolve "scratch that" / "never mind" / "forget that".
    text = _strip_scratch_that(text)
    if streaming:
        # Hold dangling trailing correction cue ("...dog food, I mean") until replacement words arrive.
        text = _DANGLING_CORRECTION_RE.sub('', text)
    # Then resolve inline correction markers left-to-right.
    while True:
        m = _CORRECTION_MARKER_RE.search(text)
        if not m:
            break
        marker_text = m.group(0).lower()
        # Only treat bare "actually" as a self-correction if preceded by clause content (or preceded by a comma).
        if 'actually' in marker_text and ',' not in marker_text:
            before_clause = text[:m.start()].strip()
            if len(before_clause.split()) < 2:
                # Neutral sentence-leading "actually" — keep word and stop looping on it.
                text = text[:m.start()] + text[m.start():m.end()].replace('actually', '\x00ACT\x00') + text[m.end():]
                continue
        before = text[:m.start()]
        after = text[m.end():]
        if not before.strip():
            text = after.lstrip(' ,;:')
            continue
        if streaming and not after.strip(' ,.;:…'):
            text = before.rstrip(' ,;:')
            break
        text = _replace_span_for_correction(before, after)
    return text.replace('\x00ACT\x00', 'actually')


_DOTTED_ABBREV_RE = re.compile(r'\b([ap]\.m\.|e\.g\.|i\.e\.|u\.s\.|u\.k\.)', re.I)


def _apply_inline_deletions(text: str) -> str:
    """Resolve spoken 'delete last word' and 'delete last line' editing commands."""
    while True:
        m = _INLINE_DELETE_LINE_RE.search(text)
        if not m:
            break
        before = text[:m.start()]
        after = text[m.end():].lstrip(' ,;:')
        nl = before.rfind('\n')
        kept = before[:nl + 1] if nl >= 0 else ''
        text = kept + after
    while True:
        m = _INLINE_DELETE_WORD_RE.search(text)
        if not m:
            break
        before = text[:m.start()].rstrip(' ,;:.!?')
        after = text[m.end():].lstrip(' ,;:')
        before = re.sub(r'\S+$', '', before).rstrip(' ')
        if before and after and not before.endswith('\n'):
            text = f'{before} {after}'
        else:
            text = before + after
    return text


def _replace_enter_and_numbered_commands(text: str) -> str:
    def _enter_repl(match: re.Match) -> str:
        lead = match.group('lead') or ''
        # Keep sentence period/question/exclamation before ". Enter.", drop separating comma.
        kept_lead = lead if lead in ('.', '!', '?', '\n') else ''
        return f'{kept_lead}\n'

    text = _ENTER_BEFORE_STRUCT_RE.sub('\n', text)
    text = _PUNCT_ENTER_CMD_RE.sub(_enter_repl, text)

    def _num_repl(match: re.Match) -> str:
        raw_n = match.group(1).lower()
        digit = _WORD_NUMBERS.get(raw_n, raw_n)
        lead = match.group(0)
        keep_punct = ''
        if lead and lead[0] in ('.', '!', '?'):
            keep_punct = lead[0]
        return f'{keep_punct}\n{digit}. '

    text = _NUMBERED_ITEM_RE.sub(_num_repl, text)
    return text


_LIST_OR_HEADING_PREFIX_RE = re.compile(r'^(- \[ \] |- |\d{1,2}\. |## |# )(.*)$')


def _capitalize_and_punctuate_line(
    line: str,
    *,
    streaming: bool = False,
    suppress_auto_period: bool = False,
) -> str:
    if not line.strip():
        return ''
    if line in ('    ',):
        return line
    prefix = ''
    body = line.strip()
    pm = _LIST_OR_HEADING_PREFIX_RE.match(body)
    if pm:
        prefix = pm.group(1)
        body = pm.group(2).strip()
    elif body in ('-', '- [ ]', '#', '##') or re.fullmatch(r'\d{1,2}\.', body):
        # Preserve bare spoken list/heading prefix ("bullet point", "action item") before item words arrive!
        return body + ' '
    if not body:
        return prefix

    # Protect dotted abbreviations (e.g., "4 p.m.", "a.m.", "e.g.") from punctuation splitting.
    saved_abbrevs: list[str] = []

    def _stash_abbrev(match: re.Match) -> str:
        token = match.group(1)
        idx = len(saved_abbrevs)
        saved_abbrevs.append(token.lower() if token[0].lower() in ('a', 'p', 'e', 'i') else token.upper())
        return f'\x01ABBR{idx}\x01'

    body = _DOTTED_ABBREV_RE.sub(_stash_abbrev, body)

    # Clean punctuation spacing without breaking decimals (3.14), thousands (1,000) or times (10:30).
    body = re.sub(r'\s+([,.;:!?…])', r'\1', body)
    body = re.sub(r'([;!?])(?=[A-Za-z0-9])', r'\1 ', body)
    body = re.sub(r'([,:])(?=[A-Za-z])', r'\1 ', body)
    body = re.sub(r'(?<=[A-Za-z]{2})\.(?=[A-Z])', '. ', body)
    body = re.sub(r',{2,}', ',', body)
    body = re.sub(r'(?<!\.)\.{2}(?!\.)', '.', body)
    body = re.sub(r',\s*([.!?:;])', r'\1', body)
    body = re.sub(r' {2,}', ' ', body).strip()

    # Capitalize standalone pronoun "I" and contractions.
    body = re.sub(r'\bi\b(?=(?:\'(?:m|ve|ll|d))?\b)', 'I', body)

    # Capitalize first letter of line and letters after terminal punctuation.
    chars = list(body)
    cap_next = True
    in_token = False
    for idx, ch in enumerate(chars):
        if ch == '\x01':
            in_token = not in_token
            if not in_token:
                cap_next = False
            continue
        if in_token:
            continue
        if cap_next and ch.isalpha():
            chars[idx] = ch.upper()
            cap_next = False
        elif ch in '.!?':
            # Do not treat decimal points (3.14) as sentence boundaries.
            prev_digit = idx > 0 and chars[idx - 1].isdigit()
            next_digit = idx + 1 < len(chars) and chars[idx + 1].isdigit()
            if not (ch == '.' and prev_digit and next_digit):
                cap_next = True
    body = ''.join(chars)

    for idx, tok in enumerate(saved_abbrevs):
        body = body.replace(f'\x01ABBR{idx}\x01', tok)

    if streaming:
        # While actively dictating mid-sentence, strip Whisper's speculative trailing period/comma
        # so the next spoken words append smoothly without backspacing punctuation on every tick.
        if body.endswith(('.', ',')) and not any(body.lower().endswith(ab) for ab in ('a.m.', 'p.m.', 'e.g.', 'i.e.', 'u.s.', 'u.k.')):
            body = body[:-1].rstrip()
        return (prefix + body) if body else prefix

    # Smart terminal punctuation for ordinary prose lines (skip list items, headings, short list rows & colon headings).
    if not prefix and not suppress_auto_period and body[-1] not in '.!?:;…"':
        first_word = re.match(r'^([A-Za-z]+)', body)
        is_imperative_do_not = bool(re.match(r'^do\s+not\b', body, re.I))
        if first_word and first_word.group(1).lower() in _QUESTION_STARTERS and not is_imperative_do_not and ',' not in body:
            body += '?'
        else:
            body += '.'
    return prefix + body


_ANSI_CSI_RE = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')
_NON_SPEECH_TAG_RE = re.compile(
    r'(?:\[\s*(?:blank[_\s-]*audio|silence|inaudible|unintelligible|music|singing|applause|'
    r'laughter|noise|static|pause|cough(?:ing)?|sigh(?:s|ing)?|clears?\s+throat|typing|'
    r'clicking|sound[^\]]*|audio[^\]]*)\s*\]'
    r'|\(\s*(?:blank[_\s-]*audio|silence|inaudible|unintelligible|music|singing|applause|'
    r'laughter|noise|static|pause|cough(?:ing)?|sigh(?:s|ing)?|clears?\s+throat|typing|'
    r'clicking)\s*\)'
    r'|\*\s*(?:blank[_\s-]*audio|silence|music|sigh(?:s|ing)?|cough(?:s|ing)?|laughs?)\s*\*)',
    re.I,
)


def clean_whisper_raw_output(raw_text: str) -> str:
    """Strip ANSI escapes and Whisper non-speech acoustic tags such as [BLANK_AUDIO]."""
    if not isinstance(raw_text, str):
        return ''
    cleaned = _ANSI_CSI_RE.sub('', raw_text)
    cleaned = _NON_SPEECH_TAG_RE.sub(' ', cleaned)
    lines = [re.sub(r'[ \t]{2,}', ' ', ln).strip() for ln in cleaned.replace('\r\n', '\n').replace('\r', '\n').split('\n')]
    return '\n'.join(ln for ln in lines if ln).strip()


def extract_polish_request(raw_text: str, *, streaming: bool = False) -> tuple[str, bool]:
    """Strip a trailing spoken 'polish that' / 'clean that up' / 'proofread that' command if present."""
    if not isinstance(raw_text, str) or not raw_text.strip():
        return '', False
    cleaned = clean_whisper_raw_output(raw_text).strip()
    if not cleaned:
        return '', False
    m = _POLISH_TRAILING_RE.search(cleaned)
    if m:
        kept = cleaned[:m.start()].rstrip(' ,;:')
        return kept, True
    if streaming:
        dm = _DANGLING_POLISH_RE.search(cleaned)
        if dm:
            return cleaned[:dm.start()].rstrip(' ,;:'), False
    return raw_text, False


_CHATBOT_PREAMBLE_RE = re.compile(
    r'^(?:sure[,!.\s]|certainly[,!.\s]|of course[,!.\s]|here(?:\'s| is)\b|i can(?:not|\'t)\b|as an ai\b)',
    re.I,
)


def accept_polished_dictation(original: str, candidate: str) -> str:
    """Validate local LLM dictation polish output and preserve leading/trailing line breaks."""
    if not isinstance(original, str) or not original.strip():
        return original
    if not isinstance(candidate, str):
        return original
    lead_nls = len(original) - len(original.lstrip('\n'))
    trail_nls = len(original) - len(original.rstrip('\n'))
    orig_core = original.strip()
    cand_core = candidate.strip()
    if not cand_core:
        return original
    ratio = len(cand_core) / max(1, len(orig_core))
    if not (0.40 <= ratio <= 2.2):
        return original
    if _CHATBOT_PREAMBLE_RE.match(cand_core) and not _CHATBOT_PREAMBLE_RE.match(orig_core):
        return original
    if orig_core.count('\n') >= 2 and cand_core.count('\n') == 0:
        return original
    return ('\n' * min(2, lead_nls)) + cand_core + ('\n' * min(2, trail_nls))


def refine_prose(raw_text: str, clean_speech: bool = True, *, streaming: bool = False) -> str:
    """Refine raw speech transcript locally (Rambler-style prose cleanup)."""
    if not isinstance(raw_text, str):
        return ''
    stripped_raw = clean_whisper_raw_output(raw_text)
    if not stripped_raw:
        return ''
    text = _strip_control_chars(stripped_raw, allow_newline=True)
    if not clean_speech:
        lines = [re.sub(r' {2,}', ' ', ln).strip() for ln in text.split('\n')]
        joined = '\n'.join(lines).strip()
        if streaming and joined.endswith(('.', ',')):
            joined = joined[:-1].rstrip()
        return joined

    # 1. Strip hesitations BEFORE resolving commands/corrections so "um, enter" or "uh, no wait" matches cleanly.
    text = _strip_fillers(text).strip()
    if not text:
        return ''

    # 1b. Fast-path standalone break/tab commands ("Enter", "New line", "New paragraph", "Press tab").
    sb = _STANDALONE_BREAK_RE.match(text)
    if sb:
        if sb.group('para'):
            return '\n\n'
        if sb.group('line'):
            return '\n'
        return '    '

    keep_leading_break = bool(_LEADING_BREAK_RE.match(text))

    # 2. Spoken structural cues, Enter/numbered list commands & explicit punctuation.
    text = _ENTER_BEFORE_STRUCT_RE.sub('\n', text)
    text = _PUNCT_ENTER_CMD_RE.sub(
        lambda m: f"{m.group('lead') if (m.group('lead') or '') in ('.', '!', '?', '\n') else ''}\n",
        text,
    )
    for regex, repl in _STRUCTURAL_REPLACEMENTS:
        text = regex.sub(repl, text)
    text = _replace_enter_and_numbered_commands(text)
    for regex, repl in _EXPLICIT_PUNCT:
        text = regex.sub(repl, text)

    # Collapse accidental double newline when "new line" is immediately followed by "bullet point" / "action item".
    text = re.sub(r'[ \t]+\n', '\n', text)
    text = re.sub(r'\n[ \t]+(?![ ])', '\n', text)
    text = re.sub(r'\n{2,}(- (?:\[ \] )?|\d{1,2}\. )', r'\n\1', text)
    text = re.sub(r'\n{3,}', '\n\n', text)

    # 3. Mid-sentence self-corrections ("no wait", "actually", "I mean", "scratch that", "delete last word/line").
    text = _apply_inline_deletions(text)
    text = _apply_self_corrections(text, streaming=streaming)

    # 4. Re-strip any fillers exposed by correction removal, then collapse word stutters.
    text = _strip_fillers(text)
    text = _collapse_stutters(text)

    # Preserve intentional leading/trailing line breaks spoken by the user ("...new line", "...new paragraph").
    leading_nls = 0
    if keep_leading_break:
        while leading_nls < len(text) and text[leading_nls] == '\n':
            leading_nls += 1
        leading_nls = min(2, leading_nls)
    trailing_nls = 0
    idx_end = len(text) - 1
    while idx_end >= 0 and text[idx_end] in (' ', '\t'):
        idx_end -= 1
    while idx_end >= 0 and text[idx_end] == '\n':
        trailing_nls += 1
        idx_end -= 1
    trailing_nls = min(2, trailing_nls)

    core = text.strip('\n')
    if not core.strip() and core != '    ':
        total_nls = max(leading_nls, trailing_nls)
        return '\n' * total_nls

    # 5. Per-line capitalization & smart punctuation.
    raw_lines = core.split('\n')
    has_single_nl_list = len(raw_lines) >= 2 and '' not in raw_lines
    out_lines = []
    for line_idx, raw_line in enumerate(raw_lines):
        if raw_line == '':
            if out_lines and out_lines[-1] != '':
                out_lines.append('')
            continue
        is_active_tail = streaming and (line_idx == len(raw_lines) - 1) and trailing_nls == 0
        # Keep 1-word newline-separated list entries ("Milk\nEggs\nBread") free of forced periods.
        word_count = len(raw_line.strip().split())
        short_list_row = has_single_nl_list and word_count == 1
        formatted = _capitalize_and_punctuate_line(
            raw_line,
            streaming=is_active_tail,
            suppress_auto_period=short_list_row,
        )
        if formatted:
            out_lines.append(formatted)
    while out_lines and out_lines[-1] == '':
        out_lines.pop()
    result = '\n'.join(out_lines)
    if leading_nls > 0 and result:
        result = ('\n' * leading_nls) + result
    if trailing_nls > 0 and result:
        result = result + ('\n' * trailing_nls)
    return result


def stabilize_streaming_prose(prev_refined: str, curr_refined: str, *, speaking_now: bool = False) -> str:
    """Apply LocalAgreement-2 tail stabilization while mid-syllable without delaying structural breaks or corrections."""
    if not curr_refined:
        return ''
    if not speaking_now:
        return curr_refined
    # Structural line breaks or bare list/heading prefixes at the tail emit immediately!
    if curr_refined.endswith(('\n', '- ', '- [ ] ', '# ', '## ')) or re.search(r'(?:^|\n)\d{1,2}\. $', curr_refined):
        return curr_refined
    lines = curr_refined.split('\n')
    last_line = lines[-1]
    prefix = ''
    body = last_line
    pm = _LIST_OR_HEADING_PREFIX_RE.match(last_line)
    if pm:
        prefix = pm.group(1)
        body = pm.group(2)
    words = body.split(' ') if body else []
    prev_last = prev_refined.split('\n')[-1] if prev_refined else ''
    prev_pm = _LIST_OR_HEADING_PREFIX_RE.match(prev_last)
    prev_body = prev_pm.group(2) if prev_pm else prev_last
    prev_words = prev_body.split(' ') if prev_body else []
    if len(words) <= 1:
        if prev_words and words == prev_words[-len(words):]:
            return curr_refined
        if prefix:
            return '\n'.join([*lines[:-1], prefix]) if lines[:-1] else prefix
        return '\n'.join(lines[:-1])
    if prev_words and words[-1].rstrip(',.:;!?') == prev_words[-1].rstrip(',.:;!?'):
        return curr_refined
    stable_body = ' '.join(words[:-1]).rstrip(' ,')
    stable_last = prefix + stable_body
    if lines[:-1]:
        return '\n'.join([*lines[:-1], stable_last]) if stable_last else '\n'.join(lines[:-1])
    return stable_last


# ---------------------------------------------------------------------------
# Pure-stdlib PCM RMS & 7-Bar Waveform Smoothing
# ---------------------------------------------------------------------------

def pcm16_rms(chunk: bytes) -> float:
    """Compute normalized RMS amplitude [0.0, 1.0] for 16-bit little-endian PCM."""
    usable = len(chunk) & ~1
    if usable <= 0:
        return 0.0
    samples = array.array('h')
    samples.frombytes(chunk[:usable])
    if sys.byteorder != 'little':
        samples.byteswap()
    n = len(samples)
    if n == 0:
        return 0.0
    acc = 0
    for s in samples:
        acc += s * s
    rms = math.sqrt(acc / n) / 32768.0
    # Apply gentle perceptual curve so normal speech moves the bars naturally.
    return max(0.0, min(1.0, math.pow(rms * 3.2, 0.72))) if rms > 0.0 else 0.0


_BAR_WEIGHTS = (0.42, 0.68, 0.90, 1.00, 0.88, 0.64, 0.40)


def update_waveform_bars(
    prev_bars: list[float] | tuple[float, ...],
    rms: float,
    *,
    reduced_motion: bool = False,
    phase: float = 0.0,
) -> list[float]:
    level = max(0.0, min(1.0, float(rms)))
    if reduced_motion:
        # 0 ms stationary quantized level indicator (no phase wave or smoothing lag).
        return [
            round(max(0.12, min(1.0, 0.12 + level * weight * 0.88)), 3)
            for weight in _BAR_WEIGHTS
        ]
    prev = list(prev_bars) if len(prev_bars) == WAVEFORM_BARS else [0.12] * WAVEFORM_BARS
    updated = []
    for idx, weight in enumerate(_BAR_WEIGHTS):
        ripple = 0.78 + 0.22 * math.sin(phase * 4.5 + idx * 0.95)
        target = max(0.12, min(1.0, 0.12 + level * weight * ripple * 0.92))
        alpha = 0.65 if target >= prev[idx] else 0.30
        updated.append(round(prev[idx] + (target - prev[idx]) * alpha, 3))
    return updated


# ---------------------------------------------------------------------------
# Private 0600 Temporary WAV Buffer
# ---------------------------------------------------------------------------

def _build_wav_header(data_bytes: int, sample_rate: int = SAMPLE_RATE, channels: int = CHANNELS, width: int = SAMPLE_WIDTH) -> bytes:
    byte_rate = sample_rate * channels * width
    block_align = channels * width
    riff_size = 36 + max(0, data_bytes)
    return struct.pack(
        '<4sI4s4sIHHIIHH4sI',
        b'RIFF',
        riff_size,
        b'WAVE',
        b'fmt ',
        16,
        1,
        channels,
        sample_rate,
        byte_rate,
        block_align,
        width * 8,
        b'data',
        max(0, data_bytes),
    )


def create_private_wav(runtime_dir: Path | None = None) -> tuple[Path, int]:
    """Create a private 0600 WAV file inside $XDG_RUNTIME_DIR/lumen-dictation/ (0700)."""
    base = runtime_dir if runtime_dir is not None else default_runtime_dir()
    wav_dir = base / WAV_DIR_NAME
    wav_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(wav_dir, 0o700)
    token = secrets.token_hex(12)
    wav_path = wav_dir / f'dictation-{token}.wav'
    flags = os.O_CREAT | os.O_EXCL | os.O_RDWR
    fd = os.open(str(wav_path), flags, 0o600)
    try:
        os.fchmod(fd, 0o600)
        os.write(fd, _build_wav_header(0))
    except Exception:
        os.close(fd)
        try:
            wav_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise
    return wav_path, fd


def finalize_wav_header(fd: int, data_bytes: int) -> None:
    os.lseek(fd, 0, os.SEEK_SET)
    os.write(fd, _build_wav_header(data_bytes))


def cleanup_wav(path: Path | None) -> None:
    if path is None:
        return
    try:
        Path(path).unlink(missing_ok=True)
    except OSError:
        pass


# ---------------------------------------------------------------------------
# z16 Hardware-Conscious Whisper Backend Discovery & Transcription
# ---------------------------------------------------------------------------

def faster_whisper_config(model: str = 'small.en') -> dict:
    """Return strict z16 faster-whisper settings (8 physical cores, int8, VAD, nice 15)."""
    chosen = model if model in MODEL_KEYS else 'small.en'
    return {
        'model_size_or_path': chosen,
        'device': 'cpu',
        'compute_type': FASTER_WHISPER_COMPUTE_TYPE,
        'cpu_threads': FASTER_WHISPER_CPU_THREADS,
        'vad_filter': FASTER_WHISPER_VAD_FILTER,
        'nice': FASTER_WHISPER_NICE,
        'local_files_only': True,
    }


def build_whisper_cli_command(
    binary: str | Path,
    model_path: str | Path,
    wav_path: str | Path,
    *,
    use_gpu: bool = True,
) -> list[str]:
    cmd = [
        str(binary),
        '-m', str(model_path),
        '-f', str(wav_path),
        '-nt', '-np', '-sns',
        '-l', 'en',
        '-t', str(FASTER_WHISPER_CPU_THREADS),
    ]
    if not use_gpu:
        cmd.append('-ng')
    return cmd


def _find_whisper_cli(
    which_fn=shutil.which,
    *,
    bundled_paths: tuple[Path, ...] = BUNDLED_WHISPER_PATHS,
) -> str | None:
    found = which_fn('whisper-cli') or which_fn('whisper-cpp')
    if found:
        return str(found)
    if which_fn is shutil.which:
        candidates = (*bundled_paths, Path.home() / '.local' / 'bin' / 'whisper-cli')
        for path in candidates:
            try:
                if path.is_file() and os.access(path, os.X_OK):
                    return str(path)
            except OSError:
                continue
    return None


def _find_whisper_stream(
    which_fn=shutil.which,
    *,
    bundled_paths: tuple[Path, ...] = BUNDLED_STREAM_PATHS,
) -> str | None:
    found = which_fn('lumen-whisper-stream')
    if found:
        return str(found)
    if which_fn is shutil.which:
        candidates = (*bundled_paths, Path.home() / '.local' / 'bin' / 'lumen-whisper-stream')
        for path in candidates:
            try:
                if path.is_file() and os.access(path, os.X_OK):
                    return str(path)
            except OSError:
                continue
    return None


_VULKAN_GPU_PROBE_CACHE: dict[str, dict] = {}


def probe_vulkan_gpu(env=None, *, dri_dir: Path = Path('/dev/dri'), run_fn=subprocess.run) -> dict:
    """Detect whether a physical DRM GPU is present and select a discrete Vulkan GPU when available."""
    use_cache = env is None and dri_dir == Path('/dev/dri') and run_fn is subprocess.run
    environ = os.environ if env is None else env
    explicit = (environ.get('GGML_VK_VISIBLE_DEVICES') or '').strip()
    cache_key = f'vk:{explicit}'
    if use_cache and cache_key in _VULKAN_GPU_PROBE_CACHE:
        return dict(_VULKAN_GPU_PROBE_CACHE[cache_key])
    try:
        has_render = dri_dir.is_dir() and any(dri_dir.glob('renderD*'))
    except OSError:
        has_render = False
    if not has_render:
        res = {'use_gpu': False, 'vk_visible_devices': ''}
        if use_cache:
            _VULKAN_GPU_PROBE_CACHE[cache_key] = dict(res)
        return res
    if explicit:
        res = {'use_gpu': True, 'vk_visible_devices': explicit}
        if use_cache:
            _VULKAN_GPU_PROBE_CACHE[cache_key] = dict(res)
        return res
    vinfo = shutil.which('vulkaninfo')
    if vinfo:
        try:
            proc = run_fn([vinfo, '--summary'], capture_output=True, text=True, timeout=1.2, check=False)
            cur_idx: int | None = None
            hw_indices: list[int] = []
            discrete_idx: int | None = None
            for line in (proc.stdout or '').splitlines():
                m = re.match(r'^\s*GPU(\d+)\s*:', line)
                if m:
                    cur_idx = int(m.group(1))
                    continue
                if cur_idx is not None and 'deviceType' in line:
                    if 'PHYSICAL_DEVICE_TYPE_DISCRETE_GPU' in line:
                        hw_indices.append(cur_idx)
                        if discrete_idx is None:
                            discrete_idx = cur_idx
                    elif 'PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU' in line:
                        hw_indices.append(cur_idx)
                    cur_idx = None
            if discrete_idx is not None:
                res = {'use_gpu': True, 'vk_visible_devices': str(discrete_idx)}
                if use_cache:
                    _VULKAN_GPU_PROBE_CACHE[cache_key] = dict(res)
                return res
            if not hw_indices and proc.returncode == 0:
                res = {'use_gpu': False, 'vk_visible_devices': ''}
                if use_cache:
                    _VULKAN_GPU_PROBE_CACHE[cache_key] = dict(res)
                return res
        except (OSError, subprocess.SubprocessError):
            pass
    res = {'use_gpu': True, 'vk_visible_devices': ''}
    if use_cache:
        _VULKAN_GPU_PROBE_CACHE[cache_key] = dict(res)
    return res


def build_faster_whisper_command(wav_path: str | Path, model: str = 'small.en', *, python_bin: str = sys.executable) -> list[str]:
    cfg = faster_whisper_config(model)
    script = (
        'import json, sys\n'
        'from faster_whisper import WhisperModel\n'
        'cfg = json.loads(sys.argv[1])\n'
        'wav_path = sys.argv[2]\n'
        'm = WhisperModel(cfg["model_size_or_path"], device=cfg["device"], '
        'compute_type=cfg["compute_type"], cpu_threads=cfg["cpu_threads"], '
        'local_files_only=cfg["local_files_only"])\n'
        'segments, _ = m.transcribe(wav_path, vad_filter=cfg["vad_filter"])\n'
        'print(" ".join(s.text.strip() for s in segments if s.text.strip()))\n'
    )
    return [
        'nice', '-n', str(FASTER_WHISPER_NICE),
        python_bin, '-c', script,
        json.dumps(cfg), str(wav_path),
    ]


def _preferred_vulkan_files(model: str) -> list[str]:
    if model == 'large-v3-turbo':
        return ['ggml-large-v3-turbo-q5_0.bin', 'ggml-medium.en-q8_0.bin', 'ggml-small.en-q8_0.bin']
    if model == 'distil-medium.en':
        return ['ggml-medium.en-q8_0.bin', 'ggml-large-v3-turbo-q5_0.bin', 'ggml-small.en-q8_0.bin']
    return ['ggml-small.en-q8_0.bin', 'ggml-large-v3-turbo-q5_0.bin', 'ggml-medium.en-q8_0.bin']


def discover_backend(
    model: str = 'small.en',
    *,
    whisper_dir: Path | None = None,
    which_fn=shutil.which,
    find_spec_fn=importlib.util.find_spec,
    env=None,
    runtime_dir: Path | None = None,
) -> dict:
    environ = os.environ if env is None else env
    chosen = model if model in MODEL_KEYS else 'small.en'
    model_dir = whisper_dir if whisper_dir is not None else default_whisper_dir(environ)
    exact_fname = MODEL_CATALOG[chosen]['filename']
    exact_candidate = model_dir / exact_fname
    selected_installed = bool(model_dir.is_dir() and exact_candidate.is_file() and exact_candidate.stat().st_size > 0)

    # 1. Prefer Vulkan GPU whisper-cli / whisper.cpp with quantized GGML models.
    binary = _find_whisper_cli(which_fn)
    stream_binary = _find_whisper_stream(which_fn)
    if binary and model_dir.is_dir():
        for fname in _preferred_vulkan_files(chosen):
            candidate = model_dir / fname
            if candidate.is_file() and candidate.stat().st_size > 0:
                vk = probe_vulkan_gpu(environ)
                return {
                    'backend': 'whisper_vulkan',
                    'label': 'whisper.cpp (Vulkan)',
                    'ready': True,
                    'selected_ready': selected_installed,
                    'binary': str(binary),
                    'stream_binary': str(stream_binary) if stream_binary else '',
                    'model_path': str(candidate),
                    'model': chosen,
                    'config': {
                        'cpu_threads': FASTER_WHISPER_CPU_THREADS,
                        'use_gpu': bool(vk['use_gpu']),
                        'vk_visible_devices': str(vk['vk_visible_devices']),
                    },
                }

    # 2. Fall back to faster-whisper strictly with int8 / 8 threads / VAD / nice 15.
    try:
        fw_spec = find_spec_fn('faster_whisper')
    except (ImportError, ValueError):
        fw_spec = None
    if fw_spec is not None:
        return {
            'backend': 'faster_whisper',
            'label': 'faster-whisper (int8 · 8 threads)',
            'ready': True,
            'selected_ready': True,
            'model': chosen,
            'config': faster_whisper_config(chosen),
        }

    # 3. Deterministic offline fixture backend for headless tests.
    if test_mode_enabled(environ):
        fixture = load_test_fixture(runtime_dir, environ)
        return {
            'backend': 'test',
            'label': str(fixture.get('engineLabel') or 'faster-whisper (int8 · 8 threads)'),
            'ready': True,
            'selected_ready': True,
            'model': chosen,
            'config': faster_whisper_config(chosen),
        }

    # 4. Neither engine nor model ready.
    return {
        'backend': 'unavailable',
        'label': 'Model required',
        'ready': False,
        'selected_ready': False,
        'model': chosen,
        'config': faster_whisper_config(chosen),
    }


def _verify_private_wav(wav_path: Path) -> None:
    st = wav_path.stat()
    if (st.st_mode & 0o777) != 0o600:
        raise PermissionError('Dictation buffer permissions must be 0600')
    with wave.open(str(wav_path), 'rb') as wf:
        if wf.getnchannels() != CHANNELS or wf.getsampwidth() != SAMPLE_WIDTH:
            raise ValueError('Unexpected dictation buffer format')


def pcm_bytes_has_speech_energy(
    pcm_bytes: bytes,
    *,
    sample_rate: int = SAMPLE_RATE,
    min_duration_sec: float = 0.16,
    min_raw_rms: float = 0.0045,
) -> bool:
    """Return True when raw 16-bit mono PCM bytes contain minimal speech energy."""
    usable = len(pcm_bytes) & ~1
    if usable < int(sample_rate * 2 * min_duration_sec):
        return False
    chunk_bytes = max(320, int(sample_rate * 0.04) * 2)
    active_chunks = 0
    for off in range(0, usable, chunk_bytes):
        seg = pcm_bytes[off:min(usable, off + chunk_bytes)]
        seg_usable = len(seg) & ~1
        if seg_usable <= 0:
            continue
        samples = array.array('h')
        samples.frombytes(seg[:seg_usable])
        if sys.byteorder != 'little':
            samples.byteswap()
        acc = 0
        for s in samples:
            acc += s * s
        if math.sqrt(acc / len(samples)) / 32768.0 >= min_raw_rms:
            active_chunks += 1
            if active_chunks >= 2:
                return True
    return False


class WhisperStreamWorker:
    """Warm persistent on-device Vulkan/CPU Whisper process over private stdin/stdout pipes."""

    def __init__(self):
        self._lock = threading.Lock()
        self._proc: subprocess.Popen | None = None
        self._key: tuple | None = None

    def _desired_key(self, backend_info: dict) -> tuple | None:
        stream_bin = str(backend_info.get('stream_binary') or '').strip()
        model_path = str(backend_info.get('model_path') or '').strip()
        if not stream_bin or not model_path or backend_info.get('backend') != 'whisper_vulkan':
            return None
        cfg = backend_info.get('config') or {}
        return (
            stream_bin,
            model_path,
            bool(cfg.get('use_gpu', True)),
            str(cfg.get('vk_visible_devices') or '').strip(),
            int(cfg.get('cpu_threads') or FASTER_WHISPER_CPU_THREADS),
        )

    def ensure_warm(self, backend_info: dict, *, env=None) -> bool:
        key = self._desired_key(backend_info)
        if key is None:
            return False
        with self._lock:
            return self._ensure_locked(key, env=env)

    def _ensure_locked(self, key: tuple, *, env=None) -> bool:
        if self._proc is not None and self._proc.poll() is None and self._key == key:
            return True
        self._stop_locked()
        stream_bin, model_path, use_gpu, vk_dev, threads = key
        cmd = [stream_bin, '-m', model_path, '-t', str(threads), '-l', 'en']
        if not use_gpu:
            cmd.append('-ng')
        run_env = dict(os.environ if env is None else env)
        if use_gpu and vk_dev and 'GGML_VK_VISIBLE_DEVICES' not in run_env:
            run_env['GGML_VK_VISIBLE_DEVICES'] = vk_dev
        try:
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                env=run_env,
                bufsize=0,
            )
            assert proc.stdout is not None
            line = proc.stdout.readline().decode('utf-8', errors='replace').strip()
            msg = json.loads(line) if line else {}
            if not msg.get('ready'):
                proc.kill()
                proc.wait(timeout=1.0)
                return False
            self._proc = proc
            self._key = key
            return True
        except (OSError, ValueError, subprocess.SubprocessError):
            self._stop_locked()
            return False

    def decode_pcm(self, pcm_bytes: bytes, backend_info: dict, *, final: bool = False, env=None) -> str | None:
        """Decode raw 16 kHz s16le mono PCM using the warm worker; return None if worker unavailable."""
        key = self._desired_key(backend_info)
        if key is None:
            return None
        usable = len(pcm_bytes) & ~1
        if not pcm_bytes_has_speech_energy(pcm_bytes[:usable]):
            return ''
        with self._lock:
            if not self._ensure_locked(key, env=env) or self._proc is None:
                return None
            proc = self._proc
            try:
                assert proc.stdin is not None and proc.stdout is not None
                header = f'DECODE {usable} {1 if final else 0}\n'.encode('ascii')
                proc.stdin.write(header)
                if usable > 0:
                    proc.stdin.write(pcm_bytes[:usable])
                proc.stdin.flush()
                raw_line = proc.stdout.readline().decode('utf-8', errors='replace').strip()
                if not raw_line:
                    self._stop_locked()
                    return None
                reply = json.loads(raw_line)
                if not reply.get('ok'):
                    return ''
                return clean_whisper_raw_output(str(reply.get('text') or ''))
            except (OSError, ValueError):
                self._stop_locked()
                return None

    def stop(self) -> None:
        with self._lock:
            self._stop_locked()

    def _stop_locked(self) -> None:
        proc = self._proc
        self._proc = None
        self._key = None
        if proc is None:
            return
        try:
            if proc.poll() is None and proc.stdin is not None:
                proc.stdin.write(b'QUIT\n')
                proc.stdin.flush()
                proc.wait(timeout=1.2)
        except (OSError, subprocess.SubprocessError):
            pass
        if proc.poll() is None:
            try:
                proc.kill()
                proc.wait(timeout=1.0)
            except (OSError, subprocess.SubprocessError):
                pass


def wav_has_speech_energy(
    wav_path: Path,
    *,
    min_duration_sec: float = 0.16,
    min_raw_rms: float = 0.0045,
) -> bool:
    """Return True when a 16-bit PCM WAV contains minimal speech energy (blocks silence hallucinations)."""
    try:
        with wave.open(str(wav_path), 'rb') as wf:
            rate = max(1, wf.getframerate())
            if wf.getnframes() < int(rate * min_duration_sec):
                return False
            chunk_frames = max(160, int(rate * 0.04))
            active_chunks = 0
            while True:
                raw = wf.readframes(chunk_frames)
                if not raw:
                    break
                usable = len(raw) & ~1
                if usable <= 0:
                    continue
                samples = array.array('h')
                samples.frombytes(raw[:usable])
                if sys.byteorder != 'little':
                    samples.byteswap()
                acc = 0
                for s in samples:
                    acc += s * s
                if math.sqrt(acc / len(samples)) / 32768.0 >= min_raw_rms:
                    active_chunks += 1
                    if active_chunks >= 2:
                        return True
    except (OSError, wave.Error):
        return False
    return False


def transcribe_wav(
    wav_path: Path,
    backend_info: dict,
    *,
    runtime_dir: Path | None = None,
    env=None,
    run_fn=subprocess.run,
    fixture: dict | None = None,
) -> str:
    """Transcribe a private 0600 WAV file using the selected local backend (never logs text)."""
    _verify_private_wav(wav_path)
    kind = backend_info.get('backend')
    if kind in ('whisper_vulkan', 'faster_whisper') and run_fn is subprocess.run:
        if not wav_has_speech_energy(wav_path):
            return ''
    if kind == 'whisper_vulkan':
        cfg = backend_info.get('config') or {}
        use_gpu = bool(cfg.get('use_gpu', True))
        cmd = build_whisper_cli_command(
            backend_info['binary'],
            backend_info['model_path'],
            wav_path,
            use_gpu=use_gpu,
        )
        run_env = dict(os.environ if env is None else env)
        vk_dev = str(cfg.get('vk_visible_devices') or '').strip()
        if use_gpu and vk_dev and 'GGML_VK_VISIBLE_DEVICES' not in run_env:
            run_env['GGML_VK_VISIBLE_DEVICES'] = vk_dev
        proc = run_fn(cmd, capture_output=True, text=True, timeout=120, check=True, env=run_env)
        return clean_whisper_raw_output(proc.stdout or '')
    if kind == 'faster_whisper':
        cmd = build_faster_whisper_command(wav_path, backend_info.get('model', 'small.en'))
        proc = run_fn(cmd, capture_output=True, text=True, timeout=180, check=True)
        return clean_whisper_raw_output(proc.stdout or '')
    if kind == 'test':
        data = fixture if fixture is not None else load_test_fixture(runtime_dir, env)
        delay_ms = max(0, int(data.get('delayMs', 0) or 0))
        if delay_ms:
            time.sleep(min(delay_ms, 5000) / 1000.0)
        if data.get('simulateError'):
            raise RuntimeError(str(data.get('simulateError')))
        return clean_whisper_raw_output(str(data.get('raw_text') or ''))
    raise RuntimeError('No on-device speech model installed.')


# ---------------------------------------------------------------------------
# Activities Bridge (matches desktop/continuity.py in-process pattern)
# ---------------------------------------------------------------------------

class _ActivitiesBridge:
    def __init__(self, desktop, *, on_show=None, on_stop=None):
        self._desktop = desktop
        self._on_show = on_show
        self._on_stop = on_stop
        self._inproc_ids: set[str] = set()

    def _controller(self):
        act = getattr(self._desktop, 'activities', None)
        return act if getattr(act, '_is_activities_controller', False) is True else None

    def _handle_command(self, command: str, _item) -> bool:
        if command == 'show' and callable(self._on_show):
            self._on_show()
            return True
        if command == 'stop' and callable(self._on_stop):
            self._on_stop()
            return True
        return False

    def upsert(self, op_id: str, label: str, status: str, completed: int, total: int, can_stop: bool = True) -> None:
        ctrl = self._controller()
        if ctrl is None or not (hasattr(ctrl, '_native_items') and hasattr(ctrl, '_emit_changed')):
            return
        from activities import ActivityItem
        item_id = f'dictation:{op_id}'
        existing = ctrl._native_items.get(item_id)
        seq = existing.started_seq if existing is not None else ctrl._next_seq()
        ctrl._native_items[item_id] = ActivityItem(
            id=item_id,
            source='native',
            kind='job',
            app_key='org.lumenstep.settings.desktop',
            app_id='org.lumenstep.settings',
            app_name='Voice Dictation',
            icon_key='LumenSettings',
            label=label,
            status=status,
            completed=max(0, min(int(total), int(completed))) if total > 0 else 0,
            total=max(0, int(total)),
            can_stop=bool(can_stop),
            can_show=True,
            pid=os.getpid(),
            verified_app=True,
            started_seq=seq,
            raw_op_id=op_id,
        )
        handlers = getattr(ctrl, '_local_handlers', None)
        if not isinstance(handlers, dict):
            handlers = {}
            ctrl._local_handlers = handlers
        handlers[item_id] = self._handle_command
        self._inproc_ids.add(item_id)
        ctrl._emit_changed()

    def finish(self, op_id: str) -> None:
        ctrl = self._controller()
        if ctrl is None or not hasattr(ctrl, '_native_items'):
            return
        item_id = f'dictation:{op_id}'
        self._inproc_ids.discard(item_id)
        handlers = getattr(ctrl, '_local_handlers', None)
        if isinstance(handlers, dict):
            handlers.pop(item_id, None)
        if ctrl._native_items.pop(item_id, None) is not None and hasattr(ctrl, '_emit_changed'):
            ctrl._emit_changed()

    def close(self) -> None:
        ctrl = self._controller()
        if ctrl is not None and hasattr(ctrl, '_native_items') and self._inproc_ids:
            removed = False
            handlers = getattr(ctrl, '_local_handlers', None)
            for iid in list(self._inproc_ids):
                if isinstance(handlers, dict):
                    handlers.pop(iid, None)
                if ctrl._native_items.pop(iid, None) is not None:
                    removed = True
            self._inproc_ids.clear()
            if removed and hasattr(ctrl, '_emit_changed'):
                ctrl._emit_changed()


# ---------------------------------------------------------------------------
# Explicit Offline-Safe SHA-256 Verified Model Installer
# ---------------------------------------------------------------------------

class ModelInstaller:
    def __init__(
        self,
        *,
        whisper_dir: Path | None = None,
        personal: bool = False,
        activities: _ActivitiesBridge | None = None,
        on_update=None,
        opener=None,
    ):
        self.whisper_dir = whisper_dir if whisper_dir is not None else default_whisper_dir()
        self.personal = bool(personal)
        self.activities = activities
        self.on_update = on_update
        self._opener = opener
        self._cancel = threading.Event()
        self._thread: threading.Thread | None = None
        self.downloading = False
        self.status = ''
        self.error = ''
        self.progress = 0.0

    def _notify(self) -> None:
        if callable(self.on_update):
            if GLib is not None:
                GLib.idle_add(self.on_update)
            else:
                self.on_update()

    def can_prepare(self, *, offline: bool = False) -> bool:
        if not self.personal or offline:
            return False
        if os.environ.get('LUMEN_DICTATION_OFFLINE', '').strip() == '1':
            return False
        return True

    def start(self, model: str, *, offline: bool = False, expected_sha256: str | None = None, url: str | None = None) -> bool:
        if self.downloading:
            return False
        if model not in MODEL_CATALOG:
            self.error = 'Unknown speech model.'
            self.status = ''
            self._notify()
            return False
        if not self.can_prepare(offline=offline):
            self.error = (
                'Model downloads are unavailable in offline or preview sessions.'
                if not self.personal
                else 'Connect to the internet to prepare an offline speech model.'
            )
            self.status = ''
            self._notify()
            return False
        meta = MODEL_CATALOG[model]
        self._cancel.clear()
        self.downloading = True
        self.error = ''
        self.progress = 0.0
        self.status = f"Downloading {meta['label']}… 0%"
        self._notify()

        def worker():
            try:
                self.install_sync(
                    model,
                    offline=offline,
                    expected_sha256=expected_sha256 or meta['sha256'],
                    url=url or meta['url'],
                )
            except Exception:
                pass

        self._thread = threading.Thread(target=worker, daemon=True)
        self._thread.start()
        return True

    def cancel(self) -> None:
        self._cancel.set()

    def install_sync(
        self,
        model: str,
        *,
        offline: bool = False,
        expected_sha256: str | None = None,
        url: str | None = None,
    ) -> Path:
        if model not in MODEL_CATALOG:
            raise ValueError('Unknown speech model.')
        if not self.can_prepare(offline=offline):
            self.downloading = False
            self.error = 'Model downloads are unavailable in offline or preview sessions.'
            self.status = ''
            self._notify()
            raise RuntimeError(self.error)
        meta = MODEL_CATALOG[model]
        target_sha = (expected_sha256 or meta['sha256']).strip().lower()
        target_url = url or meta['url']
        self.whisper_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(self.whisper_dir, 0o700)
        dest = self.whisper_dir / meta['filename']
        fd, tmp_name = tempfile.mkstemp(prefix='.whisper-dl-', dir=str(self.whisper_dir))
        tmp_path = Path(tmp_name)
        op_id = f'model-{model}'
        total = int(meta.get('size_bytes') or 0)
        written = 0
        hasher = hashlib.sha256()
        self.downloading = True
        self.error = ''
        last_notify = 0.0
        last_pct = -1
        try:
            open_fn = self._opener if self._opener is not None else urllib.request.urlopen
            with open_fn(target_url, timeout=30) as resp, os.fdopen(fd, 'wb') as out:
                os.fchmod(out.fileno(), 0o600)
                headers = getattr(resp, 'headers', None)
                if headers is not None and headers.get('Content-Length'):
                    try:
                        total = int(headers.get('Content-Length'))
                    except ValueError:
                        pass
                if self.activities is not None:
                    self.activities.upsert(op_id, f"Downloading {meta['label']}", 'Starting…', 0, max(1, total))
                while True:
                    if self._cancel.is_set():
                        raise InterruptedError('Model download cancelled.')
                    chunk = resp.read(65536)
                    if not chunk:
                        break
                    out.write(chunk)
                    hasher.update(chunk)
                    written += len(chunk)
                    if total > 0:
                        self.progress = min(1.0, written / float(total))
                    pct = int(round(self.progress * 100)) if total > 0 else 0
                    if total > 0:
                        mb_done = written / (1024.0 * 1024.0)
                        mb_total = max(1.0, total / (1024.0 * 1024.0))
                        self.status = f"Downloading {meta['label']}… {pct}% ({mb_done:.0f} / {mb_total:.0f} MB)"
                    else:
                        self.status = f"Downloading {meta['label']}… {written // 1024} KiB"
                    if self.activities is not None:
                        self.activities.upsert(
                            op_id,
                            f"Downloading {meta['label']}",
                            f'{pct}% downloaded' if total > 0 else f'{written // 1024} KiB',
                            written,
                            max(written, total, 1),
                        )
                    now = time.monotonic()
                    if (now - last_notify >= 0.25) or (total > 0 and pct - last_pct >= 2):
                        last_notify = now
                        last_pct = pct
                        self._notify()
            digest = hasher.hexdigest().lower()
            if digest != target_sha:
                raise ValueError('Downloaded model checksum did not match expected SHA-256.')
            os.replace(tmp_path, dest)
            self.downloading = False
            self.progress = 1.0
            self.error = ''
            self.status = f"{meta['label']} verified and ready offline."
            self._notify()
            return dest
        except InterruptedError as exc:
            cleanup_wav(tmp_path)
            self.downloading = False
            self.progress = 0.0
            self.error = ''
            self.status = str(exc) or 'Model download cancelled.'
            self._notify()
            raise
        except Exception as exc:
            cleanup_wav(tmp_path)
            self.downloading = False
            self.progress = 0.0
            self.error = str(exc) or 'Could not install offline speech model.'
            self.status = ''
            self._notify()
            raise
        finally:
            if self.activities is not None:
                self.activities.finish(op_id)


# ---------------------------------------------------------------------------
# PulseAudio / PipeWire Live Capture into 0600 WAV + Mute Probe
# ---------------------------------------------------------------------------

def probe_default_source(run_fn=subprocess.check_output) -> tuple[str, bool, bool]:
    """Return (source_name, muted, available) for the default non-monitor PulseAudio source."""
    if shutil.which('pactl') is None:
        return ('', False, False)
    try:
        name = run_fn(
            ['pactl', 'get-default-source'],
            text=True,
            errors='replace',
            timeout=1.5,
            stderr=subprocess.DEVNULL,
            env=dict(os.environ, LC_ALL='C.UTF-8'),
        ).strip()
    except (OSError, subprocess.SubprocessError):
        name = ''
    if name.endswith('.monitor'):
        name = ''
    target = name or '@DEFAULT_SOURCE@'
    try:
        mute_out = run_fn(
            ['pactl', 'get-source-mute', target],
            text=True,
            errors='replace',
            timeout=1.5,
            stderr=subprocess.DEVNULL,
            env=dict(os.environ, LC_ALL='C.UTF-8'),
        ).strip().lower()
    except (OSError, subprocess.SubprocessError):
        return (name, False, bool(name))
    return (name, 'yes' in mute_out, True)


class AudioRecorder:
    """Captures 16 kHz mono s16le PCM via parec (or an explicit local audio replay file) into a private 0600 WAV buffer."""

    def __init__(self, runtime_dir: Path | None = None, *, on_rms=None, on_replay_eof=None):
        self.runtime_dir = runtime_dir if runtime_dir is not None else default_runtime_dir()
        self.on_rms = on_rms
        self.on_replay_eof = on_replay_eof
        self.wav_path: Path | None = None
        self._wav_fd: int | None = None
        self._proc: subprocess.Popen | None = None
        self._reader: threading.Thread | None = None
        self._stop_event = threading.Event()
        self._data_bytes = 0
        self._utterance_pcm = bytearray()
        self._last_speech_at = 0.0
        self._started_mono = 0.0
        self._closed = False
        self._replaying = False
        self._lock = threading.Lock()
        self.source_name = ''

    def start(self, source_name: str = '', *, replay_audio: str | Path | None = None) -> Path:
        replay_str = str(replay_audio or os.environ.get('LUMEN_DICTATION_REPLAY_AUDIO') or '').strip()
        if replay_str:
            rpath = Path(replay_str)
            if not rpath.is_file():
                raise RuntimeError('Replay audio file does not exist.')
            if shutil.which('ffmpeg') is None:
                raise RuntimeError('ffmpeg is required for audio replay.')
            cmd = [
                'ffmpeg', '-nostdin', '-v', 'error',
                '-i', str(rpath),
                '-f', 's16le', '-acodec', 'pcm_s16le',
                '-ar', str(SAMPLE_RATE), '-ac', str(CHANNELS),
                '-',
            ]
            is_replay = True
        else:
            if shutil.which('parec') is None:
                raise RuntimeError('Microphone capture tool (parec) is unavailable.')
            cmd = [
                'parec',
                '--format=s16le',
                f'--rate={SAMPLE_RATE}',
                f'--channels={CHANNELS}',
                '--latency-msec=40',
                '--client-name=Voice Dictation',
                '--stream-name=Dictation',
                '--property=application.id=org.lumenstep.dictation',
                '--property=application.name=Voice Dictation',
            ]
            if source_name:
                cmd.append(f'--device={source_name}')
            is_replay = False

        wav_path, fd = create_private_wav(self.runtime_dir)
        try:
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                bufsize=0,
            )
        except Exception:
            os.close(fd)
            cleanup_wav(wav_path)
            raise
        self.wav_path = wav_path
        self._wav_fd = fd
        self._proc = proc
        self._replaying = is_replay
        self.source_name = source_name
        self._stop_event.clear()
        now = time.monotonic()
        with self._lock:
            self._data_bytes = 0
            self._utterance_pcm = bytearray()
            self._last_speech_at = now
            self._started_mono = now
            self._closed = False
        self._reader = threading.Thread(target=self._read_loop, args=(proc, fd, is_replay), daemon=True)
        self._reader.start()
        return wav_path

    def get_utterance_snapshot(self) -> tuple[bytes, float, float]:
        """Return (active_utterance_pcm_bytes, trailing_silence_seconds, snapshot_monotonic)."""
        now = time.monotonic()
        with self._lock:
            pcm = bytes(self._utterance_pcm)
            silence_sec = max(0.0, now - self._last_speech_at) if self._last_speech_at > 0 else 0.0
        return pcm, silence_sec, now

    def reset_utterance(self) -> None:
        with self._lock:
            self._utterance_pcm = bytearray()
            self._last_speech_at = time.monotonic()

    def consume_utterance(self, n_bytes: int, snapshot_mono: float = 0.0) -> None:
        """Drop a sealed utterance prefix without losing speech that started while polishing."""
        with self._lock:
            if snapshot_mono > 0.0 and self._last_speech_at <= snapshot_mono:
                self._utterance_pcm = bytearray()
                self._last_speech_at = time.monotonic()
            else:
                drop = max(0, min(int(n_bytes), len(self._utterance_pcm)))
                if drop > 0:
                    del self._utterance_pcm[:drop]
                if not self._utterance_pcm:
                    self._last_speech_at = time.monotonic()

    def _read_loop(self, proc: subprocess.Popen, fd: int, is_replay: bool = False) -> None:
        stream = proc.stdout
        if stream is None:
            return
        max_utterance_bytes = 35 * SAMPLE_RATE * SAMPLE_WIDTH
        reached_eof = False
        try:
            while not self._stop_event.is_set():
                chunk = stream.read(1280)  # 40 ms @ 16 kHz s16le mono
                if not chunk:
                    reached_eof = True
                    break
                rms = pcm16_rms(chunk)
                now = time.monotonic()
                with self._lock:
                    if self._closed:
                        break
                    try:
                        os.write(fd, chunk)
                        self._data_bytes += len(chunk)
                    except OSError:
                        break
                    self._utterance_pcm.extend(chunk)
                    if len(self._utterance_pcm) > max_utterance_bytes:
                        del self._utterance_pcm[:-max_utterance_bytes]
                    if rms >= 0.035:
                        self._last_speech_at = now
                if callable(self.on_rms):
                    self.on_rms(rms)
                if is_replay:
                    # Pace audio replay at real-time 40 ms cadence so streaming decode & pause sealing behave identically to live speech.
                    if self._stop_event.wait(0.038):
                        break
            if is_replay and reached_eof and not self._stop_event.is_set():
                # Append ~1.4s of trailing silence so any pending utterance / "polish that" seals naturally before auto-commit.
                silent_chunk = b'\x00' * 1280
                for _ in range(35):
                    if self._stop_event.wait(0.038):
                        break
                    with self._lock:
                        if self._closed:
                            break
                        try:
                            os.write(fd, silent_chunk)
                            self._data_bytes += len(silent_chunk)
                        except OSError:
                            break
                if not self._stop_event.is_set() and callable(self.on_replay_eof):
                    self.on_replay_eof()
        finally:
            try:
                stream.close()
            except OSError:
                pass

    def stop_and_close(self, *, unlink_now: bool = False) -> Path | None:
        self._stop_event.set()
        proc = self._proc
        self._proc = None
        if proc is not None:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=1.5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=1.0)
        reader = self._reader
        self._reader = None
        if reader is not None and reader is not threading.current_thread():
            reader.join(timeout=1.0)
        with self._lock:
            self._closed = True
            fd = self._wav_fd
            self._wav_fd = None
            data_bytes = self._data_bytes
            final_utterance = bytes(self._utterance_pcm)
            self._utterance_pcm = bytearray()
        self._final_utterance_pcm = final_utterance
        if fd is not None:
            try:
                finalize_wav_header(fd, data_bytes)
            except OSError:
                pass
            try:
                os.close(fd)
            except OSError:
                pass
        path = self.wav_path
        if unlink_now:
            cleanup_wav(path)
            self.wav_path = None
            return None
        return path


# ---------------------------------------------------------------------------
# Safe Text Delivery (stdin only — never argv, never logged)
# ---------------------------------------------------------------------------

def compute_stream_patch(prev_text: str, next_text: str) -> tuple[int, str]:
    """Compute (backspaces_to_erase, suffix_to_type) via Unicode NFC Longest Common Prefix."""
    prev_n = unicodedata.normalize('NFC', prev_text or '')
    next_n = unicodedata.normalize('NFC', next_text or '')
    common = 0
    limit = min(len(prev_n), len(next_n))
    while common < limit and prev_n[common] == next_n[common]:
        common += 1
    return (len(prev_n) - common, next_n[common:])


class _NativeDictationTarget:
    """Direct AF_UNIX SOCK_SEQPACKET text session to a focused native GNUstep app (`\\0lumen-dictation-<pid>`)."""

    def __init__(self, sock: socket.socket, pid: int, mode: str = 'textview', *, seat_focused: bool = False):
        self.sock = sock
        self.pid = pid
        self.mode = mode
        self.seat_focused = bool(seat_focused)

    @staticmethod
    def discover_live_pids() -> list[int]:
        """Find candidate native GNUstep PIDs listening on `\\0lumen-dictation-<pid>` when switcher PID isn't cached yet."""
        pids: list[int] = []
        try:
            with open('/proc/net/unix', encoding='utf-8', errors='replace') as fh:
                for line in fh:
                    idx = line.find('@lumen-dictation-')
                    if idx < 0:
                        continue
                    tail = line[idx + len('@lumen-dictation-'):].strip().split()[0]
                    if tail.isdigit():
                        pid = int(tail)
                        if pid > 1 and pid not in pids:
                            pids.append(pid)
        except OSError:
            pass
        return pids

    @staticmethod
    def pid_matches_app_id(pid: int, app_id: str, *, cmdline_reader=None) -> bool:
        """Return True if `/proc/<pid>/cmdline` argv[0] matches the compositor's focused `app_id`."""
        wanted = str(app_id or '').strip().lower()
        if not wanted or pid <= 1:
            return False
        try:
            if callable(cmdline_reader):
                raw = cmdline_reader(pid)
            else:
                raw = Path(f'/proc/{pid}/cmdline').read_bytes()
        except OSError:
            return False
        if not raw:
            return False
        argv0 = raw.split(b'\0', 1)[0].decode('utf-8', errors='replace').strip()
        if not argv0:
            return False
        exe_name = os.path.basename(argv0).lower()
        if exe_name == wanted:
            return True
        wanted_tail = wanted.rsplit('.', 1)[-1].removeprefix('lumen')
        exe_tail = exe_name.removeprefix('lumen')
        return bool(wanted_tail and wanted_tail == exe_tail)

    @classmethod
    def connect_focused(
        cls,
        preferred_pid: int = 0,
        *,
        focused_app_id: str = '',
        has_window_list: bool = False,
        discover_fn=None,
        cmdline_reader=None,
    ) -> tuple['_NativeDictationTarget | None', bool]:
        """Connect safely to the focused native GNUstep app without ever hijacking background windows."""
        # Tier 1: Authoritative compositor PID (`labwc` `session_windows`).
        # Only connect to `preferred_pid` — if it is a non-GNUstep app (e.g. terminal/browser), fall back to wtype.
        if isinstance(preferred_pid, int) and preferred_pid > 1:
            return cls.connect(preferred_pid)

        candidates = discover_fn() if callable(discover_fn) else cls.discover_live_pids()
        if not candidates:
            return None, False

        # Tier 2: Compositor window list is active (`focused_app_id` known before async PID cache fills).
        if has_window_list or focused_app_id:
            app_matched: '_NativeDictationTarget | None' = None
            for cand_pid in candidates:
                matches_app = bool(
                    focused_app_id
                    and cls.pid_matches_app_id(cand_pid, focused_app_id, cmdline_reader=cmdline_reader)
                )
                target, blocked = cls.connect(cand_pid, require_focused_if_blocked=not matches_app)
                if blocked:
                    if app_matched is not None:
                        app_matched.close()
                    return None, True
                if target is None:
                    continue
                if getattr(target, 'seat_focused', False):
                    if app_matched is not None:
                        app_matched.close()
                    return target, False
                if matches_app and app_matched is None:
                    app_matched = target
                else:
                    target.close()
            return app_matched, False

        # Tier 3: Standalone app session with no compositor window list (`LUMEN_SESSION` unset).
        fallback_targets: list['_NativeDictationTarget'] = []
        for cand_pid in candidates:
            target, blocked = cls.connect(cand_pid, require_focused_if_blocked=len(candidates) > 1)
            if blocked:
                for prev in fallback_targets:
                    prev.close()
                return None, True
            if target is None:
                continue
            if getattr(target, 'seat_focused', False):
                for prev in fallback_targets:
                    prev.close()
                return target, False
            fallback_targets.append(target)
        if len(fallback_targets) == 1:
            return fallback_targets[0], False
        for t in fallback_targets:
            t.close()
        return None, False

    @classmethod
    def connect(cls, pid: int, *, require_focused_if_blocked: bool = False) -> tuple['_NativeDictationTarget | None', bool]:
        """Return (target_or_none, blocked_by_private_field)."""
        if not isinstance(pid, int) or pid <= 1:
            return None, False
        s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        s.settimeout(0.8)
        try:
            s.connect(f'\0lumen-dictation-{pid}'.encode('ascii'))
            raw_cred = s.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
            peer_pid, peer_uid, _ = struct.unpack('3i', raw_cred)
            if peer_uid != os.getuid() or peer_pid != pid:
                s.close()
                return None, False
            hello = s.recv(4096)
            if not hello:
                s.close()
                return None, False
            info = json.loads(hello.decode('utf-8'))
            seat_focused = bool(isinstance(info, dict) and info.get('focused'))
            if isinstance(info, dict) and info.get('private'):
                s.close()
                if require_focused_if_blocked and not seat_focused:
                    return None, False
                return None, True
            if not isinstance(info, dict) or not info.get('ok'):
                s.close()
                return None, False
            s.settimeout(2.0)
            return cls(s, pid, str(info.get('mode') or 'textview'), seat_focused=seat_focused), False
        except (OSError, ValueError):
            try:
                s.close()
            except OSError:
                pass
            return None, False

    def apply(self, full_text: str, *, op: str = 'set', final: bool = False) -> bool:
        if self.sock is None:
            return False
        payload = json.dumps({
            'op': op,
            'text': unicodedata.normalize('NFC', full_text or ''),
            'final': bool(final),
        }).encode('utf-8')
        if len(payload) > 65000:
            return False
        try:
            self.sock.send(payload)
            raw = self.sock.recv(4096)
            if not raw:
                self.close()
                return False
            reply = json.loads(raw.decode('utf-8'))
            ok = bool(isinstance(reply, dict) and reply.get('ok'))
            if final or not ok:
                self.close()
            return ok
        except (OSError, ValueError):
            self.close()
            return False

    def close(self) -> None:
        s = self.sock
        self.sock = None
        if s is not None:
            try:
                s.close()
            except OSError:
                pass


def _wtype_build_backspaces(count: int) -> list[str]:
    """Build paced BackSpace args inside ONE wtype process (avoids spawning multiple virtual-keyboard keymaps)."""
    ks: list[str] = []
    for idx in range(max(0, int(count))):
        if idx > 0 and (idx % 12) == 0:
            ks.extend(('-s', '6'))
        ks.extend(('-k', 'BackSpace'))
    return ks


def apply_stream_patch(
    backspaces: int,
    insert_text: str,
    *,
    prefer_plain_return: bool = False,
    on_patch=None,
    which_fn=shutil.which,
    run_fn=subprocess.run,
    sleep_fn=time.sleep,
    env=None,
) -> str:
    """Apply an incremental (backspaces, insert_text) diff to a non-GNUstep Wayland input via stdin."""
    environ = os.environ if env is None else env
    bs = max(0, int(backspaces))
    ins = unicodedata.normalize('NFC', insert_text or '')
    if bs == 0 and not ins:
        return 'noop'
    if callable(on_patch):
        on_patch(bs, ins)
    if test_mode_enabled(environ):
        return 'test'
    wtype_bin = which_fn('wtype')
    if not wtype_bin:
        return 'unavailable'
    ks = _wtype_build_backspaces(bs)
    try:
        # When plain Return is allowed (or no newline is present), send everything in ONE single wtype
        # invocation (only 1 virtual keyboard creation = 2 FDs total, never overflowing libwayland's 28-FD ring).
        if '\n' not in ins or prefer_plain_return:
            if ins:
                proc = run_fn(
                    [wtype_bin, *ks, '-d', '2', '-'],
                    input=ins.encode('utf-8'),
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=8,
                )
            else:
                proc = run_fn(
                    [wtype_bin, *ks],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=8,
                )
            return 'typed' if getattr(proc, 'returncode', 1) == 0 else 'unavailable'

        lines = ins.split('\n')
        first_line = lines[0]
        if first_line:
            proc = run_fn(
                [wtype_bin, *ks, '-d', '2', '-'],
                input=first_line.encode('utf-8'),
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=8,
            )
            if getattr(proc, 'returncode', 1) != 0:
                return 'unavailable'
        elif ks:
            proc = run_fn(
                [wtype_bin, *ks],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=8,
            )
            if getattr(proc, 'returncode', 1) != 0:
                return 'unavailable'
        for extra_line in lines[1:]:
            sleep_fn(0.018)
            proc_nl = run_fn(
                [wtype_bin, '-M', 'shift', '-k', 'Return', '-m', 'shift'],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
            )
            if getattr(proc_nl, 'returncode', 1) != 0:
                return 'unavailable'
            if extra_line:
                sleep_fn(0.018)
                proc_ln = run_fn(
                    [wtype_bin, '-d', '2', '-'],
                    input=extra_line.encode('utf-8'),
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=8,
                )
                if getattr(proc_ln, 'returncode', 1) != 0:
                    return 'unavailable'
        return 'typed'
    except (OSError, subprocess.SubprocessError):
        return 'unavailable'


def deliver_text(
    text: str,
    *,
    on_commit=None,
    which_fn=shutil.which,
    run_fn=subprocess.run,
    sleep_fn=time.sleep,
    env=None,
) -> str:
    """Deliver finalized dictated text over stdin via single-process paced wtype or safe wl-copy fallback."""
    (void_sleep := sleep_fn)  # preserve keyword compatibility
    del void_sleep
    environ = os.environ if env is None else env
    if not text:
        return 'empty'
    if callable(on_commit):
        on_commit(text)
    if test_mode_enabled(environ):
        capture_file = (environ.get('LUMEN_DICTATION_CAPTURE_FILE') or '').strip()
        if capture_file:
            _atomic_write_private(Path(capture_file), text.encode('utf-8'), 0o600)
            return 'test'
    payload = unicodedata.normalize('NFC', text).encode('utf-8')
    wtype_bin = which_fn('wtype')
    if wtype_bin:
        try:
            proc = run_fn(
                [wtype_bin, '-d', '2', '-'],
                input=payload,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=8,
            )
            if getattr(proc, 'returncode', 1) == 0:
                return 'typed'
        except (OSError, subprocess.SubprocessError):
            pass
    wl_copy_bin = which_fn('wl-copy')
    if wl_copy_bin:
        try:
            proc = run_fn(
                [wl_copy_bin, '--type', 'text/plain;charset=utf-8'],
                input=payload,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
            )
            if getattr(proc, 'returncode', 1) == 0:
                return 'clipboard'
        except (OSError, subprocess.SubprocessError):
            pass
    return 'unavailable'


# ---------------------------------------------------------------------------
# Shared Pill Visual Geometry & Palette Payload
# ---------------------------------------------------------------------------

def _hex_rgb(raw: str, fallback: tuple[int, int, int]) -> tuple[int, int, int]:
    if isinstance(raw, str):
        s = raw.strip().lstrip('#')
        if len(s) == 6:
            try:
                return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16))
            except ValueError:
                pass
    return fallback


def _load_tokens() -> dict:
    here = Path(__file__).resolve().parent
    for path in (here / 'tokens.json', here.parent / 'docs/hig/tokens.json', Path('/opt/lumen/tokens.json')):
        if path.is_file():
            try:
                return json.loads(path.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                pass
    return {}


_TOKENS = _load_tokens()
_PALETTE_TOKENS = _TOKENS.get('palette') or {}


def _status_colors(dark: bool) -> dict[str, tuple[int, int, int]]:
    pal = _PALETTE_TOKENS.get('dark' if dark else 'light') or {}
    return {
        'success': _hex_rgb(pal.get('success', ''), (115, 222, 173) if dark else (18, 105, 68)),
        'warning': _hex_rgb(pal.get('warning', ''), (255, 203, 128) if dark else (133, 70, 0)),
        'danger': _hex_rgb(pal.get('danger', ''), (255, 155, 169) if dark else (172, 32, 57)),
    }


def _rounded_rect(ctx, x: float, y: float, w: float, h: float, r: float) -> None:
    r = max(0.0, min(r, w / 2.0, h / 2.0))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2.0, 0.0)
    ctx.arc(x + w - r, y + h - r, r, 0.0, math.pi / 2.0)
    ctx.arc(x + r, y + h - r, r, math.pi / 2.0, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    ctx.close_path()


def _button_rects() -> tuple[tuple[float, float, float, float], tuple[float, float, float, float]]:
    px = (PILL_CANVAS_W - PILL_BODY_W) / 2.0
    py = 6.0
    done_w, cancel_w, btn_h = 64.0, 68.0, 28.0
    done_x = px + PILL_BODY_W - 14.0 - done_w
    cancel_x = done_x - 8.0 - cancel_w
    btn_y = py + 11.0
    return (cancel_x, btn_y, cancel_w, btn_h), (done_x, btn_y, done_w, btn_h)


# ---------------------------------------------------------------------------
# DictationController (State Machine + SO_PEERCRED Socket + GTK/AppKit Pill)
# ---------------------------------------------------------------------------

class DictationController:
    """Orchestrates push-to-talk dictation across GTK and AppKit shells."""

    def __init__(
        self,
        desktop,
        surface_factory=None,
        *,
        out_dir: Path | None = None,
        runtime_dir: Path | None = None,
        pref_path: Path | None = None,
        whisper_dir: Path | None = None,
        personal: bool = False,
        on_change=None,
        on_commit=None,
    ):
        self.desktop = desktop
        self.surface_factory = surface_factory
        self.runtime_dir = Path(runtime_dir) if runtime_dir is not None else default_runtime_dir()
        self.out_dir = Path(out_dir) if out_dir is not None else Path(os.getenv('LUMEN_OUT', str(self.runtime_dir)))
        self.pref_path = Path(pref_path) if pref_path is not None else default_pref_path()
        self.whisper_dir = Path(whisper_dir) if whisper_dir is not None else default_whisper_dir()
        self.personal = bool(personal)
        self.on_change = on_change
        self.on_commit = on_commit

        self.config = DictationConfig.load(self.pref_path, personal=self.personal)
        self.activities = _ActivitiesBridge(
            desktop,
            on_show=self._open_dictation_settings,
            on_stop=self.cancel_prepare,
        )
        self.installer = ModelInstaller(
            whisper_dir=self.whisper_dir,
            personal=self.personal,
            activities=self.activities,
            on_update=self._emit_settings_change,
        )
        self.recorder = AudioRecorder(
            runtime_dir=self.runtime_dir,
            on_rms=self._on_audio_rms,
            on_replay_eof=self._on_replay_eof,
        )
        self.stream_worker = WhisperStreamWorker()
        self._pool = ThreadPoolExecutor(max_workers=1)
        self._idle_unload_timer = 0

        # Runtime state
        self.state = 'idle'  # 'idle' | 'listening' | 'muted' | 'refining'
        self.started_at = 0.0
        self.elapsed = 0.0
        self.preview = ''
        self.last_rms = 0.0
        self.bars = [0.12] * WAVEFORM_BARS
        self._phase = 0.0
        self._envelope_step = 0
        self._active_wav: Path | None = None
        self._focused_window_id = None
        self._last_error = ''
        self._last_note = ''
        self._session_seq = 0
        self._stopped = False

        # Live streaming & retroactive diff-patching state
        self._sealed_prefix = ''
        self._utterance_history: list[tuple[str, str]] = []
        self._unsealed_context_raw = ''
        self._unsealed_trailing_ws = ''
        self._active_utterance_text = ''
        self._prev_stream_refined = ''
        self._utterance_sep = ''
        self._stream_busy = False
        self._last_stream_at = 0.0
        self._last_decoded_bytes = 0
        self._polish_pause_checked_bytes = 0
        self._last_mute_probe_at = 0.0
        self._test_stream_idx = 0
        self._stream_supported = True
        self._native_target: _NativeDictationTarget | None = None
        self.patch_history: list[tuple[int, str]] = []

        # Control socket & trigger file watchers
        self.socket_path = self.runtime_dir / SOCKET_FILENAME
        self.trigger_path = self.out_dir / TRIGGER_FILENAME
        self.lock_path = self.runtime_dir / 'locked'
        self._server_sock: socket.socket | None = None
        self._server_watch = 0
        self._trigger_monitor = None
        self._lock_monitor = None
        self._poll_timer = 0
        self._tick_timer = 0

        # GTK floating pill state
        self.window = None
        self.area = None
        self._hover_btn = ''
        self._pressed_btn = ''
        self._gtk_output_monitor = None

        # AppKit bridge state
        self.native_output: str | None = None
        self.native_serial = 0

        if GLib is not None:
            self._start_watchers()
            self._start_socket()

    # --- Settings Snapshot & Updates ---

    def _backend_info(self) -> dict:
        return discover_backend(
            self.config.model,
            whisper_dir=self.whisper_dir,
            runtime_dir=self.runtime_dir,
        )

    def _open_dictation_settings(self) -> None:
        settings = getattr(self.desktop, 'settings', None)
        if settings is not None and hasattr(settings, 'show'):
            try:
                settings.show('dictation')
            except Exception:
                pass

    def snapshot(self) -> dict:
        backend = self._backend_info()
        model_index = MODEL_KEYS.index(self.config.model) if self.config.model in MODEL_KEYS else 0
        selected_ready = bool(backend.get('selected_ready', backend['ready']))
        model_status = self.installer.status
        if not model_status and selected_ready and not self.installer.downloading and not self.installer.error:
            meta = MODEL_CATALOG.get(self.config.model)
            if meta is not None and backend.get('backend') == 'whisper_vulkan':
                model_status = f"{meta['label']} is installed and ready offline."
        return {
            'enabled': bool(self.config.enabled),
            'cleanSpeech': bool(self.config.clean_speech),
            'model': self.config.model,
            'modelIndex': model_index,
            'modelNames': list(MODEL_LABELS),
            'shortcut': SHORTCUT_LABEL,
            'engineLabel': backend['label'],
            'engineKind': backend['backend'],
            'modelReady': bool(backend['ready']),
            'selectedModelReady': selected_ready,
            'canPrepare': bool(self.installer.can_prepare()),
            'downloading': bool(self.installer.downloading),
            'downloadProgress': round(self.installer.progress, 3),
            'modelStatus': model_status,
            'state': self.state,
            'error': self._last_error or self.installer.error,
            'note': self._last_note,
        }

    def _prewarm_worker_async(self) -> None:
        if self._stopped or not self.config.enabled or test_mode_enabled():
            return
        backend = self._backend_info()
        if backend.get('backend') == 'whisper_vulkan' and backend.get('stream_binary'):
            self._cancel_idle_unload()
            self._pool.submit(self.stream_worker.ensure_warm, backend)

    def _schedule_idle_unload(self, seconds: int = 180) -> None:
        self._cancel_idle_unload()
        if GLib is not None and not self._stopped:
            self._idle_unload_timer = GLib.timeout_add_seconds(seconds, self._on_idle_unload)

    def _cancel_idle_unload(self) -> None:
        if self._idle_unload_timer and GLib is not None:
            GLib.source_remove(self._idle_unload_timer)
        self._idle_unload_timer = 0

    def _on_idle_unload(self) -> bool:
        self._idle_unload_timer = 0
        if self.state == 'idle':
            self._pool.submit(self.stream_worker.stop)
        return False

    def set_enabled(self, enabled: bool) -> None:
        want = bool(enabled)
        self.config.enabled = want
        self.config.save(self.pref_path, personal=self.personal)
        self._last_error = ''
        if not want:
            if self.state != 'idle':
                self.abort(reason='disabled')
            self._cancel_idle_unload()
            self._pool.submit(self.stream_worker.stop)
        else:
            self._prewarm_worker_async()
        self._emit_settings_change()

    def set_clean_speech(self, clean: bool) -> None:
        self.config.clean_speech = bool(clean)
        self.config.save(self.pref_path, personal=self.personal)
        if self.state == 'listening' and test_mode_enabled():
            fixture = load_test_fixture(self.runtime_dir)
            raw_partial = str(fixture.get('partial_text') or fixture.get('raw_text') or '')
            if raw_partial:
                self.preview = refine_prose(raw_partial, clean_speech=self.config.clean_speech)
                self._refresh_pill()
        self._emit_settings_change()

    def set_model(self, model_or_index) -> None:
        if isinstance(model_or_index, int) and not isinstance(model_or_index, bool):
            if not 0 <= model_or_index < len(MODEL_KEYS):
                raise ValueError('Invalid dictation model index')
            chosen = MODEL_KEYS[model_or_index]
        elif isinstance(model_or_index, str) and model_or_index in MODEL_KEYS:
            chosen = model_or_index
        else:
            raise ValueError('Invalid dictation model')
        self.config.model = chosen
        self.config.save(self.pref_path, personal=self.personal)
        self._last_error = ''
        self._last_note = ''
        if not self.installer.downloading:
            self.installer.status = ''
            self.installer.error = ''
        if self.config.enabled and self.state == 'idle':
            self._prewarm_worker_async()
        self._emit_settings_change()

    def prepare_model(self, *, offline: bool = False) -> bool:
        self._last_error = ''
        self._last_note = ''
        ok = self.installer.start(self.config.model, offline=offline)
        if not ok:
            self._last_error = self.installer.error
        self._emit_settings_change()
        return ok

    def cancel_prepare(self) -> None:
        self.installer.cancel()
        self._emit_settings_change()

    def _emit_settings_change(self) -> None:
        if callable(self.on_change):
            self.on_change()
        return False

    # --- Lock, Focus & Control Paths ---

    def is_locked(self) -> bool:
        return self.lock_path.exists()

    def _current_focused_window_info(self) -> tuple[object, int, str, bool]:
        switcher = getattr(self.desktop, 'switcher', None)
        live = getattr(switcher, 'live_windows', None) or ()
        has_windows = bool(live)
        for win in live:
            if isinstance(win, dict) and win.get('focused'):
                wid = win.get('id') or win.get('app_id') or None
                raw_pid = win.get('pid')
                pid = int(raw_pid) if isinstance(raw_pid, int) else 0
                app_id = str(win.get('app_id') or '').strip()
                return wid, pid, app_id, True
        return None, 0, '', has_windows

    def _current_focused_window_and_pid(self) -> tuple[object, int]:
        wid, pid, _app_id, _has = self._current_focused_window_info()
        return wid, pid

    def _current_focused_window(self):
        return self._current_focused_window_and_pid()[0]

    def _close_native_target(self) -> None:
        nt = self._native_target
        self._native_target = None
        if nt is not None:
            nt.close()

    def on_focus_changed(self, new_window_id) -> None:
        """Immediately abort active capture if keyboard focus moves to another window."""
        if self.state == 'idle':
            return
        if self._focused_window_id is not None and new_window_id != self._focused_window_id:
            self.abort(reason='focus_lost')

    def check_health(self) -> None:
        if self._stopped:
            return
        if self.trigger_path.exists():
            try:
                self.trigger_path.unlink(missing_ok=True)
            except OSError:
                pass
            self.toggle()
        if self.state != 'idle':
            if self.is_locked():
                self.abort(reason='locked')
                return
            current_focus = self._current_focused_window()
            if self._focused_window_id is not None and current_focus is not None and current_focus != self._focused_window_id:
                self.abort(reason='focus_lost')

    def _start_watchers(self) -> None:
        try:
            self.out_dir.mkdir(parents=True, exist_ok=True)
            self._trigger_monitor = Gio.File.new_for_path(str(self.trigger_path)).monitor_file(
                Gio.FileMonitorFlags.NONE, None
            )
            self._trigger_monitor.connect('changed', self._on_trigger_changed)
        except (GLib.Error, OSError):
            self._trigger_monitor = None
        try:
            self.runtime_dir.mkdir(parents=True, exist_ok=True)
            self._lock_monitor = Gio.File.new_for_path(str(self.lock_path)).monitor_file(
                Gio.FileMonitorFlags.NONE, None
            )
            self._lock_monitor.connect('changed', self._on_lock_changed)
        except (GLib.Error, OSError):
            self._lock_monitor = None
        self._poll_timer = GLib.timeout_add(300, self._on_poll_timer)

    def _on_trigger_changed(self, *_args) -> None:
        if self.trigger_path.exists():
            try:
                self.trigger_path.unlink(missing_ok=True)
            except OSError:
                pass
            self.toggle()

    def _on_lock_changed(self, _mon, _file, _other, _event) -> None:
        if self.is_locked():
            if self.state != 'idle':
                self.abort(reason='locked')
            self._cancel_idle_unload()
            self._pool.submit(self.stream_worker.stop)

    def _on_poll_timer(self) -> bool:
        if self._stopped:
            return False
        self.check_health()
        return True

    def _start_socket(self) -> None:
        if self._server_sock is not None:
            return
        try:
            self.socket_path.parent.mkdir(parents=True, exist_ok=True)
            if self.socket_path.exists() or self.socket_path.is_symlink():
                self.socket_path.unlink(missing_ok=True)
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.setblocking(False)
            sock.bind(str(self.socket_path))
            os.chmod(self.socket_path, 0o600)
            sock.listen(16)
            self._server_sock = sock
            self._server_watch = GLib.io_add_watch(
                sock.fileno(),
                GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                self._on_socket_accept,
            )
        except OSError as error:
            print(f'Dictation socket unavailable: {error}', flush=True)
            self._server_sock = None

    def _on_socket_accept(self, _fd: int, condition: int) -> bool:
        if self._stopped or self._server_sock is None:
            return False
        if condition & (GLib.IO_ERR | GLib.IO_HUP):
            return False
        while True:
            try:
                conn, _ = self._server_sock.accept()
            except BlockingIOError:
                break
            except OSError:
                break
            self._handle_socket_conn(conn)
        return True

    def _handle_socket_conn(self, conn: socket.socket) -> None:
        try:
            raw_cred = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
            _pid, uid, _gid = struct.unpack('3i', raw_cred)
            if uid != os.getuid():
                return
            conn.settimeout(0.3)
            raw = conn.recv(_MAX_SOCK_LINE).decode('utf-8', errors='replace').strip()
            if not raw:
                return
            if raw.startswith('{'):
                obj = json.loads(raw)
                cmd = str(obj.get('cmd') or obj.get('action') or '').strip().lower()
                audio_arg = str(obj.get('audio_path') or '').strip()
            else:
                cmd = raw.splitlines()[0].strip().lower()
                audio_arg = ''
            reply = self.handle_command(cmd, audio_path=audio_arg)
            conn.sendall((json.dumps(reply) + '\n').encode('utf-8'))
        except (OSError, ValueError):
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def handle_command(self, cmd: str, *, audio_path: str = '') -> dict:
        """Process a user-authenticated control command (never returns spoken text or WAV paths)."""
        if cmd == 'toggle':
            self.toggle()
        elif cmd == 'start':
            self.start()
        elif cmd == 'replay':
            if not audio_path or not Path(audio_path).is_file():
                return {'ok': False, 'error': 'Replay audio_path must be an existing local file.'}
            self.start(replay_audio=audio_path)
        elif cmd in ('commit', 'done', 'stop'):
            self.commit()
        elif cmd == 'cancel':
            self.cancel()
        elif cmd != 'status':
            return {'ok': False, 'error': 'Unknown command'}
        return {
            'ok': True,
            'enabled': bool(self.config.enabled),
            'state': self.state,
            'nativeTarget': self._native_target.mode if self._native_target is not None else '',
            'cleanSpeech': bool(self.config.clean_speech),
            'model': self.config.model,
            'elapsed': round(self.elapsed, 2),
        }

    # --- Dictation Session Lifecycle ---

    def _source_status(self) -> tuple[str, bool, bool]:
        fixture = load_test_fixture(self.runtime_dir)
        source_name, muted, available = probe_default_source()
        if fixture.get('simulate_muted'):
            muted = True
            available = True
        return source_name, muted, available

    def toggle(self) -> None:
        if self.state == 'idle':
            self.start()
        elif self.state in ('listening', 'muted'):
            self.commit()

    def _on_replay_eof(self) -> None:
        if GLib is not None:
            GLib.idle_add(lambda: (self.commit() if self.state == 'listening' else None, False)[1])
        elif self.state == 'listening':
            self.commit()

    def start(self, *, replay_audio: str | Path | None = None) -> bool:
        if self.state != 'idle' or self._stopped:
            return False
        if not self.config.enabled:
            self._last_note = 'Enable Voice Dictation in System Settings → Input Devices → Dictation.'
            self._emit_settings_change()
            return False
        if self.is_locked():
            return False
        backend = self._backend_info()
        if not backend['ready']:
            self._last_error = ''
            self._last_note = 'Prepare an offline speech model below to start dictating.'
            self._open_dictation_settings()
            self._emit_settings_change()
            return False

        is_replay = bool(str(replay_audio or os.environ.get('LUMEN_DICTATION_REPLAY_AUDIO') or '').strip())
        source_name, muted, _available = ('', False, True) if is_replay else self._source_status()
        focused_wid, focused_pid, focused_app_id, has_window_list = self._current_focused_window_info()
        self._close_native_target()
        native_target, blocked_private = _NativeDictationTarget.connect_focused(
            focused_pid,
            focused_app_id=focused_app_id,
            has_window_list=has_window_list,
        )
        if blocked_private:
            self._last_error = ''
            self._last_note = 'Voice Dictation is disabled in password fields.'
            self._emit_settings_change()
            return False
        self._cancel_idle_unload()
        self._last_error = ''
        self._last_note = ''
        self._session_seq += 1
        self._focused_window_id = focused_wid
        self.started_at = time.monotonic()
        self.elapsed = 0.0
        self.last_rms = 0.0
        self._phase = 0.0
        self._envelope_step = 0
        self.bars = [0.12] * WAVEFORM_BARS
        self._reset_streaming_state()
        self._native_target = native_target
        if native_target is not None:
            self._stream_supported = True

        if muted:
            self._close_native_target()
            self.state = 'muted'
            self.preview = 'Unmute your microphone to start dictating.'
            self._show_pill()
            self._start_tick()
            self._notify_privacy()
            self._emit_settings_change()
            return True

        try:
            self._active_wav = self.recorder.start(source_name, replay_audio=replay_audio)
        except Exception:
            self._close_native_target()
            self._active_wav = None
            self.state = 'idle'
            self._last_error = 'Could not open the microphone stream.'
            self._emit_settings_change()
            return False

        self.state = 'listening'
        fixture = load_test_fixture(self.runtime_dir)
        raw_partial = str(fixture.get('partial_text') or '')
        if raw_partial:
            self.preview = refine_prose(raw_partial, clean_speech=self.config.clean_speech)
        else:
            self.preview = 'Speak naturally — words stream and self-correct as you talk.'
        if backend.get('backend') == 'whisper_vulkan' and backend.get('stream_binary') and not test_mode_enabled():
            self._pool.submit(self.stream_worker.ensure_warm, backend)
        ai_ctrl = self._ai_polish_controller()
        if ai_ctrl is not None and hasattr(ai_ctrl, 'prewarm_async') and not test_mode_enabled():
            ai_ctrl.prewarm_async()
        self._show_pill()
        self._start_tick()
        self._notify_privacy()
        self._emit_settings_change()
        return True

    def _ai_polish_controller(self):
        ai_ctrl = getattr(self.desktop, 'ai', None)
        if ai_ctrl is not None and hasattr(ai_ctrl, 'is_feature_ready') and ai_ctrl.is_feature_ready('dictation'):
            return ai_ctrl
        return None

    def _focused_prefers_plain_return(self) -> bool:
        switcher = getattr(self.desktop, 'switcher', None)
        for win in getattr(switcher, 'live_windows', None) or ():
            if isinstance(win, dict) and win.get('focused'):
                app_id = str(win.get('app_id') or '').strip().lower()
                base = app_id.rsplit('.', 1)[-1]
                return app_id in _PLAIN_RETURN_APPS or base in _PLAIN_RETURN_APPS
        return False

    def _reset_streaming_state(self) -> None:
        self._sealed_prefix = ''
        self._utterance_history = []
        self._unsealed_context_raw = ''
        self._unsealed_trailing_ws = ''
        self._active_utterance_text = ''
        self._prev_stream_refined = ''
        self._utterance_sep = ''
        self._stream_busy = False
        self._last_stream_at = 0.0
        self._last_decoded_bytes = 0
        self._polish_pause_checked_bytes = 0
        self._last_mute_probe_at = 0.0
        self._test_stream_idx = 0
        self._stream_supported = bool(test_mode_enabled() or shutil.which('wtype'))
        self.patch_history = []

    def _recompute_sep_from_sealed(self) -> None:
        if not self._sealed_prefix:
            self._utterance_sep = ''
        elif self._sealed_prefix.endswith(('\n', ' ')):
            self._utterance_sep = ''
        else:
            self._utterance_sep = ' '

    def _prepare_raw_with_cross_pause_edits(self, raw_text: str) -> str:
        """If a new utterance after a pause begins with a correction/deletion/polish command, unseal the prior clause."""
        if not raw_text:
            return ''
        if not self._unsealed_context_raw and not self._active_utterance_text and self._utterance_history:
            stripped = _strip_fillers(clean_whisper_raw_output(raw_text)).strip()
            if _LEADING_SESSION_EDIT_RE.match(stripped):
                trailing_ws = ''
                # If user dictated a sentence, said "Enter" / "New line", and then said "Polish that",
                # reach across the pure-newline break to polish the sentence while keeping the break.
                if _LEADING_POLISH_ONLY_RE.match(stripped):
                    while len(self._utterance_history) >= 2 and not self._utterance_history[-1][0].strip():
                        ws_typed, _ = self._utterance_history.pop()
                        trailing_ws = ws_typed + trailing_ws
                prev_typed, prev_raw = self._utterance_history.pop()
                self._sealed_prefix = ''.join(ch for ch, _ in self._utterance_history)
                self._recompute_sep_from_sealed()
                self._active_utterance_text = prev_typed + trailing_ws
                self._unsealed_context_raw = prev_raw
                self._unsealed_trailing_ws = trailing_ws
        if self._unsealed_context_raw:
            return f'{self._unsealed_context_raw}, {raw_text}'
        return raw_text

    def _format_utterance_with_sep(self, body: str) -> str:
        if not body:
            return ''
        with_tail = body + self._unsealed_trailing_ws
        if with_tail.startswith('\n'):
            if self._sealed_prefix.endswith('\n') and not with_tail.startswith('\n\n') and with_tail != '\n':
                return with_tail[1:]
            return with_tail
        if self._sealed_prefix and not self._sealed_prefix.endswith('\n'):
            if _LIST_OR_HEADING_PREFIX_RE.match(with_tail) or with_tail in ('- ', '- [ ] ', '# ', '## '):
                return '\n' + with_tail
        if self._utterance_sep:
            return self._utterance_sep + with_tail
        return with_tail

    def _apply_live_utterance_target(
        self,
        target_body: str,
        *,
        raw_source: str = '',
        seal: bool = False,
        consumed_bytes: int = 0,
        snapshot_mono: float = 0.0,
    ) -> bool:
        target = self._format_utterance_with_sep(target_body)
        bs, ins = compute_stream_patch(self._active_utterance_text, target)
        if bs > 0 or ins:
            if self._native_target is not None:
                live_full_native = self._sealed_prefix + target
                if not self._native_target.apply(live_full_native, op='set', final=False):
                    self._close_native_target()
                    self.abort(reason='focus_lost')
                    return False
                self.patch_history.append((bs, ins))
            else:
                res = apply_stream_patch(
                    bs,
                    ins,
                    prefer_plain_return=self._focused_prefers_plain_return(),
                    on_patch=lambda b, s: self.patch_history.append((b, s)),
                )
                if res == 'unavailable':
                    self._stream_supported = False
                    return False
            self._active_utterance_text = target
            if test_mode_enabled():
                cap = (os.environ.get('LUMEN_DICTATION_CAPTURE_FILE') or '').strip()
                if cap:
                    live_full = self._sealed_prefix + self._active_utterance_text
                    if live_full:
                        _atomic_write_private(Path(cap), live_full.encode('utf-8'), 0o600)
                    else:
                        Path(cap).unlink(missing_ok=True)
        if target_body.strip():
            self.preview = target_body.strip()
        elif target_body == '\n\n':
            self.preview = '↵ New paragraph'
        elif target_body == '\n':
            self.preview = '↵ New line'
        if seal:
            if self._active_utterance_text:
                trailing_ws = self._unsealed_trailing_ws
                if trailing_ws and self._active_utterance_text.endswith(trailing_ws):
                    core_typed = self._active_utterance_text[:-len(trailing_ws)]
                    if core_typed:
                        self._utterance_history.append((core_typed, raw_source or target_body))
                    self._utterance_history.append((trailing_ws, '\n'))
                else:
                    self._utterance_history.append((self._active_utterance_text, raw_source or target_body))
                self._sealed_prefix = ''.join(ch for ch, _ in self._utterance_history)
            self._active_utterance_text = ''
            self._unsealed_context_raw = ''
            self._unsealed_trailing_ws = ''
            self._prev_stream_refined = ''
            self._recompute_sep_from_sealed()
            if consumed_bytes > 0:
                self.recorder.consume_utterance(consumed_bytes, snapshot_mono)
            else:
                self.recorder.reset_utterance()
            self._last_decoded_bytes = 0
            self._polish_pause_checked_bytes = 0
        return True

    def _handle_stream_transcript(
        self,
        raw_text: str,
        *,
        speaking_now: bool,
        should_seal: bool,
        silence_sec: float,
        session_seq: int,
        decoded_len: int = 0,
        snapshot_mono: float = 0.0,
    ) -> None:
        clean_speech = bool(self.config.clean_speech)
        ai_ctrl = self._ai_polish_controller()
        combined_raw = self._prepare_raw_with_cross_pause_edits(raw_text) if clean_speech else raw_text
        if clean_speech:
            stripped_raw, explicit_polish = extract_polish_request(combined_raw, streaming=not should_seal)
        else:
            stripped_raw, explicit_polish = combined_raw, False

        # Trigger explicit "polish that" after a brief 0.45s pause without waiting the full 1.15s utterance timeout.
        if explicit_polish and (should_seal or silence_sec >= 0.45):
            should_seal = True
            speaking_now = False

        refined = refine_prose(stripped_raw, clean_speech=clean_speech, streaming=not should_seal) if stripped_raw.strip() else ''

        if explicit_polish and not refined.strip():
            # Standalone "Polish that" spoken before any sentence was dictated: never print "Polish that" verbatim!
            self._apply_live_utterance_target(
                '',
                raw_source='',
                seal=should_seal,
                consumed_bytes=decoded_len,
                snapshot_mono=snapshot_mono,
            )
            self.preview = (
                'Dictate a sentence, then say "polish that" — or press Super+/ on selected text.'
                if ai_ctrl is not None
                else 'Turn on On-Device AI in Settings → Actions & AI to use "polish that".'
            )
            self._refresh_pill()
            return

        stable = (
            refined
            if (should_seal or explicit_polish)
            else stabilize_streaming_prose(self._prev_stream_refined, refined, speaking_now=speaking_now)
        )
        self._prev_stream_refined = refined

        want_live_ai_polish = (
            should_seal
            and ai_ctrl is not None
            and bool(refined and refined.strip())
            and (explicit_polish or (clean_speech and len(refined.split()) >= 8))
        )
        if not want_live_ai_polish:
            self._apply_live_utterance_target(
                stable,
                raw_source=stripped_raw,
                seal=should_seal,
                consumed_bytes=decoded_len,
                snapshot_mono=snapshot_mono,
            )
            if explicit_polish and ai_ctrl is None:
                self.preview = 'Turn on On-Device AI in Settings → Actions & AI to use "polish that".'
            self._refresh_pill()
            return

        # Apply the Tier-1 cleaned text immediately (with "polish that" stripped), then patch with Gemma output.
        if not self._apply_live_utterance_target(refined, raw_source=stripped_raw, seal=False):
            self._refresh_pill()
            return

        self._stream_busy = True
        self.preview = 'Polishing on this device…'
        self._refresh_pill()
        polish_input = refined

        def polish_job():
            return ai_ctrl.run_task('polish_dictation', polish_input, timeout=10.0)

        def polish_done(fut):
            self._stream_busy = False
            if self._stopped or session_seq != self._session_seq or self.state != 'listening' or self.is_locked():
                return False
            current_focus = self._current_focused_window()
            if self._focused_window_id is not None and current_focus is not None and current_focus != self._focused_window_id:
                self.abort(reason='focus_lost')
                return False
            chosen = polish_input
            try:
                ai_out = fut.result()
                if isinstance(ai_out, str) and ai_out.strip():
                    chosen = accept_polished_dictation(polish_input, ai_out)
            except Exception:
                pass
            self._apply_live_utterance_target(
                chosen,
                raw_source=chosen,
                seal=True,
                consumed_bytes=decoded_len,
                snapshot_mono=snapshot_mono,
            )
            self._refresh_pill()
            return False

        fut = self._pool.submit(polish_job)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(polish_done, f))
        else:
            polish_done(fut)

    def _maybe_schedule_stream_decode(self) -> None:
        if self._stream_busy or not self._stream_supported or self.state != 'listening':
            return
        now = time.monotonic()
        if now - self._last_stream_at < 0.28:
            return
        backend = self._backend_info()
        session_seq = self._session_seq

        if backend.get('backend') == 'test':
            fixture = load_test_fixture(self.runtime_dir)
            steps = fixture.get('stream_steps')
            if not isinstance(steps, list) or self._test_stream_idx >= len(steps):
                return
            step_item = steps[self._test_stream_idx]
            self._test_stream_idx += 1
            self._last_stream_at = now
            if isinstance(step_item, dict):
                raw_step = str(step_item.get('text') or '')
                speaking_now = bool(step_item.get('speaking', True))
                should_seal = bool(step_item.get('seal', False))
                silence_sec = float(step_item.get('silence_sec', 1.2 if should_seal else (0.0 if speaking_now else 0.5)))
            else:
                raw_step = str(step_item or '')
                speaking_now = True
                should_seal = False
                silence_sec = 0.0
            self._handle_stream_transcript(
                raw_step,
                speaking_now=speaking_now,
                should_seal=should_seal,
                silence_sec=silence_sec,
                session_seq=session_seq,
            )
            return

        if backend.get('backend') != 'whisper_vulkan' or not backend.get('stream_binary'):
            return

        pcm, silence_sec, snapshot_mono = self.recorder.get_utterance_snapshot()
        min_bytes = int(SAMPLE_RATE * SAMPLE_WIDTH * 0.36)
        if len(pcm) < min_bytes:
            return
        should_seal = (
            (silence_sec >= 1.15 and len(pcm) >= int(SAMPLE_RATE * SAMPLE_WIDTH * 0.75) and bool(self._active_utterance_text or self._unsealed_context_raw))
            or (len(pcm) >= int(SAMPLE_RATE * SAMPLE_WIDTH * 22.0) and silence_sec >= 0.40)
        )
        # Also allow re-check once silence crosses 0.45s so a trailing "polish that" seals promptly without waiting for 1.15s.
        polish_pause_ready = silence_sec >= 0.45 and len(pcm) >= int(SAMPLE_RATE * SAMPLE_WIDTH * 0.55)
        if not should_seal and not polish_pause_ready and len(pcm) == self._last_decoded_bytes:
            return
        if not should_seal and polish_pause_ready and len(pcm) == self._last_decoded_bytes and self._polish_pause_checked_bytes == len(pcm):
            return

        self._stream_busy = True
        self._last_stream_at = now
        decoded_len = len(pcm)
        if polish_pause_ready:
            self._polish_pause_checked_bytes = decoded_len
        speaking_now = silence_sec < 0.16 and not should_seal

        def stream_job():
            raw = self.stream_worker.decode_pcm(pcm, backend, final=should_seal or polish_pause_ready)
            return raw

        def stream_done(fut):
            self._stream_busy = False
            if self._stopped or session_seq != self._session_seq or self.state != 'listening' or self.is_locked():
                return False
            current_focus = self._current_focused_window()
            if self._focused_window_id is not None and current_focus is not None and current_focus != self._focused_window_id:
                self.abort(reason='focus_lost')
                return False
            try:
                raw_text = fut.result()
            except Exception:
                return False
            if raw_text is None:
                return False
            self._last_decoded_bytes = decoded_len
            if not raw_text:
                if should_seal and self._active_utterance_text:
                    self._apply_live_utterance_target(
                        self._prev_stream_refined,
                        raw_source=self._unsealed_context_raw,
                        seal=True,
                        consumed_bytes=decoded_len,
                        snapshot_mono=snapshot_mono,
                    )
                    self._refresh_pill()
                return False
            self._handle_stream_transcript(
                raw_text,
                speaking_now=speaking_now,
                should_seal=should_seal,
                silence_sec=silence_sec,
                session_seq=session_seq,
                decoded_len=decoded_len,
                snapshot_mono=snapshot_mono,
            )
            return False

        fut = self._pool.submit(stream_job)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(stream_done, f))
        else:
            stream_done(fut)

    def _on_audio_rms(self, rms: float) -> None:
        if self.state != 'listening':
            return
        self.last_rms = max(self.last_rms * 0.45, rms)

    def _start_tick(self) -> None:
        if GLib is None:
            return
        if self._tick_timer:
            GLib.source_remove(self._tick_timer)
        self._tick_timer = GLib.timeout_add(80, self._on_active_tick)

    def _stop_tick(self) -> None:
        if self._tick_timer and GLib is not None:
            GLib.source_remove(self._tick_timer)
        self._tick_timer = 0

    def _on_active_tick(self) -> bool:
        if self._stopped or self.state == 'idle':
            self._tick_timer = 0
            return False
        if self.is_locked():
            self.abort(reason='locked')
            return False
        current_focus = self._current_focused_window()
        if self._focused_window_id is not None and current_focus is not None and current_focus != self._focused_window_id:
            self.abort(reason='focus_lost')
            return False

        now_mono = time.monotonic()
        self.elapsed = max(0.0, now_mono - self.started_at)
        self._phase += 0.08
        if (
            self.state in ('listening', 'muted')
            and not getattr(self.recorder, '_replaying', False)
            and (test_mode_enabled() or (now_mono - getattr(self, '_last_mute_probe_at', 0.0) >= 1.0))
        ):
            self._last_mute_probe_at = now_mono
            source_name, muted, _ = self._source_status()
            if muted and self.state == 'listening':
                # Switch cleanly to muted warning while releasing the silent mic capture.
                self.recorder.stop_and_close(unlink_now=True)
                self._active_wav = None
                self.state = 'muted'
                self.bars = [0.12] * WAVEFORM_BARS
                self.preview = 'Unmute your microphone to continue.'
                self._notify_privacy()
            elif not muted and self.state == 'muted':
                try:
                    self._active_wav = self.recorder.start(source_name)
                    self.state = 'listening'
                    self.preview = 'Speak naturally — words stream and self-correct as you talk.'
                    self._notify_privacy()
                except Exception:
                    self.abort(reason='error')
                    return False

        if self.state == 'listening':
            rms = self.last_rms
            if test_mode_enabled() and rms < 0.04:
                rms = _TEST_ENVELOPE[self._envelope_step % len(_TEST_ENVELOPE)]
                self._envelope_step += 1
            self.last_rms *= 0.72
            self.bars = update_waveform_bars(self.bars, rms, reduced_motion=self.is_reduced_motion(), phase=self._phase)
            self._maybe_schedule_stream_decode()
        else:
            self.bars = [0.12] * WAVEFORM_BARS

        self._refresh_pill()
        return True

    def commit(self) -> None:
        if self.state == 'idle':
            return
        if self.state == 'muted':
            self.cancel()
            return
        if self.state == 'refining':
            return
        if self.is_locked():
            self.abort(reason='locked')
            return

        session_seq = self._session_seq
        wav_path = self.recorder.stop_and_close(unlink_now=False)
        final_utterance_pcm = getattr(self.recorder, '_final_utterance_pcm', b'')
        self.recorder._final_utterance_pcm = b''
        had_streamed = bool(self._sealed_prefix or self._active_utterance_text)
        self._active_wav = wav_path
        self._notify_privacy()
        if wav_path is None:
            self.abort(reason='error')
            return

        backend = self._backend_info()
        clean_speech = bool(self.config.clean_speech)
        ai_ctrl = self._ai_polish_controller()
        ai_polish_ready = ai_ctrl is not None
        self.state = 'refining'
        self.preview = self._active_utterance_text.strip() or 'Finishing…'
        self._refresh_pill()
        self._emit_settings_change()

        def work():
            try:
                raw_text = None
                if backend.get('backend') == 'whisper_vulkan' and backend.get('stream_binary'):
                    if final_utterance_pcm:
                        raw_text = self.stream_worker.decode_pcm(final_utterance_pcm, backend, final=True)
                    elif had_streamed:
                        raw_text = ''
                if raw_text is None:
                    raw_text = transcribe_wav(wav_path, backend, runtime_dir=self.runtime_dir)
                return raw_text, ''
            except Exception:
                return '', 'Could not transcribe audio locally.'
            finally:
                cleanup_wav(wav_path)

        def finish(future):
            try:
                raw_text, err = future.result()
            except Exception:
                raw_text, err = '', 'Could not transcribe audio locally.'
            cleanup_wav(wav_path)
            if self._stopped or session_seq != self._session_seq:
                return False
            self._active_wav = None
            if self.is_locked():
                self.abort(reason='locked')
                return False
            explicit_polish = False
            if not err:
                # Read live unsealed state here (after any serialized in-flight polish_job on self._pool finished).
                cur_unsealed_raw = self._unsealed_context_raw
                fallback_active_raw = cur_unsealed_raw or self._prev_stream_refined
                if clean_speech and had_streamed and raw_text:
                    combined_raw = self._prepare_raw_with_cross_pause_edits(raw_text)
                elif cur_unsealed_raw and raw_text:
                    combined_raw = f'{cur_unsealed_raw}, {raw_text}'
                else:
                    combined_raw = raw_text or fallback_active_raw
                if clean_speech and combined_raw:
                    combined_raw, explicit_polish = extract_polish_request(combined_raw, streaming=False)
                refined = refine_prose(combined_raw, clean_speech=clean_speech, streaming=False) if combined_raw.strip() else ''
            else:
                refined = ''

            def finalize_delivery(final_prose: str):
                if self._stopped or session_seq != self._session_seq:
                    return False
                if self.is_locked():
                    self.abort(reason='locked')
                    return False
                self._stop_tick()
                plain_return = self._focused_prefers_plain_return()
                target_win = self._focused_window_id
                self._focused_window_id = None
                self.state = 'idle'
                self.bars = [0.12] * WAVEFORM_BARS
                self._hide_pill()
                self._schedule_idle_unload(180)
                if Gdk is not None:
                    disp = Gdk.Display.get_default()
                    if disp is not None:
                        disp.flush()
                switcher = getattr(self.desktop, 'switcher', None)
                if isinstance(target_win, int) and switcher is not None and hasattr(switcher, 'focus_view'):
                    switcher.focus_view(target_win)

                def _complete_delivery():
                    if self._stopped or self.is_locked():
                        return False
                    if err:
                        self._close_native_target()
                        self._last_error = err
                    elif self._native_target is not None:
                        final_target = self._format_utterance_with_sep(final_prose) if final_prose else ''
                        bs, ins = compute_stream_patch(self._active_utterance_text, final_target)
                        if bs > 0 or ins:
                            self.patch_history.append((bs, ins))
                        full_text = self._sealed_prefix + final_target
                        self._native_target.apply(full_text, op='set', final=True)
                        self._close_native_target()
                        if full_text:
                            if callable(self.on_commit):
                                self.on_commit(full_text)
                            if test_mode_enabled():
                                cap = (os.environ.get('LUMEN_DICTATION_CAPTURE_FILE') or '').strip()
                                if cap:
                                    _atomic_write_private(Path(cap), full_text.encode('utf-8'), 0o600)
                        self._last_note = ''
                    else:
                        if had_streamed and self._stream_supported:
                            final_target = self._format_utterance_with_sep(final_prose) if final_prose else ''
                            bs, ins = compute_stream_patch(self._active_utterance_text, final_target)
                            if bs > 0 or ins:
                                apply_stream_patch(
                                    bs,
                                    ins,
                                    prefer_plain_return=plain_return,
                                    on_patch=lambda b, s: self.patch_history.append((b, s)),
                                )
                            full_text = self._sealed_prefix + final_target
                            if full_text:
                                if callable(self.on_commit):
                                    self.on_commit(full_text)
                                if test_mode_enabled():
                                    cap = (os.environ.get('LUMEN_DICTATION_CAPTURE_FILE') or '').strip()
                                    if cap:
                                        _atomic_write_private(Path(cap), full_text.encode('utf-8'), 0o600)
                            self._last_note = ''
                        elif final_prose:
                            delivery = deliver_text(final_prose, on_commit=self.on_commit)
                            self._last_note = (
                                'Copied dictated text. Press Ctrl+V to paste.'
                                if delivery == 'clipboard'
                                else ''
                            )
                    self._sealed_prefix = ''
                    self._utterance_history = []
                    self._unsealed_context_raw = ''
                    self._unsealed_trailing_ws = ''
                    self._active_utterance_text = ''
                    self._prev_stream_refined = ''
                    self._utterance_sep = ''
                    if explicit_polish and not final_prose and not had_streamed:
                        self._last_note = (
                            'Dictate a sentence, then say "polish that" to refine it.'
                            if ai_polish_ready
                            else 'Turn on On-Device AI in System Settings → Actions & AI to use "polish that".'
                        )
                    self._notify_privacy()
                    self._emit_settings_change()
                    return False

                if not err and (final_prose or had_streamed) and GLib is not None and not test_mode_enabled():
                    GLib.timeout_add(35 if had_streamed else 65, _complete_delivery)
                else:
                    _complete_delivery()
                return False

            should_ai_polish = (
                not err
                and ai_polish_ready
                and ai_ctrl is not None
                and bool(refined and refined.strip())
                and (explicit_polish or (clean_speech and len(refined.split()) >= 8))
            )
            if should_ai_polish:
                self.preview = 'Polishing on this device…'
                self._refresh_pill()

                def on_ai_done(ok: bool, ai_out: str):
                    chosen = refined
                    if ok and isinstance(ai_out, str) and ai_out.strip():
                        chosen = accept_polished_dictation(refined, ai_out)
                    finalize_delivery(chosen)

                ai_ctrl.submit_task('polish_dictation', refined, on_ai_done, timeout=10.0)
                return False

            return finalize_delivery(refined)

        fut = self._pool.submit(work)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(finish, f))
        else:
            finish(fut)

    def cancel(self) -> None:
        self.abort(reason='cancelled')

    def abort(self, *, reason: str = 'cancelled') -> None:
        self._session_seq += 1
        self._stop_tick()
        self.recorder.stop_and_close(unlink_now=True)
        self.recorder._final_utterance_pcm = b''
        cleanup_wav(self._active_wav)
        self._active_wav = None
        # If the user explicitly cancelled while the target editor still owns focus,
        # cleanly roll back any uncommitted words streamed during the active utterance.
        if self._native_target is not None:
            if reason == 'cancelled' and not self.is_locked():
                self._native_target.apply(self._sealed_prefix, op='cancel', final=True)
                if test_mode_enabled():
                    cap = (os.environ.get('LUMEN_DICTATION_CAPTURE_FILE') or '').strip()
                    if cap:
                        if self._sealed_prefix:
                            _atomic_write_private(Path(cap), self._sealed_prefix.encode('utf-8'), 0o600)
                        else:
                            Path(cap).unlink(missing_ok=True)
            self._close_native_target()
        elif reason == 'cancelled' and self._active_utterance_text and not self.is_locked():
            current_focus = self._current_focused_window()
            if self._focused_window_id is None or current_focus == self._focused_window_id:
                rollback_n = len(unicodedata.normalize('NFC', self._active_utterance_text))
                apply_stream_patch(
                    rollback_n,
                    '',
                    on_patch=lambda b, s: self.patch_history.append((b, s)),
                )
            if test_mode_enabled():
                cap = (os.environ.get('LUMEN_DICTATION_CAPTURE_FILE') or '').strip()
                if cap and not self._sealed_prefix:
                    try:
                        Path(cap).unlink(missing_ok=True)
                    except OSError:
                        pass
        self._sealed_prefix = ''
        self._utterance_history = []
        self._unsealed_context_raw = ''
        self._unsealed_trailing_ws = ''
        self._active_utterance_text = ''
        self._prev_stream_refined = ''
        self._utterance_sep = ''
        self._stream_busy = False
        self.state = 'idle'
        self.elapsed = 0.0
        self.preview = ''
        self.last_rms = 0.0
        self.bars = [0.12] * WAVEFORM_BARS
        self._focused_window_id = None
        if reason == 'error':
            self._last_error = 'Dictation stopped due to an audio error.'
        if reason == 'idle' or reason == 'cancelled':
            self._schedule_idle_unload(180)
        self._hide_pill()
        self._notify_privacy()
        self._emit_settings_change()

    def _notify_privacy(self) -> None:
        privacy = getattr(self.desktop, 'privacy', None)
        if privacy is not None and hasattr(privacy, 'refresh_now'):
            privacy.refresh_now()

    def shutdown(self) -> None:
        self._stopped = True
        self._cancel_idle_unload()
        self.installer.cancel()
        self.abort(reason='shutdown')
        self.stream_worker.stop()
        if self._poll_timer and GLib is not None:
            GLib.source_remove(self._poll_timer)
            self._poll_timer = 0
        if self._server_watch and GLib is not None:
            GLib.source_remove(self._server_watch)
            self._server_watch = 0
        if self._server_sock is not None:
            try:
                self._server_sock.close()
            except OSError:
                pass
            self._server_sock = None
        try:
            self.socket_path.unlink(missing_ok=True)
        except OSError:
            pass
        self._trigger_monitor = None
        self._lock_monitor = None
        self.activities.close()
        self._pool.shutdown(wait=False)

    # --- Shared Pill State & Appearance ---

    def is_reduced_motion(self) -> bool:
        return is_reduced_motion()

    def _status_label(self) -> str:
        if self.state == 'refining':
            return 'Refining…'
        if self.state == 'muted':
            return 'Microphone muted'
        return 'Listening…'

    def _accessible_label(self) -> str:
        label = self._status_label()
        timer = format_elapsed(self.elapsed)
        if self.state == 'muted':
            return f'Voice Dictation: {label}. {self.preview}'.strip()
        return f'Voice Dictation: {label} {timer}'

    def _palette(self) -> dict:
        settings = getattr(self.desktop, 'settings', None)
        appearance = getattr(settings, 'appearance', None)
        if appearance is not None:
            p = appearance.effective_palette()
            dark = p.get('scheme') == 'dark'
            return dict(p, dark=dark)
        return {
            'scheme': 'light',
            'dark': False,
            'card_bg': (255, 255, 255),
            'card_border': (203, 210, 224),
            'fg_primary': (32, 43, 67),
            'fg_secondary': (69, 82, 106),
            'accent': (66, 99, 235),
        }

    def pill_payload(self) -> dict:
        pal = self._palette()
        dark = bool(pal.get('dark', False))
        st_colors = _status_colors(dark)
        reduced = self.is_reduced_motion()
        elapsed_text = format_elapsed(self.elapsed)
        return {
            'state': self.state,
            'statusLabel': self._status_label(),
            'elapsedText': elapsed_text,
            'preview': self.preview or '',
            'levels': list(self.bars),
            'canDone': self.state == 'listening',
            'reducedMotion': reduced,
            'accessibleLabel': self._accessible_label(),
            'width': PILL_CANVAS_W,
            'height': PILL_CANVAS_H,
            'dark': int(dark),
            'font': (
                self.desktop.settings.appearance.state.get('font_family', 'Inter')
                if getattr(getattr(self.desktop, 'settings', None), 'appearance', None) is not None
                else 'Inter'
            ),
            'surface': (*pal['card_bg'], 0.97),
            'border': (*pal['card_border'], 0.85),
            'ink': (*pal['fg_primary'], 1.0),
            'muted': (*pal['fg_secondary'], 1.0),
            'accent': (*pal['accent'], 1.0),
            'success': (*st_colors['success'], 1.0),
            'warning': (*st_colors['warning'], 1.0),
        }

    def sync_appearance(self) -> None:
        if self.state == 'idle':
            return
        self._refresh_pill()

    def is_open(self) -> bool:
        if self.native_output is not None:
            return True
        return self.window is not None and self.window.get_visible()

    def _active_output_name(self) -> str:
        layers = getattr(self.desktop, 'layers', None)
        if layers is None or not layers.sizes:
            return ''
        switcher = getattr(self.desktop, 'switcher', None)
        for win in getattr(switcher, 'live_windows', None) or ():
            if win.get('focused') and win.get('output') in layers.sizes:
                return win['output']
        return next(iter(layers.sizes))

    def _show_pill(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            self._hide_gtk_pill()
            output = self._active_output_name()
            if output:
                self.native_serial += 1
                self.native_output = output
                layers.send('dictationPill', present=True, serial=self.native_serial, output=output, **self.pill_payload())
                return
        self._show_gtk_pill()

    def _refresh_pill(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and self.native_output is not None:
            layers.send('dictationPill', present=True, serial=self.native_serial, output=self.native_output, **self.pill_payload())
            return
        if self.window is not None and self.area is not None:
            self.area.get_accessible().set_name(self._accessible_label())
            self.area.queue_draw()

    def _hide_pill(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and self.native_output is not None:
            layers.send('dictationPill', present=False, serial=self.native_serial)
        self.native_output = None
        self._hide_gtk_pill()

    def dispatch_native(self, message: dict) -> None:
        if message.get('serial') != self.native_serial:
            return
        action = message.get('action')
        if action == 'commit':
            self.commit()
        elif action == 'cancel':
            self.cancel()

    def on_native_reset(self) -> None:
        self.native_output = None

    def on_native_fallback(self) -> None:
        self.native_output = None
        if self.state != 'idle':
            self._show_gtk_pill()

    def on_monitor_removed(self, monitor) -> None:
        if self.window is not None and Layer is not None and Layer.get_monitor(self.window) == monitor:
            self._hide_gtk_pill()
            if self.state != 'idle':
                self._show_gtk_pill()

    # --- GTK Floating Waveform Pill ---

    def _ensure_gtk_pill(self) -> bool:
        if self.window is not None:
            return True
        if self.surface_factory is None or Gtk is None or Layer is None:
            return False
        win = self.surface_factory('dictation', Layer.Layer.OVERLAY, [Layer.Edge.BOTTOM])
        Layer.set_margin(win, Layer.Edge.BOTTOM, PILL_BOTTOM_MARGIN)
        Layer.set_exclusive_zone(win, -1)
        Layer.set_keyboard_mode(win, Layer.KeyboardMode.NONE)
        win.set_app_paintable(True)
        win.set_decorated(False)
        win.set_resizable(False)
        win.set_default_size(PILL_CANVAS_W, PILL_CANVAS_H)
        win.add_events(Gdk.EventMask.KEY_PRESS_MASK)
        win.connect('key-press-event', self._on_gtk_key)
        win.connect('delete-event', lambda *_: (self.cancel(), True)[1])

        area = Gtk.DrawingArea()
        area.set_size_request(PILL_CANVAS_W, PILL_CANVAS_H)
        area.set_can_focus(True)
        area.add_events(
            Gdk.EventMask.POINTER_MOTION_MASK
            | Gdk.EventMask.LEAVE_NOTIFY_MASK
            | Gdk.EventMask.BUTTON_PRESS_MASK
            | Gdk.EventMask.BUTTON_RELEASE_MASK
        )
        area.connect('draw', self._draw_gtk_pill)
        area.connect('motion-notify-event', self._on_gtk_motion)
        area.connect('leave-notify-event', self._on_gtk_leave)
        area.connect('button-press-event', self._on_gtk_press)
        area.connect('button-release-event', self._on_gtk_release)
        acc = area.get_accessible()
        if Atk is not None:
            acc.set_role(Atk.Role.STATUSBAR)
        acc.set_name(self._accessible_label())
        acc.set_description('Press Return to finish dictating or Escape to cancel')
        win.add(area)
        area.show()
        self.window = win
        self.area = area
        return True

    def _show_gtk_pill(self) -> None:
        if not self._ensure_gtk_pill():
            return
        display = Gdk.Display.get_default()
        if display is not None and display.get_n_monitors() > 0:
            mon = next(iter(getattr(self.desktop, 'views', None) or {}), display.get_monitor(0))
            Layer.set_monitor(self.window, mon)
            self._gtk_output_monitor = mon
        self.area.get_accessible().set_name(self._accessible_label())
        self.window.show_all()
        self.area.queue_draw()

    def _hide_gtk_pill(self) -> None:
        self._hover_btn = ''
        self._pressed_btn = ''
        if self.window is not None:
            self.window.hide()

    def _hit_gtk_button(self, x: float, y: float) -> str:
        cancel_r, done_r = _button_rects()
        for name, (bx, by, bw, bh) in (('cancel', cancel_r), ('done', done_r)):
            if bx <= x <= bx + bw and by <= y <= by + bh:
                if name == 'done' and self.state != 'listening':
                    return ''
                return name
        return ''

    def _on_gtk_key(self, _win, event) -> bool:
        if event.keyval == Gdk.KEY_Escape:
            self.cancel()
            return True
        if event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            self.commit()
            return True
        return False

    def _on_gtk_motion(self, _area, event) -> bool:
        nxt = self._hit_gtk_button(event.x, event.y)
        if nxt != self._hover_btn:
            self._hover_btn = nxt
            self.area.queue_draw()
        return True

    def _on_gtk_leave(self, _area, _event) -> bool:
        if self._hover_btn:
            self._hover_btn = ''
            self.area.queue_draw()
        return True

    def _on_gtk_press(self, _area, event) -> bool:
        if event.button != 1:
            return False
        self._pressed_btn = self._hit_gtk_button(event.x, event.y)
        self.area.queue_draw()
        return True

    def _on_gtk_release(self, _area, event) -> bool:
        if event.button != 1:
            return False
        target = self._hit_gtk_button(event.x, event.y)
        pressed = self._pressed_btn
        self._pressed_btn = ''
        if target and target == pressed:
            if target == 'done':
                self.commit()
            elif target == 'cancel':
                self.cancel()
        else:
            self.area.queue_draw()
        return True

    def _draw_pango(self, ctx, text: str, x: float, y: float, max_w: float, *, size: float, bold: bool, rgba, font_family: str, tabular: bool = False, align_right: bool = False, align_center: bool = False) -> float:
        layout = PangoCairo.create_layout(ctx)
        desc = Pango.FontDescription()
        desc.set_family(font_family or 'Inter')
        desc.set_absolute_size(size * Pango.SCALE)
        desc.set_weight(Pango.Weight.SEMIBOLD if bold else Pango.Weight.NORMAL)
        layout.set_font_description(desc)
        if tabular:
            attrs = Pango.AttrList()
            attrs.insert(Pango.attr_font_features_new('tnum=1'))
            layout.set_attributes(attrs)
        layout.set_ellipsize(Pango.EllipsizeMode.END)
        layout.set_single_paragraph_mode(True)
        layout.set_width(int(max(8.0, max_w) * Pango.SCALE))
        if align_center:
            layout.set_alignment(Pango.Alignment.CENTER)
        elif align_right:
            layout.set_alignment(Pango.Alignment.RIGHT)
        layout.set_text(text, -1)
        _ink_r, log_r = layout.get_pixel_extents()
        draw_x = x
        draw_y = y - log_r.height * 0.5
        ctx.save()
        ctx.set_source_rgba(*rgba)
        ctx.move_to(round(draw_x), round(draw_y))
        PangoCairo.show_layout(ctx, layout)
        ctx.restore()
        return float(log_r.width)

    def _draw_gtk_pill(self, area, ctx) -> bool:
        data = self.pill_payload()
        w = area.get_allocated_width()
        h = area.get_allocated_height()
        ctx.save()
        ctx.set_operator(cairo.OPERATOR_CLEAR)
        ctx.paint()
        ctx.restore()

        px = (w - PILL_BODY_W) / 2.0
        py = 6.0
        pw = float(PILL_BODY_W)
        ph = float(PILL_BODY_H)
        radius = 18.0
        dark = bool(data['dark'])

        # Soft raised floating shadow (0/12/32 feel)
        for i in range(6, 0, -1):
            _rounded_rect(ctx, px - i * 0.9, py + i * 1.15, pw + i * 1.8, ph + i * 0.9, radius + i * 0.7)
            ctx.set_source_rgba(0.03, 0.06, 0.14, (0.045 if dark else 0.025) * (7 - i) / 6.0)
            ctx.fill()

        surf_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['surface']))
        border_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['border']))
        ink_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['ink']))
        muted_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['muted']))
        accent_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['accent']))
        success_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['success']))
        warning_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['warning']))

        _rounded_rect(ctx, px + 0.5, py + 0.5, pw - 1.0, ph - 1.0, radius)
        ctx.set_source_rgba(*surf_rgba)
        ctx.fill_preserve()
        ctx.set_source_rgba(*border_rgba)
        ctx.set_line_width(1.0)
        ctx.stroke()

        state_col = (
            warning_rgba if data['state'] == 'muted'
            else accent_rgba if data['state'] == 'refining'
            else success_rgba
        )

        # 7-bar live waveform well
        well_x, well_y, well_w, well_h = px + 14.0, py + 11.0, 52.0, 28.0
        _rounded_rect(ctx, well_x, well_y, well_w, well_h, 9.0)
        ctx.set_source_rgba(state_col[0], state_col[1], state_col[2], 0.16 if dark else 0.12)
        ctx.fill()
        levels = data['levels']
        bar_w = 3.2
        bar_gap = 3.3
        total_bw = WAVEFORM_BARS * bar_w + (WAVEFORM_BARS - 1) * bar_gap
        bx0 = well_x + (well_w - total_bw) / 2.0
        for idx in range(WAVEFORM_BARS):
            amp = max(0.12, min(1.0, float(levels[idx] if idx < len(levels) else 0.12)))
            bh = max(4.0, amp * 19.0)
            by = well_y + (well_h - bh) / 2.0
            _rounded_rect(ctx, bx0 + idx * (bar_w + bar_gap), by, bar_w, bh, bar_w / 2.0)
            ctx.set_source_rgba(state_col[0], state_col[1], state_col[2], 0.96 if data['state'] == 'listening' else 0.60)
            ctx.fill()

        # Status dot + label + tabular elapsed seconds
        dot_x = well_x + well_w + 13.0
        mid_y = py + 25.0
        ctx.arc(dot_x, mid_y, 3.6, 0.0, math.tau)
        ctx.set_source_rgba(*state_col)
        ctx.fill()

        font_family = data['font']
        self._draw_pango(
            ctx, data['statusLabel'], dot_x + 9.0, mid_y, 134.0,
            size=13.0, bold=True, rgba=ink_rgba, font_family=font_family,
        )

        cancel_r, done_r = _button_rects()
        self._draw_pango(
            ctx, data['elapsedText'], cancel_r[0] - 58.0, mid_y, 48.0,
            size=12.5, bold=False, rgba=muted_rgba, font_family=font_family,
            tabular=True, align_right=True,
        )

        # Cancel & Done pill buttons
        cx, cy, cw, ch = cancel_r
        c_alpha = 0.16 if self._pressed_btn == 'cancel' else (0.11 if self._hover_btn == 'cancel' else (0.10 if dark else 0.06))
        _rounded_rect(ctx, cx, cy, cw, ch, 8.0)
        ctx.set_source_rgba(ink_rgba[0], ink_rgba[1], ink_rgba[2], c_alpha)
        ctx.fill_preserve()
        ctx.set_source_rgba(border_rgba[0], border_rgba[1], border_rgba[2], 0.72)
        ctx.set_line_width(1.0)
        ctx.stroke()
        self._draw_pango(
            ctx, 'Cancel', cx, cy + ch / 2.0, cw,
            size=12.0, bold=True, rgba=ink_rgba, font_family=font_family, align_center=True,
        )

        dx, dy, dw, dh = done_r
        can_done = bool(data['canDone'])
        _rounded_rect(ctx, dx, dy, dw, dh, 8.0)
        if can_done:
            shade = 0.86 if self._pressed_btn == 'done' else (0.93 if self._hover_btn == 'done' else 1.0)
            ctx.set_source_rgba(accent_rgba[0] * shade, accent_rgba[1] * shade, accent_rgba[2] * shade, 1.0)
            ctx.fill()
            done_fg = (1.0, 1.0, 1.0, 1.0)
        else:
            ctx.set_source_rgba(ink_rgba[0], ink_rgba[1], ink_rgba[2], 0.08)
            ctx.fill()
            done_fg = (muted_rgba[0], muted_rgba[1], muted_rgba[2], 0.52)
        self._draw_pango(
            ctx, 'Done', dx, dy + dh / 2.0, dw,
            size=12.0, bold=True, rgba=done_fg, font_family=font_family, align_center=True,
        )

        # Hairline divider + live partial / cleaned preview line
        div_y = py + 48.5
        ctx.set_source_rgba(ink_rgba[0], ink_rgba[1], ink_rgba[2], 0.10)
        ctx.rectangle(px + 14.0, div_y, pw - 28.0, 1.0)
        ctx.fill()

        preview = ' '.join((data['preview'] or '').split())
        if preview:
            self._draw_pango(
                ctx, preview, px + 16.0, py + 66.0, pw - 32.0,
                size=12.5, bold=False,
                rgba=muted_rgba if data['state'] != 'muted' else warning_rgba,
                font_family=font_family,
            )
        return True
