# SPDX-License-Identifier: GPL-2.0-or-later
"""Opt-in weekly usage summary for the LumenStep project.

Off by default. While off, the shell does not load this module, starts no timers
or threads, writes no state files and makes no network connections.

When the account turns on Weekly usage summary in System Settings -> Privacy,
LumenStep counts launches of bundled first-party apps, allowlisted desktop
features and unhandled standard MIME types during the current ISO week, and
sends one compact JSON summary per week over HTTPS to telemetry.lumenstep.org.

Privacy invariants by construction:
  - No persistent user or machine identifier: each ISO week (YYYY-Www) generates
    a fresh 128-bit random week_token for deduplication, and discards the old
    token as soon as the week advances or the preference is turned off.
  - Install age is bucketed coarsely into week_1, month_1 or month_3+.
  - Third-party app names, filenames, file paths, arguments, URLs, account names
    and computer names are never recorded.
  - The most recent sent summary is saved privately (0600) under
    ~/.local/state/lumenstep/usage-pulse/last-pulse.txt so the person can review
    what goes out at any time.
"""
from __future__ import annotations

from datetime import date, datetime, timezone
import json
import os
from pathlib import Path
import platform
import re
import secrets
from tempfile import NamedTemporaryFile
import threading
import urllib.error
import urllib.parse
import urllib.request

SCHEMA_VERSION = 1
DEFAULT_PULSE_URL = 'https://telemetry.lumenstep.org/v1/pulse'
MAX_PAYLOAD_BYTES = 16 * 1024
PULSE_TIMEOUT = 8
USER_AGENT = 'lumenstep-usage-pulse/1.0'

INSTALLED_VERSION_FILE = Path('/usr/lib/lumenstep/version')
CONTAINER_VERSION_FILE = Path('/work/login/version')
REPO_VERSION_FILE = Path(__file__).resolve().parent.parent / 'login/version'

ALLOWLISTED_APPS: tuple[str, ...] = (
    'Activity Monitor',
    'App Builder',
    'Assistant',
    'Calculator',
    'Calendar',
    'Camera',
    'Chess',
    'Contacts',
    'Controls',
    'Dictionary',
    'Editor',
    'Files',
    'Fonts',
    'Install LumenStep',
    'Interface Builder',
    'Listen',
    'Lumen',
    'Mail',
    'Notes',
    'PikoPixel',
    'Preview',
    'ProjectCenter',
    'Reader',
    'Recorder',
    'Restore LumenStep',
    'Store',
    'System Settings',
    'Terminal',
    'Vienna',
    'Virtual Machines',
    'Watch',
    'Welcome',
)

ALLOWLISTED_FEATURES: tuple[str, ...] = (
    'actions',
    'assistant',
    'backups',
    'casting',
    'clipboard_history',
    'continuity',
    'demo_mode',
    'dictation',
    'file_history',
    'firewall',
    'focus_session',
    'live_captions',
    'local_models',
    'on_screen_keyboard',
    'personal_apps',
    'quick_insert',
    'recall',
    'screen_recording',
    'screenshot',
    'summon_console',
    'widgets',
    'workspaces',
)

ALLOWLISTED_INPUT_KINDS: tuple[str, ...] = (
    'keyboard',
    'mouse',
    'on_screen_keyboard',
    'pointing_stick',
    'stylus',
    'touchpad',
    'touchscreen',
    'voice_dictation',
)

ALLOWLISTED_ARCHES = frozenset({'aarch64', 'amd64', 'arm64', 'unknown', 'x86_64'})
ALLOWLISTED_INSTALL_AGES = frozenset({'week_1', 'month_1', 'month_3+'})
ALLOWLISTED_DISPLAY_COUNTS = frozenset({'1', '2', '3+'})
_APP_SET = frozenset(ALLOWLISTED_APPS)
_FEATURE_SET = frozenset(ALLOWLISTED_FEATURES)
_INPUT_KIND_SET = frozenset(ALLOWLISTED_INPUT_KINDS)

_WEEK_BUCKET_RE = re.compile(r'^\d{4}-W(?:0[1-9]|[1-4]\d|5[0-3])$')
_WEEK_TOKEN_RE = re.compile(r'^[0-9a-f]{32}$')
_VERSION_RE = re.compile(r'^[A-Za-z0-9._+-]{1,64}$')
_SCALE_RE = re.compile(r'^(\d{2,3})%$')
_STANDARD_MIME_RE = re.compile(
    r'^(?:application|audio|chemical|font|image|inode|message|model|multipart|text|video)/'
    r'[a-z0-9][a-z0-9.+-]{0,63}$'
)
_CONTROL_RE = re.compile(r'[\x00-\x1f\x7f]')
_FORBIDDEN_PATH_RE = re.compile(r'/(?:home|Users)/|/run/user/', re.IGNORECASE)

_lock = threading.RLock()


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Weekly summaries go only to the configured endpoint and never follow redirects."""

    def redirect_request(self, *_):
        return None


def _xdg_dir(env_name: str, fallback_rel: str) -> Path:
    raw = os.environ.get(env_name, '')
    if raw and os.path.isabs(raw):
        return Path(raw)
    return Path.home() / fallback_rel


def config_path() -> Path:
    override = os.environ.get('LUMEN_USAGE_PULSE_CONFIG', '')
    if override:
        return Path(override)
    return _xdg_dir('XDG_CONFIG_HOME', '.config') / 'lumenstep-usage-pulse.json'


def state_dir() -> Path:
    override = os.environ.get('LUMEN_USAGE_PULSE_STATE_DIR', '')
    if override:
        return Path(override)
    return _xdg_dir('XDG_STATE_HOME', '.local/state') / 'lumenstep' / 'usage-pulse'


def state_path() -> Path:
    return state_dir() / 'state.json'


def last_pulse_path() -> Path:
    return state_dir() / 'last-pulse.txt'


def initialized_marker_path() -> Path:
    return _xdg_dir('XDG_CONFIG_HOME', '.config') / 'lumenstep-initialized'


def _write_private_text(target: Path, content: str) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(target.parent, 0o700)
    except OSError:
        pass
    with NamedTemporaryFile('w', dir=target.parent, delete=False, encoding='utf-8') as tmp:
        try:
            os.chmod(tmp.name, 0o600)
            tmp.write(content)
            tmp.flush()
            os.replace(tmp.name, target)
        except BaseException:
            try:
                os.unlink(tmp.name)
            except OSError:
                pass
            raise


def has_preference_file() -> bool:
    """Fast startup check so opted-out sessions avoid importing or starting anything."""
    try:
        return config_path().is_file()
    except OSError:
        return False


def preferences() -> dict:
    path = config_path()
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
        if isinstance(data, dict):
            return {'enabled': bool(data.get('enabled', False))}
    except (OSError, ValueError):
        pass
    return {'enabled': False}


def is_enabled() -> bool:
    return bool(preferences().get('enabled', False))


def set_enabled(enabled: bool) -> bool:
    """Persist the account's opt-in choice atomically (0600); clear unsent counters when turned off."""
    enabled = bool(enabled)
    with _lock:
        try:
            _write_private_text(config_path(), json.dumps({'enabled': enabled}) + '\n')
        except OSError:
            return False
        if not enabled:
            try:
                state_path().unlink(missing_ok=True)
            except OSError:
                pass
        return True


def _is_live_boot() -> bool:
    try:
        import first_sign_in
        return bool(first_sign_in.is_live())
    except Exception:
        return False


def may_send() -> bool:
    """True only when this session is permitted to send a weekly summary over the network."""
    if os.environ.get('LUMEN_USAGE_PULSE_ALLOW') == '1':
        return True
    if os.environ.get('LUMEN_USAGE_PULSE_DISABLED') == '1':
        return False
    if 'LUMEN_SESSION_TEST' in os.environ:
        return False
    if 'LUMEN_PERSONAL' not in os.environ:
        return False
    if _is_live_boot():
        return False
    return True


def pulse_url() -> str:
    """Return the validated HTTPS endpoint (allowing http://127.0.0.1 only for loopback tests)."""
    raw = (os.environ.get('LUMEN_USAGE_PULSE_URL') or DEFAULT_PULSE_URL).strip()
    if not raw:
        raise ValueError('empty usage pulse URL')
    parsed = urllib.parse.urlsplit(raw)
    host = parsed.hostname or ''
    if parsed.scheme == 'https' and host:
        return raw
    if parsed.scheme == 'http' and host == '127.0.0.1':
        return raw
    raise ValueError('weekly usage summaries require HTTPS (or http://127.0.0.1 for loopback tests)')


def release_version() -> str:
    env_ver = (os.environ.get('LUMEN_SESSION_VERSION') or '').strip()
    if env_ver and _VERSION_RE.fullmatch(env_ver):
        return env_ver
    for candidate in (INSTALLED_VERSION_FILE, CONTAINER_VERSION_FILE, REPO_VERSION_FILE):
        try:
            if candidate.is_file():
                ver = candidate.read_text(encoding='utf-8').strip()
                if ver and _VERSION_RE.fullmatch(ver):
                    return ver
        except OSError:
            continue
    return 'unknown'


def machine_arch() -> str:
    raw = (platform.machine() or '').strip()
    return raw if raw in ALLOWLISTED_ARCHES else 'unknown'


def current_week_bucket(now: datetime | date | None = None) -> str:
    if now is None:
        dt = datetime.now(timezone.utc)
    elif isinstance(now, datetime):
        dt = now.astimezone(timezone.utc) if now.tzinfo else now.replace(tzinfo=timezone.utc)
    else:
        dt = now
    iso = dt.isocalendar()
    return f'{iso[0]:04d}-W{iso[1]:02d}'


def install_age_bucket(*, now_ts: float | None = None, marker: Path | None = None) -> str:
    """Bucket install age coarsely into week_1 (< 7d), month_1 (7..89d) or month_3+ (>= 90d)."""
    ref_now = datetime.now(timezone.utc).timestamp() if now_ts is None else float(now_ts)
    candidates = [marker] if marker is not None else [initialized_marker_path(), config_path()]
    for path in candidates:
        if path is None:
            continue
        try:
            mtime = path.stat().st_mtime
        except OSError:
            continue
        age_days = max(0.0, (ref_now - mtime) / 86400.0)
        if age_days < 7.0:
            return 'week_1'
        if age_days < 90.0:
            return 'month_1'
        return 'month_3+'
    return 'week_1'


def is_standard_mime(mime: str) -> bool:
    if not isinstance(mime, str) or not mime or len(mime) > 96:
        return False
    if _FORBIDDEN_PATH_RE.search(mime) or '@' in mime or ';' in mime or '\\' in mime:
        return False
    if _CONTROL_RE.search(mime):
        return False
    return bool(_STANDARD_MIME_RE.fullmatch(mime))


def _clean_count_map(raw, validator, max_entries: int = 64) -> dict[str, int]:
    if not isinstance(raw, dict):
        return {}
    out: dict[str, int] = {}
    for k, v in raw.items():
        if len(out) >= max_entries:
            break
        if isinstance(k, str) and validator(k) and type(v) is int and 1 <= v <= 100000:
            out[k] = v
    return out


def _fresh_week_state(week: str, *, last_sent_week: str = '') -> dict:
    kept_last = last_sent_week if isinstance(last_sent_week, str) and _WEEK_BUCKET_RE.fullmatch(last_sent_week) else ''
    return {
        'week_bucket': week,
        'week_token': secrets.token_hex(16),
        'last_sent_week': kept_last,
        'app_launches': {},
        'features': {},
        'input_kinds': {},
        'unhandled_mimes': {},
    }


def _load_or_rotate_state(week: str, *, persist_on_rotate: bool = True) -> dict:
    """Load current ISO week state; discard prior week_token and counters when the week advances."""
    path = state_path()
    loaded = None
    try:
        if path.is_file():
            loaded = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        loaded = None

    if isinstance(loaded, dict):
        stored_week = loaded.get('week_bucket')
        stored_token = loaded.get('week_token')
        last_sent = loaded.get('last_sent_week') if isinstance(loaded.get('last_sent_week'), str) else ''
        if stored_week == week and isinstance(stored_token, str) and _WEEK_TOKEN_RE.fullmatch(stored_token):
            return {
                'week_bucket': week,
                'week_token': stored_token,
                'last_sent_week': last_sent if _WEEK_BUCKET_RE.fullmatch(last_sent) else '',
                'app_launches': _clean_count_map(loaded.get('app_launches'), lambda k: k in _APP_SET),
                'features': _clean_count_map(loaded.get('features'), lambda k: k in _FEATURE_SET),
                'input_kinds': _clean_count_map(loaded.get('input_kinds'), lambda k: k in _INPUT_KIND_SET, 16),
                'unhandled_mimes': _clean_count_map(loaded.get('unhandled_mimes'), is_standard_mime),
            }
        fresh = _fresh_week_state(week, last_sent_week=last_sent)
    else:
        fresh = _fresh_week_state(week)

    if persist_on_rotate:
        _save_state(fresh)
    return fresh


def _save_state(state: dict) -> None:
    try:
        _write_private_text(state_path(), json.dumps(state, indent=2, sort_keys=True) + '\n')
    except OSError:
        pass


def record_app_launch(name: str, *, now: datetime | date | None = None) -> bool:
    """Count one launch of an allowlisted bundled first-party app when opted in."""
    if not isinstance(name, str) or name not in _APP_SET:
        return False
    with _lock:
        if not is_enabled():
            return False
        week = current_week_bucket(now)
        state = _load_or_rotate_state(week)
        launches = state['app_launches']
        launches[name] = min(100000, launches.get(name, 0) + 1)
        _save_state(state)
        return True


def record_feature(key: str, *, now: datetime | date | None = None) -> bool:
    """Count one use of an allowlisted desktop feature enum key when opted in."""
    if not isinstance(key, str) or key not in _FEATURE_SET:
        return False
    with _lock:
        if not is_enabled():
            return False
        week = current_week_bucket(now)
        state = _load_or_rotate_state(week)
        features = state['features']
        features[key] = min(100000, features.get(key, 0) + 1)
        _save_state(state)
        return True


def record_input_kind(kind: str, *, now: datetime | date | None = None) -> bool:
    """Count an allowlisted input device category when opted in."""
    if not isinstance(kind, str) or kind not in _INPUT_KIND_SET:
        return False
    with _lock:
        if not is_enabled():
            return False
        week = current_week_bucket(now)
        state = _load_or_rotate_state(week)
        kinds = state['input_kinds']
        kinds[kind] = min(100000, kinds.get(kind, 0) + 1)
        _save_state(state)
        return True


def record_unhandled_mime(mime: str, *, now: datetime | date | None = None) -> bool:
    """Count a standard type/subtype unhandled MIME string when opted in (never filenames or paths)."""
    if not isinstance(mime, str):
        return False
    if _FORBIDDEN_PATH_RE.search(mime) or '@' in mime or ';' in mime or '\\' in mime or _CONTROL_RE.search(mime):
        return False
    cleaned = mime.strip().lower()
    if not is_standard_mime(cleaned):
        return False
    with _lock:
        if not is_enabled():
            return False
        week = current_week_bucket(now)
        state = _load_or_rotate_state(week)
        mimes = state['unhandled_mimes']
        if cleaned not in mimes and len(mimes) >= 64:
            return False
        mimes[cleaned] = min(100000, mimes.get(cleaned, 0) + 1)
        _save_state(state)
        return True


def _normalize_scale(raw) -> str:
    if isinstance(raw, str):
        m = _SCALE_RE.fullmatch(raw.strip())
        if m:
            pct = int(m.group(1))
            if 25 <= pct <= 400:
                return f'{pct}%'
    elif isinstance(raw, (int, float)) and not isinstance(raw, bool):
        pct = round(raw * 100) if raw <= 4.0 else round(raw)
        if 25 <= pct <= 400:
            return f'{pct}%'
    return '100%'


def _normalize_display_count(raw) -> str:
    if isinstance(raw, str) and raw in ALLOWLISTED_DISPLAY_COUNTS:
        return raw
    if isinstance(raw, int) and not isinstance(raw, bool):
        if raw <= 1:
            return '1'
        if raw == 2:
            return '2'
        return '3+'
    return '1'


def _read_dark_mode_pref() -> bool:
    try:
        path = _xdg_dir('XDG_CONFIG_HOME', '.config') / 'lumenstep-appearance.json'
        if path.is_file():
            data = json.loads(path.read_text(encoding='utf-8'))
            if isinstance(data, dict):
                return data.get('mode') == 'dark'
    except (OSError, ValueError):
        pass
    return False


def _read_reduce_motion_pref() -> bool:
    try:
        import motion
        if motion.reduced():
            return True
        return bool(motion.chosen())
    except Exception:
        return False


def _detect_xwayland_installed() -> bool:
    return bool(os.environ.get('DISPLAY') or os.access('/usr/bin/Xwayland', os.X_OK))


def _contains_forbidden_string(obj) -> bool:
    if isinstance(obj, str):
        return bool(_FORBIDDEN_PATH_RE.search(obj) or '@' in obj or _CONTROL_RE.search(obj))
    if isinstance(obj, dict):
        return any(_contains_forbidden_string(k) or _contains_forbidden_string(v) for k, v in obj.items())
    if isinstance(obj, (list, tuple)):
        return any(_contains_forbidden_string(item) for item in obj)
    return False


def build_pulse_payload(
    context: dict | None = None,
    *,
    now: datetime | date | None = None,
    persist_state: bool = False,
) -> dict:
    """Assemble a scrubbed, schema-compliant weekly summary dictionary."""
    ctx = context if isinstance(context, dict) else {}
    week = current_week_bucket(now)
    with _lock:
        state = _load_or_rotate_state(week, persist_on_rotate=persist_state)

    input_kinds = dict(state['input_kinds'])
    extra_inputs = ctx.get('input_kinds')
    if isinstance(extra_inputs, dict):
        for k, v in extra_inputs.items():
            if k in _INPUT_KIND_SET and type(v) is int and v >= 1:
                input_kinds[k] = min(100000, max(input_kinds.get(k, 0), v))
    elif isinstance(extra_inputs, (list, tuple, set, frozenset)):
        for k in extra_inputs:
            if isinstance(k, str) and k in _INPUT_KIND_SET:
                input_kinds.setdefault(k, 1)

    now_ts = None
    if isinstance(now, datetime):
        dt = now.astimezone(timezone.utc) if now.tzinfo else now.replace(tzinfo=timezone.utc)
        now_ts = dt.timestamp()

    age = ctx.get('install_age_bucket')
    if age not in ALLOWLISTED_INSTALL_AGES:
        age = install_age_bucket(now_ts=now_ts)

    dark_mode = bool(ctx['dark_mode']) if 'dark_mode' in ctx else _read_dark_mode_pref()
    reduce_motion = bool(ctx['reduce_motion']) if 'reduce_motion' in ctx else _read_reduce_motion_pref()
    xwayland = bool(ctx['xwayland_installed']) if 'xwayland_installed' in ctx else _detect_xwayland_installed()

    display_count = ctx.get('display_count_bucket', ctx.get('display_count', 1))

    payload = {
        'schema_version': SCHEMA_VERSION,
        'week_bucket': week,
        'week_token': state['week_token'],
        'lumenstep_version': release_version(),
        'arch': machine_arch(),
        'install_age_bucket': age,
        'display_scale': _normalize_scale(ctx.get('display_scale', '100%')),
        'display_count_bucket': _normalize_display_count(display_count),
        'dark_mode': dark_mode,
        'reduce_motion': reduce_motion,
        'xwayland_installed': xwayland,
        'app_launches': dict(sorted(state['app_launches'].items())),
        'features': dict(sorted(state['features'].items())),
        'input_kinds': dict(sorted(input_kinds.items())),
        'unhandled_mimes': dict(sorted(state['unhandled_mimes'].items())),
    }
    if _contains_forbidden_string(payload):
        raise ValueError('scrubbed pulse payload failed zero-PII verification')
    return payload


def _format_map_summary(mapping: dict[str, int]) -> str:
    if not mapping:
        return 'none recorded this week'
    return ', '.join(f'{k} ({v})' for k, v in sorted(mapping.items()))


def _format_human_pulse(payload: dict, *, status_line: str) -> str:
    age_words = {
        'week_1': 'First week (< 7 days)',
        'month_1': 'Under 3 months (7–89 days)',
        'month_3+': '3 months or older',
    }.get(payload.get('install_age_bucket', ''), str(payload.get('install_age_bucket', 'week_1')))
    lines = [
        'LumenStep weekly usage summary',
        f'Status: {status_line}',
        f'ISO week: {payload["week_bucket"]}',
        f'Weekly deduplication token: {payload["week_token"]} (random per week, discarded next week)',
        f'LumenStep: {payload["lumenstep_version"]} ({payload["arch"]})',
        f'Install age bucket: {age_words}',
        f'Displays: {payload["display_count_bucket"]} at {payload["display_scale"]} scale',
        (
            f'Appearance: {"Dark" if payload["dark_mode"] else "Light"}'
            f' · Reduce motion: {"On" if payload["reduce_motion"] else "Off"}'
            f' · XWayland installed: {"Yes" if payload["xwayland_installed"] else "No"}'
        ),
        f'Bundled app launches: {_format_map_summary(payload["app_launches"])}',
        f'Desktop features: {_format_map_summary(payload["features"])}',
        f'Input categories: {_format_map_summary(payload["input_kinds"])}',
        f'Unhandled file types: {_format_map_summary(payload["unhandled_mimes"])}',
        'Personal data: none (no persistent ID, computer name, account name, filenames or web addresses)',
    ]
    return '\n'.join(lines) + '\n'


def maybe_send_weekly(
    context: dict | None = None,
    *,
    now: datetime | date | None = None,
) -> bool:
    """Send this ISO week's summary at most once when opted in; reset counters on 2xx."""
    with _lock:
        if not is_enabled() or not may_send():
            return False
        week = current_week_bucket(now)
        state = _load_or_rotate_state(week, persist_on_rotate=True)
        if state.get('last_sent_week') == week:
            return False
        try:
            url = pulse_url()
            payload = build_pulse_payload(context, now=now, persist_state=True)
            wire = json.dumps(payload, separators=(',', ':')).encode('utf-8')
        except ValueError:
            return False
        if len(wire) > MAX_PAYLOAD_BYTES:
            return False

        req = urllib.request.Request(
            url,
            data=wire,
            headers={
                'Content-Type': 'application/json',
                'User-Agent': USER_AGENT,
            },
            method='POST',
        )
        try:
            with urllib.request.build_opener(_NoRedirect).open(req, timeout=PULSE_TIMEOUT) as resp:
                ok = 200 <= resp.status < 300
        except urllib.error.HTTPError as err:
            err.close()
            return False
        except Exception:
            return False

        if not ok:
            return False

        day_str = (
            now.strftime('%Y-%m-%d')
            if isinstance(now, (datetime, date))
            else datetime.now(timezone.utc).strftime('%Y-%m-%d')
        )
        try:
            _write_private_text(
                last_pulse_path(),
                _format_human_pulse(payload, status_line=f'Sent on {day_str}'),
            )
        except OSError:
            pass

        state['last_sent_week'] = week
        state['app_launches'] = {}
        state['features'] = {}
        state['input_kinds'] = {}
        state['unhandled_mimes'] = {}
        _save_state(state)
        return True


def preview_pulse_text(context: dict | None = None) -> str:
    """What System Settings -> Privacy shows when the person clicks Review Weekly Summary…"""
    path = last_pulse_path()
    try:
        if path.is_file():
            saved = path.read_text(encoding='utf-8').strip()
            if saved:
                return saved + '\n'
    except OSError:
        pass

    if is_enabled():
        payload = build_pulse_payload(context, persist_state=False)
        return _format_human_pulse(payload, status_line='Current week (not sent yet)')

    sample = {
        'schema_version': SCHEMA_VERSION,
        'week_bucket': current_week_bucket(),
        'week_token': '00000000000000000000000000000000',
        'lumenstep_version': release_version(),
        'arch': machine_arch(),
        'install_age_bucket': install_age_bucket(),
        'display_scale': '100%',
        'display_count_bucket': '1',
        'dark_mode': _read_dark_mode_pref(),
        'reduce_motion': _read_reduce_motion_pref(),
        'xwayland_installed': _detect_xwayland_installed(),
        'app_launches': {'Editor': 3, 'Files': 5, 'Terminal': 4},
        'features': {'assistant': 2, 'screenshot': 1},
        'input_kinds': {'keyboard': 1, 'touchpad': 1},
        'unhandled_mimes': {},
    }
    return _format_human_pulse(
        sample,
        status_line='Example (no weekly summaries sent from this account yet)',
    )


def snapshot(context: dict | None = None) -> dict:
    return {
        'enabled': is_enabled(),
        'preview': preview_pulse_text(context),
    }
