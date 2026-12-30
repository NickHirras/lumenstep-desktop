# SPDX-License-Identifier: GPL-2.0-or-later
"""Host-brokered Local-LAN Companion Web View server for LumenStep Personal Apps.

Spawned exclusively by `LumenAppHost` over an anonymous `AF_UNIX` `socketpair()`
when the user explicitly chooses Actions -> Share on Wi-Fi...

Security & privacy posture:
- Pure Python 3 stdlib (zero pip, zero external binaries, zero CDN).
- Binds strictly to a private LAN IPv4 address (or 127.0.0.1 in isolated tests)
  on an ephemeral OS-assigned port; rejects non-private peers on every request.
- Uses an ephemeral 128-bit join token (QR code) + rate-limited 6-digit PIN,
  upgrading immediately to an HttpOnly SameSite=Strict session cookie plus
  Origin/Host/X-Lumen-CSRF validation on every state-changing POST.
- Enforces View-only mode at the HTTP boundary and strips `host_only` nodes +
  actions before serving manifests to phones.
- Shuts down immediately when the host closes the socketpair or sends `stop`.
"""
from __future__ import annotations

from copy import deepcopy
from http import cookies
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import html
import ipaddress
import json
import os
from pathlib import Path
import queue
import secrets
import select
import socket
import stat
import sys
import threading
import time
from typing import Any
from urllib.parse import parse_qs, unquote, urlparse

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))

import personal_apps  # noqa: E402

_MEDIA_TYPES = {
    '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
    '.gif': 'image/gif', '.webp': 'image/webp', '.svg': 'image/svg+xml', '.bmp': 'image/bmp',
}
_MAX_MEDIA_BYTES = 16 * 1024 * 1024
_MAX_BODY_BYTES = 256 * 1024
_MAX_DEVICES = 32
_PIN_IP_LIMIT = 5
_PIN_IP_LOCKOUT_SECS = 60.0
_PIN_GLOBAL_ROTATE_LIMIT = 20
_ACTION_RATE_WINDOW = 1.0
_ACTION_RATE_LIMIT = 10

# ============================================================================
# Pure-Python ISO/IEC 18004 QR Code Generator (Byte Mode, Versions 1..6, ECC M)
# ============================================================================

_GF_EXP = [0] * 512
_GF_LOG = [0] * 256


def _init_gf256() -> None:
    x = 1
    for i in range(255):
        _GF_EXP[i] = x
        _GF_LOG[x] = i
        x <<= 1
        if x & 0x100:
            x ^= 0x11D
    for i in range(255, 512):
        _GF_EXP[i] = _GF_EXP[i - 255]


_init_gf256()


def _gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _GF_EXP[_GF_LOG[a] + _GF_LOG[b]]


def _rs_generator(degree: int) -> list[int]:
    poly = [1]
    for i in range(degree):
        next_poly = [0] * (len(poly) + 1)
        factor = _GF_EXP[i]
        for j, coef in enumerate(poly):
            next_poly[j] ^= coef
            next_poly[j + 1] ^= _gf_mul(coef, factor)
        poly = next_poly
    return poly


def _rs_remainder(data: list[int], ec_count: int) -> list[int]:
    gen = _rs_generator(ec_count)
    rem = list(data) + [0] * ec_count
    for i in range(len(data)):
        coef = rem[i]
        if coef != 0:
            for j in range(1, len(gen)):
                rem[i + j] ^= _gf_mul(gen[j], coef)
    return rem[len(data):]


# Version -> (total_data_codewords, ec_per_block, blocks_list[(count, data_cw)], align_centers)
_QR_VER_M: dict[int, tuple[int, int, tuple[tuple[int, int], ...], tuple[int, ...]]] = {
    1: (16, 10, ((1, 16),), ()),
    2: (28, 16, ((1, 28),), (6, 18)),
    3: (44, 26, ((1, 44),), (6, 22)),
    4: (64, 18, ((2, 32),), (6, 26)),
    5: (86, 24, ((2, 43),), (6, 30)),
    6: (108, 16, ((4, 27),), (6, 34)),
}


def _qr_format_bits(mask: int) -> int:
    # ECC M = 00 (2 bits), mask = 3 bits
    data = (0b00 << 3) | (mask & 0x7)
    rem = data << 10
    for i in range(4, -1, -1):
        if rem & (1 << (i + 10)):
            rem ^= 0x537 << i
    return ((data << 10) | rem) ^ 0x5412


def _qr_penalty(grid: list[list[int]]) -> int:
    n = len(grid)
    score = 0
    # Rule 1: adjacent runs >= 5
    for row in grid:
        run_c = row[0]
        run_len = 1
        for cell in row[1:]:
            if cell == run_c:
                run_len += 1
            else:
                if run_len >= 5:
                    score += run_len - 2
                run_c = cell
                run_len = 1
        if run_len >= 5:
            score += run_len - 2
    for c in range(n):
        run_c = grid[0][c]
        run_len = 1
        for r in range(1, n):
            cell = grid[r][c]
            if cell == run_c:
                run_len += 1
            else:
                if run_len >= 5:
                    score += run_len - 2
                run_c = cell
                run_len = 1
        if run_len >= 5:
            score += run_len - 2
    # Rule 2: 2x2 blocks
    for r in range(n - 1):
        for c in range(n - 1):
            v = grid[r][c]
            if v == grid[r][c + 1] == grid[r + 1][c] == grid[r + 1][c + 1]:
                score += 3
    # Rule 3: finder-like patterns
    pat1 = [1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0]
    pat2 = [0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1]
    for r in range(n):
        row = grid[r]
        for c in range(n - 10):
            seg = row[c:c + 11]
            if seg == pat1 or seg == pat2:
                score += 40
    for c in range(n):
        col = [grid[r][c] for r in range(n)]
        for r in range(n - 10):
            seg = col[r:r + 11]
            if seg == pat1 or seg == pat2:
                score += 40
    # Rule 4: dark ratio balance
    dark = sum(sum(row) for row in grid)
    total = n * n
    k = abs((dark * 100) // total - 50) // 5
    score += k * 10
    return score


def encode_qr_matrix(text: str) -> dict[str, Any]:
    """Encode UTF-8 text into a deterministic QR Code matrix (ECC-M, Versions 1..6)."""
    payload = text.encode('utf-8')
    version = 0
    for ver in range(1, 7):
        data_cw = _QR_VER_M[ver][0]
        # 4 bits mode + 8 bits len + payload + 4 bits terminator
        if len(payload) + 2 <= data_cw:
            version = ver
            break
    if version == 0:
        raise ValueError(f'QR payload too long ({len(payload)} bytes; max 106).')

    total_data_cw, ec_per_block, blocks_spec, align_centers = _QR_VER_M[version]
    bits: list[int] = []

    def _push(val: int, width: int) -> None:
        for shift in range(width - 1, -1, -1):
            bits.append((val >> shift) & 1)

    _push(0b0100, 4)  # Byte mode
    _push(len(payload), 8)
    for b in payload:
        _push(b, 8)
    max_bits = total_data_cw * 8
    term = min(4, max_bits - len(bits))
    _push(0, term)
    while len(bits) % 8 != 0:
        bits.append(0)
    codewords = [
        sum(bits[i + j] << (7 - j) for j in range(8))
        for i in range(0, len(bits), 8)
    ]
    pad_bytes = (0xEC, 0x11)
    pad_i = 0
    while len(codewords) < total_data_cw:
        codewords.append(pad_bytes[pad_i % 2])
        pad_i += 1

    # Split into blocks and interleave data + ECC codewords
    data_blocks: list[list[int]] = []
    ec_blocks: list[list[int]] = []
    off = 0
    for count, dcw in blocks_spec:
        for _ in range(count):
            blk = codewords[off:off + dcw]
            off += dcw
            data_blocks.append(blk)
            ec_blocks.append(_rs_remainder(blk, ec_per_block))

    final_cw: list[int] = []
    max_dcw = max(len(b) for b in data_blocks)
    for i in range(max_dcw):
        for blk in data_blocks:
            if i < len(blk):
                final_cw.append(blk[i])
    for i in range(ec_per_block):
        for eblk in ec_blocks:
            final_cw.append(eblk[i])

    stream_bits: list[int] = []
    for cw in final_cw:
        for shift in range(7, -1, -1):
            stream_bits.append((cw >> shift) & 1)

    size = version * 4 + 17
    base = [[0] * size for _ in range(size)]
    func = [[False] * size for _ in range(size)]

    def _set_func(r: int, c: int, val: int) -> None:
        if 0 <= r < size and 0 <= c < size:
            base[r][c] = val
            func[r][c] = True

    def _draw_finder(r0: int, c0: int) -> None:
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                r, c = r0 + dr, c0 + dc
                if 0 <= r < size and 0 <= c < size:
                    in_outer = 0 <= dr <= 6 and 0 <= dc <= 6
                    on_border = dr in (0, 6) or dc in (0, 6)
                    in_core = 2 <= dr <= 4 and 2 <= dc <= 4
                    _set_func(r, c, 1 if (in_outer and (on_border or in_core)) else 0)

    _draw_finder(0, 0)
    _draw_finder(0, size - 7)
    _draw_finder(size - 7, 0)

    # Alignment patterns
    for ar in align_centers:
        for ac in align_centers:
            if (ar == 6 and ac == 6) or (ar == 6 and ac == size - 7) or (ar == size - 7 and ac == 6):
                continue
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    val = 1 if (max(abs(dr), abs(dc)) in (0, 2)) else 0
                    _set_func(ar + dr, ac + dc, val)

    # Timing patterns
    for i in range(8, size - 8):
        val = 1 if (i % 2 == 0) else 0
        if not func[6][i]:
            _set_func(6, i, val)
        if not func[i][6]:
            _set_func(i, 6, val)

    # Reserve format info modules & dark module
    for i in range(9):
        if i != 6:
            _set_func(8, i, 0)
            _set_func(i, 8, 0)
    for i in range(8):
        _set_func(8, size - 1 - i, 0)
        _set_func(size - 1 - i, 8, 0)
    _set_func(size - 8, 8, 1)

    # Zigzag place data bits
    bit_idx = 0
    upward = True
    col = size - 1
    while col > 0:
        if col == 6:
            col -= 1
        rows_iter = range(size - 1, -1, -1) if upward else range(size)
        for r in rows_iter:
            for dc in (0, -1):
                c = col + dc
                if not func[r][c]:
                    b = stream_bits[bit_idx] if bit_idx < len(stream_bits) else 0
                    base[r][c] = b
                    bit_idx += 1
        upward = not upward
        col -= 2

    def _apply_mask(mask_id: int) -> list[list[int]]:
        grid = [row[:] for row in base]
        for r in range(size):
            for c in range(size):
                if func[r][c]:
                    continue
                flip = False
                if mask_id == 0:
                    flip = (r + c) % 2 == 0
                elif mask_id == 1:
                    flip = r % 2 == 0
                elif mask_id == 2:
                    flip = c % 3 == 0
                elif mask_id == 3:
                    flip = (r + c) % 3 == 0
                elif mask_id == 4:
                    flip = ((r // 2) + (c // 3)) % 2 == 0
                elif mask_id == 5:
                    flip = ((r * c) % 2) + ((r * c) % 3) == 0
                elif mask_id == 6:
                    flip = (((r * c) % 2) + ((r * c) % 3)) % 2 == 0
                elif mask_id == 7:
                    flip = (((r + c) % 2) + ((r * c) % 3)) % 2 == 0
                if flip:
                    grid[r][c] ^= 1
        fmt = _qr_format_bits(mask_id)
        for i in range(6):
            grid[8][i] = (fmt >> (14 - i)) & 1
        grid[8][7] = (fmt >> 8) & 1
        grid[8][8] = (fmt >> 7) & 1
        grid[7][8] = (fmt >> 6) & 1
        for i in range(6):
            grid[5 - i][8] = (fmt >> (5 - i)) & 1
        for i in range(7):
            grid[size - 1 - i][8] = (fmt >> (14 - i)) & 1
        for i in range(8):
            grid[8][size - 8 + i] = (fmt >> (7 - i)) & 1
        return grid

    best_grid = None
    best_score = 10**9
    for mid in range(8):
        cand = _apply_mask(mid)
        sc = _qr_penalty(cand)
        if sc < best_score:
            best_score = sc
            best_grid = cand

    assert best_grid is not None
    return {
        'size': size,
        'rows': [''.join('1' if cell else '0' for cell in row) for row in best_grid],
    }


# ============================================================================
# Network Detection & Manifest Filtering
# ============================================================================

def is_private_lan_ip(ip_str: str, *, allow_loopback: bool = False) -> bool:
    try:
        ip = ipaddress.ip_address(str(ip_str or '').strip())
    except ValueError:
        return False
    if ip.is_loopback:
        return allow_loopback
    if ip.is_link_local or ip.is_multicast or ip.is_unspecified:
        return False
    return bool(ip.is_private)


def detect_lan_ipv4() -> str | None:
    """Return the active private RFC1918 LAN IPv4 address, or None if offline."""
    override = os.environ.get('LUMEN_LAN_BIND_HOST', '').strip()
    if override:
        try:
            ip = ipaddress.ip_address(override)
            if ip.version == 4 and (ip.is_private or ip.is_loopback):
                return str(ip)
        except ValueError:
            pass
    for probe in (('192.0.2.1', 80), ('10.255.255.255', 1), ('192.168.255.255', 1), ('172.16.255.255', 1)):
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
                s.settimeout(0.2)
                s.connect(probe)
                cand = s.getsockname()[0]
                if is_private_lan_ip(cand, allow_loopback=False):
                    return cand
        except OSError:
            continue
    # Fallback: inspect hostname addresses
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            cand = str(info[4][0])
            if is_private_lan_ip(cand, allow_loopback=False):
                return cand
    except OSError:
        pass
    return None


def filter_manifest_for_companion(manifest: dict[str, Any]) -> tuple[dict[str, Any], set[str]]:
    """Return a companion-safe manifest copy (with `host_only` nodes stripped) and allowed actions."""
    clean = deepcopy(manifest) if isinstance(manifest, dict) else {}
    allowed_actions: set[str] = set()

    def _filter_node(node: Any) -> dict[str, Any] | None:
        if not isinstance(node, dict):
            return None
        if node.get('host_only') is True:
            return None
        out = deepcopy(node)
        for ak in personal_apps.ACTION_KEYS:
            val = out.get(ak)
            if isinstance(val, str) and val:
                allowed_actions.add(val)
        ntype = str(out.get('type') or '')
        if ntype == 'split':
            sb = _filter_node(out.get('sidebar'))
            dt = _filter_node(out.get('detail'))
            if sb is None and dt is None:
                return None
            if sb is None:
                return dt
            if dt is None:
                return sb
            out['sidebar'] = sb
            out['detail'] = dt
        elif ntype in ('tabs', 'tab_sidebar'):
            pages = []
            for pg in out.get('pages') or []:
                if not isinstance(pg, dict) or pg.get('host_only') is True:
                    continue
                view = _filter_node(pg.get('view'))
                if view is not None:
                    pg_copy = deepcopy(pg)
                    pg_copy['view'] = view
                    pages.append(pg_copy)
            if not pages:
                return None
            out['pages'] = pages
        elif ntype == 'scroll':
            ch = _filter_node(out.get('child'))
            if ch is None:
                return None
            out['child'] = ch
        elif ntype in ('stack', 'group', 'toolbar'):
            kept = []
            for ch in out.get('children') or []:
                f = _filter_node(ch)
                if f is not None:
                    kept.append(f)
            out['children'] = kept
        return out

    root = _filter_node(clean.get('root'))
    clean['root'] = root if root is not None else {'id': 'empty', 'type': 'text', 'text': 'Nothing shared yet.'}
    # Strip top-level desktop menus from mobile payload; mobile uses the view tree directly.
    clean['menus'] = []
    return clean, allowed_actions


def _short_device_label(user_agent: str, fallback_num: int) -> str:
    ua = str(user_agent or '')
    low = ua.lower()
    if 'iphone' in low:
        return f'iPhone #{fallback_num}'
    if 'ipad' in low:
        return f'iPad #{fallback_num}'
    if 'android' in low:
        return f'Android #{fallback_num}'
    if 'macintosh' in low or 'mac os' in low:
        return f'Mac #{fallback_num}'
    if 'windows' in low:
        return f'Windows #{fallback_num}'
    if 'linux' in low:
        return f'Linux #{fallback_num}'
    return f'Device #{fallback_num}'


def _sanitize_name(raw: str, fallback: str) -> str:
    cleaned = ' '.join(''.join(ch for ch in str(raw or '') if ord(ch) >= 0x20).split())[:32].strip()
    return cleaned or fallback


# ============================================================================
# Self-Contained Mobile HTML/CSS/JS Companion Renderer (Zero CDN)
# ============================================================================

def _tokens_css_vars() -> str:
    pal = personal_apps.TOKENS.get('palette', personal_apps.DEFAULT_TOKENS['palette'])
    lt = pal.get('light', personal_apps.DEFAULT_TOKENS['palette']['light'])
    dk = pal.get('dark', personal_apps.DEFAULT_TOKENS['palette']['dark'])
    return f""":root {{
  --bg: {lt.get('window', '#F6F8FC')};
  --surface: {lt.get('raised', '#FFFFFF')};
  --canvas: {lt.get('canvas', '#FFFFFF')};
  --ink: {lt.get('ink', '#202B43')};
  --muted: {lt.get('secondary', '#45526A')};
  --border: rgba(100,115,139,0.28);
  --accent: #2E5BFF;
  --accent-text: {lt.get('accentText', '#2847C7')};
  --on-accent: #FFFFFF;
  --danger: {lt.get('danger', '#AC2039')};
  --success: {lt.get('success', '#126944')};
  --warning: {lt.get('warning', '#854600')};
  --tonal: rgba(46,91,255,0.11);
  --radius: 12px;
}}
@media (prefers-color-scheme: dark) {{
  :root {{
    --bg: {dk.get('window', '#171A21')};
    --surface: {dk.get('raised', '#242935')};
    --canvas: {dk.get('canvas', '#171A21')};
    --ink: {dk.get('ink', '#E8EDF6')};
    --muted: {dk.get('secondary', '#B8C5DB')};
    --border: rgba(148,163,189,0.28);
    --accent: #5A7BFF;
    --accent-text: {dk.get('accentText', '#B5C5FF')};
    --on-accent: #FFFFFF;
    --danger: {dk.get('danger', '#FF9BA9')};
    --success: {dk.get('success', '#73DEAD')};
    --warning: {dk.get('warning', '#FFCB80')};
    --tonal: rgba(181,197,255,0.14);
  }}
}}"""


def render_pin_page(app_name: str) -> str:
    safe_name = html.escape(app_name or 'Personal App')
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>{safe_name} — Join on Wi-Fi</title>
<style>
{_tokens_css_vars()}
* {{ box-sizing: border-box; }}
body {{
  margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  background: var(--bg); color: var(--ink); min-height: 100vh;
  display: flex; align-items: center; justify-content: center; padding: 20px;
}}
.card {{
  width: 100%; max-width: 380px; background: var(--surface);
  border: 1px solid var(--border); border-radius: 16px; padding: 24px;
}}
h1 {{ margin: 0 0 6px; font-size: 22px; }}
p {{ margin: 0 0 18px; color: var(--muted); font-size: 14px; line-height: 1.45; }}
label {{ display: block; font-size: 13px; font-weight: 600; margin: 12px 0 6px; color: var(--muted); }}
input {{
  width: 100%; min-height: 46px; padding: 10px 14px; border-radius: 10px;
  border: 1px solid var(--border); background: var(--canvas); color: var(--ink);
  font-size: 17px; outline: none;
}}
input.pin {{ font-variant-numeric: tabular-nums; letter-spacing: 0.25em; text-align: center; font-size: 24px; font-weight: 600; }}
input:focus {{ border-color: var(--accent); box-shadow: 0 0 0 3px var(--tonal); }}
button {{
  margin-top: 18px; width: 100%; min-height: 48px; border: 0; border-radius: 10px;
  background: var(--accent); color: var(--on-accent); font-size: 16px; font-weight: 600; cursor: pointer;
}}
.err {{ margin-top: 12px; color: var(--danger); font-size: 14px; min-height: 20px; }}
</style>
</head>
<body>
<form class="card" id="f">
  <h1>{safe_name}</h1>
  <p>Enter the 6-digit code shown on the computer hosting this app on Wi-Fi.</p>
  <label for="pin">6-Digit Code</label>
  <input id="pin" class="pin" name="pin" inputmode="numeric" pattern="[0-9]*" maxlength="6" autocomplete="one-time-code" required autofocus>
  <label for="name">Your Name (optional)</label>
  <input id="name" name="name" maxlength="32" placeholder="e.g. Alex">
  <button type="submit">Join App</button>
  <div class="err" id="err" role="alert"></div>
</form>
<script>
const form = document.getElementById('f');
const err = document.getElementById('err');
form.addEventListener('submit', async (ev) => {{
  ev.preventDefault();
  err.textContent = '';
  const pin = document.getElementById('pin').value.replace(/\\D+/g, '');
  const name = document.getElementById('name').value.trim();
  try {{
    const r = await fetch('/api/pin', {{
      method: 'POST',
      headers: {{'Content-Type': 'application/json'}},
      body: JSON.stringify({{pin, name}})
    }});
    const j = await r.json();
    if (!r.ok || !j.ok) {{
      err.textContent = j.error || 'Could not join.';
      return;
    }}
    window.location.replace('/');
  }} catch (e) {{
    err.textContent = 'Could not reach host on Wi-Fi.';
  }}
}});
</script>
</body>
</html>
"""


def render_companion_app_page(app_name: str, csrf_token: str) -> str:
    safe_name = html.escape(app_name or 'Personal App')
    safe_csrf = json.dumps(csrf_token)
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>{safe_name}</title>
<style>
{_tokens_css_vars()}
* {{ box-sizing: border-box; }}
html, body {{ margin: 0; padding: 0; background: var(--bg); color: var(--ink);
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  -webkit-text-size-adjust: 100%; }}
body {{ padding-bottom: calc(28px + env(safe-area-inset-bottom, 0px)); }}
.topbar {{
  position: sticky; top: 0; z-index: 20; display: flex; align-items: center; gap: 10px;
  padding: calc(10px + env(safe-area-inset-top, 0px)) 16px 10px;
  background: var(--surface); border-bottom: 1px solid var(--border);
}}
.dot {{ width: 9px; height: 9px; border-radius: 50%; background: var(--success); flex: 0 0 auto; }}
.dot.warn {{ background: var(--warning); }}
.dot.off {{ background: var(--danger); }}
.app-title {{ font-size: 16px; font-weight: 600; flex: 1; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }}
.chip {{
  font-size: 12px; font-weight: 600; padding: 5px 10px; border-radius: 999px;
  border: 1px solid var(--border); background: var(--bg); color: var(--muted);
  cursor: pointer; white-space: nowrap;
}}
.chip.ro {{ color: var(--accent-text); border-color: var(--accent); background: var(--tonal); cursor: default; }}
main {{ max-width: 920px; margin: 0 auto; padding: 14px; }}
.stack {{ display: flex; gap: 12px; }}
.stack.v {{ flex-direction: column; }}
.stack.h {{ flex-direction: row; flex-wrap: wrap; align-items: stretch; }}
.stack.h > * {{ flex: 1 1 140px; min-width: 0; }}
.stack.h > .btn {{ flex: 0 1 auto; }}
.group {{
  background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius);
  padding: 14px; display: flex; flex-direction: column; gap: 10px;
}}
.group-title {{ font-size: 13px; font-weight: 600; color: var(--muted); margin: 0 0 2px; }}
.tone-danger {{ border-color: var(--danger) !important; background: color-mix(in srgb, var(--danger) 10%, var(--surface)) !important; }}
.tone-warning {{ border-color: var(--warning) !important; background: color-mix(in srgb, var(--warning) 10%, var(--surface)) !important; }}
.tone-success {{ border-color: var(--success) !important; background: color-mix(in srgb, var(--success) 10%, var(--surface)) !important; }}
.tone-accent {{ border-color: var(--accent) !important; background: color-mix(in srgb, var(--accent) 10%, var(--surface)) !important; }}
.txt-display {{ font-size: 32px; font-weight: 700; line-height: 1.15; }}
.txt-title {{ font-size: 24px; font-weight: 600; line-height: 1.25; }}
.txt-heading {{ font-size: 18px; font-weight: 600; line-height: 1.3; }}
.txt-cardTitle {{ font-size: 16px; font-weight: 600; }}
.txt-body {{ font-size: 15px; line-height: 1.45; }}
.txt-label, .txt-medium, .txt-action {{ font-size: 14px; font-weight: 500; }}
.txt-metadata {{ font-size: 13px; color: var(--muted); }}
.txt-caption {{ font-size: 12px; color: var(--muted); }}
.c-secondary {{ color: var(--muted); }}
.c-accent {{ color: var(--accent-text); }}
.c-success {{ color: var(--success); }}
.c-warning {{ color: var(--warning); }}
.c-danger {{ color: var(--danger); }}
.toolbar {{ display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }}
.btn {{
  min-height: 44px; padding: 10px 16px; border-radius: 10px; font-size: 15px; font-weight: 600;
  border: 1px solid transparent; cursor: pointer; display: inline-flex; align-items: center;
  justify-content: center; gap: 6px; transition: opacity 0.12s;
}}
.btn.large {{ min-height: 56px; font-size: 17px; padding: 14px 20px; }}
.btn.primary {{ background: var(--accent); color: var(--on-accent); }}
.btn.tonal {{ background: var(--tonal); color: var(--accent-text); }}
.btn.outlined {{ background: var(--surface); color: var(--ink); border-color: var(--border); }}
.btn.subtle {{ background: transparent; color: var(--accent-text); }}
.btn.destructive {{ background: var(--danger); color: #fff; border-color: var(--danger); }}
.btn.outlined.destructive {{ background: transparent; color: var(--danger); border-color: var(--danger); }}
.btn:disabled {{ opacity: 0.48; cursor: not-allowed; }}
.segs {{ display: flex; gap: 4px; background: var(--surface); border: 1px solid var(--border);
  border-radius: 10px; padding: 4px; overflow-x: auto; max-width: 100%; }}
.seg {{
  flex: 1 0 auto; min-height: 36px; padding: 6px 12px; border: 0; border-radius: 7px;
  background: transparent; color: var(--muted); font-size: 14px; font-weight: 600; cursor: pointer;
  white-space: nowrap;
}}
.seg.active {{ background: var(--accent); color: var(--on-accent); }}
.stat {{
  background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius);
  padding: 12px 14px;
}}
.stat-lbl {{ font-size: 12px; font-weight: 600; color: var(--muted); margin-bottom: 4px; }}
.stat-val {{ font-size: 24px; font-weight: 700; font-variant-numeric: tabular-nums; word-break: break-word; }}
.prog {{ background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius); padding: 12px 14px; }}
.prog-head {{ display: flex; justify-content: space-between; font-size: 13px; font-weight: 600; margin-bottom: 8px; font-variant-numeric: tabular-nums; }}
.prog-track {{ height: 10px; background: var(--bg); border-radius: 999px; overflow: hidden; }}
.prog-fill {{ height: 100%; background: var(--accent); border-radius: 999px; transition: width 0.2s; }}
.field-wrap {{ display: flex; flex-direction: column; gap: 5px; }}
.field-lbl {{ font-size: 13px; font-weight: 600; color: var(--muted); }}
.field-input, select.field-input, textarea.field-input {{
  width: 100%; min-height: 44px; padding: 10px 12px; border-radius: 10px;
  border: 1px solid var(--border); background: var(--canvas); color: var(--ink);
  font-size: 16px; font-family: inherit;
}}
textarea.field-input {{ min-height: 110px; resize: vertical; }}
textarea.mono {{ font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13px; }}
.remedy {{ font-size: 12px; color: var(--danger); }}
.switch-row {{
  display: flex; align-items: center; justify-content: space-between; gap: 12px;
  min-height: 44px; padding: 8px 12px; background: var(--surface);
  border: 1px solid var(--border); border-radius: 10px;
}}
.switch-row input {{ width: 22px; height: 22px; accent-color: var(--accent); }}
.list-wrap {{ display: flex; flex-direction: column; gap: 6px; }}
.list-hdr {{ font-size: 12px; font-weight: 600; color: var(--muted); padding: 0 4px; }}
.list-row {{
  width: 100%; text-align: left; padding: 12px 14px; border-radius: 10px;
  border: 1px solid var(--border); background: var(--surface); color: var(--ink);
  cursor: pointer; display: flex; flex-direction: column; gap: 3px; position: relative;
}}
.list-row.sel {{ border-color: var(--accent); background: var(--tonal); }}
.list-row-title {{ font-size: 15px; font-weight: 600; }}
.list-row-detail {{ font-size: 13px; color: var(--muted); }}
.tbl-wrap {{ overflow-x: auto; background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius); }}
table {{ width: 100%; border-collapse: collapse; font-size: 14px; font-variant-numeric: tabular-nums; }}
th, td {{ text-align: left; padding: 10px 12px; border-bottom: 1px solid var(--border); }}
th {{ font-size: 12px; font-weight: 600; color: var(--muted); background: var(--bg); position: sticky; top: 0; }}
tr.sel td {{ background: var(--tonal); }}
tr {{ cursor: pointer; }}
.chart-card {{ background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius); padding: 12px 14px; }}
.chart-head {{ display: flex; justify-content: space-between; font-size: 13px; font-weight: 600; color: var(--muted); margin-bottom: 8px; }}
.img-card {{ background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius); padding: 10px; text-align: center; }}
.img-card img {{ max-width: 100%; max-height: 300px; border-radius: 8px; object-fit: contain; }}
.md-card {{ background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius); padding: 14px; line-height: 1.5; }}
.html-frame {{ width: 100%; min-height: 320px; border: 1px solid var(--border); border-radius: 10px; background: #fff; }}
.canvas-box {{
  position: relative; width: 100%; aspect-ratio: 4/3; background: var(--surface);
  border: 1px solid var(--border); border-radius: var(--radius); overflow: hidden;
}}
.canvas-item {{
  position: absolute; border-radius: 8px; padding: 6px 8px; font-size: 12px; overflow: hidden;
  border: 1px solid var(--border); background: var(--canvas); color: var(--ink); cursor: pointer;
}}
.canvas-item.sel {{ border: 2px solid var(--accent); }}
.split {{ display: grid; gap: 14px; }}
@media (min-width: 760px) {{
  .split {{ grid-template-columns: minmax(240px, 320px) 1fr; align-items: start; }}
  .split-back {{ display: none !important; }}
}}
@media (max-width: 759px) {{
  .split.show-detail > .split-sb {{ display: none; }}
  .split:not(.show-detail) > .split-dt {{ display: none; }}
}}
.toast {{
  position: fixed; left: 50%; bottom: calc(18px + env(safe-area-inset-bottom, 0px));
  transform: translateX(-50%); background: var(--ink); color: var(--bg);
  padding: 10px 16px; border-radius: 999px; font-size: 14px; font-weight: 500;
  z-index: 40; box-shadow: 0 6px 20px rgba(0,0,0,0.22); max-width: 90vw;
}}
.modal-scrim {{
  position: fixed; inset: 0; background: rgba(15,20,30,0.58); z-index: 50;
  display: flex; align-items: center; justify-content: center; padding: 20px;
}}
.modal-card {{
  width: 100%; max-width: 380px; background: var(--surface); border: 1px solid var(--border);
  border-radius: 16px; padding: 20px; display: flex; flex-direction: column; gap: 12px;
}}
.modal-card h2 {{ margin: 0; font-size: 18px; }}
.modal-card p {{ margin: 0; font-size: 14px; color: var(--muted); line-height: 1.45; }}
.modal-actions {{ display: flex; gap: 10px; justify-content: flex-end; margin-top: 6px; }}
.ended-banner {{
  margin: 40px auto; max-width: 400px; text-align: center; background: var(--surface);
  border: 1px solid var(--border); border-radius: 16px; padding: 28px 20px;
}}
</style>
</head>
<body>
<header class="topbar">
  <span id="dot" class="dot" aria-label="Connected"></span>
  <div id="title" class="app-title">{safe_name}</div>
  <span id="roChip" class="chip ro" style="display:none">View only</span>
  <button id="nameBtn" type="button" class="chip" title="Change your display name">Device</button>
</header>
<main id="app" aria-live="polite"></main>
<div id="toast" class="toast" style="display:none" role="status"></div>
<div id="modal" class="modal-scrim" style="display:none" role="dialog" aria-modal="true"></div>
<script>
const CSRF = {safe_csrf};
let manifest = null;
let state = {{}};
let mode = 'interactive';
let clientInfo = {{id: '', name: 'Device'}};
let remedies = {{}};
let localTabs = {{}};
let localSplitDetail = {{}};
let localSelected = {{}};
let formDrafts = {{}};
let toastTimer = null;
let ended = false;

function el(tag, cls, text) {{
  const n = document.createElement(tag);
  if (cls) n.className = cls;
  if (text !== undefined && text !== null) n.textContent = String(text);
  return n;
}}

function resolveRaw(v) {{
  if (typeof v === 'string' && v.startsWith('$') && v.length > 1) return state[v.slice(1)];
  return v;
}}
function resolveStr(v) {{
  const r = resolveRaw(v);
  if (r === undefined || r === null) return '';
  return String(r);
}}
function resolveBool(v, fallback) {{
  if (v === undefined || v === null) return fallback;
  const r = resolveRaw(v);
  if (r === undefined || r === null) return false;
  return Boolean(r);
}}
function isVisible(node) {{
  if (!node || typeof node !== 'object') return false;
  if (node.visible === undefined) return true;
  return resolveBool(node.visible, true);
}}
function optLabel(o) {{
  if (o && typeof o === 'object') return String(o.label || o.title || o.value || '');
  return String(o ?? '');
}}
function optVal(o) {{
  if (o && typeof o === 'object') return String(o.value || o.key || optLabel(o));
  return String(o ?? '');
}}
function rowKey(entry, idx) {{
  if (entry && typeof entry === 'object') return String(entry.key ?? entry.id ?? idx);
  return String(idx);
}}
function showToast(msg) {{
  if (!msg) return;
  const t = document.getElementById('toast');
  t.textContent = String(msg);
  t.style.display = 'block';
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {{ t.style.display = 'none'; }}, 3200);
}}

async function dispatchAction(action, args, statePatch) {{
  if (ended) return;
  if (mode === 'read_only') {{
    showToast('Sharing is set to View only.');
    return;
  }}
  if (!action) return;
  try {{
    const r = await fetch('/api/action', {{
      method: 'POST',
      headers: {{'Content-Type': 'application/json', 'X-Lumen-CSRF': CSRF}},
      body: JSON.stringify({{action, args: args || {{}}, state_patch: statePatch || {{}}}})
    }});
    const j = await r.json().catch(() => ({{}}));
    if (!r.ok || !j.ok) showToast(j.error || 'Action could not run.');
  }} catch (e) {{
    showToast('Connection lost — retrying…');
  }}
}}

function renderMarkdown(md) {{
  const frag = document.createDocumentFragment();
  const lines = String(md || '').split(/\\r?\\n/);
  let ul = null;
  for (const raw of lines) {{
    const line = raw.trimEnd();
    if (/^[-*]\\s+/.test(line)) {{
      if (!ul) {{ ul = el('ul'); frag.appendChild(ul); }}
      ul.appendChild(el('li', '', line.replace(/^[-*]\\s+/, '')));
      continue;
    }}
    ul = null;
    if (line.startsWith('### ')) frag.appendChild(el('h3', '', line.slice(4)));
    else if (line.startsWith('## ')) frag.appendChild(el('h2', '', line.slice(3)));
    else if (line.startsWith('# ')) frag.appendChild(el('h1', '', line.slice(2)));
    else if (line.trim()) frag.appendChild(el('p', '', line));
  }}
  return frag;
}}

function renderChart(node) {{
  const card = el('div', 'chart-card');
  const vals = Array.isArray(resolveRaw(node.values)) ? resolveRaw(node.values) : [];
  const nums = vals.map(Number).filter(v => Number.isFinite(v));
  const unit = node.unit ? ' ' + node.unit : '';
  const latest = nums.length ? nums[nums.length - 1].toFixed(1) + unit : '—';
  const hd = el('div', 'chart-head');
  hd.append(el('span', '', resolveStr(node.label)), el('span', '', latest));
  card.appendChild(hd);
  if (!nums.length) {{
    card.appendChild(el('div', 'txt-metadata', 'No data yet'));
    return card;
  }}
  const W = 320, H = 120, pad = 8;
  const mx = Math.max(1, ...nums) * 1.12;
  const svgNS = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(svgNS, 'svg');
  svg.setAttribute('viewBox', `0 0 ${{W}} ${{H}}`);
  svg.style.width = '100%';
  svg.style.height = '130px';
  const style = node.style || 'area';
  if (style === 'bars') {{
    const slot = (W - pad * 2) / nums.length;
    const bw = Math.max(6, Math.min(34, slot * 0.62));
    nums.forEach((v, i) => {{
      const bh = Math.max(2, (Math.max(0, v) / mx) * (H - pad * 2));
      const rect = document.createElementNS(svgNS, 'rect');
      rect.setAttribute('x', (pad + i * slot + (slot - bw) / 2).toFixed(1));
      rect.setAttribute('y', (H - pad - bh).toFixed(1));
      rect.setAttribute('width', bw.toFixed(1));
      rect.setAttribute('height', bh.toFixed(1));
      rect.setAttribute('rx', '3');
      rect.setAttribute('fill', 'var(--accent)');
      rect.setAttribute('opacity', i === nums.length - 1 ? '1' : '0.58');
      svg.appendChild(rect);
    }});
  }} else {{
    const step = nums.length > 1 ? (W - pad * 2) / (nums.length - 1) : 0;
    const pts = nums.map((v, i) => [
      pad + i * step,
      H - pad - (Math.max(0, v) / mx) * (H - pad * 2)
    ]);
    if (style !== 'line' && pts.length > 1) {{
      const area = document.createElementNS(svgNS, 'polygon');
      const ap = [...pts.map(p => p.join(',')), `${{pts[pts.length-1][0]}},${{H-pad}}`, `${{pts[0][0]}},${{H-pad}}`].join(' ');
      area.setAttribute('points', ap);
      area.setAttribute('fill', 'var(--accent)');
      area.setAttribute('opacity', '0.16');
      svg.appendChild(area);
    }}
    const pl = document.createElementNS(svgNS, 'polyline');
    pl.setAttribute('points', pts.map(p => p.join(',')).join(' '));
    pl.setAttribute('fill', 'none');
    pl.setAttribute('stroke', 'var(--accent)');
    pl.setAttribute('stroke-width', '2.5');
    svg.appendChild(pl);
  }}
  card.appendChild(svg);
  return card;
}}

function renderNode(node) {{
  if (!isVisible(node)) return null;
  const nid = String(node.id || '');
  const t = String(node.type || '');
  const ro = (mode === 'read_only');

  if (t === 'scroll') {{
    return node.child ? renderNode(node.child) : null;
  }}
  if (t === 'stack') {{
    const box = el('div', 'stack ' + (node.axis === 'horizontal' ? 'h' : 'v'));
    for (const c of (node.children || [])) {{
      const ch = renderNode(c);
      if (ch) box.appendChild(ch);
    }}
    return box;
  }}
  if (t === 'group') {{
    const tone = resolveStr(node.tone);
    const cls = 'group' + (['danger','warning','success','accent'].includes(tone) ? ' tone-' + tone : '');
    const g = el('section', cls);
    if (node.title) g.appendChild(el('div', 'group-title', resolveStr(node.title)));
    for (const c of (node.children || [])) {{
      const ch = renderNode(c);
      if (ch) g.appendChild(ch);
    }}
    return g;
  }}
  if (t === 'toolbar') {{
    const bar = el('div', 'toolbar');
    for (const c of (node.children || [])) {{
      const ch = renderNode(c);
      if (ch) bar.appendChild(ch);
    }}
    return bar;
  }}
  if (t === 'split') {{
    const sp = el('div', 'split' + (localSplitDetail[nid] ? ' show-detail' : ''));
    const sb = el('div', 'split-sb');
    const sbNode = renderNode(node.sidebar);
    if (sbNode) sb.appendChild(sbNode);
    const dt = el('div', 'split-dt stack v');
    const back = el('button', 'btn outlined split-back', '← Back');
    back.type = 'button';
    back.addEventListener('click', () => {{ localSplitDetail[nid] = false; renderApp(); }});
    dt.appendChild(back);
    const dtNode = renderNode(node.detail);
    if (dtNode) dt.appendChild(dtNode);
    sp.append(sb, dt);
    return sp;
  }}
  if (t === 'tabs' || t === 'tab_sidebar') {{
    const pages = Array.isArray(node.pages) ? node.pages : [];
    const wrap = el('div', 'stack v');
    const bindKey = typeof node.selected === 'string' && node.selected.startsWith('$')
      ? node.selected.slice(1)
      : (typeof node.value === 'string' && node.value.startsWith('$') ? node.value.slice(1) : '');
    let activeIdx = localTabs[nid] ?? 0;
    if (bindKey && state[bindKey] !== undefined) {{
      const want = String(state[bindKey]);
      const found = pages.findIndex(p => String(p.id) === want || String(p.title) === want);
      if (found >= 0) activeIdx = found;
    }}
    if (activeIdx < 0 || activeIdx >= pages.length) activeIdx = 0;
    const bar = el('div', 'segs');
    pages.forEach((pg, idx) => {{
      const b = el('button', 'seg' + (idx === activeIdx ? ' active' : ''), pg.title || ('Tab ' + (idx + 1)));
      b.type = 'button';
      b.addEventListener('click', () => {{
        localTabs[nid] = idx;
        if (bindKey && !ro) state[bindKey] = pg.id || pg.title;
        renderApp();
      }});
      bar.appendChild(b);
    }});
    wrap.appendChild(bar);
    if (pages[activeIdx] && pages[activeIdx].view) {{
      const pv = renderNode(pages[activeIdx].view);
      if (pv) wrap.appendChild(pv);
    }}
    return wrap;
  }}
  if (t === 'text') {{
    const role = node.role || 'body';
    const tone = resolveStr(node.tone || 'ink');
    const cls = 'txt-' + role + (tone && tone !== 'ink' ? ' c-' + tone : '');
    return el('div', cls, resolveStr(node.text ?? node.value));
  }}
  if (t === 'stat') {{
    const tone = resolveStr(node.tone);
    const card = el('div', 'stat' + (['danger','warning','success','accent'].includes(tone) ? ' tone-' + tone : ''));
    card.append(el('div', 'stat-lbl', resolveStr(node.label)), el('div', 'stat-val', resolveStr(node.value) || '—'));
    return card;
  }}
  if (t === 'progress') {{
    const rawV = Number(resolveRaw(node.value) ?? 0);
    const rawM = Number(resolveRaw(node.max) ?? 0);
    const frac = Math.max(0, Math.min(1, rawM > 0 ? rawV / rawM : (rawV > 1 ? rawV / 100 : rawV)));
    const box = el('div', 'prog');
    const hd = el('div', 'prog-head');
    hd.append(el('span', '', resolveStr(node.label)), el('span', '', resolveStr(node.detail) || (Math.round(frac * 100) + '%')));
    const tr = el('div', 'prog-track');
    const fl = el('div', 'prog-fill');
    fl.style.width = (frac * 100).toFixed(1) + '%';
    const tone = resolveStr(node.tone);
    if (['danger','warning','success'].includes(tone)) fl.style.background = `var(--${{tone}})`;
    tr.appendChild(fl);
    box.append(hd, tr);
    return box;
  }}
  if (t === 'button') {{
    const role = node.role || 'tonal';
    const cls = 'btn ' + role + (node.size === 'large' ? ' large' : '') + (node.destructive ? ' destructive' : '');
    const b = el('button', cls, resolveStr(node.label));
    b.type = 'button';
    b.disabled = ro || !resolveBool(node.enabled, true);
    b.addEventListener('click', () => dispatchAction(node.action, {{source_id: nid}}));
    return b;
  }}
  if (t === 'segments') {{
    const opts = Array.isArray(resolveRaw(node.options)) ? resolveRaw(node.options) : [];
    const cur = resolveStr(node.value);
    const bar = el('div', 'segs');
    opts.forEach(o => {{
      const val = optVal(o);
      const b = el('button', 'seg' + (val === cur || optLabel(o) === cur ? ' active' : ''), optLabel(o));
      b.type = 'button';
      b.disabled = ro;
      b.addEventListener('click', () => {{
        const patch = {{}};
        if (typeof node.value === 'string' && node.value.startsWith('$')) patch[node.value.slice(1)] = val;
        dispatchAction(node.change_action, {{value: val, source_id: nid}}, patch);
      }});
      bar.appendChild(b);
    }});
    return bar;
  }}
  if (t === 'choice') {{
    const w = el('div', 'field-wrap');
    if (node.label) w.appendChild(el('label', 'field-lbl', resolveStr(node.label)));
    const sel = el('select', 'field-input');
    sel.disabled = ro;
    const opts = Array.isArray(resolveRaw(node.options)) ? resolveRaw(node.options) : [];
    const cur = resolveStr(node.value);
    opts.forEach(o => {{
      const opt = el('option', '', optLabel(o));
      opt.value = optVal(o);
      if (opt.value === cur || optLabel(o) === cur) opt.selected = true;
      sel.appendChild(opt);
    }});
    sel.addEventListener('change', () => {{
      const val = sel.value;
      const patch = {{}};
      if (typeof node.value === 'string' && node.value.startsWith('$')) patch[node.value.slice(1)] = val;
      dispatchAction(node.change_action, {{value: val, source_id: nid}}, patch);
    }});
    w.appendChild(sel);
    return w;
  }}
  if (t === 'switch') {{
    const row = el('label', 'switch-row');
    row.appendChild(el('span', 'txt-label', resolveStr(node.label)));
    const cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.checked = resolveBool(node.checked, false);
    cb.disabled = ro;
    cb.addEventListener('change', () => {{
      const patch = {{}};
      if (typeof node.checked === 'string' && node.checked.startsWith('$')) patch[node.checked.slice(1)] = cb.checked;
      dispatchAction(node.change_action, {{value: cb.checked, source_id: nid}}, patch);
    }});
    row.appendChild(cb);
    return row;
  }}
  if (t === 'search' || t === 'field') {{
    const w = el('div', 'field-wrap');
    if (node.label) w.appendChild(el('label', 'field-lbl', resolveStr(node.label)));
    const inp = el('input', 'field-input');
    inp.dataset.lumenId = nid;
    inp.type = (t === 'field' && node.secret) ? 'password' : (t === 'search' ? 'search' : 'text');
    inp.placeholder = resolveStr(node.placeholder);
    inp.value = formDrafts['node:' + nid] ?? resolveStr(node.value);
    inp.disabled = ro;
    inp.addEventListener('input', () => {{
      formDrafts['node:' + nid] = inp.value;
      const patch = {{}};
      if (typeof node.value === 'string' && node.value.startsWith('$')) patch[node.value.slice(1)] = inp.value;
      if (node.change_action) dispatchAction(node.change_action, {{value: inp.value, source_id: nid}}, patch);
    }});
    inp.addEventListener('blur', () => {{ delete formDrafts['node:' + nid]; }});
    w.appendChild(inp);
    return w;
  }}
  if (t === 'editor') {{
    const w = el('div', 'field-wrap');
    if (node.label) w.appendChild(el('label', 'field-lbl', resolveStr(node.label)));
    const ta = el('textarea', 'field-input' + (node.monospace ? ' mono' : ''));
    ta.dataset.lumenId = nid;
    ta.placeholder = resolveStr(node.placeholder);
    ta.value = formDrafts['node:' + nid] ?? resolveStr(node.value);
    ta.readOnly = ro;
    ta.addEventListener('change', () => {{
      delete formDrafts['node:' + nid];
      const patch = {{}};
      if (typeof node.value === 'string' && node.value.startsWith('$')) patch[node.value.slice(1)] = ta.value;
      if (node.change_action) dispatchAction(node.change_action, {{value: ta.value, source_id: nid}}, patch);
    }});
    ta.addEventListener('input', () => {{ formDrafts['node:' + nid] = ta.value; }});
    w.appendChild(ta);
    return w;
  }}
  if (t === 'form') {{
    const form = el('form', 'group');
    if (node.title) form.appendChild(el('div', 'group-title', resolveStr(node.title)));
    const fields = Array.isArray(node.fields) ? node.fields : [];
    const inputs = {{}};
    for (const f of fields) {{
      const fk = String(f.key || '');
      const fw = el('div', 'field-wrap');
      fw.appendChild(el('label', 'field-lbl', f.label + (f.required ? ' *' : '')));
      const inp = el('input', 'field-input');
      inp.dataset.lumenId = nid + '::' + fk;
      inp.type = f.secret ? 'password' : 'text';
      inp.required = Boolean(f.required);
      inp.value = formDrafts[nid + '::' + fk] ?? (state[fk] ?? '');
      inp.disabled = ro;
      inp.addEventListener('input', () => {{ formDrafts[nid + '::' + fk] = inp.value; }});
      fw.appendChild(inp);
      if (remedies[fk]) fw.appendChild(el('div', 'remedy', remedies[fk]));
      form.appendChild(fw);
      inputs[fk] = inp;
    }}
    const sub = el('button', 'btn primary', node.submit_label || 'Submit');
    sub.type = 'submit';
    sub.disabled = ro;
    form.appendChild(sub);
    form.addEventListener('submit', (ev) => {{
      ev.preventDefault();
      const args = {{source_id: nid}};
      const patch = {{}};
      for (const fk of Object.keys(inputs)) {{
        args[fk] = inputs[fk].value;
        patch[fk] = inputs[fk].value;
        delete formDrafts[nid + '::' + fk];
      }}
      dispatchAction(node.action || node.submit_action, args, patch);
    }});
    return form;
  }}
  if (t === 'list') {{
    const wrap = el('div', 'list-wrap');
    if (node.label) wrap.appendChild(el('div', 'list-hdr', resolveStr(node.label)));
    const items = Array.isArray(resolveRaw(node.items)) ? resolveRaw(node.items) : [];
    const selKey = ro ? (localSelected[nid] ?? resolveStr(node.selected)) : resolveStr(node.selected);
    items.forEach((it, idx) => {{
      const k = rowKey(it, idx);
      const tone = (it && typeof it === 'object' && it.tone) ? String(it.tone) : '';
      const cls = 'list-row' + (k === selKey ? ' sel' : '') + (['danger','warning','success','accent'].includes(tone) ? ' tone-' + tone : '');
      const row = el('button', cls);
      row.type = 'button';
      const title = (it && typeof it === 'object') ? (it.title || it.name || it.label || it.item || k) : String(it);
      const detail = (it && typeof it === 'object') ? (it.detail || it.subtitle || it.summary || '') : '';
      row.appendChild(el('div', 'list-row-title', title));
      if (detail) row.appendChild(el('div', 'list-row-detail', detail));
      row.addEventListener('click', () => {{
        localSelected[nid] = k;
        // Open mobile detail pane if inside a split
        const spEl = row.closest('.split');
        if (spEl) {{
          Object.keys(localSplitDetail).forEach(() => {{}});
        }}
        for (const ksp of findAncestorSplitIds(manifest.root, nid)) localSplitDetail[ksp] = true;
        if (!ro && node.select_action) {{
          const patch = {{}};
          if (typeof node.selected === 'string' && node.selected.startsWith('$')) patch[node.selected.slice(1)] = k;
          dispatchAction(node.select_action, {{key: k, id: k, source_id: nid}}, patch);
        }}
        renderApp();
      }});
      wrap.appendChild(row);
    }});
    if (!items.length) wrap.appendChild(el('div', 'txt-metadata', 'No items yet'));
    return wrap;
  }}
  if (t === 'table') {{
    const wrap = el('div', 'tbl-wrap');
    const cols = Array.isArray(resolveRaw(node.columns)) ? resolveRaw(node.columns) : [];
    const rows = Array.isArray(resolveRaw(node.rows)) ? resolveRaw(node.rows) : [];
    const selKey = resolveStr(node.selected);
    const tbl = document.createElement('table');
    const thead = document.createElement('thead');
    const htr = document.createElement('tr');
    cols.forEach(c => htr.appendChild(el('th', '', c.label || c.key)));
    thead.appendChild(htr);
    tbl.appendChild(thead);
    const tbody = document.createElement('tbody');
    rows.forEach((r, idx) => {{
      const k = rowKey(r, idx);
      const tr = el('tr', k === selKey ? 'sel' : '');
      cols.forEach(c => tr.appendChild(el('td', '', (r && typeof r === 'object') ? (r[c.key] ?? '') : '')));
      tr.addEventListener('click', () => {{
        if (!ro && node.select_action) {{
          const patch = {{}};
          if (typeof node.selected === 'string' && node.selected.startsWith('$')) patch[node.selected.slice(1)] = k;
          dispatchAction(node.select_action, {{key: k, id: k, source_id: nid}}, patch);
        }}
      }});
      tbody.appendChild(tr);
    }});
    tbl.appendChild(tbody);
    wrap.appendChild(tbl);
    return wrap;
  }}
  if (t === 'reader') {{
    const wrap = el('div', 'stack v');
    const arts = Array.isArray(resolveRaw(node.articles)) ? resolveRaw(node.articles) : [];
    const sel = localSelected[nid] || resolveStr(node.selected) || (arts[0] ? rowKey(arts[0], 0) : '');
    const list = el('div', 'list-wrap');
    arts.forEach((a, idx) => {{
      const k = rowKey(a, idx);
      const b = el('button', 'list-row' + (k === sel ? ' sel' : ''));
      b.type = 'button';
      b.appendChild(el('div', 'list-row-title', a.title || k));
      b.addEventListener('click', () => {{
        localSelected[nid] = k;
        if (!ro && node.select_action) dispatchAction(node.select_action, {{key: k, id: k, source_id: nid}});
        renderApp();
      }});
      list.appendChild(b);
    }});
    const cur = arts.find((a, idx) => rowKey(a, idx) === sel) || arts[0];
    wrap.appendChild(list);
    if (cur) {{
      const card = el('div', 'md-card');
      card.append(el('h2', '', cur.title || ''), el('p', '', cur.body || ''));
      wrap.appendChild(card);
    }}
    return wrap;
  }}
  if (t === 'chart') return renderChart(node);
  if (t === 'image') {{
    const card = el('div', 'img-card');
    const src = resolveStr(node.src ?? node.value ?? node.path);
    if (src) {{
      const img = document.createElement('img');
      img.alt = resolveStr(node.label || node.placeholder || 'Image');
      img.src = src.startsWith('data:image/') ? src : ('/media/' + encodeURI(src.replace(/^\\/+/, '')));
      card.appendChild(img);
    }} else {{
      card.appendChild(el('div', 'txt-metadata', resolveStr(node.placeholder) || 'No photo attached'));
    }}
    if (node.label) card.appendChild(el('div', 'txt-caption', resolveStr(node.label)));
    return card;
  }}
  if (t === 'markdown') {{
    const card = el('div', 'md-card');
    card.appendChild(renderMarkdown(resolveStr(node.markdown ?? node.value)));
    return card;
  }}
  if (t === 'html_preview') {{
    const wrap = el('div', 'stack v');
    const rawHtml = resolveStr(node.html);
    const frame = el('iframe', 'html-frame');
    frame.setAttribute('sandbox', '');
    frame.setAttribute('title', resolveStr(node.label) || 'Preview');
    frame.srcdoc = rawHtml || '<p style="font-family:sans-serif;padding:16px;color:#555">No preview yet.</p>';
    wrap.appendChild(frame);
    return wrap;
  }}
  if (t === 'canvas') {{
    const box = el('div', 'canvas-box');
    const cw = Math.max(100, Number(node.width || 560));
    const ch = Math.max(100, Number(node.height || 420));
    const items = Array.isArray(resolveRaw(node.items)) ? resolveRaw(node.items) : [];
    const sel = resolveStr(node.selected);
    items.forEach(it => {{
      const d = el('div', 'canvas-item' + (String(it.id) === sel ? ' sel' : ''));
      d.style.left = ((Number(it.x || 0) / cw) * 100).toFixed(2) + '%';
      d.style.top = ((Number(it.y || 0) / ch) * 100).toFixed(2) + '%';
      d.style.width = ((Number(it.w || 140) / cw) * 100).toFixed(2) + '%';
      d.style.height = ((Number(it.h || 64) / ch) * 100).toFixed(2) + '%';
      d.append(el('strong', '', it.title || ''), el('div', '', it.body || ''));
      d.addEventListener('click', () => {{
        if (!ro && node.select_action) dispatchAction(node.select_action, {{id: String(it.id || ''), source_id: nid}});
      }});
      box.appendChild(d);
    }});
    return box;
  }}
  return null;
}}

function findAncestorSplitIds(node, targetId, acc = []) {{
  if (!node || typeof node !== 'object') return [];
  if (String(node.id || '') === targetId) return acc;
  const t = node.type;
  if (t === 'split') {{
    const r1 = findAncestorSplitIds(node.sidebar, targetId, [...acc, String(node.id)]);
    if (r1.length) return r1;
    const r2 = findAncestorSplitIds(node.detail, targetId, acc);
    if (r2.length) return r2;
  }} else if (t === 'tabs' || t === 'tab_sidebar') {{
    for (const p of (node.pages || [])) {{
      const r = findAncestorSplitIds(p.view, targetId, acc);
      if (r.length) return r;
    }}
  }} else if (t === 'scroll') {{
    return findAncestorSplitIds(node.child, targetId, acc);
  }} else if (Array.isArray(node.children)) {{
    for (const c of node.children) {{
      const r = findAncestorSplitIds(c, targetId, acc);
      if (r.length) return r;
    }}
  }}
  return [];
}}

function renderApp() {{
  const rootEl = document.getElementById('app');
  if (ended) {{
    rootEl.innerHTML = '<div class="ended-banner"><h2>Sharing Ended</h2><p class="txt-metadata">The host computer stopped sharing this app on Wi-Fi.</p></div>';
    document.getElementById('dot').className = 'dot off';
    return;
  }}
  if (!manifest) return;
  document.getElementById('title').textContent = manifest.name || 'Personal App';
  document.getElementById('roChip').style.display = mode === 'read_only' ? 'inline-block' : 'none';
  document.getElementById('nameBtn').textContent = clientInfo.name || 'Device';

  // Preserve active input focus & caret across live SSE updates
  const active = document.activeElement;
  const focusKey = active && active.dataset ? active.dataset.lumenId : null;
  const selStart = active && typeof active.selectionStart === 'number' ? active.selectionStart : null;
  const selEnd = active && typeof active.selectionEnd === 'number' ? active.selectionEnd : null;

  rootEl.innerHTML = '';
  const tree = renderNode(manifest.root);
  if (tree) rootEl.appendChild(tree);

  if (focusKey) {{
    const next = rootEl.querySelector(`[data-lumen-id="${{CSS.escape(focusKey)}}"]`);
    if (next) {{
      next.focus();
      if (selStart !== null && typeof next.setSelectionRange === 'function') {{
        try {{ next.setSelectionRange(selStart, selEnd); }} catch (_) {{}}
      }}
    }}
  }}
}}

function showConfirmModal(cfg) {{
  const m = document.getElementById('modal');
  m.innerHTML = '';
  const card = el('div', 'modal-card');
  card.append(el('h2', '', cfg.title || 'Are you sure?'));
  if (cfg.explanation) card.append(el('p', '', cfg.explanation));
  const row = el('div', 'modal-actions');
  const cancelBtn = el('button', 'btn outlined', 'Cancel');
  const okBtn = el('button', 'btn ' + (cfg.destructive ? 'destructive' : 'primary'), cfg.verb || 'Confirm');
  async function answer(confirmed) {{
    m.style.display = 'none';
    await fetch('/api/confirm_reply', {{
      method: 'POST',
      headers: {{'Content-Type': 'application/json', 'X-Lumen-CSRF': CSRF}},
      body: JSON.stringify({{call_id: cfg.call_id, confirmed}})
    }});
  }}
  cancelBtn.addEventListener('click', () => answer(false));
  okBtn.addEventListener('click', () => answer(true));
  row.append(cancelBtn, okBtn);
  card.appendChild(row);
  m.appendChild(card);
  m.style.display = 'flex';
  cancelBtn.focus();
}}

document.getElementById('nameBtn').addEventListener('click', async () => {{
  const next = window.prompt('Your display name for this session:', clientInfo.name || '');
  if (next === null) return;
  const trimmed = next.trim().slice(0, 32);
  if (!trimmed) return;
  const r = await fetch('/api/client_name', {{
    method: 'POST',
    headers: {{'Content-Type': 'application/json', 'X-Lumen-CSRF': CSRF}},
    body: JSON.stringify({{name: trimmed}})
  }});
  const j = await r.json().catch(() => ({{}}));
  if (j.ok && j.name) {{
    clientInfo.name = j.name;
    renderApp();
  }}
}});

function connectSSE() {{
  const dot = document.getElementById('dot');
  const es = new EventSource('/api/events');
  es.onopen = () => {{ dot.className = 'dot'; }};
  es.onerror = () => {{ if (!ended) dot.className = 'dot warn'; }};
  es.addEventListener('snapshot', (ev) => {{
    const d = JSON.parse(ev.data);
    manifest = d.manifest;
    state = d.state || {{}};
    mode = d.mode || 'interactive';
    clientInfo = d.client || clientInfo;
    remedies = d.remedies || {{}};
    renderApp();
  }});
  es.addEventListener('state', (ev) => {{
    const d = JSON.parse(ev.data);
    if (d.state) state = d.state;
    remedies = d.remedies || {{}};
    if (d.toast) showToast(d.toast);
    renderApp();
  }});
  es.addEventListener('manifest', (ev) => {{
    const d = JSON.parse(ev.data);
    manifest = d.manifest;
    if (d.state) state = d.state;
    remedies = {{}};
    showToast('Updated live');
    renderApp();
  }});
  es.addEventListener('mode', (ev) => {{
    const d = JSON.parse(ev.data);
    mode = d.mode || mode;
    showToast(mode === 'read_only' ? 'Switched to View only' : 'Interactive mode enabled');
    renderApp();
  }});
  es.addEventListener('confirm', (ev) => {{
    const d = JSON.parse(ev.data);
    showConfirmModal(d);
  }});
  es.addEventListener('toast', (ev) => {{
    const d = JSON.parse(ev.data);
    if (d.message) showToast(d.message);
  }});
  es.addEventListener('ended', () => {{
    ended = true;
    es.close();
    renderApp();
  }});
}}

connectSSE();
</script>
</body>
</html>
"""


# ============================================================================
# Companion LAN Server Core
# ============================================================================

class LanCompanionServer:
    """Host-side HTTP + SSE bridge for one running Personal App session."""

    def __init__(
        self,
        *,
        app_dir: Path,
        manifest: dict[str, Any],
        state: dict[str, Any],
        mode: str = 'interactive',
        bind_host: str | None = None,
        on_host_message: Any = None,
    ) -> None:
        self.app_dir = Path(app_dir).resolve()
        self.origin = personal_apps.get_app_grants(self.app_dir).get('origin', 'imported')
        self.bind_host = bind_host or detect_lan_ipv4()
        if not self.bind_host:
            raise RuntimeError('Connect to Wi-Fi to share this app with nearby devices.')
        self.allow_loopback = ipaddress.ip_address(self.bind_host).is_loopback
        self._lock = threading.RLock()
        self._on_host_message = on_host_message

        self.raw_manifest = deepcopy(manifest)
        self.manifest, self.allowed_actions = filter_manifest_for_companion(manifest)
        self.state = deepcopy(state) if isinstance(state, dict) else {}
        self.rev = 1
        # Imported .lumenapp bundles always start in View only until the host explicitly approves Interactive.
        if self.origin != 'local':
            self.mode = 'read_only'
        else:
            self.mode = 'read_only' if mode == 'read_only' else 'interactive'

        self.join_token = secrets.token_urlsafe(16)
        self.pin = f'{secrets.randbelow(1_000_000):06d}'
        self.sessions: dict[str, dict[str, Any]] = {}
        self._sse_queues: dict[str, list[queue.Queue[tuple[str, dict[str, Any]] | None]]] = {}
        self._pin_failures_by_ip: dict[str, list[float]] = {}
        self._pin_global_failures = 0
        self._action_timestamps: dict[str, list[float]] = {}
        self._next_device_num = 1
        self._stopped = False

        self._httpd: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None
        self.port = 0

    @property
    def base_url(self) -> str:
        return f'http://{self.bind_host}:{self.port}'

    @property
    def join_url(self) -> str:
        return f'{self.base_url}/join?t={self.join_token}'

    def _emit_host(self, msg: dict[str, Any]) -> None:
        if self._on_host_message is not None:
            self._on_host_message(msg)

    def info_payload(self) -> dict[str, Any]:
        with self._lock:
            devices = self._devices_summary_locked()
            return {
                'op': 'lan_ready',
                'url': self.base_url,
                'join_url': self.join_url,
                'pin': self.pin,
                'mode': self.mode,
                'origin': self.origin,
                'bind_host': self.bind_host,
                'port': self.port,
                'qr': encode_qr_matrix(self.join_url),
                'devices': devices,
                'device_count': len(devices),
            }

    def _devices_summary_locked(self) -> list[dict[str, Any]]:
        out = []
        for sess in self.sessions.values():
            cid = sess['client_id']
            active_streams = len(self._sse_queues.get(cid, []))
            if active_streams > 0 or (time.monotonic() - sess['last_seen']) < 30.0:
                out.append({
                    'id': cid,
                    'name': sess['name'],
                    'ip': sess['ip'],
                    'connected': active_streams > 0,
                })
        return out

    def _notify_devices_changed_locked(self) -> None:
        devs = self._devices_summary_locked()
        self._emit_host({'op': 'lan_clients', 'devices': devs, 'device_count': len(devs)})

    def _broadcast_locked(self, event: str, payload: dict[str, Any], *, target_client: str | None = None) -> None:
        targets = [target_client] if target_client else list(self._sse_queues.keys())
        for cid in targets:
            for q in list(self._sse_queues.get(cid, [])):
                try:
                    q.put_nowait((event, payload))
                except queue.Full:
                    pass

    def start(self) -> dict[str, Any]:
        parent = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = 'HTTP/1.1'

            def log_message(self, _fmt: str, *_args: Any) -> None:
                return

            def _peer_ip(self) -> str:
                return str(self.client_address[0] if self.client_address else '')

            def _reject_if_untrusted_peer(self) -> bool:
                if not is_private_lan_ip(self._peer_ip(), allow_loopback=parent.allow_loopback):
                    self._send_json(403, {'ok': False, 'error': 'Local Wi-Fi devices only.'})
                    return True
                return False

            def _expected_host(self) -> str:
                return f'{parent.bind_host}:{parent.port}'

            def _check_host_and_origin(self, *, require_origin: bool = True) -> bool:
                host_hdr = str(self.headers.get('Host') or '').strip().lower()
                expected = self._expected_host().lower()
                if host_hdr != expected:
                    return False
                origin = str(self.headers.get('Origin') or '').strip().lower()
                if origin:
                    if origin != f'http://{expected}':
                        return False
                elif require_origin:
                    # Allow same-origin requests without Origin only if X-Lumen-CSRF is also verified separately.
                    return True
                return True

            def _get_session(self) -> dict[str, Any] | None:
                raw_cookie = self.headers.get('Cookie') or ''
                if not raw_cookie:
                    return None
                jar = cookies.SimpleCookie()
                try:
                    jar.load(raw_cookie)
                except cookies.CookieError:
                    return None
                morsel = jar.get('lumen_lan')
                if morsel is None:
                    return None
                sid, sep, sec = morsel.value.partition('.')
                if not sep:
                    return None
                with parent._lock:
                    sess = parent.sessions.get(sid)
                    if sess and hmac.compare_digest(sess['cookie_secret'], sec):
                        sess['last_seen'] = time.monotonic()
                        return sess
                return None

            def _create_session(self, preferred_name: str = '') -> tuple[dict[str, Any], str]:
                with parent._lock:
                    if len(parent.sessions) >= _MAX_DEVICES:
                        oldest = min(parent.sessions, key=lambda k: parent.sessions[k]['last_seen'])
                        parent.sessions.pop(oldest, None)
                    num = parent._next_device_num
                    parent._next_device_num += 1
                    sid = secrets.token_urlsafe(12)
                    csec = secrets.token_urlsafe(24)
                    csrf = secrets.token_urlsafe(18)
                    cid = f'phone-{secrets.token_hex(4)}'
                    default_name = _short_device_label(self.headers.get('User-Agent') or '', num)
                    sess = {
                        'session_id': sid,
                        'cookie_secret': csec,
                        'csrf': csrf,
                        'client_id': cid,
                        'name': _sanitize_name(preferred_name, default_name),
                        'ip': self._peer_ip(),
                        'connected_at': time.monotonic(),
                        'last_seen': time.monotonic(),
                    }
                    parent.sessions[sid] = sess
                    parent._notify_devices_changed_locked()
                    return sess, f'lumen_lan={sid}.{csec}; HttpOnly; SameSite=Strict; Path=/'

            def _send_bytes(
                self,
                status: int,
                body: bytes,
                content_type: str,
                *,
                extra_headers: dict[str, str] | None = None,
                media: bool = False,
            ) -> None:
                self.send_response(status)
                self.send_header('Content-Type', content_type)
                self.send_header('Content-Length', str(len(body)))
                self.send_header('Cache-Control', 'no-store')
                self.send_header('X-Content-Type-Options', 'nosniff')
                self.send_header('X-Frame-Options', 'DENY')
                self.send_header(
                    'Content-Security-Policy',
                    "sandbox; default-src 'none'; style-src 'unsafe-inline'" if media else
                    "default-src 'self'; img-src 'self' data:; style-src 'unsafe-inline'; "
                    "script-src 'unsafe-inline'; frame-src 'self' data: blob:;",
                )
                for k, v in (extra_headers or {}).items():
                    self.send_header(k, v)
                self.end_headers()
                if body:
                    self.wfile.write(body)

            def _send_json(self, status: int, obj: dict[str, Any], *, extra_headers: dict[str, str] | None = None) -> None:
                raw = json.dumps(obj, ensure_ascii=False).encode('utf-8')
                self._send_bytes(status, raw, 'application/json; charset=utf-8', extra_headers=extra_headers)

            def _read_json_body(self) -> dict[str, Any] | None:
                try:
                    length = int(self.headers.get('Content-Length') or '0')
                except ValueError:
                    return None
                if length < 0 or length > _MAX_BODY_BYTES:
                    return None
                raw = self.rfile.read(length) if length > 0 else b'{}'
                try:
                    parsed = json.loads(raw.decode('utf-8'))
                except ValueError:
                    return None
                return parsed if isinstance(parsed, dict) else None

            def do_GET(self) -> None:
                if self._reject_if_untrusted_peer():
                    return
                parsed = urlparse(self.path)
                path = parsed.path

                if path == '/join':
                    qs = parse_qs(parsed.query)
                    tok = str((qs.get('t') or [''])[0])
                    with parent._lock:
                        ok = bool(tok) and hmac.compare_digest(tok, parent.join_token)
                    if not ok:
                        self._send_bytes(403, b'Invalid or expired link. Scan the QR code again.', 'text/plain; charset=utf-8')
                        return
                    _sess, cookie_hdr = self._create_session()
                    self.send_response(302)
                    self.send_header('Location', '/')
                    self.send_header('Set-Cookie', cookie_hdr)
                    self.send_header('Cache-Control', 'no-store')
                    self.send_header('Content-Length', '0')
                    self.end_headers()
                    return

                if path == '/':
                    sess = self._get_session()
                    with parent._lock:
                        app_name = str(parent.manifest.get('name') or 'Personal App')
                    if sess is None:
                        page = render_pin_page(app_name).encode('utf-8')
                        self._send_bytes(200, page, 'text/html; charset=utf-8')
                        return
                    page = render_companion_app_page(app_name, sess['csrf']).encode('utf-8')
                    self._send_bytes(200, page, 'text/html; charset=utf-8')
                    return

                if path == '/api/state':
                    sess = self._get_session()
                    if sess is None:
                        self._send_json(401, {'ok': False, 'error': 'Authentication required.'})
                        return
                    with parent._lock:
                        self._send_json(200, {
                            'ok': True,
                            'manifest': parent.manifest,
                            'state': parent.state,
                            'mode': parent.mode,
                            'rev': parent.rev,
                            'client': {'id': sess['client_id'], 'name': sess['name']},
                        })
                    return

                if path == '/api/events':
                    sess = self._get_session()
                    if sess is None:
                        self._send_json(401, {'ok': False, 'error': 'Authentication required.'})
                        return
                    cid = sess['client_id']
                    q: queue.Queue[tuple[str, dict[str, Any]] | None] = queue.Queue(maxsize=64)
                    with parent._lock:
                        parent._sse_queues.setdefault(cid, []).append(q)
                        snap = {
                            'manifest': parent.manifest,
                            'state': parent.state,
                            'mode': parent.mode,
                            'rev': parent.rev,
                            'client': {'id': cid, 'name': sess['name']},
                        }
                        parent._notify_devices_changed_locked()

                    self.send_response(200)
                    self.send_header('Content-Type', 'text/event-stream; charset=utf-8')
                    self.send_header('Cache-Control', 'no-store')
                    self.send_header('Connection', 'keep-alive')
                    self.send_header('X-Accel-Buffering', 'no')
                    self.end_headers()
                    try:
                        frame = f'event: snapshot\ndata: {json.dumps(snap, ensure_ascii=False)}\n\n'.encode('utf-8')
                        self.wfile.write(frame)
                        self.wfile.flush()
                        while not parent._stopped:
                            try:
                                item = q.get(timeout=15.0)
                            except queue.Empty:
                                self.wfile.write(b': ping\n\n')
                                self.wfile.flush()
                                continue
                            if item is None:
                                break
                            ev_name, ev_data = item
                            chunk = f'event: {ev_name}\ndata: {json.dumps(ev_data, ensure_ascii=False)}\n\n'.encode('utf-8')
                            self.wfile.write(chunk)
                            self.wfile.flush()
                            if ev_name == 'ended':
                                break
                    except (OSError, BrokenPipeError, ConnectionResetError):
                        pass
                    finally:
                        with parent._lock:
                            lst = parent._sse_queues.get(cid, [])
                            if q in lst:
                                lst.remove(q)
                            if not lst:
                                parent._sse_queues.pop(cid, None)
                            parent._notify_devices_changed_locked()
                    return

                if path.startswith('/media/'):
                    sess = self._get_session()
                    if sess is None:
                        self._send_json(401, {'ok': False, 'error': 'Authentication required.'})
                        return
                    rel = unquote(path[len('/media/'):]).lstrip('/')
                    image = parent._read_media(rel)
                    if image is None:
                        self._send_json(404, {'ok': False, 'error': 'Image not found.'})
                        return
                    blob, ctype = image
                    self._send_bytes(200, blob, ctype, media=True)
                    return

                self._send_json(404, {'ok': False, 'error': 'Not found.'})

            def do_POST(self) -> None:
                if self._reject_if_untrusted_peer():
                    return
                if not self._check_host_and_origin():
                    self._send_json(403, {'ok': False, 'error': 'Blocked cross-origin request.'})
                    return
                parsed = urlparse(self.path)
                path = parsed.path

                if path == '/api/pin':
                    body = self._read_json_body()
                    if body is None:
                        self._send_json(400, {'ok': False, 'error': 'Invalid request.'})
                        return
                    peer = self._peer_ip()
                    now = time.monotonic()
                    with parent._lock:
                        recent = [t for t in parent._pin_failures_by_ip.get(peer, []) if now - t < _PIN_IP_LOCKOUT_SECS]
                        parent._pin_failures_by_ip[peer] = recent
                        if len(recent) >= _PIN_IP_LIMIT:
                            self._send_json(429, {'ok': False, 'error': 'Too many attempts. Wait 60 seconds and try again.'})
                            return
                        cand = ''.join(ch for ch in str(body.get('pin') or '') if ch.isdigit())
                        ok = bool(cand) and hmac.compare_digest(cand, parent.pin)
                        if not ok:
                            recent.append(now)
                            parent._pin_failures_by_ip[peer] = recent
                            parent._pin_global_failures += 1
                            if parent._pin_global_failures >= _PIN_GLOBAL_ROTATE_LIMIT:
                                parent._pin_global_failures = 0
                                parent.pin = f'{secrets.randbelow(1_000_000):06d}'
                                parent._emit_host(parent.info_payload())
                            self._send_json(403, {'ok': False, 'error': 'Wrong 6-digit code.'})
                            return
                    _sess, cookie_hdr = self._create_session(str(body.get('name') or ''))
                    self._send_json(200, {'ok': True}, extra_headers={'Set-Cookie': cookie_hdr})
                    return

                sess = self._get_session()
                if sess is None:
                    self._send_json(401, {'ok': False, 'error': 'Authentication required.'})
                    return
                csrf_hdr = str(self.headers.get('X-Lumen-CSRF') or '')
                if not hmac.compare_digest(csrf_hdr, sess['csrf']):
                    self._send_json(403, {'ok': False, 'error': 'Invalid session token.'})
                    return

                body = self._read_json_body()
                if body is None:
                    self._send_json(400, {'ok': False, 'error': 'Invalid JSON payload.'})
                    return

                if path == '/api/client_name':
                    with parent._lock:
                        sess['name'] = _sanitize_name(str(body.get('name') or ''), sess['name'])
                        parent._notify_devices_changed_locked()
                        new_name = sess['name']
                    self._send_json(200, {'ok': True, 'name': new_name})
                    return

                if path == '/api/confirm_reply':
                    call_id = str(body.get('call_id') or '').strip()
                    confirmed = bool(body.get('confirmed'))
                    if not call_id:
                        self._send_json(400, {'ok': False, 'error': 'Missing call_id.'})
                        return
                    parent._emit_host({
                        'op': 'lan_confirm_reply',
                        'call_id': call_id,
                        'confirmed': confirmed,
                        'client_id': sess['client_id'],
                    })
                    self._send_json(200, {'ok': True})
                    return

                if path == '/api/action':
                    with parent._lock:
                        if parent.mode == 'read_only':
                            self._send_json(403, {'ok': False, 'error': 'Sharing is set to View only.'})
                            return
                        action = str(body.get('action') or '').strip()
                        if not action or action not in parent.allowed_actions:
                            self._send_json(403, {'ok': False, 'error': 'Action is not available from companion devices.'})
                            return
                        cid = sess['client_id']
                        now = time.monotonic()
                        stamps = [t for t in parent._action_timestamps.get(cid, []) if now - t < _ACTION_RATE_WINDOW]
                        if len(stamps) >= _ACTION_RATE_LIMIT:
                            self._send_json(429, {'ok': False, 'error': 'Slow down a moment and try again.'})
                            return
                        stamps.append(now)
                        parent._action_timestamps[cid] = stamps
                        client_meta = {'id': cid, 'name': sess['name'], 'via': 'lan'}
                    args = dict(body.get('args') or {}) if isinstance(body.get('args'), dict) else {}
                    args['_client'] = client_meta
                    patch = dict(body.get('state_patch') or {}) if isinstance(body.get('state_patch'), dict) else {}
                    parent._emit_host({
                        'op': 'lan_event',
                        'action': action,
                        'args': args,
                        'state_patch': patch,
                        'client': client_meta,
                    })
                    self._send_json(200, {'ok': True})
                    return

                self._send_json(404, {'ok': False, 'error': 'Not found.'})

        self._httpd = ThreadingHTTPServer((self.bind_host, 0), Handler)
        self._httpd.daemon_threads = True
        self.port = int(self._httpd.server_address[1])
        self._thread = threading.Thread(target=self._httpd.serve_forever, kwargs={'poll_interval': 0.2}, daemon=True)
        self._thread.start()
        return self.info_payload()

    def _read_media(self, rel_path: str) -> tuple[bytes, str] | None:
        raw = rel_path.strip()
        rel = Path(raw)
        if not raw or len(raw) > 4096 or '\0' in raw or rel.is_absolute() or '..' in rel.parts:
            return None
        content_type = _MEDIA_TYPES.get(rel.suffix.lower())
        if not content_type:
            return None
        directory_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
        for folder in ('data', 'assets'):
            try:
                app = os.open(self.app_dir, directory_flags)
                try:
                    directory = os.open(folder, directory_flags, dir_fd=app)
                finally:
                    os.close(app)
            except OSError:
                continue
            try:
                for part in rel.parts[:-1]:
                    child = os.open(part, directory_flags, dir_fd=directory)
                    os.close(directory)
                    directory = child
                fd = os.open(rel.name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=directory)
                with os.fdopen(fd, 'rb') as image:
                    info = os.fstat(image.fileno())
                    if not stat.S_ISREG(info.st_mode) or info.st_size > _MAX_MEDIA_BYTES:
                        continue
                    data = image.read(_MAX_MEDIA_BYTES + 1)
                    if len(data) <= _MAX_MEDIA_BYTES:
                        return data, content_type
            except OSError:
                continue
            finally:
                os.close(directory)
        return None

    def push_state(
        self,
        state: dict[str, Any],
        *,
        rev: int | None = None,
        toast: str = '',
        remedies: dict[str, str] | None = None,
    ) -> None:
        with self._lock:
            self.state = deepcopy(state) if isinstance(state, dict) else {}
            if rev is not None:
                self.rev = int(rev)
            payload: dict[str, Any] = {'state': self.state, 'rev': self.rev}
            if toast:
                payload['toast'] = str(toast)
            if remedies:
                payload['remedies'] = dict(remedies)
            self._broadcast_locked('state', payload)

    def push_manifest(self, manifest: dict[str, Any], state: dict[str, Any], *, rev: int | None = None) -> None:
        with self._lock:
            self.raw_manifest = deepcopy(manifest)
            self.manifest, self.allowed_actions = filter_manifest_for_companion(manifest)
            self.state = deepcopy(state) if isinstance(state, dict) else self.state
            if rev is not None:
                self.rev = int(rev)
            self._broadcast_locked('manifest', {'manifest': self.manifest, 'state': self.state, 'rev': self.rev})

    def set_mode(self, mode: str, *, approved_imported: bool = False) -> dict[str, Any]:
        with self._lock:
            want = 'read_only' if mode == 'read_only' else 'interactive'
            if want == 'interactive' and self.origin != 'local' and not approved_imported:
                want = 'read_only'
            self.mode = want
            self._broadcast_locked('mode', {'mode': self.mode})
            return self.info_payload()

    def push_confirm(self, client_id: str, call_id: str, title: str, explanation: str, verb: str, destructive: bool) -> bool:
        with self._lock:
            if not self._sse_queues.get(client_id):
                return False
            self._broadcast_locked('confirm', {
                'call_id': call_id,
                'title': title,
                'explanation': explanation,
                'verb': verb,
                'destructive': bool(destructive),
            }, target_client=client_id)
            return True

    def push_client_toast(self, client_id: str, message: str) -> None:
        with self._lock:
            self._broadcast_locked('toast', {'message': str(message)}, target_client=client_id)

    def reset_code(self) -> dict[str, Any]:
        with self._lock:
            self._broadcast_locked('ended', {'reason': 'reset'})
            for qs in self._sse_queues.values():
                for q in qs:
                    try:
                        q.put_nowait(None)
                    except queue.Full:
                        pass
            self._sse_queues.clear()
            self.sessions.clear()
            self._pin_failures_by_ip.clear()
            self._pin_global_failures = 0
            self.join_token = secrets.token_urlsafe(16)
            self.pin = f'{secrets.randbelow(1_000_000):06d}'
            return self.info_payload()

    def stop(self) -> None:
        has_clients = False
        with self._lock:
            if self._stopped:
                return
            self._stopped = True
            has_clients = bool(self._sse_queues)
            self._broadcast_locked('ended', {'reason': 'stopped'})
            for qs in self._sse_queues.values():
                for q in qs:
                    try:
                        q.put_nowait(None)
                    except queue.Full:
                        pass
            self._sse_queues.clear()
            self.sessions.clear()
            srv = self._httpd
            self._httpd = None
        if has_clients:
            time.sleep(0.05)
        if srv is not None:
            try:
                srv.shutdown()
            except OSError:
                pass
            try:
                srv.server_close()
            except OSError:
                pass


# ============================================================================
# Socketpair CLI Entrypoint (spawned by LumenAppHost)
# ============================================================================

def _run_socketpair_daemon(app_dir: Path, fd: int) -> int:
    sock = socket.socket(fileno=fd)
    sock.setblocking(True)
    send_lock = threading.Lock()

    def _send(obj: dict[str, Any]) -> None:
        raw = (json.dumps(obj, ensure_ascii=False) + '\n').encode('utf-8')
        with send_lock:
            try:
                sock.sendall(raw)
            except OSError:
                pass

    server: LanCompanionServer | None = None
    buf = bytearray()
    try:
        while True:
            rlist, _, _ = select.select([sock], [], [], 0.5)
            if not rlist:
                continue
            chunk = sock.recv(65536)
            if not chunk:
                break
            buf.extend(chunk)
            while True:
                nl = buf.find(b'\n')
                if nl < 0:
                    break
                line = bytes(buf[:nl])
                del buf[:nl + 1]
                if not line.strip():
                    continue
                try:
                    msg = json.loads(line.decode('utf-8'))
                except ValueError:
                    continue
                if not isinstance(msg, dict):
                    continue
                op = str(msg.get('op') or '')
                if op == 'start':
                    if server is not None:
                        server.stop()
                    try:
                        server = LanCompanionServer(
                            app_dir=app_dir,
                            manifest=msg.get('manifest') if isinstance(msg.get('manifest'), dict) else {},
                            state=msg.get('state') if isinstance(msg.get('state'), dict) else {},
                            mode=str(msg.get('mode') or 'interactive'),
                            on_host_message=_send,
                        )
                        _send(server.start())
                    except Exception as exc:
                        server = None
                        _send({'op': 'lan_error', 'error': str(exc)})
                elif op == 'state' and server is not None:
                    server.push_state(
                        msg.get('state') if isinstance(msg.get('state'), dict) else {},
                        rev=msg.get('rev'),
                        toast=str(msg.get('toast') or ''),
                        remedies=msg.get('remedies') if isinstance(msg.get('remedies'), dict) else None,
                    )
                elif op == 'manifest' and server is not None:
                    server.push_manifest(
                        msg.get('manifest') if isinstance(msg.get('manifest'), dict) else {},
                        msg.get('state') if isinstance(msg.get('state'), dict) else {},
                        rev=msg.get('rev'),
                    )
                elif op == 'set_mode' and server is not None:
                    _send(server.set_mode(
                        str(msg.get('mode') or 'interactive'),
                        approved_imported=bool(msg.get('approved_imported')),
                    ))
                elif op == 'reset_code' and server is not None:
                    _send(server.reset_code())
                elif op == 'confirm' and server is not None:
                    delivered = server.push_confirm(
                        str(msg.get('client_id') or ''),
                        str(msg.get('call_id') or ''),
                        str(msg.get('title') or 'Are you sure?'),
                        str(msg.get('explanation') or ''),
                        str(msg.get('verb') or 'Confirm'),
                        bool(msg.get('destructive', True)),
                    )
                    if not delivered:
                        _send({
                            'op': 'lan_confirm_reply',
                            'call_id': str(msg.get('call_id') or ''),
                            'confirmed': False,
                            'client_id': str(msg.get('client_id') or ''),
                        })
                elif op == 'client_toast' and server is not None:
                    server.push_client_toast(str(msg.get('client_id') or ''), str(msg.get('message') or ''))
                elif op == 'stop':
                    if server is not None:
                        server.stop()
                        server = None
                    return 0
    finally:
        if server is not None:
            server.stop()
        try:
            sock.close()
        except OSError:
            pass
    return 0


def main() -> int:
    if len(sys.argv) == 4 and sys.argv[1] == '--serve-fd':
        return _run_socketpair_daemon(Path(sys.argv[2]), int(sys.argv[3]))
    if len(sys.argv) == 3 and sys.argv[1] == '--qr':
        print(json.dumps(encode_qr_matrix(sys.argv[2])))
        return 0
    sys.stderr.write('Usage: lumen_app_lan.py --serve-fd <app_dir> <fd>\n')
    return 2


if __name__ == '__main__':
    raise SystemExit(main())
