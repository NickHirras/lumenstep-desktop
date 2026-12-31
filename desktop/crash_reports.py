# SPDX-License-Identifier: GPL-2.0-or-later
"""Opt-in crash reporting and low-rate performance tracing through Sentry.

Off by default. While off, the desktop loads no SDK, opens no network connection
and adds zero wakeups or resident memory at rest. When the account turns on
Automatic crash reports in System Settings -> Privacy, unhandled Python
exceptions and a 10% sample of desktop timing spans go to lumenstep-shell, and
fatal signal or uncaught NSException stack traces from native LumenStep apps go
to lumenstep-native.

Every event is scrubbed on this computer before leaving: computer names, account
names, home-folder paths, runtime directories, local variable dumps, email
addresses and token-shaped secrets are removed. The most recent scrubbed report
is saved privately under ~/.local/state/lumenstep/crash-reports/ so the person
can inspect what is sent at any time.
"""
from __future__ import annotations

from contextlib import contextmanager
from datetime import datetime, timezone
import getpass
import inspect
import json
import os
from pathlib import Path
import platform
import random
import re
import signal
import socket
import subprocess
import sys
from tempfile import NamedTemporaryFile
import threading
import time
import traceback
import urllib.parse
import urllib.request
import uuid

DEFAULT_SHELL_DSN = (
    'https://aa8289549b259f5dec53b32b2bbb8e6a@o4512694528442368.ingest.us.sentry.io/4512694551969792'
)
DEFAULT_NATIVE_DSN = (
    'https://46ed425c40c6c748ae7dcc5ce43eb428@o4512694528442368.ingest.us.sentry.io/4512694552035328'
)
DEFAULT_TRACES_SAMPLE_RATE = 0.1

INSTALLED_VERSION_FILE = Path('/usr/lib/lumenstep/version')
CONTAINER_VERSION_FILE = Path('/work/login/version')
REPO_VERSION_FILE = Path(__file__).resolve().parent.parent / 'login/version'
LOCAL_HOSTS = ('127.0.0.1', '::1', 'localhost')
ENVELOPE_TIMEOUT = 5
USER_AGENT = 'lumenstep-crash-reporter/1.0'

# Signals that indicate an actual program fault rather than an orderly stop or logout.
CRASH_SIGNALS = {
    signal.SIGSEGV: 'SIGSEGV',
    signal.SIGABRT: 'SIGABRT',
    signal.SIGILL: 'SIGILL',
    signal.SIGFPE: 'SIGFPE',
    getattr(signal, 'SIGBUS', 7): 'SIGBUS',
    getattr(signal, 'SIGTRAP', 5): 'SIGTRAP',
}

_EMAIL_RE = re.compile(r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b')
_SECRET_RE = re.compile(
    r'\b(?:sntry[a-z]*_[A-Za-z0-9_=-]{12,}|sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{16,}|'
    r'ya29\.[A-Za-z0-9._-]{16,}|eyJ[A-Za-z0-9_-]{12,}\.[A-Za-z0-9._-]{12,})\b'
)
_BEARER_RE = re.compile(r'(?i)\b(Bearer|token|password|passwd|secret|api[_-]?key)\s*[:=]\s*\S+')
_HOME_PATH_RE = re.compile(r'/home/[^/\s:\'")\]]+')
_RUN_USER_RE = re.compile(r'/run/user/\d+')

_NATIVE_CRASH_HEADER_RE = re.compile(r'^=== LUMEN_NATIVE_CRASH signal=(\d+)\s*(?:\(([A-Z0-9]+)\))?\s*===$')
_NATIVE_EXC_HEADER_RE = re.compile(r'^=== LUMEN_NATIVE_EXCEPTION name=([^\s=]+)\s*===$')
_GNUSTEP_EXC_RE = re.compile(r'Uncaught exception ([A-Za-z0-9_]+)')
# glibc backtrace_symbols_fd formats:
#   /path/to/bin(+0x14a20)[0x55a1b2014a20]
#   /path/to/bin(func_name+0x24)[0x55a1b2014a20]
#   /path/to/bin[0x55a1b2014a20]
_BT_LINE_RE = re.compile(
    r'^\s*(?P<module>[^\s(\[]+)(?:\((?P<symbol>[^+)]*)?(?:\+(?P<offset>0x[0-9a-fA-F]+))?\))?'
    r'\s*\[(?P<addr>0x[0-9a-fA-F]+)\]\s*$'
)

_SKIP_NATIVE_FUNCTIONS = frozenset({
    'lmCrashSignalHandler',
    'lmUncaughtExceptionHandler',
    'lmWriteBacktrace',
    '__restore_rt',
    '__sigaction',
})

_lock = threading.Lock()
_sdk_initialized = False
_hooks_installed = False
_active = False
_previous_excepthook = None
_previous_threading_hook = None


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Crash reports go to the configured Sentry ingest address or nowhere."""

    def redirect_request(self, *_):
        return None


def _xdg_dir(env_name: str, fallback_rel: str) -> Path:
    raw = os.environ.get(env_name, '')
    if raw and os.path.isabs(raw):
        return Path(raw)
    return Path.home() / fallback_rel


def config_path() -> Path:
    override = os.environ.get('LUMEN_CRASH_REPORTS_CONFIG', '')
    if override:
        return Path(override)
    return _xdg_dir('XDG_CONFIG_HOME', '.config') / 'lumenstep-crash-reports.json'


def state_dir() -> Path:
    override = os.environ.get('LUMEN_CRASH_REPORTS_STATE_DIR', '')
    if override:
        return Path(override)
    return _xdg_dir('XDG_STATE_HOME', '.local/state') / 'lumenstep' / 'crash-reports'


def last_report_path() -> Path:
    return state_dir() / 'last-report.txt'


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
    """Persist the account's opt-in preference atomically (0600) and update live reporting."""
    enabled = bool(enabled)
    path = config_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile('w', dir=path.parent, delete=False, encoding='utf-8') as tmp:
            os.chmod(tmp.name, 0o600)
            tmp.write(json.dumps({'enabled': enabled}) + '\n')
            tmp.flush()
            os.replace(tmp.name, path)
    except OSError:
        return False
    configure()
    return True


def _is_live_boot() -> bool:
    try:
        import first_sign_in
        return bool(first_sign_in.is_live())
    except Exception:
        return False


def may_send() -> bool:
    """True only when this session is allowed to transmit reports over the network."""
    if os.environ.get('LUMEN_CRASH_REPORTS_ALLOW') == '1':
        return True
    if os.environ.get('LUMEN_CRASH_REPORTS_DISABLED') == '1':
        return False
    if 'LUMEN_SESSION_TEST' in os.environ:
        return False
    if 'LUMEN_PERSONAL' not in os.environ:
        return False
    if _is_live_boot():
        return False
    return True


def shell_dsn() -> str:
    return (
        os.environ.get('LUMEN_SENTRY_SHELL_DSN')
        or os.environ.get('SENTRY_DSN')
        or DEFAULT_SHELL_DSN
    ).strip()


def native_dsn() -> str:
    return (
        os.environ.get('LUMEN_SENTRY_NATIVE_DSN')
        or DEFAULT_NATIVE_DSN
    ).strip()


def release_version() -> str:
    env_ver = (os.environ.get('LUMEN_SESSION_VERSION') or os.environ.get('SENTRY_RELEASE') or '').strip()
    if env_ver:
        return env_ver
    for candidate in (INSTALLED_VERSION_FILE, CONTAINER_VERSION_FILE, REPO_VERSION_FILE):
        try:
            if candidate.is_file():
                ver = candidate.read_text(encoding='utf-8').strip()
                if ver:
                    return ver
        except OSError:
            continue
    return 'unknown'


def environment_name() -> str:
    explicit = (os.environ.get('LUMEN_SENTRY_ENVIRONMENT') or os.environ.get('SENTRY_ENVIRONMENT') or '').strip()
    if explicit:
        return explicit
    if os.environ.get('LUMEN_INSTALLED') == '1':
        return 'installed'
    if 'LUMEN_PERSONAL' in os.environ:
        return 'personal'
    return 'development'


def traces_sample_rate() -> float:
    if not is_enabled():
        return 0.0
    raw = os.environ.get('LUMEN_SENTRY_TRACES_SAMPLE_RATE', '').strip()
    if raw:
        try:
            return max(0.0, min(1.0, float(raw)))
        except ValueError:
            pass
    return DEFAULT_TRACES_SAMPLE_RATE


def _sensitive_tokens() -> tuple[tuple[str, str], ...]:
    pairs: list[tuple[str, str]] = []
    runtime = os.environ.get('XDG_RUNTIME_DIR', '').strip()
    if runtime and len(runtime) > 1:
        pairs.append((runtime.rstrip('/'), '<runtime>'))
    lumen_run = os.environ.get('LUMEN_RUN', '').strip()
    if lumen_run and len(lumen_run) > 1:
        pairs.append((lumen_run.rstrip('/'), '<runtime>'))
    try:
        home = str(Path.home()).rstrip('/')
        if home and home != '/':
            pairs.append((home, '~'))
    except Exception:
        pass
    try:
        host = socket.gethostname().strip()
        if host and host.lower() not in ('localhost', 'ubuntu', 'debian', 'lumenstep') and len(host) >= 3:
            pairs.append((host, '<computer>'))
    except Exception:
        pass
    try:
        user = getpass.getuser().strip()
        if user and user.lower() not in ('root', 'nobody', 'lumenstep') and len(user) >= 3:
            pairs.append((f'/home/{user}', '~'))
    except Exception:
        pass
    pairs.sort(key=lambda item: len(item[0]), reverse=True)
    return tuple(pairs)


def scrub_text(value: str) -> str:
    """Remove home paths, runtime paths, hostnames, emails and secrets from a string."""
    if not isinstance(value, str) or not value:
        return value
    out = value
    for needle, replacement in _sensitive_tokens():
        if needle in out:
            out = out.replace(needle, replacement)
    out = _RUN_USER_RE.sub('/run/user/<id>', out)
    out = _HOME_PATH_RE.sub('~', out)
    out = _EMAIL_RE.sub('<email>', out)
    out = _SECRET_RE.sub('<secret>', out)
    out = _BEARER_RE.sub(r'\1=<secret>', out)
    return out


def _scrub_value(obj, depth: int = 0):
    if depth > 12:
        return '<truncated>'
    if isinstance(obj, str):
        return scrub_text(obj)
    if isinstance(obj, list):
        return [_scrub_value(item, depth + 1) for item in obj]
    if isinstance(obj, tuple):
        return [_scrub_value(item, depth + 1) for item in obj]
    if isinstance(obj, dict):
        cleaned = {}
        for k, v in obj.items():
            key_str = str(k)
            if key_str in ('vars', 'cookies', 'env', 'environ'):
                continue
            cleaned[key_str] = _scrub_value(v, depth + 1)
        return cleaned
    return obj


def scrub_event(event: dict, _hint: dict | None = None) -> dict | None:
    """Sentry before_send / envelope scrubber enforcing LumenStep's zero-PII guarantee."""
    if not isinstance(event, dict):
        return None
    cleaned = _scrub_value(event)
    cleaned.pop('user', None)
    cleaned['server_name'] = ''
    contexts = cleaned.get('contexts')
    if isinstance(contexts, dict):
        device = contexts.get('device')
        if isinstance(device, dict):
            device.pop('name', None)
    req = cleaned.get('request')
    if isinstance(req, dict):
        req.pop('cookies', None)
        req.pop('headers', None)
        req.pop('env', None)
    for exc_item in ((cleaned.get('exception') or {}).get('values') or ()):
        if not isinstance(exc_item, dict):
            continue
        for frame in ((exc_item.get('stacktrace') or {}).get('frames') or ()):
            if not isinstance(frame, dict):
                continue
            loc = f"{frame.get('abs_path', '')} {frame.get('filename', '')}"
            if any(p in loc for p in ('/desktop/', 'desktop/', '/usr/lib/lumenstep/', '/login/', '/welcome/')):
                if 'site-packages' not in loc and 'dist-packages' not in loc:
                    frame['in_app'] = True
    return cleaned


def _format_human_summary(project: str, event: dict) -> str:
    """Plain-text summary of a scrubbed event for System Settings -> Privacy review."""
    kind = event.get('type') or 'error'
    rel = event.get('release') or release_version()
    env = event.get('environment') or environment_name()
    tags = event.get('tags') or {}
    arch = tags.get('arch') or platform.machine()
    lines = [
        f'LumenStep diagnostic report ({project})',
        f'Kind: {kind}',
        f'LumenStep: {rel} ({arch}, {env})',
        f'Recorded: {event.get("timestamp", datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))}',
    ]
    if tags.get('app'):
        lines.append(f'Component: {tags["app"]}')
    if tags.get('signal'):
        lines.append(f'Signal: {tags["signal"]}')
    if kind == 'transaction':
        lines.append(f'Operation: {event.get("transaction", "desktop.operation")}')
    exc_values = (event.get('exception') or {}).get('values') or []
    for item in exc_values:
        etype = item.get('type') or 'Crash'
        eval_text = item.get('value') or ''
        lines.append(f'Fault: {etype}' + (f' — {eval_text}' if eval_text else ''))
        frames = ((item.get('stacktrace') or {}).get('frames')) or []
        if frames:
            lines.append('Stack trace (most recent call last):')
            for frame in frames[-15:]:
                fn = frame.get('function') or '<unknown>'
                fname = frame.get('filename') or frame.get('package') or '<module>'
                lineno = frame.get('lineno')
                loc = f'{fname}:{lineno}' if lineno else fname
                lines.append(f'  {fn} ({loc})')
    lines.append('Personal data: removed (no computer name, account name, local variables or home paths)')
    return '\n'.join(lines) + '\n'


def _record_last_report(project: str, event: dict) -> None:
    try:
        summary = _format_human_summary(project, event)
        target = last_report_path()
        target.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile('w', dir=target.parent, delete=False, encoding='utf-8') as tmp:
            os.chmod(tmp.name, 0o600)
            tmp.write(summary)
            tmp.flush()
            os.replace(tmp.name, target)
    except OSError:
        pass


def preview_report_text() -> str:
    """What System Settings -> Privacy shows when the person clicks Review What Is Sent…"""
    path = last_report_path()
    try:
        if path.is_file():
            saved = path.read_text(encoding='utf-8').strip()
            if saved:
                return saved + '\n'
    except OSError:
        pass
    sample = {
        'type': 'error',
        'release': release_version(),
        'environment': environment_name(),
        'timestamp': 'example (no crash reports sent from this account yet)',
        'tags': {'arch': platform.machine(), 'app': 'Files', 'signal': 'SIGSEGV'},
        'exception': {
            'values': [{
                'type': 'SIGSEGV',
                'value': 'Segmentation fault',
                'stacktrace': {
                    'frames': [
                        {'function': 'main', 'filename': 'files/main.m', 'lineno': 1842, 'in_app': True},
                        {'function': '-[FilesController openSelected:]', 'filename': 'files/main.m', 'lineno': 914, 'in_app': True},
                    ]
                },
            }]
        },
    }
    return (
        _format_human_summary('lumenstep-native & lumenstep-shell', sample)
        + '\nTiming sample (10% when enabled): operation name and duration only (for example '
        'desktop.app.launch · Files · 84 ms), never document names or arguments.\n'
    )


def snapshot() -> dict:
    return {
        'enabled': is_enabled(),
        'preview': preview_report_text(),
    }


def _parse_dsn(dsn: str) -> tuple[str, str, str]:
    """Return (envelope_url, public_key, project_id) or raise ValueError."""
    if not dsn:
        raise ValueError('empty DSN')
    parsed = urllib.parse.urlsplit(dsn)
    host = parsed.hostname or ''
    if parsed.scheme != 'https' and not (parsed.scheme == 'http' and host in LOCAL_HOSTS):
        raise ValueError('crash reports require HTTPS')
    public_key = parsed.username or ''
    parts = [p for p in parsed.path.split('/') if p]
    if not public_key or not host or not parts:
        raise ValueError('invalid Sentry DSN')
    project_id = parts[-1]
    prefix = '/' + '/'.join(parts[:-1]) if len(parts) > 1 else ''
    netloc = f'{host}:{parsed.port}' if parsed.port else host
    envelope_url = f'{parsed.scheme}://{netloc}{prefix}/api/{project_id}/envelope/'
    return envelope_url, public_key, project_id


def send_envelope(dsn: str, item_type: str, payload: dict, *, project_label: str = 'lumenstep') -> bool:
    """Scrub and post one Sentry envelope item over HTTPS using stdlib urllib."""
    if not is_enabled() or not may_send():
        return False
    cleaned = scrub_event(payload)
    if not cleaned:
        return False
    try:
        envelope_url, public_key, _ = _parse_dsn(dsn)
    except ValueError:
        return False

    event_id = str(cleaned.get('event_id') or uuid.uuid4().hex).replace('-', '')
    cleaned['event_id'] = event_id
    _record_last_report(project_label, cleaned)

    sent_at = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%fZ')
    envelope_header = json.dumps({'event_id': event_id, 'sent_at': sent_at, 'dsn': dsn}, separators=(',', ':'))
    item_header = json.dumps({'type': item_type, 'content_type': 'application/json'}, separators=(',', ':'))
    item_body = json.dumps(cleaned, separators=(',', ':'))
    wire = f'{envelope_header}\n{item_header}\n{item_body}\n'.encode('utf-8')

    req = urllib.request.Request(
        envelope_url,
        data=wire,
        headers={
            'Content-Type': 'application/x-sentry-envelope',
            'User-Agent': USER_AGENT,
            'X-Sentry-Auth': (
                f'Sentry sentry_version=7, sentry_key={public_key}, '
                f'sentry_client={USER_AGENT}'
            ),
        },
        method='POST',
    )
    try:
        with urllib.request.build_opener(_NoRedirect).open(req, timeout=ENVELOPE_TIMEOUT) as resp:
            return 200 <= resp.status < 300
    except urllib.error.HTTPError as err:
        err.close()
        return False
    except Exception:
        return False


def _sdk_before_send(event, hint):
    if not _active or not is_enabled() or not may_send():
        return None
    cleaned = scrub_event(event, hint)
    if cleaned:
        _record_last_report('lumenstep-shell', cleaned)
    return cleaned


def _sdk_before_send_transaction(event, hint):
    if not _active or not is_enabled() or not may_send():
        return None
    return scrub_event(event, hint)


def _install_fallback_hooks() -> None:
    global _hooks_installed, _previous_excepthook, _previous_threading_hook
    if _hooks_installed:
        return
    _hooks_installed = True
    _previous_excepthook = sys.excepthook
    _previous_threading_hook = getattr(threading, 'excepthook', None)

    def _on_uncaught(exc_type, exc_value, exc_tb):
        if _active and not issubclass(exc_type, (KeyboardInterrupt, SystemExit)):
            capture_exception((exc_type, exc_value, exc_tb), handled=False)
        if _previous_excepthook is not None:
            _previous_excepthook(exc_type, exc_value, exc_tb)

    def _on_thread_uncaught(args):
        if _active and not issubclass(args.exc_type, (KeyboardInterrupt, SystemExit)):
            capture_exception((args.exc_type, args.exc_value, args.exc_traceback), handled=False)
        if _previous_threading_hook is not None:
            _previous_threading_hook(args)

    sys.excepthook = _on_uncaught
    if _previous_threading_hook is not None:
        threading.excepthook = _on_thread_uncaught


def configure() -> bool:
    """Enable or disable live Python error & trace collection according to current opt-in state."""
    global _active, _sdk_initialized
    with _lock:
        wanted = is_enabled() and may_send()
        if not wanted:
            _active = False
            if _sdk_initialized:
                try:
                    import sentry_sdk
                    sentry_sdk.init(dsn='')
                except Exception:
                    pass
                _sdk_initialized = False
            return False

        _active = True
        dsn = shell_dsn()
        rel = release_version()
        env = environment_name()
        rate = traces_sample_rate()
        try:
            import sentry_sdk
            params = inspect.signature(sentry_sdk.init).parameters
            kwargs = {
                'dsn': dsn,
                'release': rel,
                'environment': env,
                'traces_sample_rate': rate,
                'server_name': '',
                'before_send': _sdk_before_send,
            }
            if 'send_default_pii' in params:
                kwargs['send_default_pii'] = False
            elif 'data_collection' in params:
                kwargs['data_collection'] = {'user_info': False}
            if 'include_local_variables' in params:
                kwargs['include_local_variables'] = False
            elif 'with_locals' in params:
                kwargs['with_locals'] = False
            if 'before_send_transaction' in params:
                kwargs['before_send_transaction'] = _sdk_before_send_transaction
            sentry_sdk.init(**kwargs)
            sentry_sdk.set_tag('arch', platform.machine())
            sentry_sdk.set_tag('desktop', 'LumenStep')
            _sdk_initialized = True
            return True
        except ImportError:
            _sdk_initialized = False
            _install_fallback_hooks()
            return True
        except Exception:
            _sdk_initialized = False
            return False


def _python_event_from_exc(exc_info, *, component: str = 'shell', handled: bool = True) -> dict:
    if isinstance(exc_info, BaseException):
        exc_type, exc_value, exc_tb = type(exc_info), exc_info, exc_info.__traceback__
    elif isinstance(exc_info, tuple) and len(exc_info) == 3:
        exc_type, exc_value, exc_tb = exc_info
    else:
        exc_type, exc_value, exc_tb = sys.exc_info()
    frames = []
    for fs in traceback.extract_tb(exc_tb):
        fname = scrub_text(fs.filename)
        in_app = ('/desktop/' in fname or fname.startswith('desktop/') or '/login/' in fname
                  or '/welcome/' in fname or 'lumenstep' in fname) and 'site-packages' not in fname
        frame = {
            'filename': fname,
            'function': fs.name,
            'lineno': fs.lineno,
            'in_app': in_app,
        }
        if fs.line:
            frame['context_line'] = scrub_text(fs.line)
        frames.append(frame)
    return {
        'event_id': uuid.uuid4().hex,
        'timestamp': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%fZ'),
        'platform': 'python',
        'level': 'error' if handled else 'fatal',
        'release': release_version(),
        'environment': environment_name(),
        'server_name': '',
        'tags': {
            'arch': platform.machine(),
            'desktop': 'LumenStep',
            'app': component,
        },
        'exception': {
            'values': [{
                'type': getattr(exc_type, '__name__', 'Exception'),
                'value': scrub_text(str(exc_value)),
                'mechanism': {'type': 'excepthook' if not handled else 'generic', 'handled': handled},
                'stacktrace': {'frames': frames},
            }]
        },
    }


def capture_exception(exc: BaseException | tuple | None = None, *, component: str = 'shell',
                      handled: bool = True, flush: bool = False) -> str | None:
    """Capture a Python exception into lumenstep-shell when opt-in reporting is enabled."""
    if not is_enabled() or not may_send():
        return None
    if not _active:
        configure()
    if _sdk_initialized:
        try:
            import sentry_sdk
            with sentry_sdk.new_scope() as scope:
                scope.set_tag('app', component)
                scope.set_tag('arch', platform.machine())
                target = exc if isinstance(exc, BaseException) else None
                event_id = sentry_sdk.capture_exception(target)
            if flush:
                sentry_sdk.flush(timeout=ENVELOPE_TIMEOUT)
            return event_id
        except Exception:
            pass
    payload = _python_event_from_exc(exc, component=component, handled=handled)
    if send_envelope(shell_dsn(), 'event', payload, project_label='lumenstep-shell'):
        return payload['event_id']
    return None


@contextmanager
def trace(op: str, name: str, *, component: str = 'shell'):
    """Record a performance transaction at traces_sample_rate() when opted in; zero cost when off."""
    if not _active or not is_enabled() or not may_send():
        yield None
        return
    safe_name = scrub_text(name)
    if _sdk_initialized:
        try:
            import sentry_sdk
            with sentry_sdk.start_transaction(op=op, name=safe_name) as trx:
                trx.set_tag('app', component)
                yield trx
            return
        except Exception:
            yield None
            return
    rate = traces_sample_rate()
    sampled = rate >= 1.0 or (rate > 0.0 and random.random() < rate)
    if not sampled:
        yield None
        return
    start_wall = time.time()
    start_mono = time.monotonic()
    status = 'ok'
    try:
        yield None
    except Exception:
        status = 'internal_error'
        raise
    finally:
        end_wall = start_wall + max(0.0, time.monotonic() - start_mono)
        trace_id = uuid.uuid4().hex
        span_id = uuid.uuid4().hex[:16]
        payload = {
            'event_id': uuid.uuid4().hex,
            'type': 'transaction',
            'platform': 'python',
            'release': release_version(),
            'environment': environment_name(),
            'server_name': '',
            'transaction': safe_name,
            'start_timestamp': start_wall,
            'timestamp': end_wall,
            'contexts': {
                'trace': {
                    'trace_id': trace_id,
                    'span_id': span_id,
                    'op': op,
                    'status': status,
                }
            },
            'spans': [],
            'tags': {
                'arch': platform.machine(),
                'desktop': 'LumenStep',
                'app': component,
            },
        }
        send_envelope(shell_dsn(), 'transaction', payload, project_label='lumenstep-shell')


def flush(timeout: float = 1.0) -> None:
    """Flush queued SDK events at session exit when opt-in reporting is active."""
    if not _active or not _sdk_initialized:
        return
    try:
        import sentry_sdk
        sentry_sdk.flush(timeout=timeout)
    except Exception:
        pass


def _demangle_objc_symbol(symbol: str) -> str:
    """Convert GNUstep GCC Objective-C symbols (_i_Class__sel_a_ -> -[Class sel:a:])."""
    if not symbol or not (symbol.startswith('_i_') or symbol.startswith('_c_')):
        return symbol
    kind = '-' if symbol.startswith('_i_') else '+'
    rest = symbol[3:]
    if '__' not in rest:
        return symbol
    cls_part, sel_part = rest.split('__', 1)
    if not cls_part or not sel_part:
        return symbol
    category = ''
    if '_' in cls_part:
        cls_name, cat_name = cls_part.split('_', 1)
        if cls_name and cat_name:
            cls_part = cls_name
            category = f'({cat_name})'
    selector = sel_part.replace('_', ':')
    return f'{kind}[{cls_part}{category} {selector}]'


def _symbol_offsets_for_module(module_path: str, symbols: set[str]) -> dict[str, int]:
    """Resolve exported ELF symbol names to their section virtual addresses for addr2line."""
    if not symbols or not os.path.isfile(module_path):
        return {}
    nm_bin = '/usr/bin/nm'
    if not os.access(nm_bin, os.X_OK):
        return {}
    found: dict[str, int] = {}
    for flags in (['-P', '--defined-only'], ['-P', '-D', '--defined-only']):
        try:
            res = subprocess.run(
                [nm_bin, *flags, module_path],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                timeout=2, check=False, text=True, errors='replace',
            )
        except (OSError, subprocess.TimeoutExpired):
            continue
        for line in res.stdout.splitlines():
            parts = line.split()
            if len(parts) >= 3 and parts[0] in symbols:
                try:
                    found.setdefault(parts[0], int(parts[2], 16))
                except ValueError:
                    continue
        if len(found) >= len(symbols):
            break
    return found


def _addr2line_batch(module_path: str, offsets: list[str]) -> dict[str, tuple[str, str, int]]:
    """Batch-resolve module-relative hex offsets via addr2line against local DWARF debug info."""
    addr2line = '/usr/bin/addr2line'
    if not offsets or not os.path.isfile(module_path) or not os.access(addr2line, os.X_OK):
        return {}
    try:
        res = subprocess.run(
            [addr2line, '-f', '-C', '-e', module_path, *offsets],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=3, check=False, text=True, errors='replace',
        )
    except (OSError, subprocess.TimeoutExpired):
        return {}
    lines = res.stdout.splitlines()
    resolved: dict[str, tuple[str, str, int]] = {}
    for idx, off in enumerate(offsets):
        if 2 * idx + 1 >= len(lines):
            break
        func = lines[2 * idx].strip()
        loc = lines[2 * idx + 1].strip()
        loc = loc.split(' (discriminator', 1)[0].strip()
        file_part, _, line_part = loc.rpartition(':')
        try:
            lineno = int(line_part)
        except ValueError:
            lineno = 0
        if (func and func != '??') or (file_part and file_part != '??'):
            resolved[off] = (
                '' if func == '??' else func,
                '' if file_part == '??' else file_part,
                max(0, lineno),
            )
    return resolved


def _clean_source_path(path: str) -> str:
    if not path:
        return ''
    clean = scrub_text(path)
    for prefix in ('/usr/lib/lumenstep/work/', '/work/', str(REPO_VERSION_FILE.parent.parent) + '/'):
        if clean.startswith(prefix):
            return clean[len(prefix):]
    return clean


def _is_in_app_module(module_path: str, filename: str) -> bool:
    combined = f'{module_path} {filename}'
    if any(sys_prefix in module_path for sys_prefix in ('/lib/', '/usr/lib/x86_64-linux-gnu/', '/usr/lib/aarch64-linux-gnu/')):
        if 'Lumen' not in module_path and 'lumenstep' not in module_path:
            return False
    return any(tag in combined for tag in ('Lumen', 'lumen', 'files/', 'mail/', 'editor/', 'notes/',
                                           'terminal/', 'desktop/', 'theme/', 'kit/', 'welcome/',
                                           'store/', 'calendar/', 'contacts/', 'preview/', 'activity/'))


def parse_native_log(log_text: str, default_signal: int | None = None) -> tuple[str, str, list[dict]]:
    """Parse the last native crash or uncaught NSException block from an application's stderr log."""
    sig_num = default_signal
    sig_name = CRASH_SIGNALS.get(sig_num or 0, '') if sig_num else ''
    exc_name = ''
    raw_bt_lines: list[str] = []
    in_block = False

    for line in log_text.splitlines():
        stripped = line.strip()
        m_sig = _NATIVE_CRASH_HEADER_RE.match(stripped)
        if m_sig:
            sig_num = int(m_sig.group(1))
            sig_name = m_sig.group(2) or CRASH_SIGNALS.get(sig_num, f'SIG{sig_num}')
            exc_name = ''
            raw_bt_lines = []
            in_block = True
            continue
        m_exc = _NATIVE_EXC_HEADER_RE.match(stripped)
        if m_exc:
            exc_name = m_exc.group(1)
            raw_bt_lines = []
            in_block = True
            continue
        if stripped == '=== END_LUMEN_NATIVE_CRASH ===':
            in_block = False
            continue
        if in_block:
            if _BT_LINE_RE.match(stripped):
                raw_bt_lines.append(stripped)
            continue
        m_gs = _GNUSTEP_EXC_RE.search(stripped)
        if m_gs and not exc_name:
            exc_name = m_gs.group(1)
        if _BT_LINE_RE.match(stripped):
            raw_bt_lines.append(stripped)

    parsed_entries = []
    by_module_symbols: dict[str, set[str]] = {}
    for raw in raw_bt_lines[:48]:
        m = _BT_LINE_RE.match(raw)
        if not m:
            continue
        mod = m.group('module') or ''
        sym = (m.group('symbol') or '').strip()
        off = (m.group('offset') or '').strip()
        addr = (m.group('addr') or '').strip()
        parsed_entries.append({'module': mod, 'symbol': sym, 'offset': off, 'addr': addr})
        if sym and off:
            by_module_symbols.setdefault(mod, set()).add(sym)

    symbol_bases = {mod: _symbol_offsets_for_module(mod, syms) for mod, syms in by_module_symbols.items()}

    by_module_offsets: dict[str, list[str]] = {}
    for entry in parsed_entries:
        mod, sym, off = entry['module'], entry['symbol'], entry['offset']
        query_off = ''
        if not sym and off:
            query_off = off
        elif sym and off:
            base = symbol_bases.get(mod, {}).get(sym)
            if base is not None:
                try:
                    # Subtract 1 byte from return address so addr2line points to the call/fault site.
                    target = max(0, base + int(off, 16) - 1)
                    query_off = hex(target)
                except ValueError:
                    pass
        elif not sym and not off and entry['addr']:
            query_off = entry['addr']
        if query_off and not sym and off:
            try:
                val = int(query_off, 16)
                if val > 0:
                    query_off = hex(val - 1)
            except ValueError:
                pass
        entry['query_off'] = query_off
        if query_off:
            lst = by_module_offsets.setdefault(mod, [])
            if query_off not in lst:
                lst.append(query_off)

    resolved_map = {mod: _addr2line_batch(mod, offs) for mod, offs in by_module_offsets.items()}

    frames: list[dict] = []
    # Reverse from innermost-first (backtrace order) to caller-to-callee (Sentry order).
    for entry in reversed(parsed_entries):
        mod = entry['module']
        sym = entry['symbol']
        qoff = entry.get('query_off') or ''
        func, src_file, lineno = resolved_map.get(mod, {}).get(qoff, ('', '', 0))
        final_func = _demangle_objc_symbol(
            func or sym or (f'{Path(mod).name}+{entry["offset"]}' if entry['offset'] else Path(mod).name)
        )
        if final_func in _SKIP_NATIVE_FUNCTIONS:
            continue
        clean_file = _clean_source_path(src_file)
        clean_mod = _clean_source_path(mod)
        frame: dict = {
            'function': scrub_text(final_func),
            'package': clean_mod,
            'filename': clean_file or Path(clean_mod).name,
            'in_app': _is_in_app_module(mod, clean_file),
        }
        if lineno > 0:
            frame['lineno'] = lineno
        frames.append(frame)

    if exc_name:
        fault_type = scrub_text(exc_name)
        fault_value = f'Uncaught Objective-C exception ({fault_type})'
    elif sig_name:
        fault_type = sig_name
        fault_value = f'Terminated by fatal signal {sig_name}' + (f' ({sig_num})' if sig_num else '')
    else:
        fault_type = 'NativeCrash'
        fault_value = 'Application terminated unexpectedly'
    return fault_type, fault_value, frames


def build_native_crash_event(app_name: str, returncode: int, *, log_path: Path | str | None = None,
                             log_text: str | None = None) -> dict | None:
    """Build a scrubbed Sentry event for a crashed native app, or None if exit was normal."""
    sig_num: int | None = None
    if returncode < 0:
        sig_num = -returncode
    elif returncode > 128:
        sig_num = returncode - 128

    tail = log_text
    if tail is None and log_path is not None:
        try:
            p = Path(log_path)
            if p.is_file():
                with p.open('rb') as handle:
                    handle.seek(0, os.SEEK_END)
                    size = handle.tell()
                    handle.seek(max(0, size - 32768), os.SEEK_SET)
                    tail = handle.read().decode('utf-8', errors='replace')
        except OSError:
            tail = ''
    tail = tail or ''

    has_logged_crash = ('=== LUMEN_NATIVE_CRASH' in tail or '=== LUMEN_NATIVE_EXCEPTION' in tail
                        or 'Uncaught exception ' in tail)
    if (sig_num not in CRASH_SIGNALS) and not has_logged_crash:
        return None

    fault_type, fault_value, frames = parse_native_log(tail, default_signal=sig_num)
    sig_label = CRASH_SIGNALS.get(sig_num or 0, '')
    mechanism: dict = {'type': 'signal' if sig_label else 'generic', 'handled': False}
    if sig_label and sig_num:
        mechanism['meta'] = {'signal': {'number': sig_num, 'name': sig_label}}

    tags = {
        'arch': platform.machine(),
        'desktop': 'LumenStep',
        'app': scrub_text(app_name),
    }
    if sig_label:
        tags['signal'] = sig_label

    exception_entry: dict = {
        'type': fault_type,
        'value': f'{app_name}: {fault_value}',
        'mechanism': mechanism,
    }
    if frames:
        exception_entry['stacktrace'] = {'frames': frames}

    return {
        'event_id': uuid.uuid4().hex,
        'timestamp': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%fZ'),
        'platform': 'c',
        'level': 'fatal',
        'release': release_version(),
        'environment': environment_name(),
        'server_name': '',
        'tags': tags,
        'exception': {'values': [exception_entry]},
    }


def report_native_exit(app_name: str, returncode: int | None, *,
                       log_path: Path | str | None = None,
                       log_text: str | None = None) -> str | None:
    """Inspect a native process exit and send a scrubbed report to lumenstep-native if it crashed."""
    if returncode is None or returncode == 0 or not is_enabled() or not may_send():
        return None
    event = build_native_crash_event(app_name, returncode, log_path=log_path, log_text=log_text)
    if event is None:
        return None
    if send_envelope(native_dsn(), 'event', event, project_label='lumenstep-native'):
        return event['event_id']
    return None
