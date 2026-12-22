# SPDX-License-Identifier: GPL-2.0-or-later
"""Zero-API-key Subscription CLI Agent Drivers for LumenStep Assistant.

Supported protocols:
1. Agent Client Protocol (ACP) JSON-RPC 2.0 over stdio:
   - Google Antigravity (`agy acp --stdio`)
   - User-defined Custom ACP Agents (`opencode`, `gemini`, etc.)
2. Claude Code Streaming JSON (`claude -p --input-format stream-json --output-format stream-json`)
3. OpenAI Codex App Server JSON-RPC 2.0 over stdio (`codex app-server`)
4. Grok Build Streaming JSON (`grok -p --output-format stream-json`)
5. Offline deterministic `FixtureAgentDriver` (`LUMEN_ASSISTANT_TEST=1`)
"""
from __future__ import annotations

from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import threading
import time
import uuid


BUILTIN_PROVIDERS: tuple[dict, ...] = (
    {
        'id': 'claude',
        'name': 'Claude Code',
        'binary': 'claude',
        'protocol': 'claude_stream',
        'login_cmd': ['claude', 'auth', 'login'],
        'install_hint': 'curl -fsSL https://claude.ai/install.sh | bash',
        'docs_url': 'https://docs.anthropic.com/en/docs/claude-code',
    },
    {
        'id': 'codex',
        'name': 'OpenAI Codex',
        'binary': 'codex',
        'protocol': 'codex_app_server',
        'login_cmd': ['codex', 'login'],
        'install_hint': 'npm install -g @openai/codex',
        'docs_url': 'https://github.com/openai/codex',
    },
    {
        'id': 'antigravity',
        'name': 'Google Antigravity',
        'binary': 'agy',
        'protocol': 'acp',
        'login_cmd': ['agy', 'login'],
        'install_hint': 'Install the Google Antigravity CLI (`agy`) and run `agy login`.',
        'docs_url': 'https://antigravity.google',
    },
    {
        'id': 'grok',
        'name': 'Grok Build',
        'binary': 'grok',
        'protocol': 'grok_stream',
        'login_cmd': ['grok', 'login'],
        'install_hint': 'Install the Grok CLI (`grok`) and run `grok login`.',
        'docs_url': 'https://x.ai',
    },
)


def _augmented_search_path(env: dict | None = None) -> str:
    base_env = os.environ if env is None else env
    cur = base_env.get('PATH', '/usr/bin:/bin')
    home = Path(base_env.get('HOME') or Path.home())
    extras = [
        str(home / '.local/bin'),
        str(home / '.npm-global/bin'),
        str(home / 'bin'),
        '/usr/local/bin',
    ]
    parts = cur.split(':') if cur else []
    for ex in extras:
        if ex not in parts:
            parts.insert(0, ex)
    return ':'.join(parts)


def find_cli_binary(binary_name: str, *, which_fn=shutil.which, env: dict | None = None) -> str | None:
    if not binary_name:
        return None
    if '/' in binary_name:
        p = Path(binary_name).expanduser()
        return str(p) if (p.is_file() and os.access(p, os.X_OK)) else None
    found = which_fn(binary_name, path=_augmented_search_path(env))
    return str(found) if found else None


def resolve_lumen_mcp_command() -> str:
    override = (os.environ.get('LUMEN_MCP_BIN') or '').strip()
    if override and os.path.isfile(override) and os.access(override, os.X_OK):
        return override
    local = Path(__file__).resolve().parent / 'lumen-mcp'
    if local.is_file() and os.access(local, os.X_OK):
        return str(local)
    if os.path.isfile('/usr/bin/lumen-mcp') and os.access('/usr/bin/lumen-mcp', os.X_OK):
        return '/usr/bin/lumen-mcp'
    return str(local)


def test_mode_enabled(env: dict | None = None) -> bool:
    e = os.environ if env is None else env
    return e.get('LUMEN_ASSISTANT_TEST') == '1'


def probe_provider_status(
    spec: dict,
    *,
    home: Path | None = None,
    which_fn=shutil.which,
    run_fn=subprocess.run,
    env: dict | None = None,
) -> dict:
    """Detect CLI binary installation, version string, and sign-in state without network calls."""
    pid = str(spec['id'])
    name = str(spec['name'])
    protocol = str(spec.get('protocol') or 'acp')
    binary_spec = str(spec.get('binary') or spec.get('command') or '')
    home_dir = home or Path((env or os.environ).get('HOME') or Path.home())

    if test_mode_enabled(env):
        return {
            'id': pid,
            'name': name,
            'protocol': protocol,
            'installed': True,
            'binaryPath': f'/mock/bin/{binary_spec or pid}',
            'version': 'test-fixture',
            'authState': 'signed_in',
            'statusLabel': 'Signed in (Test Fixture)',
            'loginCommand': ' '.join(spec.get('login_cmd') or [binary_spec, 'login']),
            'installHint': str(spec.get('install_hint') or ''),
            'isCustom': pid.startswith('custom:'),
        }

    bin_path = find_cli_binary(binary_spec, which_fn=which_fn, env=env)
    if not bin_path:
        return {
            'id': pid,
            'name': name,
            'protocol': protocol,
            'installed': False,
            'binaryPath': '',
            'version': '',
            'authState': 'not_installed',
            'statusLabel': 'Not installed',
            'loginCommand': ' '.join(spec.get('login_cmd') or [binary_spec, 'login']),
            'installHint': str(spec.get('install_hint') or f'Install `{binary_spec}` on PATH.'),
            'isCustom': pid.startswith('custom:'),
        }

    version = ''
    try:
        vproc = run_fn([bin_path, '--version'], capture_output=True, text=True, timeout=1.5, check=False)
        first = ((vproc.stdout or vproc.stderr or '').strip().splitlines() or [''])[0].strip()
        version = first[:64]
    except (OSError, subprocess.SubprocessError):
        version = ''

    auth_state = 'unknown'
    if pid == 'claude':
        if (home_dir / '.claude/.credentials.json').is_file() or (home_dir / '.claude.json').is_file():
            auth_state = 'signed_in'
        else:
            auth_state = 'needs_login'
    elif pid == 'codex':
        if (home_dir / '.codex/auth.json').is_file():
            auth_state = 'signed_in'
        else:
            auth_state = 'needs_login'
    elif pid == 'antigravity':
        agy_dirs = [
            home_dir / '.config/antigravity-cli',
            home_dir / '.local/share/antigravity-cli',
            home_dir / '.antigravity',
            home_dir / '.gemini',
            home_dir / '.t3/userdata/providers/antigravity',
        ]
        if any(d.exists() for d in agy_dirs):
            auth_state = 'signed_in'
        else:
            auth_state = 'needs_login'
    elif pid == 'grok':
        if (home_dir / '.grok').is_dir():
            auth_state = 'signed_in'
        else:
            auth_state = 'needs_login'
    else:
        auth_state = 'signed_in'

    label_map = {
        'signed_in': 'Signed in',
        'needs_login': 'Sign-in needed',
        'unknown': 'Installed',
    }
    return {
        'id': pid,
        'name': name,
        'protocol': protocol,
        'installed': True,
        'binaryPath': bin_path,
        'version': version,
        'authState': auth_state,
        'statusLabel': label_map.get(auth_state, 'Installed'),
        'loginCommand': ' '.join(spec.get('login_cmd') or [bin_path, 'login']),
        'installHint': str(spec.get('install_hint') or ''),
        'isCustom': pid.startswith('custom:'),
    }


@dataclass
class TurnCallbacks:
    on_text_delta: object = None
    on_thinking_delta: object = None
    on_tool_event: object = None
    on_permission_request: object = None
    on_remote_session: object = None


@dataclass
class TurnRequest:
    prompt: str
    cwd: str
    attached_folders: list[str] = field(default_factory=list)
    full_access: bool = False
    mcp_command: str = ''
    mcp_session_token: str = ''
    mcp_socket_path: str = ''
    remote_session_id: str = ''
    model: str = ''


def _child_env(req: TurnRequest) -> dict[str, str]:
    env = os.environ.copy()
    env['PATH'] = _augmented_search_path(env)
    if req.mcp_session_token:
        env['LUMEN_MCP_SESSION_TOKEN'] = req.mcp_session_token
    if req.mcp_socket_path:
        env['LUMEN_MCP_SOCKET'] = req.mcp_socket_path
    return env


# ============================================================================
# Command Builders (Unit-Testable Pure Functions)
# ============================================================================

def build_claude_command(
    binary: str,
    req: TurnRequest,
    mcp_config_path: str | Path,
) -> list[str]:
    cmd = [
        binary,
        '-p',
        '--verbose',
        '--input-format', 'stream-json',
        '--output-format', 'stream-json',
        '--include-partial-messages',
        '--mcp-config', str(mcp_config_path),
    ]
    if req.model:
        cmd.extend(['--model', req.model])
    if req.remote_session_id:
        cmd.extend(['--resume', req.remote_session_id])
    for folder in req.attached_folders:
        cmd.extend(['--add-dir', str(folder)])
    if req.full_access:
        cmd.append('--dangerously-skip-permissions')
    else:
        cmd.extend(['--permission-prompt-tool', 'mcp__lumenstep__request_permission'])
    return cmd


def build_acp_command(
    binary: str,
    req: TurnRequest,
    extra_args: list[str] | None = None,
    *,
    is_agy: bool = True,
) -> list[str]:
    cmd = [binary]
    if is_agy:
        cmd.extend(['acp', '--stdio'])
        for folder in req.attached_folders:
            cmd.extend(['--add-dir', str(folder)])
        if req.full_access:
            cmd.append('--dangerously-skip-permissions')
    elif extra_args:
        cmd.extend(extra_args)
    return cmd


def build_codex_command(binary: str, req: TurnRequest) -> list[str]:
    mcp_cmd = req.mcp_command or resolve_lumen_mcp_command()
    cmd = [
        binary,
        'app-server',
        '-c', f'mcp_servers.lumenstep.command={json.dumps(mcp_cmd)}',
    ]
    if req.mcp_session_token:
        cmd.extend([
            '-c',
            f'mcp_servers.lumenstep.env={{LUMEN_MCP_SESSION_TOKEN={json.dumps(req.mcp_session_token)}}}',
        ])
    return cmd


def build_grok_command(binary: str, req: TurnRequest) -> list[str]:
    cmd = [
        binary,
        '-p',
        req.prompt,
        '--output-format', 'stream-json',
        '--include-partial-messages',
        '--cwd', req.cwd,
    ]
    if req.model:
        cmd.extend(['-m', req.model])
    if req.remote_session_id:
        cmd.extend(['-r', req.remote_session_id])
    for folder in req.attached_folders:
        cmd.extend(['--add-dir', str(folder)])
    if req.full_access:
        cmd.append('--always-approve')
    else:
        cmd.extend(['--permission-mode', 'default'])
    return cmd


# ============================================================================
# Active Turn Runners
# ============================================================================

class BaseTurnHandle:
    def __init__(self):
        self._cancel_event = threading.Event()
        self._proc: subprocess.Popen | None = None
        self._lock = threading.Lock()

    def cancel(self) -> None:
        self._cancel_event.set()
        with self._lock:
            proc = self._proc
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
            except OSError:
                pass


def run_claude_turn(
    binary: str,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    runtime_dir: Path,
) -> str:
    """Execute one streaming turn against `claude -p --input-format stream-json`."""
    cfg_dir = runtime_dir / 'lumen-assistant'
    cfg_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(cfg_dir, 0o700)
    fd, cfg_name = tempfile.mkstemp(prefix='claude-mcp-', suffix='.json', dir=str(cfg_dir))
    cfg_path = Path(cfg_name)
    mcp_env = {}
    if req.mcp_session_token:
        mcp_env['LUMEN_MCP_SESSION_TOKEN'] = req.mcp_session_token
    if req.mcp_socket_path:
        mcp_env['LUMEN_MCP_SOCKET'] = req.mcp_socket_path
    mcp_payload = {
        'mcpServers': {
            'lumenstep': {
                'command': req.mcp_command or resolve_lumen_mcp_command(),
                'args': [],
                'env': mcp_env,
            }
        }
    }
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            json.dump(mcp_payload, f)
        cmd = build_claude_command(binary, req, cfg_path)
        proc = subprocess.Popen(
            cmd,
            cwd=req.cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=_child_env(req),
        )
        with handle._lock:
            handle._proc = proc

        user_msg = {
            'type': 'user',
            'message': {'role': 'user', 'content': [{'type': 'text', 'text': req.prompt}]},
        }
        assert proc.stdin is not None
        proc.stdin.write(json.dumps(user_msg) + '\n')
        proc.stdin.flush()
        proc.stdin.close()

        collected = []
        saw_deltas = False
        assert proc.stdout is not None
        for line in proc.stdout:
            if handle._cancel_event.is_set():
                break
            raw = line.strip()
            if not raw:
                continue
            try:
                ev = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(ev, dict):
                continue
            sid = ev.get('session_id')
            if isinstance(sid, str) and sid and callable(cb.on_remote_session):
                cb.on_remote_session(sid)

            etype = ev.get('type')
            if etype == 'stream_event':
                inner = ev.get('event') if isinstance(ev.get('event'), dict) else {}
                delta = inner.get('delta') if isinstance(inner.get('delta'), dict) else {}
                dtype = delta.get('type')
                if dtype == 'text_delta' and isinstance(delta.get('text'), str):
                    saw_deltas = True
                    collected.append(delta['text'])
                    if callable(cb.on_text_delta):
                        cb.on_text_delta(delta['text'])
                elif dtype == 'thinking_delta' and isinstance(delta.get('thinking'), str):
                    if callable(cb.on_thinking_delta):
                        cb.on_thinking_delta(delta['thinking'])
            elif etype == 'assistant':
                msg = ev.get('message') if isinstance(ev.get('message'), dict) else {}
                for block in msg.get('content') or ():
                    if not isinstance(block, dict):
                        continue
                    if block.get('type') == 'tool_use' and callable(cb.on_tool_event):
                        cb.on_tool_event(
                            str(block.get('id') or uuid.uuid4().hex[:8]),
                            str(block.get('name') or 'tool'),
                            'running',
                            json.dumps(block.get('input') or {}, ensure_ascii=False)[:200],
                        )
                    elif block.get('type') == 'text' and not saw_deltas and isinstance(block.get('text'), str):
                        collected.append(block['text'])
                        if callable(cb.on_text_delta):
                            cb.on_text_delta(block['text'])
            elif etype == 'user':
                msg = ev.get('message') if isinstance(ev.get('message'), dict) else {}
                for block in msg.get('content') or ():
                    if isinstance(block, dict) and block.get('type') == 'tool_result' and callable(cb.on_tool_event):
                        cb.on_tool_event(
                            str(block.get('tool_use_id') or ''),
                            '',
                            'error' if block.get('is_error') else 'done',
                            '',
                        )
            elif etype == 'result':
                res_txt = ev.get('result')
                if isinstance(res_txt, str) and res_txt and not collected:
                    collected.append(res_txt)
                    if callable(cb.on_text_delta):
                        cb.on_text_delta(res_txt)

        proc.wait(timeout=5.0)
        if not collected and proc.returncode not in (0, None) and not handle._cancel_event.is_set():
            err_out = (proc.stderr.read() if proc.stderr else '').strip()
            raise RuntimeError(err_out or f'Claude CLI exited with code {proc.returncode}')
        return ''.join(collected)
    finally:
        try:
            cfg_path.unlink(missing_ok=True)
        except OSError:
            pass


def run_acp_turn(
    binary: str,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    *,
    is_agy: bool = True,
    extra_args: list[str] | None = None,
) -> str:
    """Execute one streaming turn over Agent Client Protocol (ACP) JSON-RPC 2.0 stdio."""
    cmd = build_acp_command(binary, req, extra_args=extra_args, is_agy=is_agy)
    proc = subprocess.Popen(
        cmd,
        cwd=req.cwd,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=_child_env(req),
    )
    with handle._lock:
        handle._proc = proc

    assert proc.stdin is not None and proc.stdout is not None
    write_lock = threading.Lock()
    next_id = 1
    pending: dict[int, tuple[threading.Event, dict]] = {}
    collected: list[str] = []

    def _send(obj: dict) -> None:
        with write_lock:
            proc.stdin.write(json.dumps(obj, separators=(',', ':')) + '\n')
            proc.stdin.flush()

    def _rpc(method: str, params: dict, timeout: float = 300.0) -> dict:
        nonlocal next_id
        rid = next_id
        next_id += 1
        ev = threading.Event()
        box: dict = {}
        pending[rid] = (ev, box)
        _send({'jsonrpc': '2.0', 'id': rid, 'method': method, 'params': params})
        if not ev.wait(timeout):
            pending.pop(rid, None)
            raise TimeoutError(f'ACP request {method} timed out.')
        if 'error' in box:
            err = box['error']
            msg = err.get('message') if isinstance(err, dict) else str(err)
            raise RuntimeError(str(msg or f'ACP {method} failed'))
        return box.get('result') if isinstance(box.get('result'), dict) else {}

    def _reader() -> None:
        for line in proc.stdout:
            raw = line.strip()
            if not raw:
                continue
            try:
                msg = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(msg, dict):
                continue
            if 'id' in msg and ('result' in msg or 'error' in msg):
                entry = pending.pop(msg['id'], None)
                if entry is not None:
                    ev, box = entry
                    if 'error' in msg:
                        box['error'] = msg['error']
                    else:
                        box['result'] = msg.get('result')
                    ev.set()
                continue

            method = msg.get('method')
            params = msg.get('params') if isinstance(msg.get('params'), dict) else {}
            if method == 'session/update':
                upd = params.get('update') if isinstance(params.get('update'), dict) else params
                kind = upd.get('sessionUpdate') or upd.get('type')
                content = upd.get('content') if isinstance(upd.get('content'), dict) else {}
                if kind == 'agent_message_chunk':
                    txt = content.get('text') if isinstance(content.get('text'), str) else str(upd.get('text') or '')
                    if txt:
                        collected.append(txt)
                        if callable(cb.on_text_delta):
                            cb.on_text_delta(txt)
                elif kind == 'agent_thought_chunk':
                    txt = content.get('text') if isinstance(content.get('text'), str) else ''
                    if txt and callable(cb.on_thinking_delta):
                        cb.on_thinking_delta(txt)
                elif kind in ('tool_call', 'tool_call_update') and callable(cb.on_tool_event):
                    st = str(upd.get('status') or ('running' if kind == 'tool_call' else 'done'))
                    cb.on_tool_event(
                        str(upd.get('toolCallId') or uuid.uuid4().hex[:8]),
                        str(upd.get('title') or upd.get('name') or 'tool'),
                        'done' if st in ('completed', 'done') else ('error' if st == 'failed' else 'running'),
                        '',
                    )
            elif method == 'session/request_permission' and 'id' in msg:
                req_id = msg['id']
                options = params.get('options') if isinstance(params.get('options'), list) else []
                tc = params.get('toolCall') if isinstance(params.get('toolCall'), dict) else {}
                title = str(tc.get('title') or params.get('title') or 'Allow agent tool?')
                approved = True
                if not req.full_access and callable(cb.on_permission_request):
                    approved = bool(cb.on_permission_request(title, json.dumps(tc)[:300], title))
                allow_id = 'allow_once'
                reject_id = 'reject_once'
                for opt in options:
                    if isinstance(opt, dict):
                        okind = str(opt.get('kind') or '')
                        oid = str(opt.get('optionId') or '')
                        if 'allow' in okind and oid:
                            allow_id = oid
                        elif 'reject' in okind and oid:
                            reject_id = oid
                chosen = allow_id if approved else reject_id
                _send({'jsonrpc': '2.0', 'id': req_id, 'result': {'outcome': {'outcome': 'selected', 'optionId': chosen}}})

        for _rid, (ev, box) in list(pending.items()):
            box['error'] = {'message': 'ACP process exited.'}
            ev.set()

    reader_thread = threading.Thread(target=_reader, daemon=True)
    reader_thread.start()
    try:
        _rpc(
            'initialize',
            {
                'protocolVersion': 1,
                'clientCapabilities': {},
                'clientInfo': {'name': 'LumenAssistant', 'version': '0.10.0'},
            },
            timeout=20.0,
        )
        mcp_env = []
        if req.mcp_session_token:
            mcp_env.append({'name': 'LUMEN_MCP_SESSION_TOKEN', 'value': req.mcp_session_token})
        if req.mcp_socket_path:
            mcp_env.append({'name': 'LUMEN_MCP_SOCKET', 'value': req.mcp_socket_path})
        mcp_servers = [
            {
                'name': 'lumenstep',
                'command': req.mcp_command or resolve_lumen_mcp_command(),
                'args': [],
                'env': mcp_env,
            }
        ]
        sess_res = _rpc('session/new', {'cwd': req.cwd, 'mcpServers': mcp_servers}, timeout=20.0)
        session_id = str(sess_res.get('sessionId') or '')
        if session_id and callable(cb.on_remote_session):
            cb.on_remote_session(session_id)
        _rpc(
            'session/prompt',
            {'sessionId': session_id, 'prompt': [{'type': 'text', 'text': req.prompt}]},
            timeout=600.0,
        )
        return ''.join(collected)
    finally:
        try:
            proc.terminate()
            proc.wait(timeout=2.0)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass


def run_codex_turn(
    binary: str,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
) -> str:
    """Execute one streaming turn over `codex app-server` JSON-RPC 2.0 stdio."""
    cmd = build_codex_command(binary, req)
    proc = subprocess.Popen(
        cmd,
        cwd=req.cwd,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=_child_env(req),
    )
    with handle._lock:
        handle._proc = proc

    assert proc.stdin is not None and proc.stdout is not None
    write_lock = threading.Lock()
    next_id = 1
    pending: dict[int, tuple[threading.Event, dict]] = {}
    turn_done = threading.Event()
    collected: list[str] = []

    def _send(obj: dict) -> None:
        with write_lock:
            proc.stdin.write(json.dumps(obj, separators=(',', ':')) + '\n')
            proc.stdin.flush()

    def _rpc(method: str, params: dict, timeout: float = 30.0) -> dict:
        nonlocal next_id
        rid = next_id
        next_id += 1
        ev = threading.Event()
        box: dict = {}
        pending[rid] = (ev, box)
        _send({'jsonrpc': '2.0', 'id': rid, 'method': method, 'params': params})
        if not ev.wait(timeout):
            pending.pop(rid, None)
            raise TimeoutError(f'Codex app-server {method} timed out.')
        if 'error' in box:
            err = box['error']
            msg = err.get('message') if isinstance(err, dict) else str(err)
            raise RuntimeError(str(msg or f'Codex {method} failed'))
        return box.get('result') if isinstance(box.get('result'), dict) else {}

    def _reader() -> None:
        for line in proc.stdout:
            raw = line.strip()
            if not raw:
                continue
            try:
                msg = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(msg, dict):
                continue
            if 'id' in msg and ('result' in msg or 'error' in msg):
                entry = pending.pop(msg['id'], None)
                if entry is not None:
                    ev, box = entry
                    if 'error' in msg:
                        box['error'] = msg['error']
                    else:
                        box['result'] = msg.get('result')
                    ev.set()
                continue

            method = msg.get('method') or ''
            params = msg.get('params') if isinstance(msg.get('params'), dict) else {}
            if method == 'item/agentMessage/delta':
                delta = str(params.get('delta') or '')
                if delta:
                    collected.append(delta)
                    if callable(cb.on_text_delta):
                        cb.on_text_delta(delta)
            elif method in ('item/started', 'item/completed') and callable(cb.on_tool_event):
                item = params.get('item') if isinstance(params.get('item'), dict) else {}
                itype = str(item.get('type') or '')
                if itype in ('mcpToolCall', 'commandExecution', 'fileChange'):
                    label = str(item.get('tool') or item.get('command') or itype)
                    cb.on_tool_event(
                        str(item.get('id') or uuid.uuid4().hex[:8]),
                        label[:80],
                        'running' if method == 'item/started' else 'done',
                        '',
                    )
            elif method in ('item/commandExecution/requestApproval', 'item/fileChange/requestApproval') and 'id' in msg:
                approved = True
                if not req.full_access and callable(cb.on_permission_request):
                    detail = str(params.get('command') or params.get('reason') or json.dumps(params)[:280])
                    approved = bool(cb.on_permission_request('Allow Codex action?', detail, method))
                _send({'jsonrpc': '2.0', 'id': msg['id'], 'result': {'decision': 'accept' if approved else 'decline'}})
            elif method == 'turn/completed':
                turn_done.set()

        turn_done.set()
        for _rid, (ev, box) in list(pending.items()):
            box['error'] = {'message': 'Codex app-server exited.'}
            ev.set()

    threading.Thread(target=_reader, daemon=True).start()
    try:
        _rpc('initialize', {'clientInfo': {'name': 'LumenAssistant', 'version': '0.10.0'}}, timeout=15.0)
        _send({'jsonrpc': '2.0', 'method': 'initialized', 'params': {}})
        approval = 'never' if req.full_access else 'on-request'
        sandbox = 'danger-full-access' if req.full_access else 'workspace-write'
        if req.remote_session_id:
            t_res = _rpc('thread/resume', {'threadId': req.remote_session_id}, timeout=20.0)
        else:
            t_res = _rpc(
                'thread/start',
                {'cwd': req.cwd, 'approvalPolicy': approval, 'sandbox': sandbox},
                timeout=20.0,
            )
        thread_obj = t_res.get('thread') if isinstance(t_res.get('thread'), dict) else t_res
        tid = str(thread_obj.get('id') or req.remote_session_id or '')
        if tid and callable(cb.on_remote_session):
            cb.on_remote_session(tid)
        _rpc(
            'turn/start',
            {
                'threadId': tid,
                'input': [{'type': 'text', 'text': req.prompt}],
                'cwd': req.cwd,
                'approvalPolicy': approval,
            },
            timeout=20.0,
        )
        while not turn_done.wait(0.25):
            if handle._cancel_event.is_set():
                break
        return ''.join(collected)
    finally:
        try:
            proc.terminate()
            proc.wait(timeout=2.0)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass


def run_grok_turn(
    binary: str,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
) -> str:
    """Execute one streaming turn over `grok -p --output-format stream-json`."""
    cmd = build_grok_command(binary, req)
    proc = subprocess.Popen(
        cmd,
        cwd=req.cwd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=_child_env(req),
    )
    with handle._lock:
        handle._proc = proc
    collected: list[str] = []
    assert proc.stdout is not None
    for line in proc.stdout:
        if handle._cancel_event.is_set():
            break
        raw = line.strip()
        if not raw:
            continue
        try:
            ev = json.loads(raw)
        except ValueError:
            collected.append(line)
            if callable(cb.on_text_delta):
                cb.on_text_delta(line)
            continue
        if not isinstance(ev, dict):
            continue
        sid = ev.get('session_id') or ev.get('sessionId')
        if isinstance(sid, str) and sid and callable(cb.on_remote_session):
            cb.on_remote_session(sid)
        txt = ev.get('delta') or ev.get('text') or ev.get('result')
        if isinstance(txt, str) and txt:
            collected.append(txt)
            if callable(cb.on_text_delta):
                cb.on_text_delta(txt)
    proc.wait(timeout=5.0)
    return ''.join(collected)


def run_fixture_turn(
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    runtime_dir: Path,
) -> str:
    """Deterministic offline test runner (`LUMEN_ASSISTANT_TEST=1`) driving real `lumen-mcp`."""
    fixture_file = runtime_dir / 'lumen-assistant-test.json'
    spec: dict = {}
    if fixture_file.is_file():
        try:
            loaded = json.loads(fixture_file.read_text(encoding='utf-8'))
            if isinstance(loaded, dict):
                spec = loaded
        except (OSError, ValueError):
            pass

    if callable(cb.on_remote_session):
        cb.on_remote_session(req.remote_session_id or f'fixture-{uuid.uuid4().hex[:8]}')

    delay_ms = int(spec.get('delay_ms') or 30)

    # Optional inline CLI permission request simulation
    perm_spec = spec.get('request_permission')
    if isinstance(perm_spec, dict) and not req.full_access and callable(cb.on_permission_request):
        approved = bool(
            cb.on_permission_request(
                str(perm_spec.get('title') or 'Allow command?'),
                str(perm_spec.get('detail') or 'python3 script.py'),
                str(perm_spec.get('tool') or 'Bash'),
            )
        )
        if not approved:
            msg = 'Cancelled because permission was denied.'
            if callable(cb.on_text_delta):
                cb.on_text_delta(msg)
            return msg

    # Optional real `lumen-mcp` stdio subprocess calls
    tool_outputs: list[str] = []
    mcp_calls = spec.get('mcp_calls')
    if isinstance(mcp_calls, list) and mcp_calls:
        mcp_bin = req.mcp_command or resolve_lumen_mcp_command()
        mcp_proc = subprocess.Popen(
            [mcp_bin],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=_child_env(req),
        )
        try:
            assert mcp_proc.stdin is not None and mcp_proc.stdout is not None
            mcp_proc.stdin.write(
                json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2024-11-05'}}) + '\n'
            )
            mcp_proc.stdin.flush()
            mcp_proc.stdout.readline()

            for idx, call in enumerate(mcp_calls, start=2):
                if handle._cancel_event.is_set():
                    break
                tname = str(call.get('name') or '')
                targs = call.get('arguments') if isinstance(call.get('arguments'), dict) else {}
                tid = f'tc-{idx}'
                if callable(cb.on_tool_event):
                    cb.on_tool_event(tid, f'lumen-mcp · {tname}', 'running', json.dumps(targs)[:160])
                mcp_proc.stdin.write(
                    json.dumps({'jsonrpc': '2.0', 'id': idx, 'method': 'tools/call', 'params': {'name': tname, 'arguments': targs}}) + '\n'
                )
                mcp_proc.stdin.flush()
                resp_line = mcp_proc.stdout.readline()
                parsed_resp = json.loads(resp_line) if resp_line else {}
                result_obj = parsed_resp.get('result') if isinstance(parsed_resp, dict) else {}
                is_err = bool(result_obj.get('isError'))
                content_list = result_obj.get('content') or []
                first_txt = content_list[0].get('text', '') if content_list and isinstance(content_list[0], dict) else ''
                tool_outputs.append(f'{tname}: {first_txt}')
                if callable(cb.on_tool_event):
                    cb.on_tool_event(tid, f'lumen-mcp · {tname}', 'error' if is_err else 'done', first_txt[:160])
        finally:
            try:
                mcp_proc.terminate()
                mcp_proc.wait(timeout=2.0)
            except Exception:
                pass

    hold_ms = int(spec.get('hold_ms') or 0)
    if hold_ms > 0:
        end_t = time.monotonic() + (hold_ms / 1000.0)
        while time.monotonic() < end_t:
            if handle._cancel_event.is_set():
                return 'Stopped.'
            time.sleep(0.05)

    reply_text = str(spec.get('reply') or f'Completed: {req.prompt}')
    if tool_outputs and spec.get('append_tool_output'):
        reply_text += '\n' + '\n'.join(tool_outputs)

    chunks = [reply_text[i:i + 24] for i in range(0, len(reply_text), 24)] or [reply_text]
    out_parts = []
    for ch in chunks:
        if handle._cancel_event.is_set():
            break
        if delay_ms > 0:
            time.sleep(min(0.1, delay_ms / 1000.0))
        out_parts.append(ch)
        if callable(cb.on_text_delta):
            cb.on_text_delta(ch)
    return ''.join(out_parts)


def execute_provider_turn(
    provider_spec: dict,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    runtime_dir: Path,
) -> str:
    if test_mode_enabled():
        return run_fixture_turn(req, cb, handle, runtime_dir)
    protocol = str(provider_spec.get('protocol') or 'acp')
    bin_spec = str(provider_spec.get('binary') or provider_spec.get('command') or '')
    binary = find_cli_binary(bin_spec)
    if not binary:
        raise RuntimeError(f"{provider_spec.get('name', 'Agent')} CLI (`{bin_spec}`) is not installed.")
    if protocol == 'claude_stream':
        return run_claude_turn(binary, req, cb, handle, runtime_dir)
    if protocol == 'codex_app_server':
        return run_codex_turn(binary, req, cb, handle)
    if protocol == 'grok_stream':
        return run_grok_turn(binary, req, cb, handle)
    extra_args = shlex.split(str(provider_spec.get('args') or '')) if provider_spec.get('args') else None
    is_agy = (provider_spec.get('id') == 'antigravity')
    return run_acp_turn(binary, req, cb, handle, is_agy=is_agy, extra_args=extra_args)
