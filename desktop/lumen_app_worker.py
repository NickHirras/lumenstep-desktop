# SPDX-License-Identifier: GPL-2.0-or-later
"""Supervised Python 3 worker & Bubblewrap (`bwrap`) launcher for Personal Apps.

Security posture:
- Every personal app runs out-of-process over an anonymous `AF_UNIX` `socketpair()`.
- `bwrap` mounts `/usr`, `/lib`, `/lib64` and the LumenStep SDK read-only, maps a
  fresh tmpfs onto `/home`, and binds ONLY `~/Apps/<Name>/data/` writable at
  `/home/app/data`. Real `$HOME`, `_PROTECTED_REL_PREFIXES` (`~/.ssh`, `~/.gnupg`,
  keyrings, browser profiles, CLI agent credentials), and `assistant_records()` are
  NEVER mounted into the worker namespace.
- Locally created apps (`origin="local"`) may use normal stdlib networking and
  ephemeral `127.0.0.1` preview servers.
- Externally imported `.lumenapp` apps (`origin="imported"`) run with `--unshare-net`
  and must route approved HTTPS requests through the host broker.
"""
from __future__ import annotations

import array
import importlib.util
import json
import os
from pathlib import Path
import re
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import traceback
import types
from typing import Any

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))

import lumen_app_sdk  # noqa: E402

_MAX_FRAME_BYTES = 16 * 1024 * 1024


def _sandbox_python_bin() -> str:
    for cand in ('/usr/bin/python3', '/bin/python3'):
        if os.access(cand, os.X_OK):
            return cand
    return '/usr/bin/python3'


def _bwrap_usable() -> bool:
    bwrap = shutil.which('bwrap')
    if not bwrap:
        return False
    try:
        proc = subprocess.run(
            [bwrap, '--ro-bind', '/', '/', '--unshare-pid', '--proc', '/proc', '--dev', '/dev', '/bin/true'],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
        return proc.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def build_bwrap_command(
    app_dir: str | Path,
    *,
    child_fd: int = 3,
    origin: str = 'imported',
    allow_network: bool = False,
    sdk_dir: str | Path | None = None,
    python_bin: str = '/usr/bin/python3',
    data_dir: str | Path | None = None,
) -> list[str]:
    bwrap = shutil.which('bwrap') or 'bwrap'
    app_path = Path(app_dir).resolve()
    data_path = Path(data_dir).resolve() if data_dir is not None else (app_path / 'data')
    data_path.mkdir(parents=True, exist_ok=True)
    sdk_path = Path(sdk_dir or _HERE).resolve()
    sandbox_py = str(python_bin or '')
    if not sandbox_py.startswith(('/usr/', '/bin/')):
        sandbox_py = _sandbox_python_bin()

    cmd = [
        bwrap,
        '--die-with-parent',
        '--new-session',
        '--unshare-pid',
        '--unshare-ipc',
        '--unshare-uts',
    ]
    if origin != 'local':
        cmd.append('--unshare-net')

    cmd.extend([
        '--ro-bind', '/usr', '/usr',
        '--symlink', 'usr/bin', '/bin',
        '--symlink', 'usr/lib', '/lib',
    ])
    if Path('/lib64').exists():
        cmd.extend(['--ro-bind-try', '/lib64', '/lib64'])
    if Path('/usr/lib64').exists():
        cmd.extend(['--ro-bind-try', '/usr/lib64', '/usr/lib64'])

    cmd.extend([
        '--ro-bind-try', '/etc/localtime', '/etc/localtime',
        '--ro-bind-try', '/etc/ssl', '/etc/ssl',
        '--ro-bind-try', '/etc/ca-certificates', '/etc/ca-certificates',
        '--ro-bind-try', '/etc/alternatives', '/etc/alternatives',
    ])
    if origin == 'local':
        cmd.extend([
            '--ro-bind-try', '/etc/resolv.conf', '/etc/resolv.conf',
            '--ro-bind-try', '/etc/hosts', '/etc/hosts',
            '--ro-bind-try', '/etc/nsswitch.conf', '/etc/nsswitch.conf',
        ])

    cmd.extend([
        '--proc', '/proc',
        '--dev', '/dev',
        '--tmpfs', '/tmp',
        '--tmpfs', '/home',
        '--dir', '/home/app',
        '--bind', str(data_path), '/home/app/data',
        '--ro-bind', str(app_path), '/app',
        '--tmpfs', '/app/data',
        '--ro-bind', str(sdk_path), '/opt/lumen-sdk',
        '--setenv', 'HOME', '/home/app/data',
        '--setenv', 'PATH', '/usr/bin:/bin',
        '--setenv', 'XDG_DATA_HOME', '/home/app/data',
        '--setenv', 'XDG_CONFIG_HOME', '/home/app/data/.config',
        '--setenv', 'XDG_CACHE_HOME', '/home/app/data/.cache',
        '--setenv', 'LUMEN_APP_DIR', '/app',
        '--setenv', 'LUMEN_APP_DATA', '/home/app/data',
        '--setenv', 'LUMEN_APP_ORIGIN', origin,
        '--setenv', 'LUMEN_APP_ALLOW_NETWORK', '1' if (origin == 'local' or allow_network) else '0',
        '--setenv', 'LUMEN_APP_FD', str(child_fd),
        '--setenv', 'LUMEN_APP_SANDBOX', 'bwrap',
        '--setenv', 'PYTHONUNBUFFERED', '1',
        '--chdir', '/app',
        sandbox_py, '-I', '-B', '/opt/lumen-sdk/lumen_app_worker.py',
    ])
    return cmd


def spawn_worker_process(
    app_dir: str | Path,
    sock_fd: int,
    *,
    origin: str = 'imported',
    allow_network: bool = False,
    sdk_dir: str | Path | None = None,
) -> subprocess.Popen[bytes]:
    app_path = Path(app_dir).resolve()
    data_path = app_path / 'data'
    data_path.mkdir(parents=True, exist_ok=True)
    sdk_path = Path(sdk_dir or _HERE).resolve()
    os.set_inheritable(sock_fd, True)

    if _bwrap_usable():
        cmd = build_bwrap_command(
            app_path,
            child_fd=sock_fd,
            origin=origin,
            allow_network=allow_network,
            sdk_dir=sdk_path,
            python_bin=_sandbox_python_bin(),
        )
        return subprocess.Popen(cmd, pass_fds=(sock_fd,), stdin=subprocess.DEVNULL)

    python_bin = _sandbox_python_bin()

    if os.environ.get('LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK') != '1':
        raise RuntimeError('Bubblewrap (bwrap) is required to run personal apps.')

    env = {
        'PATH': '/usr/bin:/bin',
        'HOME': str(data_path),
        'XDG_DATA_HOME': str(data_path),
        'XDG_CONFIG_HOME': str(data_path / '.config'),
        'XDG_CACHE_HOME': str(data_path / '.cache'),
        'LUMEN_APP_DIR': str(app_path),
        'LUMEN_APP_DATA': str(data_path),
        'LUMEN_APP_ORIGIN': origin,
        'LUMEN_APP_ALLOW_NETWORK': '1' if (origin == 'local' or allow_network) else '0',
        'LUMEN_APP_FD': str(sock_fd),
        'LUMEN_APP_SANDBOX': 'fallback',
        'LUMEN_SDK_DIR': str(sdk_path),
        'PYTHONUNBUFFERED': '1',
    }
    return subprocess.Popen(
        [python_bin, '-I', '-B', str(sdk_path / 'lumen_app_worker.py')],
        cwd=str(app_path),
        env=env,
        pass_fds=(sock_fd,),
        stdin=subprocess.DEVNULL,
    )


class _SocketTransport:
    """Line-delimited JSON + SCM_RIGHTS FD transport over the host socketpair."""

    def __init__(self, fd: int) -> None:
        self._sock = socket.socket(fileno=fd)
        self._sock.setblocking(True)
        self._buf = bytearray()
        self._pending: list[tuple[dict[str, Any], list[int]]] = []
        self._cancelled_reqs: set[int] = set()

    def send_json(self, obj: dict[str, Any]) -> None:
        raw = (json.dumps(obj, ensure_ascii=False) + '\n').encode('utf-8')
        self._sock.sendall(raw)

    def _recv_into_buf(self) -> tuple[dict[str, Any] | None, list[int]]:
        fds_seen: list[int] = []
        while True:
            nl = self._buf.find(b'\n')
            if nl >= 0:
                line = bytes(self._buf[:nl])
                del self._buf[:nl + 1]
                if not line.strip():
                    continue
                try:
                    msg = json.loads(line.decode('utf-8'))
                except ValueError:
                    continue
                if isinstance(msg, dict):
                    return msg, fds_seen
            chunk, ancdata, _flags, _addr = self._sock.recvmsg(65536, socket.CMSG_SPACE(4 * 4))
            if not chunk:
                for fd in fds_seen:
                    os.close(fd)
                return None, []
            for cmsg_level, cmsg_type, cmsg_data in ancdata:
                if cmsg_level == socket.SOL_SOCKET and cmsg_type == socket.SCM_RIGHTS:
                    arr = array.array('i')
                    arr.frombytes(cmsg_data[:len(cmsg_data) - (len(cmsg_data) % arr.itemsize)])
                    fds_seen.extend(arr.tolist())
            if len(self._buf) + len(chunk) > _MAX_FRAME_BYTES:
                raise RuntimeError('IPC frame exceeded limit.')
            self._buf.extend(chunk)

    def recv_msg(self) -> tuple[dict[str, Any] | None, list[int]]:
        if self._pending:
            return self._pending.pop(0)
        return self._recv_into_buf()

    def poll_cancel(self, req_id: int) -> bool:
        if req_id in self._cancelled_reqs:
            return True
        while True:
            rlist, _, _ = select.select([self._sock], [], [], 0)
            if not rlist:
                break
            msg, fds = self._recv_into_buf()
            if msg is None:
                return True
            if msg.get('op') == 'cancel':
                try:
                    self._cancelled_reqs.add(int(msg.get('req', 0)))
                except (TypeError, ValueError):
                    pass
                for fd in fds:
                    os.close(fd)
                if req_id in self._cancelled_reqs:
                    return True
            else:
                self._pending.append((msg, fds))
        return req_id in self._cancelled_reqs

    def rpc_with_fds(self, request: dict[str, Any]) -> tuple[dict[str, Any] | None, list[int]]:
        self.send_json(request)
        req_id = int(request.get('req', 0))
        while True:
            msg, fds = self._recv_into_buf()
            if msg is None:
                return None, []
            if msg.get('op') == 'cancel':
                for fd in fds:
                    os.close(fd)
                try:
                    self._cancelled_reqs.add(int(msg.get('req', req_id)))
                except (TypeError, ValueError):
                    pass
                raise lumen_app_sdk.AppCancelledError('Stopped by user.')
            if msg.get('op') in ('panel_reply', 'service_reply'):
                return msg, fds
            self._pending.append((msg, fds))

    def rpc(self, request: dict[str, Any]) -> dict[str, Any] | None:
        msg, fds = self.rpc_with_fds(request)
        for fd in fds:
            os.close(fd)
        return msg

    def close(self) -> None:
        try:
            self._sock.close()
        except OSError:
            pass


def _install_sdk_aliases() -> None:
    sdk_dir = os.environ.get('LUMEN_SDK_DIR') or '/opt/lumen-sdk'
    if os.path.isdir(sdk_dir) and sdk_dir not in sys.path:
        sys.path.insert(0, sdk_dir)
    if 'lumen' not in sys.modules:
        mod = types.ModuleType('lumen')
        mod.App = lumen_app_sdk.App  # type: ignore[attr-defined]
        mod.AppContext = lumen_app_sdk.AppContext  # type: ignore[attr-defined]
        mod.AppCancelledError = lumen_app_sdk.AppCancelledError  # type: ignore[attr-defined]
        sys.modules['lumen'] = mod


def _load_user_app(app_py_path: Path) -> lumen_app_sdk.App:
    _install_sdk_aliases()
    # Keep user imports deterministic and drop stale module state on reload.
    spec = importlib.util.spec_from_file_location('lumen_user_app_main', str(app_py_path))
    if spec is None or spec.loader is None:
        raise RuntimeError(f'Unable to load {app_py_path}')
    module = importlib.util.module_from_spec(spec)
    sys.modules['lumen_user_app_main'] = module
    spec.loader.exec_module(module)
    app_obj = getattr(module, 'app', None)
    if not isinstance(app_obj, lumen_app_sdk.App):
        raise RuntimeError('app.py must define `app = App()`.')
    return app_obj


def _format_exception_payload(req_id: int, handler: str, exc: BaseException) -> dict[str, Any]:
    tb = traceback.extract_tb(exc.__traceback__)
    line = 0
    filename = 'app.py'
    for frame in reversed(tb):
        if frame.filename.endswith('app.py') or 'lumen_user_app_main' in frame.filename:
            line = int(frame.lineno or 0)
            filename = 'app.py'
            break
    if line == 0 and tb:
        line = int(tb[-1].lineno or 0)
        filename = os.path.basename(tb[-1].filename)
    return {
        'op': 'error',
        'req': req_id,
        'handler': handler,
        'file': filename,
        'line': line,
        'exc_type': type(exc).__name__,
        'message': str(exc) or type(exc).__name__,
        'traceback': ''.join(traceback.format_exception(type(exc), exc, exc.__traceback__))[-8192:],
    }


def _emit_commit(transport: _SocketTransport, req_id: int, rev: int, ctx: lumen_app_sdk.AppContext) -> None:
    msg: dict[str, Any] = {
        'op': 'commit',
        'req': req_id,
        'rev': rev,
        'state': ctx.state,
    }
    if ctx.focus_id:
        msg['focus'] = ctx.focus_id
    if ctx.toast_text:
        msg['toast'] = ctx.toast_text
    if ctx.celebrate_style:
        msg['celebrate'] = ctx.celebrate_style
    if ctx.remedies:
        msg['remedies'] = dict(ctx.remedies)
    if ctx._timer_ops:
        msg['timers'] = list(ctx._timer_ops)
    transport.send_json(msg)


_DESTRUCTIVE_ACTION_RE = re.compile(
    r'(?:^|_)(?:delete|remove|clear|reset|drop|wipe|purge|destroy|trash|erase|export|save_file|open_file|pick_|attach|ocr|http|fetch|weather|sync|send_|mail|calendar)(?:$|_)',
    re.I,
)


def _collect_safe_smoke_calls(manifest: dict[str, Any], state: dict[str, Any]) -> list[tuple[str, dict[str, Any]]]:
    """Collect a bounded list of safe select/change/non-destructive handlers to click-test."""
    calls: list[tuple[str, dict[str, Any]]] = []
    seen: set[str] = set()

    def _opt_val(opt: Any) -> str:
        if isinstance(opt, dict):
            return str(opt.get('value') or opt.get('key') or opt.get('label') or opt.get('title') or '')
        return str(opt or '')

    def _resolve_list(raw: Any) -> list[Any]:
        if isinstance(raw, str) and raw.startswith('$') and len(raw) > 1:
            v = state.get(raw[1:])
            return v if isinstance(v, list) else []
        return raw if isinstance(raw, list) else []

    def _walk(node: Any) -> None:
        if not isinstance(node, dict) or len(calls) >= 10:
            return
        nid = str(node.get('id') or '')
        ntype = str(node.get('type') or '')
        if ntype in ('list', 'table'):
            act = str(node.get('select_action') or '')
            if act and act not in seen and not _DESTRUCTIVE_ACTION_RE.search(act):
                rows = _resolve_list(node.get('items' if ntype == 'list' else 'rows'))
                if rows:
                    first = rows[0]
                    k = str(first.get('key') or first.get('id') or '0') if isinstance(first, dict) else '0'
                    seen.add(act)
                    calls.append((act, {'key': k, 'id': k, 'source_id': nid}))
        elif ntype == 'search':
            act = str(node.get('change_action') or '')
            if act and act not in seen and not _DESTRUCTIVE_ACTION_RE.search(act):
                seen.add(act)
                calls.append((act, {'value': '', 'source_id': nid}))
        elif ntype in ('segments', 'choice'):
            act = str(node.get('change_action') or '')
            if act and act not in seen and not _DESTRUCTIVE_ACTION_RE.search(act):
                opts = _resolve_list(node.get('options'))
                if opts:
                    seen.add(act)
                    calls.append((act, {'value': _opt_val(opts[0]), 'source_id': nid}))
        elif ntype == 'switch':
            act = str(node.get('change_action') or '')
            if act and act not in seen and not _DESTRUCTIVE_ACTION_RE.search(act):
                raw_ck = node.get('checked')
                cur = bool(state.get(raw_ck[1:])) if (isinstance(raw_ck, str) and raw_ck.startswith('$')) else False
                seen.add(act)
                calls.append((act, {'value': cur, 'source_id': nid}))
        elif ntype == 'button' and not node.get('destructive'):
            act = str(node.get('action') or '')
            if act and act not in seen and not _DESTRUCTIVE_ACTION_RE.search(act):
                seen.add(act)
                calls.append((act, {'source_id': nid}))
        for sub_key in ('sidebar', 'detail', 'child'):
            if sub_key in node:
                _walk(node[sub_key])
        for ch in node.get('children') or []:
            _walk(ch)
        for pg in node.get('pages') or []:
            if isinstance(pg, dict) and 'view' in pg:
                _walk(pg['view'])

    _walk(manifest.get('root'))
    return calls


def _dry_run_init(app_dir_str: str) -> int:
    app_dir = Path(app_dir_str).resolve()
    manifest = json.loads((app_dir / 'app.json').read_text(encoding='utf-8'))
    state = dict(manifest.get('state') or {})
    os.environ['LUMEN_APP_DRYRUN'] = '1'
    with tempfile.TemporaryDirectory(prefix='lumen-app-dryrun-') as tmp:
        tmp_path = Path(tmp)
        seed_db = app_dir / 'data' / 'app.sqlite3'
        if os.environ.get('LUMEN_APP_DRYRUN_COPY_DB') == '1' and seed_db.is_file():
            import sqlite3
            dest_db = tmp_path / 'app.sqlite3'
            try:
                with sqlite3.connect(f'file:{seed_db}?mode=ro', uri=True) as src, sqlite3.connect(str(dest_db)) as dst:
                    src.backup(dst)
            except sqlite3.Error:
                shutil.copy2(seed_db, dest_db)
        ctx = lumen_app_sdk.AppContext(state=state, storage=tmp_path, transport=None, origin='local')
        current_handler = 'init'
        tested_actions: list[str] = []
        try:
            user_app = _load_user_app(app_dir / 'app.py')
            if user_app._init_fn is not None:
                user_app._init_fn(ctx)
            if os.environ.get('LUMEN_APP_DRYRUN_SMOKE') == '1':
                smoke_calls = _collect_safe_smoke_calls(manifest, ctx.state)
                t_start = time.monotonic()
                for act_name, act_args in smoke_calls:
                    if (time.monotonic() - t_start) > 1.5:
                        break
                    fn = user_app._actions.get(act_name)
                    if fn is None:
                        continue
                    current_handler = act_name
                    ctx._begin_request(0)
                    try:
                        fn(ctx, dict(act_args))
                        tested_actions.append(act_name)
                    except PermissionError:
                        # Expected if a handler tries live HTTP during offline dry-run.
                        continue
            print(json.dumps({
                'ok': True,
                'state': ctx.state,
                'handlers': sorted(user_app._actions),
                'smoke_tested': tested_actions,
            }))
            return 0
        except BaseException as exc:
            err = _format_exception_payload(0, current_handler, exc)
            print(json.dumps({'ok': False, 'error': err}))
            return 1
        finally:
            ctx.close()


def _exec_launch(app_dir_str: str, fd_str: str) -> int:
    """Resolve verified trust grants and exec into bwrap (or container fallback) directly."""
    import personal_apps
    app_path = Path(app_dir_str).resolve()
    sock_fd = int(fd_str)
    grants = personal_apps.get_app_grants(app_path)
    origin = grants['origin']
    allow_network = bool(grants.get('allow_network'))
    preview_override = os.environ.get('LUMEN_APP_PREVIEW_DATA', '').strip()
    data_path = Path(preview_override).resolve() if preview_override else (app_path / 'data')
    data_path.mkdir(parents=True, exist_ok=True)
    os.set_inheritable(sock_fd, True)
    if _bwrap_usable():
        cmd = build_bwrap_command(
            app_path,
            child_fd=sock_fd,
            origin=origin,
            allow_network=allow_network,
            sdk_dir=_HERE,
            python_bin=_sandbox_python_bin(),
            data_dir=data_path,
        )
        os.execv(cmd[0], cmd)
    python_bin = _sandbox_python_bin()
    if os.environ.get('LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK') != '1':
        sys.stderr.write('Bubblewrap (bwrap) is required to run personal apps.\n')
        return 1
    env = {
        'PATH': '/usr/bin:/bin',
        'HOME': str(data_path),
        'XDG_DATA_HOME': str(data_path),
        'XDG_CONFIG_HOME': str(data_path / '.config'),
        'XDG_CACHE_HOME': str(data_path / '.cache'),
        'LUMEN_APP_DIR': str(app_path),
        'LUMEN_APP_DATA': str(data_path),
        'LUMEN_APP_ORIGIN': origin,
        'LUMEN_APP_ALLOW_NETWORK': '1' if (origin == 'local' or allow_network) else '0',
        'LUMEN_APP_FD': str(sock_fd),
        'LUMEN_APP_SANDBOX': 'fallback',
        'LUMEN_SDK_DIR': str(_HERE),
        'PYTHONUNBUFFERED': '1',
    }
    os.chdir(str(app_path))
    os.execve(python_bin, [python_bin, '-I', '-B', str(_HERE / 'lumen_app_worker.py')], env)
    return 1


def _handle_host_service() -> int:
    """Handle one host-side brokered service call (`ocr`, `http`, `transcribe`, `send_to_notes`, `notify`)."""
    import base64
    import ipaddress
    import urllib.parse
    import urllib.request
    import personal_apps
    req = json.loads(sys.stdin.read() or '{}')
    svc = str(req.get('service') or '')
    app_dir = str(req.get('app_dir') or '')
    try:
        if svc == 'ocr':
            blob = base64.b64decode(str(req.get('data_b64') or '').encode('ascii'))
            tess = shutil.which('tesseract')
            if not tess:
                print(json.dumps({'ok': False, 'error': 'Offline OCR (tesseract) is not installed.'}))
                return 0
            with tempfile.NamedTemporaryFile(suffix='.png', delete=False) as tf:
                tf.write(blob)
                tmp_path = tf.name
            try:
                proc = subprocess.run([tess, tmp_path, 'stdout'], capture_output=True, text=True, timeout=20, check=False)
                print(json.dumps({'ok': proc.returncode == 0, 'text': proc.stdout or '', 'error': proc.stderr.strip() if proc.returncode else ''}))
            finally:
                Path(tmp_path).unlink(missing_ok=True)
            return 0
        if svc == 'http':
            url = str(req.get('url') or '')
            parsed = urllib.parse.urlparse(url)
            host = (parsed.hostname or '').lower()
            if parsed.scheme != 'https' or not host:
                print(json.dumps({'ok': False, 'error': 'Only https:// URLs are allowed for imported apps.'}))
                return 0
            try:
                ip = ipaddress.ip_address(host)
                if ip.is_private or ip.is_loopback or ip.is_link_local:
                    print(json.dumps({'ok': False, 'error': 'Local or private network addresses are blocked.'}))
                    return 0
            except ValueError:
                pass
            grants = personal_apps.get_app_grants(app_dir) if app_dir else {'origin': 'imported', 'hosts': [], 'allow_network': False}
            if grants['origin'] != 'local' and (not grants.get('allow_network') or host not in grants.get('hosts', [])):
                print(json.dumps({'ok': False, 'error': f'Host {host} is not allowed for this imported app.'}))
                return 0
            hdrs = {str(k): str(v) for k, v in (req.get('headers') or {}).items()} if isinstance(req.get('headers'), dict) else {}
            hdrs.setdefault('User-Agent', 'LumenStep-App/1.0')
            with urllib.request.urlopen(urllib.request.Request(url, headers=hdrs), timeout=15) as resp:
                body = resp.read(4 * 1024 * 1024).decode('utf-8', errors='replace')
            print(json.dumps({'ok': True, 'body': body}))
            return 0
        if svc == 'send_to_notes':
            notes_bin = shutil.which('lumen-notes') or '/usr/bin/lumen-notes'
            if not os.access(notes_bin, os.X_OK):
                print(json.dumps({'ok': False, 'error': 'Notes is not installed.'}))
                return 0
            payload = json.dumps({
                'action': 'create',
                'title': str(req.get('title') or 'Captured Note')[:120],
                'text': str(req.get('body') or ''),
            })
            proc = subprocess.run([notes_bin, '--json'], input=payload, text=True, capture_output=True, timeout=10, check=False)
            print(json.dumps({'ok': proc.returncode == 0, 'error': proc.stderr.strip() if proc.returncode else ''}))
            return 0
        if svc == 'transcribe':
            whisper = next((p for p in ('/usr/lib/lumenstep/opt/lumen/whisper-cli', '/opt/lumen/whisper-cli') if os.access(p, os.X_OK)), '')
            model_dir = Path(os.environ.get('XDG_DATA_HOME') or Path.home() / '.local/share') / 'lumenstep/whisper'
            models = sorted(model_dir.glob('*.bin')) if model_dir.is_dir() else []
            if not whisper or not models:
                print(json.dumps({'ok': False, 'error': 'Download a Whisper model in System Settings → Input Devices → Dictation.'}))
                return 0
            blob = base64.b64decode(str(req.get('data_b64') or '').encode('ascii'))
            with tempfile.NamedTemporaryFile(suffix='.wav', delete=False) as tf:
                tf.write(blob)
                tmp_path = tf.name
            try:
                proc = subprocess.run([whisper, '-m', str(models[0]), '-f', tmp_path, '-nt'], capture_output=True, text=True, timeout=60, check=False)
                print(json.dumps({'ok': proc.returncode == 0, 'text': (proc.stdout or '').strip(), 'error': proc.stderr.strip() if proc.returncode else ''}))
            finally:
                Path(tmp_path).unlink(missing_ok=True)
            return 0
        if svc == 'notify':
            notify_bin = shutil.which('notify-send')
            if notify_bin:
                subprocess.Popen([notify_bin, str(req.get('title') or 'App'), str(req.get('body') or '')],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                print(json.dumps({'ok': True}))
            else:
                print(json.dumps({'ok': False, 'error': 'Notifications unavailable.'}))
            return 0
        if svc == 'schedule_reminder':
            import personal_reminders
            if not app_dir:
                print(json.dumps({'ok': False, 'error': 'Missing app folder.'}))
                return 0
            grants = personal_apps.get_app_grants(app_dir)
            if grants['origin'] != 'local' and not grants.get('allow_reminders'):
                print(json.dumps({
                    'ok': False,
                    'needs_consent': True,
                    'denied': True,
                    'error': 'Background reminders are off for this imported app.',
                }))
                return 0
            app_path = Path(app_dir).resolve()
            manifest_name = app_path.name
            try:
                mf = json.loads((app_path / 'app.json').read_text(encoding='utf-8'))
                if isinstance(mf, dict) and str(mf.get('name') or '').strip():
                    manifest_name = str(mf['name']).strip()
            except (OSError, ValueError):
                pass
            rec = personal_reminders.upsert_reminder(
                app_path,
                manifest_name,
                personal_apps.slugify_app_name(manifest_name),
                reminder_id=str(req.get('id') or ''),
                title=str(req.get('title') or ''),
                body=str(req.get('body') or ''),
                at=str(req.get('at') or ''),
                repeat=req.get('repeat'),
            )
            print(json.dumps({'ok': True, 'reminder': rec}))
            return 0
        if svc == 'grant_reminders':
            if not app_dir:
                print(json.dumps({'ok': False, 'error': 'Missing app folder.'}))
                return 0
            cur = personal_apps.get_app_grants(app_dir)
            personal_apps.set_app_grants(
                app_dir,
                {
                    'hosts': cur.get('hosts', []),
                    'allow_network': bool(cur.get('allow_network')),
                    'allow_reminders': True,
                },
                origin=cur.get('origin', 'imported'),
            )
            print(json.dumps({'ok': True}))
            return 0
        if svc == 'cancel_reminder':
            import personal_reminders
            if not app_dir:
                print(json.dumps({'ok': False, 'removed': 0}))
                return 0
            removed = personal_reminders.cancel_reminder(app_dir, req.get('id'))
            print(json.dumps({'ok': True, 'removed': removed}))
            return 0
        if svc == 'list_reminders':
            import personal_reminders
            if not app_dir:
                print(json.dumps({'ok': True, 'reminders': []}))
                return 0
            items = personal_reminders.list_reminders(app_dir)
            print(json.dumps({'ok': True, 'reminders': items}))
            return 0
        if svc == 'open_url':
            url = str(req.get('url') or '')
            if not url.startswith(('http://', 'https://')):
                print(json.dumps({'ok': False, 'error': 'Only http:// and https:// URLs can be opened.'}))
                return 0
            opener = shutil.which('xdg-open') or '/usr/lib/lumenstep/bin/xdg-open'
            subprocess.Popen([opener, url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            print(json.dumps({'ok': True}))
            return 0
        if svc == 'open_attachment':
            rel = str(req.get('rel_path') or '').strip()
            rel_p = Path(rel)
            if not rel or rel_p.is_absolute() or '..' in rel_p.parts or not app_dir:
                print(json.dumps({'ok': False, 'error': 'Invalid attachment path.'}))
                return 0
            app_root = Path(app_dir).resolve()
            cand = (app_root / 'data' / rel_p).resolve()
            try:
                cand.relative_to(app_root)
            except ValueError:
                print(json.dumps({'ok': False, 'error': 'Attachment path escapes app folder.'}))
                return 0
            if not cand.is_file():
                alt = (app_root / rel_p).resolve()
                try:
                    alt.relative_to(app_root)
                    cand = alt
                except ValueError:
                    print(json.dumps({'ok': False, 'error': 'Attachment path escapes app folder.'}))
                    return 0
            if not cand.is_file():
                print(json.dumps({'ok': False, 'error': 'Attachment file not found.'}))
                return 0
            opener = shutil.which('xdg-open') or '/usr/lib/lumenstep/bin/xdg-open'
            subprocess.Popen([opener, str(cand)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            print(json.dumps({'ok': True}))
            return 0
        if svc == 'play_sound':
            import math
            import struct
            import wave
            kind = str(req.get('kind') or 'chime').strip().lower()
            player = next((shutil.which(p) for p in ('pw-play', 'paplay', 'aplay') if shutil.which(p)), '')
            if not player:
                print(json.dumps({'ok': False, 'error': 'Audio playback is unavailable on this system.'}))
                return 0
            # Pure-stdlib short PCM WAV synthesis (no external audio assets needed).
            rate = 22050
            if kind == 'cheer':
                notes = [(523.25, 0.10), (659.25, 0.10), (783.99, 0.11), (1046.5, 0.24)]
            elif kind == 'buzzer':
                notes = [(311.13, 0.18), (233.08, 0.30)]
            elif kind == 'bell':
                notes = [(880.0, 0.38)]
            elif kind == 'tick':
                notes = [(1100.0, 0.045)]
            else:  # gentle chime
                notes = [(523.25, 0.14), (659.25, 0.24)]
            frames = bytearray()
            for freq, dur in notes:
                count = int(rate * dur)
                for i in range(count):
                    t = i / rate
                    env = min(1.0, i / max(1, int(rate * 0.01))) * math.exp(-5.0 * t / max(0.05, dur))
                    val = math.sin(2.0 * math.pi * freq * t)
                    if kind == 'buzzer':
                        val = 0.7 * val + 0.3 * math.sin(4.0 * math.pi * freq * t)
                    sample = int(max(-1.0, min(1.0, val * env * 0.45)) * 32767)
                    frames.extend(struct.pack('<h', sample))
            with tempfile.NamedTemporaryFile(prefix='lumen-sfx-', suffix='.wav', delete=False) as tf:
                tmp_wav = tf.name
            with wave.open(tmp_wav, 'wb') as wf:
                wf.setnchannels(1)
                wf.setsampwidth(2)
                wf.setframerate(rate)
                wf.writeframes(bytes(frames))
            subprocess.Popen(
                ['/bin/sh', '-c', '"$1" "$2" >/dev/null 2>&1; rm -f "$2"', '_', player, tmp_wav],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            print(json.dumps({'ok': True}))
            return 0
        if svc == 'speak':
            phrase = str(req.get('text') or '').strip()[:400]
            if not phrase:
                print(json.dumps({'ok': False, 'error': 'Nothing to speak.'}))
                return 0
            if shutil.which('spd-say'):
                cmd = ['spd-say', '--', phrase]
            elif shutil.which('espeak-ng'):
                cmd = ['espeak-ng', '--', phrase]
            elif shutil.which('espeak'):
                cmd = ['espeak', '--', phrase]
            else:
                print(json.dumps({'ok': False, 'error': 'Install espeak-ng or speech-dispatcher for spoken voice audio.'}))
                return 0
            subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            print(json.dumps({'ok': True}))
            return 0
        if svc == 'add_calendar_event':
            title = str(req.get('title') or '').strip()
            ev_date = str(req.get('date') or '').strip()
            if not title or not ev_date:
                print(json.dumps({'ok': False, 'error': 'Calendar event requires a title and date (YYYY-MM-DD).'}))
                return 0
            q_parts = [f'date={urllib.parse.quote(ev_date)}', f'title={urllib.parse.quote(title)}']
            t_raw = str(req.get('time') or '').strip()
            if t_raw:
                t_parts = t_raw.split(':')
                if len(t_parts) >= 2 and t_parts[0].isdigit() and t_parts[1].isdigit():
                    minute = int(t_parts[0]) * 60 + int(t_parts[1])
                    if 0 <= minute < 1440:
                        q_parts.append(f'minute={minute}')
            if req.get('duration_minutes'):
                q_parts.append(f'duration={max(5, min(1440, int(req["duration_minutes"])))}')
            if req.get('location'):
                q_parts.append(f'location={urllib.parse.quote(str(req["location"]))}')
            if req.get('notes'):
                q_parts.append(f'notes={urllib.parse.quote(str(req["notes"]))}')
            if req.get('all_day'):
                q_parts.append('all_day=1')
            uri = 'lumen-calendar-draft:new?' + '&'.join(q_parts)
            cal_bin = shutil.which('lumen-calendar') or '/usr/bin/lumen-calendar'
            opener = cal_bin if os.access(cal_bin, os.X_OK) else (shutil.which('xdg-open') or '/usr/lib/lumenstep/bin/xdg-open')
            if not os.access(opener, os.X_OK):
                print(json.dumps({'ok': False, 'error': 'Calendar is not installed.'}))
                return 0
            subprocess.Popen([opener, uri], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            print(json.dumps({'ok': True, 'draft_uri': uri}))
            return 0
        if svc == 'search_contacts':
            q = str(req.get('query') or '').strip()
            try:
                import lumen_mcp
                hits = lumen_mcp.search_contacts_stores(Path.home(), q, max_results=30)
            except Exception:
                hits = []
            cleaned = []
            for h in hits:
                if not isinstance(h, dict):
                    continue
                cleaned.append({
                    'name': str(h.get('name') or h.get('full_name') or '').strip(),
                    'email': str(h.get('email') or (h.get('emails') or [''])[0] if isinstance(h.get('emails'), list) else h.get('email') or '').strip(),
                    'phone': str(h.get('phone') or (h.get('phones') or [''])[0] if isinstance(h.get('phones'), list) else h.get('phone') or '').strip(),
                    'organization': str(h.get('organization') or h.get('org') or '').strip(),
                })
            print(json.dumps({'ok': True, 'contacts': [c for c in cleaned if c['name'] or c['email'] or c['phone']]}))
            return 0
        if svc == 'compose_mail':
            to_addr = str(req.get('to') or '').strip()
            params = []
            if req.get('subject'):
                params.append('subject=' + urllib.parse.quote(str(req['subject'])))
            if req.get('body'):
                params.append('body=' + urllib.parse.quote(str(req['body'])))
            uri = f'mailto:{urllib.parse.quote(to_addr)}' + (('?' + '&'.join(params)) if params else '')
            mail_bin = shutil.which('lumen-mail') or '/usr/bin/lumen-mail'
            opener = mail_bin if os.access(mail_bin, os.X_OK) else (shutil.which('xdg-open') or '/usr/lib/lumenstep/bin/xdg-open')
            if not os.access(opener, os.X_OK):
                print(json.dumps({'ok': False, 'error': 'Mail is not installed.'}))
                return 0
            subprocess.Popen([opener, uri], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            print(json.dumps({'ok': True, 'mailto_uri': uri}))
            return 0
        if svc == 'ask_ai':
            import re
            import app_author
            author = app_author.discover_active_author()
            if not author:
                print(json.dumps({'ok': False, 'error': 'Connect an AI agent or local model in System Settings → Actions & AI.'}))
                return 0
            prompt = str(req.get('prompt') or '')
            if author.get('spec', {}).get('protocol') == 'inference':
                import local_models
                text = local_models.generate(
                    author['provider_id'], author['model'],
                    [{'role': 'user', 'content': prompt}],
                    lambda _: None, lambda: False, limit=1024,
                )
            else:
                text = app_author.default_ask_fn(author)(prompt, 0)
            text = re.sub(r'<think>.*?</think>', '', text or '', flags=re.S).strip()
            print(json.dumps({'ok': True, 'text': text}))
            return 0
        print(json.dumps({'ok': False, 'error': f'Unknown service: {svc}'}))
        return 0
    except Exception as exc:
        print(json.dumps({'ok': False, 'error': str(exc)[:300]}))
        return 0


def main() -> int:
    if len(sys.argv) == 3 and sys.argv[1] == '--dry-run-init':
        return _dry_run_init(sys.argv[2])
    if len(sys.argv) == 4 and sys.argv[1] == '--launch':
        return _exec_launch(sys.argv[2], sys.argv[3])
    if len(sys.argv) == 2 and sys.argv[1] == '--host-service':
        return _handle_host_service()

    fd = int(os.environ.get('LUMEN_APP_FD', '3'))
    app_dir = Path(os.environ.get('LUMEN_APP_DIR', '.')).resolve()
    data_dir = Path(os.environ.get('LUMEN_APP_DATA', str(app_dir / 'data'))).resolve()
    origin = os.environ.get('LUMEN_APP_ORIGIN', 'imported')

    transport = _SocketTransport(fd)
    ctx = lumen_app_sdk.AppContext(state={}, storage=data_dir, transport=transport, origin=origin)
    user_app: lumen_app_sdk.App | None = None
    rev = 0
    try:
        while True:
            msg, fds = transport.recv_msg()
            for extra in fds:
                os.close(extra)
            if msg is None:
                break
            op = msg.get('op')
            req_id = int(msg.get('req', 0) or 0)
            if op == 'shutdown':
                break
            if op == 'cancel':
                try:
                    transport._cancelled_reqs.add(req_id)
                except (TypeError, ValueError):
                    pass
                continue
            if op == 'init':
                rev = int(msg.get('rev', rev) or rev)
                ctx.time_format = str(msg.get('time_format') or '24h')
                if isinstance(msg.get('state'), dict):
                    ctx.state = dict(msg['state'])
                ctx._begin_request(req_id)
                try:
                    user_app = _load_user_app(app_dir / 'app.py')
                    if user_app._init_fn is not None:
                        user_app._init_fn(ctx)
                    _emit_commit(transport, req_id, rev, ctx)
                except lumen_app_sdk.AppCancelledError:
                    transport.send_json({'op': 'cancelled', 'req': req_id})
                except BaseException as exc:
                    transport.send_json(_format_exception_payload(req_id, 'init', exc))
            elif op == 'reload':
                rev = int(msg.get('rev', rev) or rev)
                if isinstance(msg.get('state_snapshot'), dict):
                    merged = dict(msg['state_snapshot'])
                    # Preserve live runtime values while accepting newly declared keys.
                    for k, v in ctx.state.items():
                        merged[k] = v
                    ctx.state = merged
                ctx._begin_request(req_id)
                try:
                    user_app = _load_user_app(app_dir / 'app.py')
                    if user_app._init_fn is not None and not msg.get('skip_init'):
                        user_app._init_fn(ctx)
                    _emit_commit(transport, req_id, rev, ctx)
                except lumen_app_sdk.AppCancelledError:
                    transport.send_json({'op': 'cancelled', 'req': req_id})
                except BaseException as exc:
                    transport.send_json(_format_exception_payload(req_id, 'reload', exc))
            elif op == 'event':
                rev = int(msg.get('rev', rev) or rev)
                action_name = str(msg.get('action') or '')
                if isinstance(msg.get('state_patch'), dict):
                    ctx.state.update(msg['state_patch'])
                ctx._begin_request(req_id)
                try:
                    if user_app is None:
                        user_app = _load_user_app(app_dir / 'app.py')
                    fn = user_app._actions.get(action_name)
                    if fn is None:
                        if action_name == 'reminder_opened':
                            ctx.state['_opened_reminder'] = str((msg.get('args') or {}).get('id') or '')
                            _emit_commit(transport, req_id, rev, ctx)
                            continue
                        raise KeyError(f'No @app.action("{action_name}") handler found in app.py.')
                    fn(ctx, dict(msg.get('args') or {}))
                    _emit_commit(transport, req_id, rev, ctx)
                except lumen_app_sdk.AppCancelledError:
                    transport.send_json({'op': 'cancelled', 'req': req_id})
                except BaseException as exc:
                    transport.send_json(_format_exception_payload(req_id, action_name, exc))
            elif op == 'appearance':
                ctx.time_format = str(msg.get('time_format') or ctx.time_format)
    finally:
        ctx.close()
        transport.close()
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
