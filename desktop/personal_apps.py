# SPDX-License-Identifier: GPL-2.0-or-later
"""LumenStep Personal Apps core engine, validator, starters & .lumenapp bundles.

Every personal app lives as a plain folder inside `~/Apps/<Name>/`:
  - `app.json`  Declarative native LumenKit UI tree, menus, initial state & grants
  - `app.py`    Event handlers & logic using Python 3 stdlib + built-in `lumen` SDK
  - `assets/`   Optional static assets shared when exporting `.lumenapp`
  - `data/`     Runtime state & SQLite (`app.sqlite3`), strictly stripped on export

Apps created locally on this device are recorded in a private per-account trust
registry (`0600`) salted with a random secret so external `.lumenapp` bundles can
never self-assert local trust.
"""
from __future__ import annotations

import ast
import base64
from copy import deepcopy
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import stat
import tempfile
import time
from typing import Any

FORMAT_TAG = 'lumenapp/1'
MAX_APP_NAME_LEN = 32
MAX_SOURCE_BYTES = 512 * 1024
MAX_MANIFEST_BYTES = 256 * 1024
MAX_ASSET_BYTES = 2 * 1024 * 1024
MAX_ASSETS_TOTAL_BYTES = 16 * 1024 * 1024
MAX_BUNDLE_BYTES = 24 * 1024 * 1024
MAX_NODES = 160
MAX_DEPTH = 12

TRUST_REL_PATH = 'lumenstep/personal-apps-trust.json'
EXCLUDED_EXPORT_NAMES = frozenset({
    'data', '.revisions', '__pycache__', '.git', '.venv', 'venv', 'node_modules',
})
EXCLUDED_EXPORT_SUFFIXES = ('.sqlite', '.sqlite3', '.sqlite-wal', '.sqlite-shm', '.db', '.db-wal', '.db-shm', '.pyc', '.env')

SAFE_FOLDER_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9 _.-]{0,31}$')
SLUG_RE = re.compile(r'[^a-z0-9]+')
ID_RE = re.compile(r'^[A-Za-z][A-Za-z0-9_-]{0,47}$')
ACTION_RE = re.compile(r'^[A-Za-z][A-Za-z0-9_]{0,47}$')
HOST_RE = re.compile(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$')

# Icon name -> (gradient_start, gradient_end, 32x32 stroke SVG path).
ALLOWED_ICONS: dict[str, tuple[str, str, str]] = {
    'gauge': ('5a8bff', '2b4acb', 'M7 21a10 10 0 1 1 18 0 M16 18l5-6 M16 21h.01'),
    'table': ('44c69f', '12656d', 'M6 8h20v16H6z M6 14h20 M6 19h20 M13 14v10 M20 14v10'),
    'notes': ('ffbe5c', 'ee6a3c', 'M23 11V8H7v17h16v-3 M11 6v4 M18 6v4 M7 13h11 M15 22l1-4 8-8 3 3-8 8z'),
    'folder': ('54caff', '006bd9', 'M6 23V9h8l2 3h10v11z M6 15h20'),
    'camera': ('8598b3', '283044', 'M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0'),
    'mic': ('ff6b6b', 'c92a2a', 'M13 10a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0z M10 15a6 6 0 0 0 12 0 M16 21v4 M12.5 25h7'),
    'share': ('52c7ff', '1254db', 'M16 19V7 M11 12l5-5 5 5 M7 17v8h18v-8'),
    'chart': ('679aff', '4542bc', 'M6 24h20 M9 24v-6 M15 24V11 M21 24v-10 M8 14l6-6 5 4 5-6'),
    'contacts': ('ffb85e', 'db542a', 'M19 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M8 24q0-7 7-7t7 7 M25 10h2m-2 5h2'),
    'calendar': ('ff8072', 'c62e50', 'M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1'),
    'globe': ('48cfcd', '2261bb', 'M26 16a10 10 0 1 1-20 0 10 10 0 0 1 20 0 M6 16h20 M16 6a15 15 0 0 1 0 20 M16 6a15 15 0 0 0 0 20'),
    'code': ('ac86ff', '5242bd', 'M11 11l-5 5 5 5 m10-10 5 5-5 5 M18 8l-4 16'),
    'layers': ('e882c7', '693db1', 'M16 6l10 5-10 5-10-5z M6 16l10 5 10-5 M6 21l10 5 10-5'),
    'check': ('58c98f', '1d7a5c', 'M6 16l7 7 13-14'),
    'plus': ('6d8dff', '3147c9', 'M16 7v18 M7 16h18'),
    'search': ('57bade', '175694', 'M20 14a6 6 0 1 1-12 0 6 6 0 0 1 12 0 M19 19l6 6'),
    'trash': ('ff789c', 'c42d6f', 'M7 10h18 M12 10V7h8v3 M9 10l1 15h12l1-15 M13 14v7 M19 14v7'),
    'edit': ('31c8c1', '2452b7', 'M7 25h5l13-13-5-5L7 20z M17 10l5 5'),
    'play': ('44c69f', '12656d', 'M10 7l15 9-15 9z'),
    'settings': ('536985', '131c32', 'M19.2 16a3.2 3.2 0 1 1-6.4 0 3.2 3.2 0 1 1 6.4 0 M16 6.6v2.6 M16 22.8v2.6 M6.6 16h2.6 M22.8 16h2.6'),
    'sparkles': ('8b7bff', '4c35de', 'M15 6 Q15 15 24 15 Q15 15 15 24 Q15 15 6 15 Q15 15 15 6 Z M24 6v4m-2-2h4'),
    'box': ('a68c75', '4b3741', 'M6 11l10-5 10 5v10l-10 5-10-5z M6 11l10 5 10-5 M16 16v10'),
    'mail': ('52c7ff', '1254db', 'M6 10h20v13H6z M6 10l10 8 10-8'),
}

# Curated custom gradient accents for App Identity (optional `accent` in app.json).
ICON_ACCENTS: dict[str, tuple[str, str]] = {
    'default': ('', ''),
    'cobalt': ('5a8bff', '2b4acb'),
    'emerald': ('44c69f', '12656d'),
    'sunset': ('ff9a5c', 'd9463e'),
    'violet': ('a77dff', '4c35de'),
    'rose': ('ff789c', 'c42d6f'),
    'amber': ('ffbe5c', 'd97706'),
    'slate': ('7b8fa8', '283449'),
}

NODE_TYPES = frozenset({
    'split', 'tabs', 'tab_sidebar', 'stack', 'group', 'scroll', 'toolbar',
    'form', 'table', 'list', 'reader', 'chart', 'stat', 'progress', 'editor',
    'markdown', 'html_preview', 'canvas', 'image', 'card_grid', 'audio',
    'button', 'choice', 'segments', 'search', 'text', 'switch', 'field',
})

INTERACTIVE_NODE_TYPES = frozenset({
    'button', 'choice', 'segments', 'search', 'switch', 'field',
    'editor', 'table', 'list', 'reader', 'canvas', 'form', 'card_grid', 'audio',
})

CONTAINER_NODE_TYPES = frozenset({'split', 'tabs', 'tab_sidebar', 'stack', 'group', 'scroll', 'toolbar'})
ACTION_KEYS = ('action', 'select_action', 'activate_action', 'change_action', 'move_action', 'click_action', 'flip_action', 'submit_action')
FORBIDDEN_GEOM_KEYS = frozenset({'frame', 'bounds', 'rect', 'top', 'left', 'pixel_x', 'pixel_y'})
IMPORTED_BANNED_IMPORTS = frozenset({'ctypes', 'cffi', 'pty'})

BUTTON_ROLES = frozenset({'primary', 'tonal', 'outlined', 'subtle'})
BUTTON_SIZES = frozenset({'normal', 'large'})
FORM_FIELD_KINDS = frozenset({'text', 'choice', 'switch', 'date'})
LIST_STYLES = frozenset({'rows', 'chips'})
TEXT_ROLES = frozenset({'caption', 'metadata', 'label', 'medium', 'action', 'body', 'heading', 'cardTitle', 'title', 'display'})
TONES = frozenset({'ink', 'secondary', 'accent', 'success', 'warning', 'danger'})
WINDOW_APPEARANCES = frozenset({'system', 'light', 'dark'})
WINDOW_CHROMES = frozenset({'standard', 'minimal', 'kiosk'})
CARD_LAYOUTS = frozenset({'grid', 'deck'})
IMAGE_FITS = frozenset({'contain', 'cover'})
CANVAS_BACKGROUNDS = frozenset({'dots', 'clean', 'dark'})
HEX_COLOR_RE = re.compile(r'^#[0-9A-Fa-f]{6}$')
NAMED_ACCENTS: dict[str, str] = {
    'cobalt': '#4263EB',
    'botanical': '#2F9E44',
    'rose': '#D63384',
    'violet': '#7950F2',
    'amber': '#D97706',
    'ocean': '#0B7285',
    'coral': '#E8590C',
    'mint': '#12B886',
}

DEFAULT_TOKENS: dict[str, Any] = {
    'space': [0, 4, 8, 12, 16, 20, 24, 32, 40, 48, 64],
    'size': {
        'target': 32, 'header': 48, 'control': 32, 'buttonMinWidth': 76,
        'buttonPad': 16, 'fieldPad': 12, 'row': 36,
    },
    'layout': {'compactMin': 320, 'pageInset': 24, 'compactInset': 16, 'detailMin': 400},
    'palette': {
        'light': {
            'window': '#F6F8FC', 'raised': '#FFFFFF', 'canvas': '#FFFFFF',
            'ink': '#202B43', 'secondary': '#45526A', 'outline': '#64738B',
            'accentText': '#2847C7', 'danger': '#AC2039', 'success': '#126944', 'warning': '#854600',
        },
        'dark': {
            'window': '#171A21', 'raised': '#242935', 'canvas': '#171A21',
            'ink': '#E8EDF6', 'secondary': '#B8C5DB', 'outline': '#94A3BD',
            'accentText': '#B5C5FF', 'danger': '#FF9BA9', 'success': '#73DEAD', 'warning': '#FFCB80',
        },
    },
}

VERIFICATION_CELLS: tuple[dict[str, Any], ...] = (
    {'name': 'light_default', 'appearance': 'light', 'width': 872, 'height': 600, 'text_scale': 1.0},
    {'name': 'dark_default', 'appearance': 'dark', 'width': 872, 'height': 600, 'text_scale': 1.0},
    {'name': 'light_compact', 'appearance': 'light', 'width': 320, 'height': 480, 'text_scale': 1.0},
    {'name': 'light_200pct', 'appearance': 'light', 'width': 680, 'height': 520, 'text_scale': 2.0},
)


def _load_tokens() -> dict[str, Any]:
    candidates = [
        Path(__file__).resolve().parent.parent / 'docs/hig/tokens.json',
        Path(__file__).resolve().parent / 'tokens.json',
        Path('/opt/lumen/tokens.json'),
        Path('/usr/lib/lumenstep/opt/lumen/tokens.json'),
    ]
    for path in candidates:
        try:
            data = json.loads(path.read_text(encoding='utf-8'))
            if isinstance(data, dict) and 'palette' in data and 'size' in data:
                return data
        except (OSError, ValueError):
            continue
    return DEFAULT_TOKENS


TOKENS = _load_tokens()


def apps_root(home: Path | None = None) -> Path:
    override = os.environ.get('LUMEN_APPS_DIR', '').strip()
    if override:
        return Path(override).expanduser()
    base = Path(home).expanduser() if home is not None else Path.home()
    return base / 'Apps'


def _state_dir() -> Path:
    override = os.environ.get('XDG_STATE_HOME', '').strip()
    return Path(override).expanduser() if override else Path.home() / '.local/state'


def trust_store_path() -> Path:
    return _state_dir() / TRUST_REL_PATH


def slugify_app_name(name: str) -> str:
    raw = SLUG_RE.sub('-', str(name or '').strip().lower()).strip('-')
    return raw[:40] or 'app'


def safe_folder_name(name: str) -> str:
    cleaned = ''.join(ch for ch in str(name or '') if ord(ch) >= 0x20 and ch not in '/\\:\0')
    cleaned = ' '.join(cleaned.split()).strip('. ')
    if not cleaned:
        raise ValueError('Enter an app name.')
    cleaned = cleaned[:MAX_APP_NAME_LEN].strip('. ')
    if not SAFE_FOLDER_RE.match(cleaned) or cleaned in ('.', '..'):
        raise ValueError('Use letters, numbers, spaces, hyphens or underscores in the app name.')
    return cleaned


def app_id_for_slug(slug: str) -> str:
    return f'userapp-{slugify_app_name(slug)}'


def desktop_id_for_slug(slug: str) -> str:
    return f'userapp.{slugify_app_name(slug)}.desktop'


def resolve_app_dir(name_or_path: str | Path, root: Path | None = None) -> Path:
    raw = str(name_or_path or '').strip()
    if not raw:
        raise ValueError('Choose an app name or folder.')
    cand = Path(raw).expanduser()
    if not cand.is_absolute() and not (Path(os.sep) in cand.parts or '/' in raw):
        base = apps_root() if root is None else Path(root)
        direct = base / raw
        if direct.is_dir():
            return direct.resolve()
        want = slugify_app_name(raw)
        if base.is_dir():
            for child in sorted(base.iterdir()):
                if child.is_dir() and not child.is_symlink() and slugify_app_name(child.name) == want:
                    return child.resolve()
        return direct
    return cand.resolve()


def _atomic_write_bytes(path: Path, data: bytes, mode: int = 0o644) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f'.{path.name}.', dir=str(path.parent))
    try:
        os.write(fd, data)
        os.fsync(fd)
        os.close(fd)
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.close(fd)
        except OSError:
            pass
        Path(tmp_name).unlink(missing_ok=True)
        raise


def _atomic_write_text(path: Path, text: str, mode: int = 0o644) -> None:
    _atomic_write_bytes(path, text.encode('utf-8'), mode=mode)


def _load_trust_store() -> dict[str, Any]:
    path = trust_store_path()
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
        if isinstance(raw, dict) and isinstance(raw.get('salt'), str) and isinstance(raw.get('apps'), dict):
            return raw
    except (OSError, ValueError):
        pass
    return {'salt': secrets.token_hex(32), 'apps': {}}


def _save_trust_store(store: dict[str, Any]) -> None:
    path = trust_store_path()
    payload = json.dumps(store, indent=2, sort_keys=True) + '\n'
    _atomic_write_text(path, payload, mode=0o600)


def _trust_key(app_dir: Path, salt: str) -> str:
    resolved = str(Path(app_dir).resolve())
    return hmac.new(salt.encode('utf-8'), resolved.encode('utf-8'), hashlib.sha256).hexdigest()


def _trust_mac(salt: str, resolved: str, origin: str, hosts: list[str], allow_reminders: bool | None = None) -> str:
    payload: dict[str, Any] = {'path': resolved, 'origin': origin, 'hosts': sorted(hosts)}
    if allow_reminders is not None:
        payload['allow_reminders'] = bool(allow_reminders)
    body = json.dumps(payload, sort_keys=True)
    return hmac.new(salt.encode('utf-8'), body.encode('utf-8'), hashlib.sha256).hexdigest()


def mark_local_app(app_dir: str | Path, *, grants: dict[str, Any] | None = None) -> dict[str, Any]:
    resolved = str(Path(app_dir).resolve())
    store = _load_trust_store()
    hosts = _clean_hosts((grants or {}).get('hosts'))
    entry = {
        'path': resolved,
        'origin': 'local',
        'hosts': hosts,
        'allow_network': True,
        'allow_reminders': True,
        'mac': _trust_mac(store['salt'], resolved, 'local', hosts, allow_reminders=True),
    }
    store['apps'][_trust_key(Path(resolved), store['salt'])] = entry
    _save_trust_store(store)
    return entry


def set_app_grants(app_dir: str | Path, grants: dict[str, Any], *, origin: str = 'imported') -> dict[str, Any]:
    resolved = str(Path(app_dir).resolve())
    norm_origin = 'local' if origin == 'local' else 'imported'
    store = _load_trust_store()
    hosts = _clean_hosts(grants.get('hosts'))
    allow_net = bool(grants.get('allow_network')) if norm_origin == 'imported' else True
    allow_rem = bool(grants.get('allow_reminders')) if norm_origin == 'imported' else True
    entry = {
        'path': resolved,
        'origin': norm_origin,
        'hosts': hosts,
        'allow_network': allow_net,
        'allow_reminders': allow_rem,
        'mac': _trust_mac(store['salt'], resolved, norm_origin, hosts, allow_reminders=allow_rem),
    }
    store['apps'][_trust_key(Path(resolved), store['salt'])] = entry
    _save_trust_store(store)
    return entry


def get_app_grants(app_dir: str | Path) -> dict[str, Any]:
    resolved = str(Path(app_dir).resolve())
    store = _load_trust_store()
    entry = store['apps'].get(_trust_key(Path(resolved), store['salt']))
    if isinstance(entry, dict):
        origin = 'local' if entry.get('origin') == 'local' else 'imported'
        hosts = _clean_hosts(entry.get('hosts'))
        has_rem = 'allow_reminders' in entry
        allow_rem = bool(entry.get('allow_reminders')) if has_rem else (origin == 'local')
        stored_mac = str(entry.get('mac') or '')
        expected_new = _trust_mac(store['salt'], resolved, origin, hosts, allow_reminders=allow_rem)
        expected_legacy = _trust_mac(store['salt'], resolved, origin, hosts, allow_reminders=None)
        if hmac.compare_digest(stored_mac, expected_new) or (not has_rem and hmac.compare_digest(stored_mac, expected_legacy)):
            return {
                'origin': origin,
                'origin_kind': origin,
                'hosts': hosts,
                'allow_network': bool(entry.get('allow_network')) if origin == 'imported' else True,
                'allow_reminders': allow_rem if origin == 'imported' else True,
            }
    return {'origin': 'imported', 'origin_kind': 'folder', 'hosts': [], 'allow_network': False, 'allow_reminders': False}


def _dock_config_path() -> Path:
    cfg = os.environ.get('XDG_CONFIG_HOME', '').strip()
    base = Path(cfg).expanduser() if cfg else (Path.home() / '.config')
    return base / 'lumenstep' / 'dock.json'


def is_app_pinned_to_dock(app_dir: str | Path) -> bool:
    app_path = resolve_app_dir(app_dir)
    mpath = app_path / 'app.json'
    name = app_path.name
    if mpath.is_file():
        try:
            m = json.loads(mpath.read_text(encoding='utf-8'))
            if isinstance(m, dict) and m.get('name'):
                name = str(m['name'])
        except (OSError, ValueError):
            pass
    did = desktop_id_for_slug(name)
    alt = desktop_id_for_slug(app_path.name)
    dock_path = _dock_config_path()
    try:
        data = json.loads(dock_path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return False
    apps_list = data if isinstance(data, list) else (data.get('apps') if isinstance(data, dict) else None)
    if not isinstance(apps_list, list):
        return False
    return did in apps_list or alt in apps_list


def pin_app_to_dock(app_dir: str | Path, pinned: bool = True) -> dict[str, Any]:
    """Pin or unpin a Personal App (`userapp.<slug>.desktop`) in `lumenstep/dock.json`."""
    app_path = resolve_app_dir(app_dir)
    mpath = app_path / 'app.json'
    name = app_path.name
    if mpath.is_file():
        try:
            m = json.loads(mpath.read_text(encoding='utf-8'))
            if isinstance(m, dict) and m.get('name'):
                name = str(m['name'])
        except (OSError, ValueError):
            pass
    did = desktop_id_for_slug(name)
    dock_path = _dock_config_path()
    dock_path.parent.mkdir(parents=True, exist_ok=True)
    raw: Any = None
    try:
        raw = json.loads(dock_path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        raw = None

    default_apps = [
        'org.lumenstep.files.desktop',
        'org.lumenstep.browser.desktop',
        'org.lumenstep.editor.desktop',
        'org.lumenstep.notes.desktop',
        'org.lumenstep.terminal.desktop',
    ]
    if isinstance(raw, list):
        apps_list = [str(x) for x in raw if isinstance(x, str)]
        payload: Any = apps_list
        use_dict = False
    elif isinstance(raw, dict):
        payload = dict(raw)
        raw_apps = payload.get('apps')
        apps_list = [str(x) for x in raw_apps if isinstance(x, str)] if isinstance(raw_apps, list) else list(default_apps)
        use_dict = True
    else:
        apps_list = list(default_apps)
        payload = apps_list
        use_dict = False

    if pinned:
        if did not in apps_list:
            apps_list.append(did)
    else:
        alt = desktop_id_for_slug(app_path.name)
        apps_list = [x for x in apps_list if x not in (did, alt)]

    if use_dict:
        payload['apps'] = apps_list
        out = payload
    else:
        out = apps_list
    _atomic_write_text(dock_path, json.dumps(out) + '\n', mode=0o644)
    return {'ok': True, 'pinned': bool(pinned), 'desktop_id': did}


def is_local_app(app_dir: str | Path) -> bool:
    return get_app_grants(app_dir)['origin'] == 'local'


def _clean_hosts(raw: Any) -> list[str]:
    if not isinstance(raw, list):
        return []
    out: list[str] = []
    for item in raw:
        host = str(item or '').strip().lower()
        if HOST_RE.match(host) and host not in out:
            out.append(host)
    return out[:24]


def _srgb_channel_linear(c: int) -> float:
    s = c / 255.0
    return s / 12.92 if s <= 0.04045 else ((s + 0.055) / 1.055) ** 2.4


def _rel_luminance(hex_color: str) -> float:
    h = hex_color.lstrip('#')
    r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
    return 0.2126 * _srgb_channel_linear(r) + 0.7152 * _srgb_channel_linear(g) + 0.0722 * _srgb_channel_linear(b)


def contrast_ratio(fg_hex: str, bg_hex: str) -> float:
    l1 = _rel_luminance(fg_hex)
    l2 = _rel_luminance(bg_hex)
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def render_app_icon_svg(icon_name: str, app_name: str = '', accent: str = '') -> str:
    icon = icon_name if icon_name in ALLOWED_ICONS else 'box'
    start, end, path = ALLOWED_ICONS[icon]
    acc = str(accent or '').strip().lower()
    if acc in ICON_ACCENTS and ICON_ACCENTS[acc][0]:
        start, end = ICON_ACCENTS[acc]
    safe_title = ''.join(ch for ch in str(app_name or icon) if ch not in '<>&"\'')[:32]
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 32 32">\n'
        f'<title>{safe_title}</title>\n'
        f'<linearGradient id="g" x2="0" y2="1">'
        f'<stop stop-color="#{start}"/><stop offset="1" stop-color="#{end}"/></linearGradient>\n'
        f'<rect x="1" y="1" width="30" height="30" rx="7" fill="url(#g)"/>\n'
        f'<path d="{path}" stroke="white" stroke-width="1.8" stroke-linecap="round" '
        f'stroke-linejoin="round" fill="none"/>\n'
        f'</svg>\n'
    )


def icon_svg_path(icon_name: str) -> str:
    return ALLOWED_ICONS.get(icon_name, ALLOWED_ICONS['box'])[2]


def _extract_python_handlers(source_py: str) -> tuple[set[str], bool, list[dict[str, Any]], list[dict[str, Any]]]:
    handlers: set[str] = set()
    has_init = False
    errors: list[dict[str, Any]] = []
    imported_modules: list[dict[str, Any]] = []
    if not isinstance(source_py, str) or not source_py.strip():
        errors.append({
            'path': 'app.py',
            'line': 1,
            'error': 'app.py is empty.',
            'fix': 'Create an `app = App()` instance and register `@app.action(...)` handlers.',
        })
        return handlers, has_init, errors, imported_modules
    try:
        tree = ast.parse(source_py, filename='app.py')
    except SyntaxError as exc:
        errors.append({
            'path': f'app.py:{exc.lineno or 1}',
            'line': int(exc.lineno or 1),
            'col': int(exc.offset or 1),
            'error': f'Syntax error: {exc.msg}',
            'fix': 'Fix the Python syntax on the reported line.',
        })
        return handlers, has_init, errors, imported_modules

    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                mod = alias.name.split('.')[0]
                imported_modules.append({'module': mod, 'line': node.lineno})
        elif isinstance(node, ast.ImportFrom) and node.module:
            mod = node.module.split('.')[0]
            imported_modules.append({'module': mod, 'line': node.lineno})
        elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            for dec in node.decorator_list:
                if (
                    isinstance(dec, ast.Attribute)
                    and dec.attr == 'init'
                ) or (
                    isinstance(dec, ast.Call)
                    and isinstance(dec.func, ast.Attribute)
                    and dec.func.attr == 'init'
                ):
                    has_init = True
                elif (
                    isinstance(dec, ast.Call)
                    and isinstance(dec.func, ast.Attribute)
                    and dec.func.attr == 'action'
                    and dec.args
                    and isinstance(dec.args[0], ast.Constant)
                    and isinstance(dec.args[0].value, str)
                ):
                    handlers.add(dec.args[0].value)
    return handlers, has_init, errors, imported_modules


def _binding_key(value: Any) -> str | None:
    if isinstance(value, str) and value.startswith('$') and len(value) > 1 and '.' not in value[1:]:
        return value[1:]
    return None


def _estimate_control_width(node: dict[str, Any], text_scale: float) -> float:
    ntype = str(node.get('type') or '')
    size_cfg = TOKENS.get('size', DEFAULT_TOKENS['size'])
    char_w = 7.4 * text_scale
    pad = float(size_cfg.get('buttonPad', 16))
    if ntype == 'button':
        label = str(node.get('label') or '')
        icon_extra = 24.0 if node.get('icon') else 0.0
        return max(float(size_cfg.get('buttonMinWidth', 76)), len(label) * char_w + pad * 2 + icon_extra)
    if ntype == 'segments':
        labels = [str(x) for x in (node.get('options') or []) if isinstance(x, (str, int, float))]
        return sum(max(44.0, len(lbl) * char_w + 20.0) for lbl in labels) + 8.0
    if ntype == 'choice':
        return max(96.0, min(220.0, len(str(node.get('label') or 'Choice')) * char_w + 48.0))
    if ntype in ('search', 'field'):
        return 140.0
    return 64.0


def validate_personal_app(
    manifest: Any,
    source_py: str,
    *,
    origin: str = 'local',
) -> dict[str, Any]:
    """Validate app.json + app.py and evaluate the 4-cell HIG geometry/contrast matrix in <100 ms."""
    t0 = time.perf_counter()
    errors: list[dict[str, Any]] = []
    warnings: list[dict[str, Any]] = []

    if not isinstance(manifest, dict):
        return {
            'ok': False, 'valid': False,
            'errors': [{'path': 'app.json', 'error': 'app.json must be a JSON object.', 'fix': 'Provide a manifest object.'}],
            'warnings': [], 'cells': [], 'handlers': [],
            'elapsed_ms': round((time.perf_counter() - t0) * 1000, 2),
        }

    if manifest.get('app') != 1:
        errors.append({'path': 'app', 'error': 'Expected "app": 1.', 'fix': 'Set "app": 1 at the top level of app.json.'})

    name = manifest.get('name')
    if not isinstance(name, str) or not (1 <= len(name.strip()) <= MAX_APP_NAME_LEN):
        errors.append({
            'path': 'name',
            'error': f'App name must be 1 to {MAX_APP_NAME_LEN} characters.',
            'fix': 'Provide a concise "name" string.',
        })

    icon = manifest.get('icon', 'box')
    if not isinstance(icon, str) or icon not in ALLOWED_ICONS:
        errors.append({
            'path': 'icon',
            'error': f'Unknown icon "{icon}".',
            'fix': f'Choose one of: {", ".join(sorted(ALLOWED_ICONS))}.',
        })
    accent = manifest.get('accent')
    if accent is not None and (not isinstance(accent, str) or accent not in ICON_ACCENTS):
        errors.append({
            'path': 'accent',
            'error': f'Unknown icon accent "{accent}".',
            'fix': f'Choose one of: {", ".join(sorted(ICON_ACCENTS))}.',
        })

    win = manifest.get('window')
    window_state_refs: list[tuple[str, str]] = []
    if not isinstance(win, dict):
        errors.append({'path': 'window', 'error': 'Missing "window" object.', 'fix': 'Add {"kind": "utility"|"document", "width": 760, "height": 520}.'})
    else:
        kind = win.get('kind', 'utility')
        if kind not in ('utility', 'document'):
            errors.append({'path': 'window.kind', 'error': f'Invalid window kind "{kind}".', 'fix': 'Use "utility" or "document".'})
        w = win.get('width', 760)
        h = win.get('height', 520)
        if not isinstance(w, (int, float)) or not (360 <= w <= 1440):
            errors.append({'path': 'window.width', 'error': f'Width {w} outside 360..1440.', 'fix': 'Set width between 360 and 1440.'})
        if not isinstance(h, (int, float)) or not (280 <= h <= 960):
            errors.append({'path': 'window.height', 'error': f'Height {h} outside 280..960.', 'fix': 'Set height between 280 and 960.'})
        if 'appearance' in win and win['appearance'] is not None:
            app_val = win['appearance']
            bk = _binding_key(app_val)
            if bk is not None:
                window_state_refs.append(('window.appearance', bk))
            elif app_val not in WINDOW_APPEARANCES:
                errors.append({'path': 'window.appearance', 'error': f'Invalid appearance "{app_val}".', 'fix': 'Use "system", "light", "dark", or a $state binding.'})
        if 'accent' in win and win['accent'] is not None:
            acc_val = win['accent']
            bk = _binding_key(acc_val)
            if bk is not None:
                window_state_refs.append(('window.accent', bk))
            elif not isinstance(acc_val, str) or (acc_val.lower() not in NAMED_ACCENTS and not HEX_COLOR_RE.match(acc_val)):
                errors.append({'path': 'window.accent', 'error': f'Invalid accent "{acc_val}".', 'fix': f'Use a #RRGGBB hex color, one of {", ".join(sorted(NAMED_ACCENTS))}, or a $state binding.'})
        if 'tinted' in win and win['tinted'] is not None:
            tv = win['tinted']
            bk = _binding_key(tv)
            if bk is not None:
                window_state_refs.append(('window.tinted', bk))
            elif not isinstance(tv, bool):
                errors.append({'path': 'window.tinted', 'error': '"window.tinted" must be true, false, or a $state binding.', 'fix': 'Set "tinted": true or false.'})
        if 'text_scale' in win and win['text_scale'] is not None:
            ts = win['text_scale']
            bk = _binding_key(ts)
            if bk is not None:
                window_state_refs.append(('window.text_scale', bk))
            elif not isinstance(ts, (int, float)) or not (1.0 <= float(ts) <= 2.0):
                errors.append({'path': 'window.text_scale', 'error': f'text_scale {ts} outside 1.0..2.0.', 'fix': 'Set text_scale between 1.0 and 2.0.'})
        if 'chrome' in win and win['chrome'] is not None:
            ch_val = win['chrome']
            bk = _binding_key(ch_val)
            if bk is not None:
                window_state_refs.append(('window.chrome', bk))
            elif ch_val not in WINDOW_CHROMES:
                errors.append({'path': 'window.chrome', 'error': f'Invalid window.chrome "{ch_val}".', 'fix': 'Use "standard", "minimal", "kiosk", or a $state binding.'})

    state = manifest.get('state', {})
    if not isinstance(state, dict):
        errors.append({'path': 'state', 'error': '"state" must be a JSON object.', 'fix': 'Declare initial state keys as a dict.'})
        state = {}

    grants = manifest.get('grants', {})
    if grants is not None and not isinstance(grants, dict):
        errors.append({'path': 'grants', 'error': '"grants" must be an object.', 'fix': 'Use {} or {"hosts": ["example.com"]}.'})
    elif isinstance(grants, dict):
        if 'hosts' in grants:
            if not isinstance(grants['hosts'], list):
                errors.append({'path': 'grants.hosts', 'error': '"grants.hosts" must be a list of hostnames.', 'fix': 'List bare hostnames like "api.open-meteo.com".'})
            else:
                for i, h_item in enumerate(grants['hosts']):
                    hs = str(h_item or '').strip().lower()
                    if not HOST_RE.match(hs):
                        errors.append({
                            'path': f'grants.hosts[{i}]',
                            'error': f'Invalid hostname "{h_item}".',
                            'fix': 'Use a bare hostname without scheme or path.',
                        })
        if 'reminders' in grants and not isinstance(grants['reminders'], bool):
            errors.append({'path': 'grants.reminders', 'error': '"grants.reminders" must be a boolean.', 'fix': 'Set "reminders": true or false.'})

    companion = manifest.get('companion')
    if companion is not None:
        if not isinstance(companion, dict):
            errors.append({'path': 'companion', 'error': '"companion" must be an object.', 'fix': 'Use {"default_mode": "interactive"|"read_only"}.'})
        else:
            dmode = companion.get('default_mode', 'interactive')
            if dmode not in ('interactive', 'read_only'):
                errors.append({'path': 'companion.default_mode', 'error': f'Invalid companion default_mode "{dmode}".', 'fix': 'Use "interactive" or "read_only".'})

    handlers, _has_init, py_errors, imported_mods = _extract_python_handlers(source_py)
    errors.extend(py_errors)
    if origin != 'local':
        for imp in imported_mods:
            if imp['module'] in IMPORTED_BANNED_IMPORTS:
                errors.append({
                    'path': f'app.py:{imp["line"]}',
                    'line': imp['line'],
                    'error': f'Imported apps cannot import "{imp["module"]}".',
                    'fix': 'Use the Python standard library and the built-in `lumen` module instead.',
                })

    seen_ids: set[str] = set()
    node_count = 0
    action_refs: list[tuple[str, str]] = []
    state_refs: list[tuple[str, str]] = list(window_state_refs)
    toolbar_nodes: list[tuple[str, dict[str, Any]]] = []
    split_nodes: list[tuple[str, dict[str, Any]]] = []

    def check_binding(val: Any, path: str) -> None:
        bk = _binding_key(val)
        if bk is not None:
            state_refs.append((path, bk))

    def walk(node: Any, path: str, depth: int) -> None:
        nonlocal node_count
        node_count += 1
        if node_count > MAX_NODES:
            errors.append({'path': path, 'error': f'Too many nodes (max {MAX_NODES}).', 'fix': 'Simplify the view tree.'})
            return
        if depth > MAX_DEPTH:
            errors.append({'path': path, 'error': f'View nesting deeper than {MAX_DEPTH}.', 'fix': 'Flatten nested stacks or groups.'})
            return
        if not isinstance(node, dict):
            errors.append({'path': path, 'error': 'Node must be a JSON object.', 'fix': 'Provide {"id": ..., "type": ...}.'})
            return

        nid = node.get('id')
        if not isinstance(nid, str) or not ID_RE.match(nid):
            errors.append({'path': f'{path}.id', 'error': f'Invalid or missing node id "{nid}".', 'fix': 'Use a unique identifier like "save_btn".'})
        elif nid in seen_ids:
            errors.append({'path': f'{path}.id', 'error': f'Duplicate node id "{nid}".', 'fix': 'Give every node a unique id.'})
        else:
            seen_ids.add(nid)

        ntype = node.get('type')
        if not isinstance(ntype, str) or ntype not in NODE_TYPES:
            errors.append({'path': f'{path}.type', 'error': f'Unknown node type "{ntype}".', 'fix': f'Choose one of: {", ".join(sorted(NODE_TYPES))}.'})
            return

        if 'host_only' in node and not isinstance(node['host_only'], bool):
            errors.append({'path': f'{path}.host_only', 'error': '"host_only" must be true or false.', 'fix': 'Set "host_only": true to hide a node on Wi-Fi companion phones.'})

        bad_geom = sorted(k for k in FORBIDDEN_GEOM_KEYS if k in node)
        if bad_geom:
            errors.append({
                'path': path,
                'error': f'Raw geometry keys ({", ".join(bad_geom)}) are not allowed on "{ntype}".',
                'fix': 'Use layout containers (`split`, `stack`, `group`, `toolbar`) instead of pixel coordinates.',
            })

        if 'icon' in node and node['icon'] is not None:
            ic = node['icon']
            if _binding_key(ic) is None and ic not in ALLOWED_ICONS:
                errors.append({'path': f'{path}.icon', 'error': f'Unknown icon "{ic}".', 'fix': f'Use one of: {", ".join(sorted(ALLOWED_ICONS))}.'})

        if ntype == 'button':
            if not str(node.get('label') or '').strip() and not str(node.get('accessibility_label') or '').strip():
                errors.append({'path': f'{path}.label', 'error': 'Button needs a visible label or accessibility_label.', 'fix': 'Add "label": "Save".'})
            role = node.get('role', 'tonal')
            if role not in BUTTON_ROLES:
                errors.append({'path': f'{path}.role', 'error': f'Invalid button role "{role}".', 'fix': f'Use one of: {", ".join(sorted(BUTTON_ROLES))}.'})
            bsize = node.get('size', 'normal')
            if bsize not in BUTTON_SIZES:
                errors.append({'path': f'{path}.size', 'error': f'Invalid button size "{bsize}".', 'fix': 'Use "normal" or "large".'})
        elif ntype == 'text':
            role = node.get('role', 'body')
            if role not in TEXT_ROLES:
                errors.append({'path': f'{path}.role', 'error': f'Invalid text role "{role}".', 'fix': f'Use one of: {", ".join(sorted(TEXT_ROLES))}.'})
            tone = node.get('tone', 'ink')
            if _binding_key(tone) is None and tone not in TONES:
                errors.append({'path': f'{path}.tone', 'error': f'Invalid tone "{tone}".', 'fix': f'Use one of: {", ".join(sorted(TONES))} or a $state binding.'})
        elif ntype in ('group', 'stat', 'progress'):
            if 'tone' in node and node['tone'] is not None:
                tone = node['tone']
                if _binding_key(tone) is None and tone not in TONES:
                    errors.append({'path': f'{path}.tone', 'error': f'Invalid tone "{tone}".', 'fix': f'Use one of: {", ".join(sorted(TONES))} or a $state binding.'})
            if ntype == 'progress' and not str(node.get('label') or node.get('accessibility_label') or '').strip():
                warnings.append({'path': f'{path}.label', 'warning': 'Progress bar has no label for accessibility.'})
        elif ntype in INTERACTIVE_NODE_TYPES:
            has_label = bool(
                str(node.get('label') or node.get('title') or node.get('placeholder') or node.get('accessibility_label') or '').strip()
            )
            if not has_label:
                errors.append({
                    'path': f'{path}.label',
                    'error': f'Interactive control "{ntype}" needs a label or title for accessibility.',
                    'fix': 'Add a descriptive "label" or "title".',
                })

        for ak in ACTION_KEYS:
            if ak in node and node[ak] is not None:
                aval = node[ak]
                if not isinstance(aval, str) or not ACTION_RE.match(aval):
                    errors.append({'path': f'{path}.{ak}', 'error': f'Invalid action name "{aval}".', 'fix': 'Use snake_case handler names.'})
                else:
                    action_refs.append((f'{path}.{ak}', aval))

        for bkey in ('value', 'text', 'src', 'path', 'rows', 'items', 'articles', 'columns', 'options', 'selected', 'enabled', 'visible', 'tone', 'detail', 'max', 'checked', 'values', 'delta', 'content', 'html', 'markdown', 'preview_url', 'series', 'label', 'title', 'caption'):
            if bkey in node:
                check_binding(node[bkey], f'{path}.{bkey}')

        if ntype == 'form':
            fields = node.get('fields')
            if not isinstance(fields, list) or not fields:
                errors.append({'path': f'{path}.fields', 'error': 'Form must have a non-empty "fields" list.', 'fix': 'Add at least one field object.'})
            else:
                fkeys: set[str] = set()
                for idx, fld in enumerate(fields):
                    fpath = f'{path}.fields[{idx}]'
                    if not isinstance(fld, dict):
                        errors.append({'path': fpath, 'error': 'Form field must be an object.', 'fix': 'Provide {"key": ..., "label": ...}.'})
                        continue
                    fk = fld.get('key')
                    if not isinstance(fk, str) or not ID_RE.match(fk):
                        errors.append({'path': f'{fpath}.key', 'error': f'Invalid field key "{fk}".', 'fix': 'Use a short identifier like "name".'})
                    elif fk in fkeys:
                        errors.append({'path': f'{fpath}.key', 'error': f'Duplicate field key "{fk}".', 'fix': 'Make field keys unique inside a form.'})
                    else:
                        fkeys.add(fk)
                    if not str(fld.get('label') or '').strip():
                        errors.append({'path': f'{fpath}.label', 'error': 'Form field needs a label.', 'fix': 'Add a readable "label".'})
                    fkind = fld.get('kind', 'text')
                    if not isinstance(fkind, str) or fkind not in FORM_FIELD_KINDS:
                        errors.append({
                            'path': f'{fpath}.kind',
                            'error': f'Invalid form field kind "{fkind}".',
                            'fix': f'Use one of: {", ".join(sorted(FORM_FIELD_KINDS))}.',
                        })
                    elif fkind == 'choice':
                        fopts = fld.get('options')
                        if fopts is None:
                            errors.append({'path': f'{fpath}.options', 'error': 'Choice form field needs "options".', 'fix': 'Provide a list or "$state_key".'})
                        elif isinstance(fopts, str):
                            check_binding(fopts, f'{fpath}.options')
                        elif not isinstance(fopts, list):
                            errors.append({'path': f'{fpath}.options', 'error': 'Choice options must be a list or $state binding.', 'fix': 'Provide ["A", "B"] or "$options".'})
                    if 'change_action' in fld and fld['change_action'] is not None:
                        fact = fld['change_action']
                        if not isinstance(fact, str) or not ACTION_RE.match(fact):
                            errors.append({'path': f'{fpath}.change_action', 'error': f'Invalid action name "{fact}".', 'fix': 'Use snake_case handler names.'})
                        else:
                            action_refs.append((f'{fpath}.change_action', fact))
                    if fk and fk not in state:
                        warnings.append({'path': f'{fpath}.key', 'warning': f'Field key "{fk}" not declared in initial state; defaulting to empty string.'})
            if node.get('action') is None and node.get('submit_action') is None:
                warnings.append({'path': path, 'warning': 'Form has no submit action.'})
        elif ntype == 'list':
            lstyle = node.get('style', 'rows')
            if not isinstance(lstyle, str) or lstyle not in LIST_STYLES:
                errors.append({'path': f'{path}.style', 'error': f'Invalid list style "{lstyle}".', 'fix': 'Use "rows" or "chips".'})
        elif ntype == 'table':
            cols = node.get('columns')
            if cols is not None and not isinstance(cols, list) and _binding_key(cols) is None:
                errors.append({'path': f'{path}.columns', 'error': 'Table columns must be a list or $state binding.', 'fix': 'Provide [{"key": ..., "label": ...}].'})
        elif ntype == 'canvas':
            items = node.get('items')
            if items is not None and not isinstance(items, list) and _binding_key(items) is None:
                errors.append({'path': f'{path}.items', 'error': 'Canvas items must be a list or $state binding.', 'fix': 'Bind "items": "$blocks".'})
            bg = node.get('background')
            if bg is not None and bg not in CANVAS_BACKGROUNDS:
                errors.append({'path': f'{path}.background', 'error': f'Invalid canvas background "{bg}".', 'fix': 'Use "dots", "clean", or "dark".'})
        elif ntype == 'card_grid':
            items = node.get('items')
            if items is not None and not isinstance(items, list) and _binding_key(items) is None:
                errors.append({'path': f'{path}.items', 'error': 'card_grid items must be a list or $state binding.', 'fix': 'Bind "items": "$cards".'})
            lay = node.get('layout', 'grid')
            if lay not in CARD_LAYOUTS:
                errors.append({'path': f'{path}.layout', 'error': f'Invalid card_grid layout "{lay}".', 'fix': 'Use "grid" or "deck".'})
            cols = node.get('columns')
            if cols is not None and cols != 'auto' and (not isinstance(cols, int) or not (1 <= cols <= 4)):
                errors.append({'path': f'{path}.columns', 'error': f'Invalid card_grid columns "{cols}".', 'fix': 'Use "auto" or an integer from 1 to 4.'})
        elif ntype == 'image':
            src = node.get('src', node.get('value', node.get('path')))
            if src is not None and not isinstance(src, str):
                errors.append({'path': f'{path}.src', 'error': 'Image "src" must be a $state binding or relative asset path string.', 'fix': 'Bind "src": "$photo_path" or "assets/photo.png".'})
            elif isinstance(src, str) and _binding_key(src) is None and src and not src.startswith('data:image/'):
                rel = Path(src)
                if rel.is_absolute() or '..' in rel.parts:
                    errors.append({'path': f'{path}.src', 'error': 'Static image path must be relative inside assets/ or data/.', 'fix': 'Use "assets/..." or bind to a state key returned by ctx.pick_attachment().'})
            ih = node.get('height')
            if ih is not None and (not isinstance(ih, (int, float)) or not (48 <= ih <= 900)):
                errors.append({'path': f'{path}.height', 'error': f'Image height {ih} outside 48..900.', 'fix': 'Set "height" between 48 and 900 (or set "fill": true).'})
            fit = node.get('fit', 'contain')
            if fit not in IMAGE_FITS:
                errors.append({'path': f'{path}.fit', 'error': f'Invalid image fit "{fit}".', 'fix': 'Use "contain" or "cover".'})
            if not str(node.get('label') or node.get('placeholder') or node.get('accessibility_label') or '').strip():
                warnings.append({'path': f'{path}.label', 'warning': 'Image has no label or placeholder for accessibility.'})
        elif ntype == 'audio':
            src = node.get('src', node.get('value', node.get('path')))
            if src is not None and not isinstance(src, str):
                errors.append({'path': f'{path}.src', 'error': 'Audio "src" must be a $state binding or relative path string.', 'fix': 'Bind "src": "$audio_path".'})
            elif isinstance(src, str) and _binding_key(src) is None and src:
                rel = Path(src)
                if rel.is_absolute() or '..' in rel.parts:
                    errors.append({'path': f'{path}.src', 'error': 'Static audio path must be relative inside assets/ or data/.', 'fix': 'Use "assets/..." or bind to a state key returned by ctx.record_audio().'})
            asize = node.get('size', 'normal')
            if asize not in BUTTON_SIZES:
                errors.append({'path': f'{path}.size', 'error': f'Invalid audio size "{asize}".', 'fix': 'Use "normal" or "large".'})
        elif ntype == 'toolbar':
            toolbar_nodes.append((path, node))
        elif ntype == 'split':
            split_nodes.append((path, node))
            if 'sidebar' not in node or 'detail' not in node:
                errors.append({'path': path, 'error': 'Split needs both "sidebar" and "detail".', 'fix': 'Supply both child objects.'})
            else:
                walk(node['sidebar'], f'{path}.sidebar', depth + 1)
                walk(node['detail'], f'{path}.detail', depth + 1)
        elif ntype in ('tabs', 'tab_sidebar'):
            pages = node.get('pages')
            if not isinstance(pages, list) or not pages:
                errors.append({'path': f'{path}.pages', 'error': f'"{ntype}" needs a non-empty "pages" list.', 'fix': 'Add [{"id": ..., "title": ..., "view": ...}].'})
            else:
                for idx, pg in enumerate(pages):
                    pp = f'{path}.pages[{idx}]'
                    if not isinstance(pg, dict) or not str(pg.get('title') or '').strip():
                        errors.append({'path': pp, 'error': 'Each page needs a non-empty "title".', 'fix': 'Add a short page title.'})
                        continue
                    if 'view' not in pg:
                        errors.append({'path': f'{pp}.view', 'error': 'Page is missing "view".', 'fix': 'Attach a child view object.'})
                    else:
                        walk(pg['view'], f'{pp}.view', depth + 1)
        if ntype in ('stack', 'group', 'scroll', 'toolbar'):
            children = node.get('children')
            if ntype in ('stack', 'toolbar'):
                if not isinstance(children, list):
                    errors.append({'path': f'{path}.children', 'error': f'"{ntype}" needs a "children" array.', 'fix': 'Add "children": [...].'})
                else:
                    for idx, ch in enumerate(children):
                        walk(ch, f'{path}.children[{idx}]', depth + 1)
            elif isinstance(children, list):
                for idx, ch in enumerate(children):
                    walk(ch, f'{path}.children[{idx}]', depth + 1)
            elif 'child' in node:
                walk(node['child'], f'{path}.child', depth + 1)

    root = manifest.get('root')
    if root is None:
        errors.append({'path': 'root', 'error': 'Missing "root" view node.', 'fix': 'Add a root container such as "stack" or "split".'})
    else:
        walk(root, 'root', 0)

    # Validate menus & bindings.
    menus = manifest.get('menus', [])
    if menus is not None:
        if not isinstance(menus, list):
            errors.append({'path': 'menus', 'error': '"menus" must be a list.', 'fix': 'Use [] or [{"title": "File", "items": [...]}].'})
        else:
            for m_idx, menu in enumerate(menus):
                mpath = f'menus[{m_idx}]'
                if not isinstance(menu, dict) or not str(menu.get('title') or '').strip():
                    errors.append({'path': mpath, 'error': 'Menu needs a "title".', 'fix': 'Add a menu title like "File".'})
                    continue
                items = menu.get('items', [])
                if not isinstance(items, list):
                    errors.append({'path': f'{mpath}.items', 'error': 'Menu items must be a list.', 'fix': 'Provide a list of item dicts.'})
                    continue
                for i_idx, item in enumerate(items):
                    ipath = f'{mpath}.items[{i_idx}]'
                    if not isinstance(item, dict) or not str(item.get('title') or '').strip():
                        errors.append({'path': ipath, 'error': 'Menu item needs a "title".', 'fix': 'Add a verb label.'})
                        continue
                    act = item.get('action')
                    if isinstance(act, str) and act:
                        action_refs.append((f'{ipath}.action', act))
                    if 'enabled' in item:
                        check_binding(item['enabled'], f'{ipath}.enabled')

    for ref_path, key in state_refs:
        if key not in state:
            errors.append({
                'path': ref_path,
                'error': f'State binding "${key}" is not declared in "state".',
                'fix': f'Add "{key}" to the top-level "state" object in app.json.',
            })

    if not py_errors:
        for ref_path, act_name in action_refs:
            if act_name not in handlers:
                errors.append({
                    'path': ref_path,
                    'error': f'Action "{act_name}" has no matching @app.action("{act_name}") handler in app.py.',
                    'fix': f'Define `@app.action("{act_name}")` in app.py or rename the action in app.json.',
                })

    # 4-cell geometry & WCAG contrast gate across tokens.json palettes and breakpoints.
    cells: list[dict[str, Any]] = []
    palettes = TOKENS.get('palette', DEFAULT_TOKENS['palette'])
    for spec in VERIFICATION_CELLS:
        cell_issues: list[str] = []
        pal = palettes.get(spec['appearance'], DEFAULT_TOKENS['palette']['light'])
        ink_cr = contrast_ratio(pal['ink'], pal['window'])
        sec_cr = contrast_ratio(pal['secondary'], pal['raised'])
        if ink_cr < 4.5:
            cell_issues.append(f'ink/window contrast {ink_cr:.2f} < 4.5:1')
        if sec_cr < 4.5:
            cell_issues.append(f'secondary/raised contrast {sec_cr:.2f} < 4.5:1')
        usable_w = spec['width'] - (32 if spec['width'] <= 400 else 48)
        for tpath, tnode in toolbar_nodes:
            ch = tnode.get('children') or []
            total_w = sum(_estimate_control_width(c, spec['text_scale']) for c in ch if isinstance(c, dict))
            total_w += max(0, len(ch) - 1) * 8.0
            if spec['width'] <= 320 and len(ch) > 6:
                warnings.append({
                    'path': tpath,
                    'warning': f'Toolbar has {len(ch)} controls; secondary items will wrap onto a second row at 320px compact width.',
                })
            elif total_w > usable_w and len(ch) >= 5 and spec['width'] >= 680:
                warnings.append({
                    'path': tpath,
                    'warning': f'Toolbar estimated width {total_w:.0f}px exceeds {usable_w}px at {spec["name"]}; controls will wrap cleanly.',
                })
        for spath, snode in split_nodes:
            if spec['width'] < 680:
                # Adaptive single-pane collapse with Back button is handled by LumenAppHost.
                if not snode.get('sidebar') or not snode.get('detail'):
                    cell_issues.append(f'{spath}: incomplete split panes at {spec["name"]}')
        cells.append({
            'cell': spec['name'],
            'appearance': spec['appearance'],
            'width': spec['width'],
            'height': spec['height'],
            'text_scale': spec['text_scale'],
            'ink_contrast': round(ink_cr, 2),
            'secondary_contrast': round(sec_cr, 2),
            'ok': not cell_issues,
            'issues': cell_issues,
        })
        for issue in cell_issues:
            errors.append({'path': f'cells.{spec["name"]}', 'error': issue, 'fix': 'Use semantic LumenKit tokens.'})

    elapsed_ms = round((time.perf_counter() - t0) * 1000, 2)
    return {
        'ok': len(errors) == 0,
        'valid': len(errors) == 0,
        'errors': errors,
        'warnings': warnings,
        'cells': cells,
        'handlers': sorted(handlers),
        'node_count': node_count,
        'elapsed_ms': elapsed_ms,
    }


def capabilities_for_app(manifest: dict[str, Any], source_py: str) -> dict[str, Any]:
    hosts = _clean_hosts((manifest.get('grants') or {}).get('hosts') if isinstance(manifest.get('grants'), dict) else [])
    src = source_py or ''
    root_dump = json.dumps(manifest.get('root') or {})
    win = manifest.get('window') if isinstance(manifest.get('window'), dict) else {}
    return {
        'network_hosts': hosts,
        'uses_network': bool(hosts) or ('http_json(' in src or 'http_text(' in src or 'urllib' in src or 'serve_static_preview(' in src),
        'uses_database': 'ctx.db' in src or 'sqlite3' in src,
        'uses_files': 'open_file(' in src or 'save_file(' in src or 'open_folder(' in src,
        'uses_ai_media': any(tok in src for tok in ('ctx.ocr(', 'ctx.transcribe(', 'ctx.ask_ai(', 'ctx.send_to_notes(')),
        'uses_timers': 'start_timer(' in src,
        'uses_reminders': 'schedule_reminder(' in src or bool((manifest.get('grants') or {}).get('reminders') if isinstance(manifest.get('grants'), dict) else False),
        'uses_microphone': 'record_audio(' in src,
        'uses_audio': 'play_sound(' in src or 'speak(' in src or 'play_audio(' in src or '"audio"' in json.dumps(manifest.get('root') or {}),
        'uses_clipboard': 'copy_text(' in src,
        'uses_canvas': '"canvas"' in root_dump,
        'uses_card_grid': '"card_grid"' in root_dump,
        'uses_html_preview': '"html_preview"' in root_dump,
        'uses_print': 'print_html(' in src or 'ctx.print(' in src,
        'uses_custom_mood': any(k in win for k in ('appearance', 'accent', 'tinted', 'text_scale', 'chrome')),
        'supports_companion': isinstance(manifest.get('companion'), dict) or '"host_only"' in root_dump or '_client' in src,
    }


# ---------------------------------------------------------------------------
# Five Complete First-Party Personal App Starters
# ---------------------------------------------------------------------------

def _starter_crm() -> dict[str, Any]:
    manifest = {
        'app': 1,
        'name': 'MiniCRM',
        'description': 'Track accounts, deals, stages and notes in a local SQLite database.',
        'icon': 'contacts',
        'window': {'kind': 'document', 'width': 1000, 'height': 700},
        'menus': [
            {'title': 'Deals', 'items': [
                {'title': 'New Deal', 'action': 'new_deal', 'key': 'n'},
                {'title': 'Export CSV…', 'action': 'export_csv', 'key': 'e'},
                {'title': 'Delete Selected…', 'action': 'delete_deal', 'key': 'backspace', 'enabled': '$has_selection'},
            ]},
        ],
        'grants': {},
        'state': {
            'stage_filter': 'All',
            'query': '',
            'rows': [],
            'selected': '',
            'has_selection': False,
            'pipeline_total': '$0',
            'won_total': '$0',
            'deal_count': '0',
            'stage_values': [0, 0, 0, 0],
            'company': '',
            'contact': '',
            'email': '',
            'amount': '',
            'stage': 'Lead',
            'notes': '',
        },
        'root': {
            'id': 'crm_split',
            'type': 'split',
            'sidebar': {
                'id': 'sidebar_col',
                'type': 'stack',
                'axis': 'vertical',
                'gap': 12,
                'children': [
                    {
                        'id': 'filter_bar',
                        'type': 'segments',
                        'label': 'Deal Stage Filter',
                        'options': ['All', 'Lead', 'Active', 'Won'],
                        'value': '$stage_filter',
                        'change_action': 'set_filter',
                    },
                    {
                        'id': 'search_deals',
                        'type': 'search',
                        'label': 'Search accounts',
                        'placeholder': 'Search accounts…',
                        'value': '$query',
                        'change_action': 'set_query',
                    },
                    {
                        'id': 'deals_list',
                        'type': 'list',
                        'label': 'Accounts and Deals',
                        'items': '$rows',
                        'selected': '$selected',
                        'select_action': 'select_deal',
                    },
                ],
            },
            'detail': {
                'id': 'detail_col',
                'type': 'stack',
                'axis': 'vertical',
                'gap': 12,
                'children': [
                    {
                        'id': 'kpi_row',
                        'type': 'stack',
                        'axis': 'horizontal',
                        'gap': 12,
                        'children': [
                            {'id': 'kpi_pipe', 'type': 'stat', 'label': 'Open Pipeline', 'value': '$pipeline_total'},
                            {'id': 'kpi_won', 'type': 'stat', 'label': 'Closed Won', 'value': '$won_total'},
                            {'id': 'kpi_count', 'type': 'stat', 'label': 'Deals', 'value': '$deal_count'},
                        ],
                    },
                    {
                        'id': 'stage_chart',
                        'type': 'chart',
                        'label': 'Pipeline Value by Stage ($)',
                        'style': 'bars',
                        'unit': '$',
                        'values': '$stage_values',
                    },
                    {
                        'id': 'deal_toolbar',
                        'type': 'toolbar',
                        'children': [
                            {'id': 'new_btn', 'type': 'button', 'label': 'New Deal', 'icon': 'plus', 'role': 'tonal', 'action': 'new_deal'},
                            {'id': 'export_btn', 'type': 'button', 'label': 'Export CSV…', 'icon': 'share', 'role': 'outlined', 'action': 'export_csv'},
                            {'id': 'del_btn', 'type': 'button', 'label': 'Delete…', 'icon': 'trash', 'role': 'outlined', 'destructive': True, 'action': 'delete_deal', 'enabled': '$has_selection'},
                        ],
                    },
                    {
                        'id': 'deal_form',
                        'type': 'form',
                        'title': 'Deal Details',
                        'submit_label': 'Save Deal',
                        'action': 'save_deal',
                        'fields': [
                            {'key': 'company', 'label': 'Company', 'required': True, 'remedy': 'Enter a company or account name.'},
                            {'key': 'contact', 'label': 'Contact Name', 'required': False},
                            {'key': 'email', 'label': 'Email', 'required': False},
                            {'key': 'amount', 'label': 'Value ($)', 'required': True, 'remedy': 'Enter a non-negative amount.'},
                            {'key': 'stage', 'label': 'Stage (Lead, Active, Won)', 'required': True},
                        ],
                        'pairs': [['contact', 'email'], ['amount', 'stage']],
                    },
                    {
                        'id': 'deal_notes',
                        'type': 'editor',
                        'label': 'Interaction Notes',
                        'value': '$notes',
                        'placeholder': 'Call notes, next steps, follow-up dates…',
                        'change_action': 'notes_changed',
                    },
                ],
            },
        },
    }
    source_py = '''import csv
import io
from datetime import date
from lumen import App

app = App()
STAGES = ("Lead", "Active", "Won")


def _ensure_schema(ctx):
    ctx.db.exec("""
        CREATE TABLE IF NOT EXISTS deals (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            company TEXT NOT NULL,
            contact TEXT DEFAULT '',
            email TEXT DEFAULT '',
            amount REAL DEFAULT 0,
            stage TEXT DEFAULT 'Lead',
            notes TEXT DEFAULT '',
            updated TEXT DEFAULT ''
        )
    """)
    if ctx.db.query("SELECT COUNT(*) AS c FROM deals")[0]["c"] == 0:
        today = date.today().isoformat()
        seeds = [
            ("Northwind Harbor", "Maya Chen", "maya@northwind.example", 14500.0, "Active", "Proposal sent for annual hosting.", today),
            ("Cedar & Co.", "Liam Brooks", "liam@cedar.example", 6800.0, "Lead", "Discovery call scheduled next week.", today),
            ("Kestrel Labs", "Nora Patel", "nora@kestrel.example", 22000.0, "Won", "Signed 12-month support agreement.", today),
        ]
        for row in seeds:
            ctx.db.exec(
                "INSERT INTO deals (company, contact, email, amount, stage, notes, updated) VALUES (?, ?, ?, ?, ?, ?, ?)",
                row,
            )


def _refresh(ctx, pick=""):
    _ensure_schema(ctx)
    all_deals = ctx.db.query("SELECT * FROM deals ORDER BY id DESC")
    stage_totals = {s: 0.0 for s in STAGES}
    open_total = 0.0
    for d in all_deals:
        st = d["stage"] if d["stage"] in stage_totals else "Lead"
        amt = float(d["amount"] or 0.0)
        stage_totals[st] += amt
        if st != "Won":
            open_total += amt
    flt = ctx.state.get("stage_filter", "All")
    q = str(ctx.state.get("query", "")).strip().casefold()
    rows = []
    for d in all_deals:
        if flt != "All" and d["stage"] != flt:
            continue
        hay = f"{d['company']} {d['contact']} {d['email']} {d['stage']}".casefold()
        if q and q not in hay:
            continue
        rows.append({
            "key": str(d["id"]),
            "title": d["company"],
            "detail": f"{d['stage']} · ${ctx.format_number(d['amount'], 0)}",
            "icon": "contacts",
        })
    valid_keys = {r["key"] for r in rows}
    sel = pick if pick in valid_keys else (ctx.state.get("selected") if ctx.state.get("selected") in valid_keys else (rows[0]["key"] if rows else ""))
    ctx.state.update(
        rows=rows,
        selected=sel,
        has_selection=bool(sel),
        pipeline_total=f"${ctx.format_number(open_total, 0)}",
        won_total=f"${ctx.format_number(stage_totals['Won'], 0)}",
        deal_count=str(len(all_deals)),
        stage_values=[
            round(stage_totals["Lead"], 0),
            round(stage_totals["Active"], 0),
            round(stage_totals["Won"], 0),
        ],
    )
    if sel:
        _load_record(ctx, int(sel))


def _load_record(ctx, deal_id):
    found = ctx.db.query("SELECT * FROM deals WHERE id = ?", (deal_id,))
    if not found:
        return
    d = found[0]
    ctx.state.update(
        company=d["company"],
        contact=d["contact"],
        email=d["email"],
        amount=f"{float(d['amount'] or 0):.2f}",
        stage=d["stage"],
        notes=d["notes"],
    )


@app.init
def init(ctx):
    _refresh(ctx)


@app.action("set_filter")
def set_filter(ctx, args):
    ctx.state["stage_filter"] = str(args.get("value") or "All")
    _refresh(ctx)


@app.action("set_query")
def set_query(ctx, args):
    ctx.state["query"] = str(args.get("value") or "")
    _refresh(ctx)


@app.action("select_deal")
def select_deal(ctx, args):
    key = str(args.get("key") or "")
    ctx.state["selected"] = key
    ctx.state["has_selection"] = bool(key)
    if key.isdigit():
        _load_record(ctx, int(key))


@app.action("new_deal")
def new_deal(ctx, args):
    ctx.state.update(
        selected="", has_selection=False,
        company="", contact="", email="", amount="0", stage="Lead", notes="",
    )
    ctx.focus("company")


@app.action("notes_changed")
def notes_changed(ctx, args):
    ctx.state["notes"] = str(args.get("value") or "")
    sel = str(ctx.state.get("selected") or "")
    if sel.isdigit():
        ctx.db.exec("UPDATE deals SET notes = ?, updated = ? WHERE id = ?",
                    (ctx.state["notes"], date.today().isoformat(), int(sel)))


@app.action("save_deal")
def save_deal(ctx, args):
    company = str(ctx.state.get("company") or "").strip()
    if not company:
        return ctx.remedy("company", "Enter a company name.")
    try:
        amount = float(str(ctx.state.get("amount") or "0").replace(",", "").replace("$", ""))
    except ValueError:
        return ctx.remedy("amount", "Enter a numeric deal value.")
    if amount < 0:
        return ctx.remedy("amount", "Deal value cannot be negative.")
    raw_stage = str(ctx.state.get("stage") or "Lead").strip().title()
    stage = raw_stage if raw_stage in STAGES else "Lead"
    contact = str(ctx.state.get("contact") or "").strip()
    email = str(ctx.state.get("email") or "").strip()
    notes = str(ctx.state.get("notes") or "")
    sel = str(ctx.state.get("selected") or "")
    if sel.isdigit():
        ctx.db.exec(
            "UPDATE deals SET company=?, contact=?, email=?, amount=?, stage=?, notes=?, updated=? WHERE id=?",
            (company, contact, email, amount, stage, notes, date.today().isoformat(), int(sel)),
        )
        pick = sel
    else:
        cur = ctx.db.exec(
            "INSERT INTO deals (company, contact, email, amount, stage, notes, updated) VALUES (?, ?, ?, ?, ?, ?, ?)",
            (company, contact, email, amount, stage, notes, date.today().isoformat()),
        )
        pick = str(cur.lastrowid)
    _refresh(ctx, pick=pick)
    ctx.toast(f"Saved {company}")


@app.action("delete_deal")
def delete_deal(ctx, args):
    sel = str(ctx.state.get("selected") or "")
    if not sel.isdigit():
        return
    if ctx.confirm("Delete this deal?", "The record and its notes will be removed from MiniCRM.", "Delete", destructive=True):
        ctx.db.exec("DELETE FROM deals WHERE id = ?", (int(sel),))
        ctx.state["selected"] = ""
        _refresh(ctx)


@app.action("export_csv")
def export_csv(ctx, args):
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow(["company", "contact", "email", "amount", "stage", "notes", "updated"])
    for r in ctx.db.query("SELECT company, contact, email, amount, stage, notes, updated FROM deals ORDER BY id"):
        writer.writerow([r["company"], r["contact"], r["email"], r["amount"], r["stage"], r["notes"], r["updated"]])
    if ctx.save_file("minicrm-deals.csv", buf.getvalue()):
        ctx.toast("Exported deals to CSV")
'''
    return {
        'id': 'crm',
        'title': 'MiniCRM',
        'description': 'Multi-pane accounts & deals CRM with SQLite, pipeline chart and CSV export.',
        'manifest': manifest,
        'app_py': source_py,
    }


def _starter_website_builder() -> dict[str, Any]:
    manifest = {
        'app': 1,
        'name': 'PageStudio',
        'description': 'Visual 2D block website builder with live HTML preview and static export.',
        'icon': 'globe',
        'window': {'kind': 'document', 'width': 980, 'height': 640},
        'menus': [
            {'title': 'Site', 'items': [
                {'title': 'Add Section', 'action': 'add_block', 'key': 'n'},
                {'title': 'Preview in Browser', 'action': 'open_browser', 'key': 'p'},
                {'title': 'Export HTML…', 'action': 'export_html', 'key': 'e'},
            ]},
        ],
        'grants': {},
        'state': {
            'site_title': 'Cedar Studio',
            'blocks': [],
            'selected_block': 'hero',
            'block_title': 'Welcome to Cedar Studio',
            'block_body': 'Clean, fast websites built right on your desktop.',
            'html_source': '',
            'preview_url': '',
        },
        'root': {
            'id': 'studio_tabs',
            'type': 'tabs',
            'pages': [
                {
                    'id': 'design_page',
                    'title': 'Canvas',
                    'view': {
                        'id': 'design_split',
                        'type': 'split',
                        'sidebar': {
                            'id': 'block_controls',
                            'type': 'stack',
                            'axis': 'vertical',
                            'gap': 12,
                            'children': [
                                {
                                    'id': 'block_bar',
                                    'type': 'toolbar',
                                    'children': [
                                        {'id': 'add_block_btn', 'type': 'button', 'label': 'Add Block', 'icon': 'plus', 'role': 'tonal', 'action': 'add_block'},
                                        {'id': 'export_btn', 'type': 'button', 'label': 'Export HTML…', 'icon': 'share', 'role': 'primary', 'action': 'export_html'},
                                    ],
                                },
                                {
                                    'id': 'block_form',
                                    'type': 'form',
                                    'title': 'Selected Section',
                                    'submit_label': 'Update Block',
                                    'action': 'update_block',
                                    'fields': [
                                        {'key': 'site_title', 'label': 'Site Title', 'required': True},
                                        {'key': 'block_title', 'label': 'Heading', 'required': True},
                                        {'key': 'block_body', 'label': 'Copy', 'required': False},
                                    ],
                                },
                                {'id': 'remove_btn', 'type': 'button', 'label': 'Remove Section', 'icon': 'trash', 'role': 'outlined', 'destructive': True, 'action': 'remove_block'},
                            ],
                        },
                        'detail': {
                            'id': 'page_canvas',
                            'type': 'canvas',
                            'label': 'Page Layout Canvas',
                            'width': 560,
                            'height': 480,
                            'items': '$blocks',
                            'selected': '$selected_block',
                            'select_action': 'select_block',
                            'move_action': 'move_block',
                        },
                    },
                },
                {
                    'id': 'preview_page',
                    'title': 'Preview',
                    'view': {
                        'id': 'preview_stack',
                        'type': 'stack',
                        'axis': 'vertical',
                        'gap': 12,
                        'children': [
                            {
                                'id': 'preview_bar',
                                'type': 'toolbar',
                                'children': [
                                    {'id': 'browser_btn', 'type': 'button', 'label': 'Open in Browser', 'icon': 'globe', 'role': 'primary', 'action': 'open_browser'},
                                    {'id': 'export_btn_2', 'type': 'button', 'label': 'Export HTML…', 'icon': 'share', 'role': 'tonal', 'action': 'export_html'},
                                ],
                            },
                            {
                                'id': 'html_view',
                                'type': 'html_preview',
                                'label': 'Rendered HTML Preview',
                                'html': '$html_source',
                                'preview_url': '$preview_url',
                            },
                        ],
                    },
                },
                {
                    'id': 'code_page',
                    'title': 'HTML',
                    'view': {
                        'id': 'html_editor',
                        'type': 'editor',
                        'label': 'Generated HTML Source',
                        'monospace': True,
                        'value': '$html_source',
                        'change_action': 'html_edited',
                    },
                },
            ],
        },
    }
    source_py = '''import html
import json
from lumen import App

app = App()

DEFAULT_BLOCKS = [
    {"id": "hero", "kind": "round_rect", "x": 28, "y": 24, "w": 504, "h": 116,
     "title": "Welcome to Cedar Studio", "body": "Clean, fast websites built right on your desktop.", "tone": "accent"},
    {"id": "feat_a", "kind": "round_rect", "x": 28, "y": 160, "w": 242, "h": 116,
     "title": "Fast Static Output", "body": "Export one self-contained HTML file to share anywhere.", "tone": "surface"},
    {"id": "feat_b", "kind": "round_rect", "x": 290, "y": 160, "w": 242, "h": 116,
     "title": "Drag to Arrange", "body": "Move blocks visually on the canvas or nudge with arrow keys.", "tone": "surface"},
    {"id": "footer", "kind": "round_rect", "x": 28, "y": 300, "w": 504, "h": 68,
     "title": "Ready to Launch", "body": "Built with PageStudio on LumenStep.", "tone": "subtle"},
]


def _render_html(site_title, blocks):
    ordered = sorted(blocks, key=lambda b: (b.get("y", 0), b.get("x", 0)))
    sections = []
    for b in ordered:
        bg = "#4263EB" if b.get("tone") == "accent" else ("#EEF2F7" if b.get("tone") == "subtle" else "#FFFFFF")
        fg = "#FFFFFF" if b.get("tone") == "accent" else "#202B43"
        sections.append(
            f'<section style="background:{bg};color:{fg};padding:24px;border-radius:12px;margin:16px 0;border:1px solid #CBD2E0">'
            f'<h2 style="margin:0 0 8px 0">{html.escape(str(b.get("title", "")))}</h2>'
            f'<p style="margin:0;opacity:0.9">{html.escape(str(b.get("body", "")))}</p></section>'
        )
    return (
        "<!doctype html>\\n<html><head><meta charset=\\"utf-8\\">"
        f"<title>{html.escape(site_title)}</title></head>"
        '<body style="font-family:sans-serif;max-width:760px;margin:32px auto;padding:0 16px;background:#F6F8FC;color:#202B43">'
        f'<header style="margin-bottom:24px"><h1>{html.escape(site_title)}</h1></header>'
        + "\\n".join(sections)
        + "</body></html>\\n"
    )


def _save_blocks(ctx, blocks):
    path = ctx.storage / "blocks.json"
    path.write_text(json.dumps(blocks, indent=2), encoding="utf-8")


def _load_blocks(ctx):
    path = ctx.storage / "blocks.json"
    if path.exists():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, list) and data:
                return data
        except (OSError, ValueError):
            pass
    return [dict(b) for b in DEFAULT_BLOCKS]


def _sync(ctx, blocks, selected=None):
    sel = selected if selected is not None else ctx.state.get("selected_block", "")
    ids = {b["id"] for b in blocks}
    if sel not in ids:
        sel = blocks[0]["id"] if blocks else ""
    active = next((b for b in blocks if b["id"] == sel), None)
    rendered = _render_html(str(ctx.state.get("site_title") or "My Site"), blocks)
    _save_blocks(ctx, blocks)
    ctx.state.update(
        blocks=blocks,
        selected_block=sel,
        block_title=active["title"] if active else "",
        block_body=active["body"] if active else "",
        html_source=rendered,
    )


@app.init
def init(ctx):
    blocks = _load_blocks(ctx)
    _sync(ctx, blocks)


@app.action("select_block")
def select_block(ctx, args):
    bid = str(args.get("id") or "")
    blocks = list(ctx.state.get("blocks") or [])
    _sync(ctx, blocks, selected=bid)


@app.action("move_block")
def move_block(ctx, args):
    bid = str(args.get("id") or "")
    blocks = [dict(b) for b in (ctx.state.get("blocks") or [])]
    for b in blocks:
        if b["id"] == bid:
            b["x"] = max(8, min(480, int(round(float(args.get("x", b["x"]))))))
            b["y"] = max(8, min(420, int(round(float(args.get("y", b["y"]))))))
    _sync(ctx, blocks, selected=bid)


@app.action("update_block")
def update_block(ctx, args):
    bid = str(ctx.state.get("selected_block") or "")
    blocks = [dict(b) for b in (ctx.state.get("blocks") or [])]
    for b in blocks:
        if b["id"] == bid:
            b["title"] = str(ctx.state.get("block_title") or b["title"])
            b["body"] = str(ctx.state.get("block_body") or "")
    _sync(ctx, blocks, selected=bid)
    ctx.toast("Updated section")


@app.action("add_block")
def add_block(ctx, args):
    blocks = [dict(b) for b in (ctx.state.get("blocks") or [])]
    new_id = f"sec_{len(blocks) + 1}"
    y = min(380, 24 + len(blocks) * 76)
    blocks.append({
        "id": new_id, "kind": "round_rect", "x": 28, "y": y, "w": 504, "h": 84,
        "title": f"Section {len(blocks) + 1}", "body": "Edit this heading and copy on the left.", "tone": "surface",
    })
    _sync(ctx, blocks, selected=new_id)


@app.action("remove_block")
def remove_block(ctx, args):
    bid = str(ctx.state.get("selected_block") or "")
    blocks = [dict(b) for b in (ctx.state.get("blocks") or []) if b["id"] != bid]
    if not blocks:
        return ctx.toast("Keep at least one section.")
    _sync(ctx, blocks, selected=blocks[0]["id"])


@app.action("html_edited")
def html_edited(ctx, args):
    ctx.state["html_source"] = str(args.get("value") or "")


@app.action("open_browser")
def open_browser(ctx, args):
    url = ctx.serve_static_preview({"index.html": ctx.state.get("html_source") or ""})
    ctx.state["preview_url"] = url
    ctx.open_url(url)
    ctx.toast(f"Preview running at {url}")


@app.action("export_html")
def export_html(ctx, args):
    if ctx.save_file("index.html", str(ctx.state.get("html_source") or "")):
        ctx.toast("Exported static HTML page")
'''
    return {
        'id': 'website_builder',
        'title': 'PageStudio',
        'description': 'Interactive 2D canvas website builder with live HTML preview & static export.',
        'manifest': manifest,
        'app_py': source_py,
    }


def _starter_tracker() -> dict[str, Any]:
    manifest = {
        'app': 1,
        'name': 'FillUp',
        'description': 'Log fill-ups, calculate MPG and chart fuel efficiency with SQLite.',
        'icon': 'gauge',
        'window': {'kind': 'document', 'width': 860, 'height': 560},
        'menus': [
            {'title': 'Log', 'items': [
                {'title': 'Export CSV…', 'action': 'export_csv', 'key': 'e'},
                {'title': 'Delete Selected…', 'action': 'delete_selected', 'key': 'backspace', 'enabled': '$has_selection'},
            ]},
        ],
        'grants': {},
        'state': {
            'rows': [], 'selected': '', 'has_selection': False,
            'mpg_series': [], 'avg_mpg': '—', 'total_spent': '$0.00',
            'odo': '', 'gallons': '', 'price': '',
        },
        'root': {
            'id': 'main_split',
            'type': 'split',
            'sidebar': {
                'id': 'entry_pane',
                'type': 'form',
                'title': 'New Fill-Up',
                'submit_label': 'Add Fill-Up',
                'action': 'add_entry',
                'fields': [
                    {'key': 'odo', 'label': 'Odometer (mi)', 'required': True, 'remedy': 'Enter miles greater than the last fill-up.'},
                    {'key': 'gallons', 'label': 'Gallons', 'required': True, 'remedy': 'Enter gallons above 0.'},
                    {'key': 'price', 'label': 'Total Cost ($)', 'required': True, 'remedy': 'Enter a dollar amount.'},
                ],
                'pairs': [['gallons', 'price']],
            },
            'detail': {
                'id': 'right_col',
                'type': 'stack',
                'axis': 'vertical',
                'gap': 16,
                'children': [
                    {
                        'id': 'stats_row',
                        'type': 'stack',
                        'axis': 'horizontal',
                        'gap': 12,
                        'children': [
                            {'id': 'stat_mpg', 'type': 'stat', 'label': 'Average MPG', 'value': '$avg_mpg'},
                            {'id': 'stat_cost', 'type': 'stat', 'label': 'Total Spent', 'value': '$total_spent'},
                            {'id': 'del_btn', 'type': 'button', 'label': 'Delete…', 'role': 'outlined', 'destructive': True, 'action': 'delete_selected', 'enabled': '$has_selection'},
                        ],
                    },
                    {'id': 'mpg_chart', 'type': 'chart', 'label': 'Miles per Gallon (latest 24)', 'unit': 'MPG', 'values': '$mpg_series', 'style': 'area'},
                    {
                        'id': 'history_table',
                        'type': 'table',
                        'label': 'Fill-Up History',
                        'rows': '$rows',
                        'selected': '$selected',
                        'select_action': 'select_row',
                        'columns': [
                            {'key': 'day', 'label': 'Date'},
                            {'key': 'odo', 'label': 'Odometer'},
                            {'key': 'gallons', 'label': 'Gal'},
                            {'key': 'mpg', 'label': 'MPG'},
                            {'key': 'cost', 'label': 'Cost'},
                        ],
                    },
                ],
            },
        },
    }
    source_py = '''import csv
import io
from datetime import date
from lumen import App

app = App()


def _refresh(ctx, selected=""):
    ctx.db.exec("""CREATE TABLE IF NOT EXISTS fills (
        id INTEGER PRIMARY KEY, day TEXT, odo REAL, gallons REAL, cost REAL)""")
    raw = ctx.db.query("SELECT * FROM fills ORDER BY odo ASC")
    if not raw:
        ctx.db.exec("INSERT INTO fills (day, odo, gallons, cost) VALUES (?, ?, ?, ?)", ("2026-12-01", 41200, 11.4, 38.76))
        ctx.db.exec("INSERT INTO fills (day, odo, gallons, cost) VALUES (?, ?, ?, ?)", ("2026-12-10", 41562, 11.2, 37.90))
        ctx.db.exec("INSERT INTO fills (day, odo, gallons, cost) VALUES (?, ?, ?, ?)", ("2026-12-20", 41940, 11.0, 36.85))
        raw = ctx.db.query("SELECT * FROM fills ORDER BY odo ASC")
    rows, series, total_cost = [], [], 0.0
    prev_odo = None
    for r in raw:
        mpg = (r["odo"] - prev_odo) / r["gallons"] if prev_odo is not None and r["gallons"] > 0 else None
        prev_odo = r["odo"]
        total_cost += r["cost"]
        if mpg is not None and mpg > 0:
            series.append(round(mpg, 1))
        rows.append({
            "key": str(r["id"]),
            "day": ctx.format_date(r["day"]),
            "odo": ctx.format_number(r["odo"], 0),
            "gallons": ctx.format_number(r["gallons"], 2),
            "mpg": ctx.format_number(mpg, 1) if mpg else "—",
            "cost": f"${ctx.format_number(r['cost'], 2)}",
        })
    rows.reverse()
    keys = {r["key"] for r in rows}
    sel = selected if selected in keys else (rows[0]["key"] if rows else "")
    avg = f"{ctx.format_number(sum(series) / len(series), 1)} MPG" if series else "—"
    ctx.state.update(
        rows=rows, selected=sel, has_selection=bool(sel),
        mpg_series=series[-24:], avg_mpg=avg,
        total_spent=f"${ctx.format_number(total_cost, 2)}",
    )


@app.init
def init(ctx):
    _refresh(ctx)


@app.action("select_row")
def select_row(ctx, args):
    key = str(args.get("key") or "")
    ctx.state["selected"] = key
    ctx.state["has_selection"] = bool(key)


@app.action("add_entry")
def add_entry(ctx, args):
    try:
        odo = float(ctx.state["odo"])
        gal = float(ctx.state["gallons"])
        cost = float(ctx.state["price"])
    except ValueError:
        return ctx.remedy("odo", "Enter valid numbers for odometer, gallons, and cost.")
    last = ctx.db.query("SELECT MAX(odo) AS m FROM fills")[0]["m"]
    if gal <= 0 or cost < 0 or (last is not None and odo <= last):
        return ctx.remedy("odo", f"Odometer must exceed {ctx.format_number(last or 0, 0)} mi.")
    cur = ctx.db.exec(
        "INSERT INTO fills (day, odo, gallons, cost) VALUES (?, ?, ?, ?)",
        (date.today().isoformat(), odo, gal, cost),
    )
    ctx.state.update(odo="", gallons="", price="")
    _refresh(ctx, selected=str(cur.lastrowid))
    ctx.focus("odo")


@app.action("delete_selected")
def delete_selected(ctx, args):
    sel = str(ctx.state.get("selected") or "")
    if sel.isdigit() and ctx.confirm("Delete this fill-up?", "MPG figures for the following entry will recalculate.", "Delete"):
        ctx.db.exec("DELETE FROM fills WHERE id = ?", (int(sel),))
        _refresh(ctx)


@app.action("export_csv")
def export_csv(ctx, args):
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow(["day", "odometer", "gallons", "cost"])
    for r in ctx.db.query("SELECT day, odo, gallons, cost FROM fills ORDER BY odo ASC"):
        writer.writerow([r["day"], r["odo"], r["gallons"], r["cost"]])
    ctx.save_file("fillups.csv", buf.getvalue())
'''
    return {
        'id': 'tracker',
        'title': 'FillUp',
        'description': 'Multi-pane SQLite fuel, mileage & MPG chart tracker with CSV export.',
        'manifest': manifest,
        'app_py': source_py,
    }


def _starter_csv_tool() -> dict[str, Any]:
    manifest = {
        'app': 1,
        'name': 'CleanCSV',
        'description': 'Open any CSV, trim whitespace, drop duplicates, filter live and save.',
        'icon': 'table',
        'window': {'kind': 'utility', 'width': 780, 'height': 520},
        'menus': [
            {'title': 'File', 'items': [
                {'title': 'Open CSV…', 'action': 'open_csv', 'key': 'o'},
                {'title': 'Save Cleaned CSV…', 'action': 'save_csv', 'key': 's', 'enabled': '$has_rows'},
            ]},
        ],
        'grants': {},
        'state': {
            'summary': 'Open a CSV file to trim whitespace, drop blank rows and remove duplicates.',
            'query': '', 'dedupe_col': 'All columns', 'col_choices': ['All columns'],
            'columns': [{'key': 'c0', 'label': 'Preview'}], 'preview_rows': [], 'has_rows': False,
        },
        'root': {
            'id': 'page',
            'type': 'stack',
            'axis': 'vertical',
            'gap': 12,
            'children': [
                {
                    'id': 'bar',
                    'type': 'toolbar',
                    'children': [
                        {'id': 'open_btn', 'type': 'button', 'label': 'Open CSV…', 'icon': 'folder', 'role': 'tonal', 'action': 'open_csv'},
                        {'id': 'dedupe_pick', 'type': 'choice', 'label': 'Deduplicate by', 'value': '$dedupe_col', 'options': '$col_choices', 'change_action': 'recompute'},
                        {'id': 'filter_box', 'type': 'search', 'label': 'Filter rows', 'value': '$query', 'placeholder': 'Filter preview…', 'change_action': 'filter_rows'},
                        {'id': 'save_btn', 'type': 'button', 'label': 'Save Cleaned…', 'role': 'primary', 'action': 'save_csv', 'enabled': '$has_rows'},
                    ],
                },
                {'id': 'status_line', 'type': 'text', 'text': '$summary', 'role': 'metadata'},
                {'id': 'grid', 'type': 'table', 'label': 'CSV Preview Table', 'columns': '$columns', 'rows': '$preview_rows'},
            ],
        },
    }
    source_py = '''import csv
import io
from lumen import App

app = App()
RAW_HEADERS = []
RAW_ROWS = []
CLEAN_ROWS = []


def _apply(ctx):
    col_name = ctx.state["dedupe_col"]
    idx = RAW_HEADERS.index(col_name) if col_name in RAW_HEADERS else None
    seen, kept = set(), []
    for i, row in enumerate(RAW_ROWS):
        if i % 2000 == 0 and len(RAW_ROWS) >= 2000:
            ctx.progress("Cleaning rows…", i, len(RAW_ROWS))
        trimmed = [" ".join(cell.split()) for cell in row]
        if not any(trimmed):
            continue
        sig = (trimmed[idx].casefold(),) if idx is not None and idx < len(trimmed) else tuple(c.casefold() for c in trimmed)
        if sig not in seen:
            seen.add(sig)
            kept.append(trimmed)
    CLEAN_ROWS[:] = kept
    removed = len(RAW_ROWS) - len(CLEAN_ROWS)
    ctx.state["has_rows"] = bool(CLEAN_ROWS)
    ctx.state["summary"] = (
        f"{ctx.format_number(len(CLEAN_ROWS), 0)} clean rows ready "
        f"({ctx.format_number(removed, 0)} duplicate or blank rows removed)."
    )
    _filter_preview(ctx)


def _filter_preview(ctx):
    q = str(ctx.state.get("query") or "").strip().casefold()
    shown = []
    for idx, r in enumerate(CLEAN_ROWS):
        if q and not any(q in cell.casefold() for cell in r):
            continue
        entry = {"key": str(idx)}
        for c_i, val in enumerate(r[:8]):
            entry[f"c{c_i}"] = val
        shown.append(entry)
        if len(shown) >= 200:
            break
    ctx.state["preview_rows"] = shown


@app.action("open_csv")
def open_csv(ctx, args):
    opened = ctx.open_file(types=["csv", "tsv", "txt"])
    if not opened:
        return
    with opened as f:
        reader = list(csv.reader(io.TextIOWrapper(f, encoding="utf-8-sig", errors="replace")))
    if not reader:
        ctx.state["summary"] = "That CSV file was empty."
        return
    RAW_HEADERS[:] = [h.strip() or f"Column {i + 1}" for i, h in enumerate(reader[0])]
    RAW_ROWS[:] = reader[1:]
    ctx.state["columns"] = [{"key": f"c{i}", "label": h} for i, h in enumerate(RAW_HEADERS[:8])]
    ctx.state["col_choices"] = ["All columns", *RAW_HEADERS]
    ctx.state["dedupe_col"] = "All columns"
    _apply(ctx)


@app.action("recompute")
def recompute(ctx, args):
    ctx.state["dedupe_col"] = str(args.get("value") or "All columns")
    if RAW_HEADERS:
        _apply(ctx)


@app.action("filter_rows")
def filter_rows(ctx, args):
    ctx.state["query"] = str(args.get("value") or "")
    _filter_preview(ctx)


@app.action("save_csv")
def save_csv(ctx, args):
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow(RAW_HEADERS)
    writer.writerows(CLEAN_ROWS)
    if ctx.save_file("cleaned.csv", buf.getvalue()):
        ctx.toast("Saved cleaned CSV")
'''
    return {
        'id': 'csv_tool',
        'title': 'CleanCSV',
        'description': 'Batch CSV whitespace trimmer, deduplicator and search tool via Open/Save.',
        'manifest': manifest,
        'app_py': source_py,
    }


def _starter_field_slips() -> dict[str, Any]:
    manifest = {
        'app': 1,
        'name': 'FieldSlips',
        'description': 'Scan receipts with offline OCR, transcribe voice memos and send to Notes.',
        'icon': 'notes',
        'window': {'kind': 'document', 'width': 820, 'height': 540},
        'menus': [
            {'title': 'Capture', 'items': [
                {'title': 'Scan Image or Receipt (OCR)…', 'action': 'import_image', 'key': 'i'},
                {'title': 'Transcribe Voice Memo…', 'action': 'import_audio', 'key': 't'},
                {'title': 'Send Slip to Notes', 'action': 'send_notes', 'key': 'n', 'enabled': '$has_current'},
                {'title': 'Delete Slip…', 'action': 'delete_slip', 'key': 'backspace', 'enabled': '$has_current'},
            ]},
        ],
        'grants': {},
        'state': {'articles': [], 'selected': '', 'has_current': False},
        'root': {
            'id': 'page',
            'type': 'stack',
            'axis': 'vertical',
            'gap': 8,
            'children': [
                {
                    'id': 'bar',
                    'type': 'toolbar',
                    'children': [
                        {'id': 'ocr_btn', 'type': 'button', 'label': 'Scan Image…', 'icon': 'camera', 'role': 'tonal', 'action': 'import_image'},
                        {'id': 'wav_btn', 'type': 'button', 'label': 'Transcribe Audio…', 'icon': 'mic', 'role': 'tonal', 'action': 'import_audio'},
                        {'id': 'notes_btn', 'type': 'button', 'label': 'Send to Notes', 'icon': 'share', 'role': 'primary', 'action': 'send_notes', 'enabled': '$has_current'},
                    ],
                },
                {
                    'id': 'slips_reader',
                    'type': 'reader',
                    'label': 'Captured Slips Reader',
                    'title': 'Captured Slips',
                    'articles': '$articles',
                    'selected': '$selected',
                    'select_action': 'select_slip',
                },
            ],
        },
    }
    source_py = '''from datetime import datetime
from lumen import App

app = App()


def _reload(ctx, pick=""):
    ctx.db.exec("""CREATE TABLE IF NOT EXISTS slips (
        id INTEGER PRIMARY KEY, kind TEXT, title TEXT, body TEXT, created TEXT)""")
    rows = ctx.db.query("SELECT * FROM slips ORDER BY id DESC")
    articles = [
        {"key": str(r["id"]), "title": f"{r['title']} · {r['kind']}", "body": r["body"]}
        for r in rows
    ]
    keys = {a["key"] for a in articles}
    sel = pick if pick in keys else (articles[0]["key"] if articles else "")
    ctx.state.update(articles=articles, selected=sel, has_current=bool(sel))


@app.init
def init(ctx):
    _reload(ctx)


@app.action("select_slip")
def select_slip(ctx, args):
    key = str(args.get("key") or "")
    ctx.state["selected"] = key
    ctx.state["has_current"] = bool(key)


@app.action("import_image")
def import_image(ctx, args):
    opened = ctx.open_file(types=["png", "jpg", "jpeg", "webp"])
    if not opened:
        return
    ctx.progress("Recognizing text on this device…")
    with opened as f:
        text = ctx.ocr(f.read()).strip()
    if not text:
        return ctx.toast("No readable text found in that image.")
    first = text.splitlines()[0][:40]
    cur = ctx.db.exec(
        "INSERT INTO slips (kind, title, body, created) VALUES (?, ?, ?, ?)",
        ("OCR", first, text, datetime.now().isoformat()),
    )
    _reload(ctx, pick=str(cur.lastrowid))


@app.action("import_audio")
def import_audio(ctx, args):
    opened = ctx.open_file(types=["wav", "mp3", "m4a", "ogg"])
    if not opened:
        return
    ctx.progress("Transcribing offline with Whisper…")
    with opened as f:
        transcript = ctx.transcribe(f).strip()
    if not transcript:
        return ctx.toast("No speech detected in recording.")
    title = " ".join(transcript.split()[:6])[:40]
    cur = ctx.db.exec(
        "INSERT INTO slips (kind, title, body, created) VALUES (?, ?, ?, ?)",
        ("Voice", title, transcript, datetime.now().isoformat()),
    )
    _reload(ctx, pick=str(cur.lastrowid))


@app.action("send_notes")
def send_notes(ctx, args):
    sel = str(ctx.state.get("selected") or "")
    if not sel.isdigit():
        return
    row = ctx.db.query("SELECT title, body FROM slips WHERE id = ?", (int(sel),))
    if row:
        ctx.send_to_notes(row[0]["title"], row[0]["body"])


@app.action("delete_slip")
def delete_slip(ctx, args):
    sel = str(ctx.state.get("selected") or "")
    if sel.isdigit() and ctx.confirm("Delete this captured slip?", "Saved copies in Notes are not affected.", "Delete"):
        ctx.db.exec("DELETE FROM slips WHERE id = ?", (int(sel),))
        _reload(ctx)
'''
    return {
        'id': 'field_slips',
        'title': 'FieldSlips',
        'description': 'Offline receipt OCR & voice memo reader with SQLite & Send to Notes.',
        'manifest': manifest,
        'app_py': source_py,
    }


def _starter_blank() -> dict[str, Any]:
    manifest = {
        'app': 1,
        'name': 'Blank App',
        'description': 'Empty starting canvas ready for AI prompts, Inspector, or Code.',
        'icon': 'sparkles',
        'window': {'kind': 'document', 'width': 820, 'height': 560},
        'menus': [],
        'grants': {},
        'state': {'status': 'Describe what you want to build in App Builder.'},
        'root': {
            'id': 'root',
            'type': 'stack',
            'axis': 'vertical',
            'gap': 12,
            'children': [
                {'id': 'heading', 'type': 'text', 'text': 'New Personal App', 'role': 'title'},
                {'id': 'status', 'type': 'text', 'text': '$status', 'tone': 'secondary'},
            ],
        },
    }
    source_py = '''from lumen import App

app = App()


@app.init
def init(ctx):
    pass
'''
    return {
        'id': 'blank',
        'title': 'Blank App',
        'description': 'Start from an empty canvas and describe your app in plain English.',
        'manifest': manifest,
        'app_py': source_py,
    }


def starter_templates() -> list[dict[str, Any]]:
    return [_starter_crm(), _starter_website_builder(), _starter_tracker(), _starter_csv_tool(), _starter_field_slips(), _starter_blank()]


def get_starter_template(template_id: str) -> dict[str, Any]:
    key = str(template_id or '').strip().lower()
    aliases = {'crm': 'crm', 'minicrm': 'crm', 'website': 'website_builder', 'website_builder': 'website_builder',
               'pagestudio': 'website_builder', 'fillup': 'tracker', 'tracker': 'tracker',
               'csv': 'csv_tool', 'csv_tool': 'csv_tool', 'cleancsv': 'csv_tool',
               'fieldslips': 'field_slips', 'field_slips': 'field_slips', 'ocr': 'field_slips',
               'blank': 'blank', 'empty': 'blank'}
    target = aliases.get(key, key)
    for tpl in starter_templates():
        if tpl['id'] == target:
            return deepcopy(tpl)
    raise ValueError(f'Unknown template "{template_id}". Choose from: {", ".join(t["id"] for t in starter_templates())}.')


def create_personal_app(
    name: str,
    *,
    template_id: str = 'tracker',
    manifest: dict[str, Any] | None = None,
    source_py: str | None = None,
    root: Path | None = None,
    overwrite: bool = False,
) -> dict[str, Any]:
    folder_name = safe_folder_name(name)
    base = apps_root() if root is None else Path(root)
    base.mkdir(parents=True, exist_ok=True)
    app_dir = base / folder_name
    if app_dir.exists() and not overwrite:
        raise FileExistsError(f'An app named "{folder_name}" already exists in {base}.')
    if manifest is None or source_py is None:
        tpl = get_starter_template(template_id)
        if manifest is None:
            manifest = tpl['manifest']
            manifest['name'] = folder_name
        if source_py is None:
            source_py = tpl['app_py']
    else:
        manifest = deepcopy(manifest)
        manifest['name'] = folder_name

    report = validate_personal_app(manifest, source_py, origin='local')
    if not report['ok']:
        first = report['errors'][0]
        raise ValueError(f'{first.get("path", "app")}: {first.get("error", "Invalid app")}')

    app_dir.mkdir(parents=True, exist_ok=True)
    data_dir = app_dir / 'data'
    data_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(data_dir, 0o700)
    (app_dir / 'assets').mkdir(parents=True, exist_ok=True)

    _atomic_write_text(app_dir / 'app.json', json.dumps(manifest, indent=2) + '\n', mode=0o644)
    _atomic_write_text(app_dir / 'app.py', source_py, mode=0o644)
    mark_local_app(app_dir, grants=manifest.get('grants') or {})
    slug = slugify_app_name(folder_name)
    return {
        'ok': True,
        'name': folder_name,
        'slug': slug,
        'app_id': app_id_for_slug(slug),
        'desktop_id': desktop_id_for_slug(slug),
        'path': str(app_dir.resolve()),
        'origin': 'local',
        'validation': report,
    }


def list_personal_apps(root: Path | None = None) -> list[dict[str, Any]]:
    base = apps_root() if root is None else Path(root)
    if not base.is_dir():
        return []
    found: list[dict[str, Any]] = []
    for entry in sorted(base.iterdir(), key=lambda p: p.name.casefold()):
        if not entry.is_dir() or entry.is_symlink():
            continue
        mpath = entry / 'app.json'
        if not mpath.is_file() or mpath.is_symlink():
            continue
        try:
            manifest = json.loads(mpath.read_text(encoding='utf-8'))
            if not isinstance(manifest, dict) or manifest.get('app') != 1:
                continue
        except (OSError, ValueError):
            continue
        slug = slugify_app_name(entry.name)
        grants = get_app_grants(entry)
        found.append({
            'name': str(manifest.get('name') or entry.name),
            'folder': entry.name,
            'slug': slug,
            'app_id': app_id_for_slug(slug),
            'desktop_id': desktop_id_for_slug(slug),
            'description': str(manifest.get('description') or ''),
            'icon': str(manifest.get('icon') or 'box'),
            'accent': str(manifest.get('accent') or 'default'),
            'path': str(entry.resolve()),
            'origin': grants['origin'],
            'origin_kind': grants.get('origin_kind', grants['origin']),
            'pinned': is_app_pinned_to_dock(entry),
            'hosts': grants['hosts'],
            'has_data': (entry / 'data' / 'app.sqlite3').is_file(),
        })
    return found


def export_lumenapp(app_dir_or_name: str | Path, dest_path: str | Path, *, root: Path | None = None) -> dict[str, Any]:
    """Export app.json + app.py + assets/ into a shareable `.lumenapp` bundle, stripping all user data."""
    app_dir = resolve_app_dir(app_dir_or_name, root=root)
    mpath = app_dir / 'app.json'
    pypath = app_dir / 'app.py'
    if not mpath.is_file() or not pypath.is_file():
        raise FileNotFoundError(f'Not a personal app folder: {app_dir}')
    manifest = json.loads(mpath.read_text(encoding='utf-8'))
    source_py = pypath.read_text(encoding='utf-8')
    # Strip any local runtime/trust keys before sharing.
    cleaned = deepcopy(manifest)
    cleaned.pop('origin', None)
    cleaned.pop('trust', None)
    cleaned.pop('local_path', None)
    if isinstance(cleaned.get('grants'), dict):
        cleaned['grants'] = {'hosts': _clean_hosts(cleaned['grants'].get('hosts'))}

    assets: dict[str, str] = {}
    assets_dir = app_dir / 'assets'
    total_asset_bytes = 0
    if assets_dir.is_dir() and not assets_dir.is_symlink():
        for file_path in sorted(assets_dir.rglob('*')):
            if file_path.is_symlink() or not file_path.is_file():
                continue
            rel = file_path.relative_to(assets_dir)
            if any(part in EXCLUDED_EXPORT_NAMES for part in rel.parts):
                continue
            if rel.name.lower().endswith(EXCLUDED_EXPORT_SUFFIXES):
                continue
            data = file_path.read_bytes()
            if len(data) > MAX_ASSET_BYTES or total_asset_bytes + len(data) > MAX_ASSETS_TOTAL_BYTES:
                continue
            total_asset_bytes += len(data)
            assets[rel.as_posix()] = base64.b64encode(data).decode('ascii')

    archive = {
        'format': FORMAT_TAG,
        'name': str(cleaned.get('name') or app_dir.name),
        'manifest': cleaned,
        'app_py': source_py,
        'assets': assets,
    }
    raw = (json.dumps(archive, indent=2) + '\n').encode('utf-8')
    if len(raw) > MAX_BUNDLE_BYTES:
        raise ValueError('Bundle exceeds maximum share size (24 MiB).')
    dest = Path(dest_path).expanduser()
    if dest.suffix.lower() != '.lumenapp':
        dest = dest.with_suffix('.lumenapp')
    _atomic_write_bytes(dest, raw, mode=0o644)
    return {
        'ok': True,
        'path': str(dest.resolve()),
        'name': archive['name'],
        'size_bytes': len(raw),
        'asset_count': len(assets),
        'data_stripped': True,
    }


def inspect_lumenapp(bundle_path: str | Path) -> dict[str, Any]:
    """Validate and inspect a `.lumenapp` archive without executing or installing it."""
    path = Path(bundle_path).expanduser()
    if not path.is_file() or path.is_symlink():
        raise FileNotFoundError(f'App bundle not found: {path}')
    if path.stat().st_size > MAX_BUNDLE_BYTES:
        raise ValueError('App bundle is too large.')
    archive = json.loads(path.read_text(encoding='utf-8'))
    if not isinstance(archive, dict) or archive.get('format') != FORMAT_TAG:
        raise ValueError(f'Expected a {FORMAT_TAG} app bundle.')
    manifest = archive.get('manifest')
    source_py = archive.get('app_py')
    if not isinstance(manifest, dict) or not isinstance(source_py, str):
        raise ValueError('App bundle is missing manifest or app_py.')
    assets = archive.get('assets') or {}
    if not isinstance(assets, dict):
        raise ValueError('App bundle assets must be a mapping.')
    for rel_str in assets:
        rel = Path(rel_str)
        if rel.is_absolute() or '..' in rel.parts or any(p in EXCLUDED_EXPORT_NAMES for p in rel.parts):
            raise ValueError(f'Unsafe asset path in bundle: {rel_str}')
    report = validate_personal_app(manifest, source_py, origin='imported')
    caps = capabilities_for_app(manifest, source_py)
    return {
        'ok': report['ok'],
        'name': str(manifest.get('name') or archive.get('name') or path.stem),
        'description': str(manifest.get('description') or ''),
        'icon': str(manifest.get('icon') or 'box'),
        'manifest': manifest,
        'app_py': source_py,
        'asset_names': sorted(assets.keys()),
        'capabilities': caps,
        'validation': report,
    }


def install_lumenapp(
    bundle_path: str | Path,
    *,
    target_root: Path | None = None,
    allow_network: bool = False,
    allow_reminders: bool = False,
) -> dict[str, Any]:
    """Unpack a verified `.lumenapp` archive into `~/Apps/<Name>/` as an isolated imported app."""
    info = inspect_lumenapp(bundle_path)
    if not info['ok']:
        first = info['validation']['errors'][0]
        raise ValueError(f'Cannot install invalid app bundle: {first.get("error")}')
    raw_name = safe_folder_name(info['name'])
    base = apps_root() if target_root is None else Path(target_root)
    base.mkdir(parents=True, exist_ok=True)
    dest = base / raw_name
    counter = 2
    while dest.exists():
        candidate_name = f'{raw_name[:max(1, MAX_APP_NAME_LEN - len(str(counter)) - 3)]} {counter}'
        dest = base / candidate_name
        counter += 1

    archive = json.loads(Path(bundle_path).read_text(encoding='utf-8'))
    manifest = deepcopy(info['manifest'])
    manifest['name'] = dest.name
    manifest.pop('origin', None)
    manifest.pop('trust', None)
    hosts = _clean_hosts((manifest.get('grants') or {}).get('hosts') if isinstance(manifest.get('grants'), dict) else [])
    manifest['grants'] = {'hosts': hosts}

    dest.mkdir(parents=True, exist_ok=True)
    data_dir = dest / 'data'
    data_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(data_dir, 0o700)
    assets_dir = dest / 'assets'
    assets_dir.mkdir(parents=True, exist_ok=True)
    for rel_str, b64_val in (archive.get('assets') or {}).items():
        rel = Path(rel_str)
        if rel.is_absolute() or '..' in rel.parts or not isinstance(b64_val, str):
            continue
        blob = base64.b64decode(b64_val.encode('ascii'))
        out_path = assets_dir / rel
        _atomic_write_bytes(out_path, blob, mode=0o644)

    _atomic_write_text(dest / 'app.json', json.dumps(manifest, indent=2) + '\n', mode=0o644)
    _atomic_write_text(dest / 'app.py', info['app_py'], mode=0o644)
    set_app_grants(
        dest,
        {'hosts': hosts, 'allow_network': bool(allow_network), 'allow_reminders': bool(allow_reminders)},
        origin='imported',
    )
    slug = slugify_app_name(dest.name)
    return {
        'ok': True,
        'name': dest.name,
        'slug': slug,
        'app_id': app_id_for_slug(slug),
        'desktop_id': desktop_id_for_slug(slug),
        'path': str(dest.resolve()),
        'origin': 'imported',
        'allow_network': bool(allow_network),
        'allow_reminders': bool(allow_reminders),
        'capabilities': info['capabilities'],
    }
