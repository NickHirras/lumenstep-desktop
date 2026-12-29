# SPDX-License-Identifier: GPL-2.0-or-later
"""AI authoring, compact 4K-token guide & 1-turn automatic repair for Personal Apps.

Uses whichever subscription CLI agent or on-device model (`lumenstep-inference`)
the user connected in System Settings -> Actions & AI. Never stores API keys or
bundles proprietary agent binaries. Supports `LUMEN_APP_AUTHOR_FIXTURE` in tests.
"""
from __future__ import annotations

import json
import math
import os
from pathlib import Path
import re
import tempfile
from typing import Any, Callable

import personal_apps

MAX_REPLY_CHARS = 240_000

# Kept compact (<= ~850 tokens) so COMPACT_GUIDE + app.json + app.py + remedies + reply <= 4,096 tokens.
COMPACT_GUIDE = """Build a LumenStep Personal App. Reply ONLY with one JSON object:
{"manifest": <app.json>, "app_py": "<app.py>", "summary": "<one plain sentence>"}

app.json:
- "app": 1, "name": <=32 chars, "icon": gauge|table|notes|folder|camera|mic|share|chart|contacts|calendar|globe|code|layers|check|plus|search|trash|edit|play|settings|sparkles|box|mail
- "window": {"kind": "utility"|"document", "width": 360..1440, "height": 280..960}
- "menus": [{"title": "File", "items": [{"title": "...", "action": "fn", "key": "e", "enabled": "$flag"}]}]
- "state": initial dict of every $key bound in root/menus
- "grants": {} or {"hosts": ["api.example.com"]}
- "root": node with unique "id" and "type" (NO pixel frame/rect/top/left):
  Containers: split(sidebar,detail), tabs|tab_sidebar(pages:[{id,title,view}]), stack(axis:vertical|horizontal,gap,children), group(title,children), scroll(child), toolbar(children)
  Data: form(title,submit_label,action,fields:[{key,label,required,remedy}],pairs:[[a,b]]), table(label,columns:[{key,label}]|$c,rows:$r,selected:$s,select_action), list(label,items:$r,selected:$s,select_action), reader(label,title,articles:$a,selected:$s,select_action), chart(label,unit,style:area|line|bars,values:$v), stat(label,value:$v)
  Creative: editor(label,value:$t,monospace,change_action), markdown(markdown:$m), html_preview(label,html:$h,preview_url:$u), canvas(label,width,height,items:$b,selected:$s,select_action,move_action)
  Controls: button(label,icon,role:primary|tonal|outlined|subtle,destructive,action,enabled), choice(label,value:$v,options:$o,change_action), segments(label,options:[],value:$v,change_action), search(label,value:$q,placeholder,change_action), field(label,value:$v,change_action), switch(label,checked:$b,change_action), text(text:$t,role,tone)

app.py (Python 3 stdlib + built-in lumen SDK, zero pip):
from lumen import App
app = App()
@app.init
def init(ctx): ...
@app.action("name")
def fn(ctx, args): ...
ctx API: ctx.state, ctx.storage (Path), ctx.db.query(sql,p)/exec(sql,p), ctx.open_file(types=[...]), ctx.save_file(name,data), ctx.confirm(title,desc,verb), ctx.progress(label,done,total), ctx.toast(msg), ctx.focus(id), ctx.remedy(field,msg), ctx.http_json(url), ctx.ocr(bytes), ctx.transcribe(stream), ctx.send_to_notes(title,body), ctx.notify(title,body), ctx.serve_static_preview({"index.html":html}), ctx.open_url(url), ctx.format_date/time/number.
"""

FULL_GUIDE = COMPACT_GUIDE + """
Rules:
- Keep state keys synchronized: every "$key" used in app.json must exist in "state".
- Every action referenced in app.json (action, select_action, change_action, move_action, activate_action) MUST have a matching @app.action("...") function in app.py.
- Give every interactive control a readable "label" or "title" for AT-SPI accessibility.
- Use ctx.db (SQLite) for structured data (CRM deals, trackers, inventories, notes) and seed helpful sample rows only when tables are empty.
- Never use raw pixel coordinates outside canvas items. Use split, stack, tabs and toolbar containers so compact 320px windows reflow cleanly.
"""


class AuthorError(RuntimeError):
    """Raised when an AI authoring reply cannot be parsed or completed."""


def estimate_tokens(text: str) -> int:
    return int(math.ceil(len(text or '') / 3.8))


def build_author_request(
    prompt: str,
    *,
    compact: bool = False,
    base_manifest: dict[str, Any] | None = None,
    base_source_py: str | None = None,
    attempt: dict[str, Any] | None = None,
    problems: list[str] | None = None,
    error_context: dict[str, Any] | None = None,
) -> str:
    parts = [COMPACT_GUIDE if compact else FULL_GUIDE]
    if base_manifest is not None and base_source_py is not None:
        parts.append('\nCurrent app.json:\n' + json.dumps(base_manifest, indent=None if compact else 2))
        parts.append('\nCurrent app.py:\n' + base_source_py)
    if error_context:
        parts.append(
            '\nRuntime error to fix:\n'
            + json.dumps({
                'handler': error_context.get('handler', ''),
                'line': error_context.get('line', 0),
                'exc_type': error_context.get('exc_type', ''),
                'message': error_context.get('message', ''),
            })
        )
    if attempt and problems:
        parts.append('\nPrevious attempt failed validation:\n- ' + '\n- '.join(problems[:6]))
        parts.append('\nFix every listed issue and reply with the corrected JSON object only.')
    parts.append('\nUser request:\n' + str(prompt or '').strip())
    return '\n'.join(parts).strip()


def _extract_json_object(raw: str) -> dict[str, Any]:
    text = str(raw or '').strip()
    if len(text) > MAX_REPLY_CHARS:
        raise AuthorError('The assistant reply was too large to read.')
    fence = re.search(r'```(?:json)?\s*(\{.*\})\s*```', text, re.S)
    candidate = fence.group(1) if fence else text
    if not candidate.startswith('{'):
        start = candidate.find('{')
        end = candidate.rfind('}')
        if start >= 0 and end > start:
            candidate = candidate[start:end + 1]
    try:
        parsed = json.loads(candidate)
    except ValueError as exc:
        raise AuthorError(f'The assistant did not return valid app JSON ({exc}).') from exc
    if not isinstance(parsed, dict):
        raise AuthorError('Expected a JSON object from the assistant.')
    return parsed


def parse_author_reply(raw: str) -> dict[str, Any]:
    data = _extract_json_object(raw)
    if 'cannot' in data and isinstance(data['cannot'], str) and data['cannot'].strip():
        return {'cannot': data['cannot'].strip()}
    manifest = data.get('manifest')
    app_py = data.get('app_py')
    if not isinstance(manifest, dict) or not isinstance(app_py, str):
        raise AuthorError('Assistant reply is missing "manifest" or "app_py".')
    return {
        'manifest': manifest,
        'app_py': app_py,
        'summary': str(data.get('summary') or '').strip() or f'Updated {manifest.get("name", "your app")}.',
    }


def _fixture_author() -> dict[str, Any] | None:
    fx = os.environ.get('LUMEN_APP_AUTHOR_FIXTURE', '').strip()
    if not fx:
        return None
    return {
        'provider_id': 'fixture',
        'provider_name': 'Fixture Agent',
        'model': 'fixture-1',
        'model_label': 'Fixture 1',
        'effort': '',
        'fixture_path': fx,
        'spec': {'id': 'fixture', 'name': 'Fixture Agent', 'binary': 'fixture', 'protocol': 'fixture'},
    }


def discover_active_author() -> dict[str, Any] | None:
    """Return the active signed-in Assistant provider or configured on-device model, or None."""
    fx = _fixture_author()
    if fx is not None:
        return fx
    try:
        import assistant_drivers
        import assistant_broker
    except ImportError:
        return None
    cfg_path = Path(os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config') / assistant_broker.CONFIG_FILENAME
    default_pid = 'claude'
    try:
        if cfg_path.is_file():
            cfg = json.loads(cfg_path.read_text(encoding='utf-8'))
            if isinstance(cfg, dict) and isinstance(cfg.get('default_provider'), str):
                default_pid = cfg['default_provider']
    except (OSError, ValueError):
        pass
    specs = list(assistant_drivers.BUILTIN_PROVIDERS)
    if default_pid == 'local':
        specs.insert(0, {'id': 'local', 'name': 'On This Device', 'binary': 'local', 'protocol': 'local'})
    for spec in sorted(specs, key=lambda s: 0 if s['id'] == default_pid else 1):
        try:
            st = assistant_drivers.probe_provider_status(spec)
        except Exception:
            continue
        if st.get('authState') == 'signed_in':
            return {
                'provider_id': spec['id'],
                'provider_name': spec['name'],
                'model': str(st.get('defaultModel') or ''),
                'model_label': str(st.get('defaultModelLabel') or st.get('defaultModel') or 'Default'),
                'effort': str(st.get('defaultEffort') or ''),
                'spec': spec,
            }
    return None


def _run_fixture_turn(fixture_path: str, request: str, attempt_index: int) -> str:
    data = json.loads(Path(fixture_path).read_text(encoding='utf-8'))
    if isinstance(data, list):
        item = data[min(attempt_index, len(data) - 1)]
        return item if isinstance(item, str) else json.dumps(item)
    if isinstance(data, dict) and 'replies' in data and isinstance(data['replies'], list):
        replies = data['replies']
        item = replies[min(attempt_index, len(replies) - 1)]
        return item if isinstance(item, str) else json.dumps(item)
    return json.dumps(data)


def default_ask_fn(author: dict[str, Any]) -> Callable[[str, int], str]:
    if author.get('fixture_path'):
        fx = author['fixture_path']
        return lambda req, idx: _run_fixture_turn(fx, req, idx)
    import assistant_drivers
    runtime = Path(os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR') or tempfile.gettempdir())
    scratch = runtime / 'lumen-app-author'
    scratch.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(scratch, 0o700)
    except OSError:
        pass

    def _ask(request: str, _idx: int) -> str:
        with tempfile.TemporaryDirectory(prefix='app-', dir=str(scratch)) as cwd:
            handle = assistant_drivers.BaseTurnHandle()
            turn = assistant_drivers.TurnRequest(
                prompt=request, cwd=cwd, full_access=False, mcp_command='',
                model=str(author.get('model') or ''), effort=str(author.get('effort') or ''),
            )
            callbacks = assistant_drivers.TurnCallbacks(on_permission_request=lambda *_: False)
            return assistant_drivers.execute_provider_turn(author['spec'], turn, callbacks, handle, runtime)

    return _ask


def generate_app_turn(
    prompt: str,
    *,
    author: dict[str, Any] | None = None,
    ask_fn: Callable[[str, int], str] | None = None,
    base_manifest: dict[str, Any] | None = None,
    base_source_py: str | None = None,
    error_context: dict[str, Any] | None = None,
    on_phase: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Generate or update a personal app with 1 automatic validation-repair turn."""
    active = author if author is not None else discover_active_author()
    if active is None and ask_fn is None:
        return {
            'ok': False,
            'error': 'Connect an AI agent or download an on-device model in System Settings → Actions & AI to generate apps.',
            'needs_agent': True,
        }
    label = f"{active['provider_name']} · {active['model_label']}" if active else 'Assistant'
    compact = bool(active and active.get('provider_id') == 'local')
    caller = ask_fn if ask_fn is not None else default_ask_fn(active)

    attempt: dict[str, Any] | None = None
    problems: list[str] = []
    for attempt_idx in (0, 1):
        if on_phase:
            if attempt_idx == 0:
                on_phase(f"Asking {active['provider_name'] if active else 'Assistant'}…")
            else:
                on_phase('Fixing a problem…')
        req = build_author_request(
            prompt,
            compact=compact,
            base_manifest=base_manifest,
            base_source_py=base_source_py,
            attempt=attempt,
            problems=problems,
            error_context=error_context,
        )
        try:
            raw = caller(req, attempt_idx)
            parsed = parse_author_reply(raw)
        except AuthorError as exc:
            if attempt_idx == 0:
                problems = [str(exc)]
                attempt = {'error': str(exc)}
                continue
            return {'ok': False, 'error': str(exc), 'agent': label, 'attempts': attempt_idx + 1}

        if 'cannot' in parsed:
            return {'ok': False, 'cannot': parsed['cannot'], 'error': parsed['cannot'], 'agent': label, 'attempts': attempt_idx + 1}

        if on_phase:
            on_phase('Checking 4 layouts…')
        report = personal_apps.validate_personal_app(parsed['manifest'], parsed['app_py'], origin='local')
        if report['ok']:
            return {
                'ok': True,
                'manifest': parsed['manifest'],
                'app_py': parsed['app_py'],
                'summary': parsed['summary'],
                'validation': report,
                'agent': label,
                'attempts': attempt_idx + 1,
                'repaired': attempt_idx > 0,
            }
        problems = [
            f"{err.get('path', 'app')}: {err.get('error', '')} Fix: {err.get('fix', '')}".strip()
            for err in report['errors'][:6]
        ]
        attempt = parsed

    return {
        'ok': False,
        'error': f'{label} returned an app that did not pass the desktop checks. Nothing was changed.',
        'detail': '\n'.join(problems),
        'problems': problems,
        'agent': label,
        'attempts': 2,
    }
