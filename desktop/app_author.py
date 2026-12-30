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
COMPACT_GUIDE = """Build a LumenStep Personal App. Reply ONLY with these three blocks (no prose outside):
SUMMARY: <one plain sentence>
```app.json
<valid JSON manifest>
```
```app.py
<raw Python 3 code, NOT JSON-escaped>
```

app.json:
- "app": 1, "name": <=32 chars, "icon": gauge|table|notes|folder|camera|mic|share|chart|contacts|calendar|globe|code|layers|check|plus|search|trash|edit|play|settings|sparkles|box|mail
- "window": {"kind": "utility"|"document", "width": 360..1440, "height": 280..960}
- "menus": [{"title": "File", "items": [{"title": "...", "action": "fn", "key": "e", "enabled": "$flag"}]}]
- "state": initial dict of every $key bound in root/menus
- "grants": {} or {"hosts": ["api.example.com"]}
- "root": node with unique "id" and "type" (NO pixel frame/rect/top/left):
  Containers: split(sidebar,detail), tabs|tab_sidebar(pages:[{id,title,view}]), stack(axis:vertical|horizontal,gap,children), group(title,children), scroll(child), toolbar(children)
  Data: form(title,submit_label,action,fields:[{key,label,required,remedy}],pairs:[[a,b]]), table(label,columns:[{key,label}]|$c,rows:$r,selected:$s,select_action), list(label,items:$r,selected:$s,select_action), reader(label,title,articles:$a,selected:$s,select_action), chart(label,unit,style:area|line|bars,values:$v), stat(label,value:$v), image(label,src:$path,height:148,placeholder)
  Creative: editor(label,value:$t,monospace,change_action), markdown(markdown:$m), html_preview(label,html:$h,preview_url:$u), canvas(label,width,height,items:$b,selected:$s,select_action,move_action)
  Controls: button(label,icon,role:primary|tonal|outlined|subtle,destructive,action,enabled), choice(label,value:$v,options:$o,change_action), segments(label,options:[],value:$v,change_action), search(label,value:$q,placeholder,change_action), field(label,value:$v,change_action), switch(label,checked:$b,change_action), text(text:$t,role,tone:ink|secondary|accent|success|warning|danger)

app.py (Python 3 stdlib + built-in lumen SDK, zero pip):
from lumen import App
app = App()
@app.init
def init(ctx): ...
@app.action("name")
def fn(ctx, args): ...
ctx API: ctx.state, ctx.storage (Path), ctx.db.query(sql,p)/exec(sql,p), ctx.open_file(types=[...]) (has .name & .read()), ctx.pick_attachment(subdir,types,title) -> {rel_path,name,size}|None, ctx.save_attachment(name,bytes,subdir)->rel_path, ctx.open_attachment(rel_path), ctx.save_file(name,data), ctx.confirm(title,desc,verb), ctx.progress(label,done,total), ctx.toast(msg), ctx.focus(id), ctx.remedy(field,msg), ctx.http_json(url), ctx.ocr(path_or_bytes), ctx.ask_ai(prompt), ctx.transcribe(stream), ctx.send_to_notes(title,body), ctx.notify(title,body), ctx.serve_static_preview({"index.html":html}), ctx.open_url(url), ctx.format_date/time/number.
"""

FULL_GUIDE = COMPACT_GUIDE + """
Rules:
- Keep state keys synchronized: every "$key" used in app.json must exist in "state".
- Every action referenced in app.json (action, select_action, change_action, move_action, activate_action) MUST have a matching @app.action("...") function in app.py.
- Give every interactive control a readable "label" or "title" for AT-SPI accessibility.
- Use ctx.db (SQLite) for structured data and seed helpful sample rows only when tables are empty. When seeding related tables, capture parent IDs via `pid = ctx.db.exec('INSERT INTO ...', ...).lastrowid` rather than assuming hardcoded IDs, and delete related child rows when deleting a parent. When updating an existing app, ALWAYS preserve existing tables and data using CREATE TABLE IF NOT EXISTS and safe ALTER TABLE migrations (checking PRAGMA table_info first).
- Use the "image" node bound to a relative attachment path (returned by ctx.pick_attachment()) to display attached photos on screen.
- For OCR auto-fill from an image receipt: call att = ctx.pick_attachment(types=["png","jpg","jpeg"]), run text = ctx.ocr(att["rel_path"]), parse values (with regex/dates and optionally ctx.ask_ai(...)), populate the form's state keys, and keep att["rel_path"] in state so saving links the receipt.
- For table rows, include a unique string "key" in every row dict and bind "columns" as [{"key":"col","label":"Label"},...]. For list items, use {"key":"id","title":"...","detail":"...","icon":"..."}.
- For form nodes, declare every field key in top-level "state" and give every field a short helpful "remedy".
- Wrap long multi-section vertical panels in a "scroll" node (with "child": {"id": ..., "type": "stack", ...}) so tall forms, tables, and image previews remain fully reachable.
- Never use raw pixel coordinates outside canvas items. Use split, stack, tabs, scroll and toolbar containers so compact 320px windows reflow cleanly.
- IMPORTANT: `split` uses `"sidebar": {...}` and `"detail": {...}` (NEVER `"children"`!). Use `window: {"kind": "document", "width": 1040, "height": 700}` for multi-pane apps.
- IMPORTANT: `app = App()` ONLY has `@app.init` and `@app.action("name")`. NEVER access `app.storage`, `app.db`, `app.state`, or `sqlite3.connect` at module top level. Always use `ctx.db.exec(sql, params)` and `ctx.db.query(sql, params)` (returns `list[dict]` rows supporting both `row["col"]` and `row[0]`) inside `@app.init` / `@app.action` handlers (passing `ctx` into helpers).
- Form submit passes field values in BOTH `args["field_key"]` and `ctx.state["field_key"]`; setting `ctx.state["field_key"] = "..."` updates the form field on screen (ideal for Edit, Clear, and OCR Auto-Fill). List/table `select_action` receives `args["key"]` (and `args["id"]`).
- Prefer `"menus": []` unless every menu item `"action"` has an exact matching `@app.action("...")` function in `app.py`.

Minimal valid skeleton:
SUMMARY: Simple project notes app with SQLite, photo attachment, and export.
```app.json
{
  "app": 1,
  "name": "Project Notes",
  "icon": "notes",
  "window": {"kind": "document", "width": 1040, "height": 700},
  "menus": [],
  "grants": {},
  "state": {"items": [], "selected_key": "", "title": "", "body": "", "photo_path": ""},
  "root": {
    "id": "main_split",
    "type": "split",
    "sidebar": {
      "id": "item_list", "type": "list", "label": "Items",
      "items": "$items", "selected": "$selected_key", "select_action": "select_item"
    },
    "detail": {
      "id": "detail_scroll", "type": "scroll",
      "child": {
        "id": "detail_stack", "type": "stack", "axis": "vertical", "gap": 12,
        "children": [
          {"id": "photo", "type": "image", "label": "Photo", "src": "$photo_path", "height": 180, "placeholder": "No photo"},
          {"id": "item_form", "type": "form", "title": "Item", "submit_label": "Save", "action": "save_item",
           "fields": [{"key": "title", "label": "Title", "required": true, "remedy": "Enter a title."}], "pairs": []},
          {"id": "attach_btn", "type": "button", "label": "Attach Photo", "role": "tonal", "action": "attach_photo"}
        ]
      }
    }
  }
}
```
```app.py
from lumen import App

app = App()

def _refresh(ctx):
    rows = ctx.db.query("SELECT id, title, photo_path FROM items ORDER BY id DESC")
    ctx.state["items"] = [{"key": str(r["id"]), "title": r["title"], "detail": r["photo_path"] or ""} for r in rows]

@app.init
def init(ctx):
    ctx.db.exec("CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, photo_path TEXT)")
    _refresh(ctx)

@app.action("select_item")
def select_item(ctx, args):
    key = args.get("key") or args.get("id") or ""
    rows = ctx.db.query("SELECT * FROM items WHERE id = ?", (key,))
    if rows:
        ctx.state["selected_key"] = key
        ctx.state["title"] = rows[0]["title"]
        ctx.state["photo_path"] = rows[0]["photo_path"] or ""

@app.action("save_item")
def save_item(ctx, args):
    title = (args.get("title") or ctx.state.get("title") or "").strip()
    if not title:
        ctx.remedy("title", "Enter a title.")
        return
    ctx.db.exec("INSERT INTO items (title, photo_path) VALUES (?, ?)", (title, ctx.state.get("photo_path") or ""))
    _refresh(ctx)
    ctx.toast("Saved")

@app.action("attach_photo")
def attach_photo(ctx, args):
    att = ctx.pick_attachment(subdir="photos", types=["png", "jpg", "jpeg"], title="Choose Photo")
    if att:
        ctx.state["photo_path"] = att["rel_path"]
        ctx.toast("Photo attached")
```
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
        if not compact and isinstance(attempt, dict) and isinstance(attempt.get('manifest'), dict) and isinstance(attempt.get('app_py'), str):
            parts.append('\nPrevious draft app.json:\n```app.json\n' + json.dumps(attempt['manifest'], indent=2) + '\n```')
            parts.append('\nPrevious draft app.py:\n```app.py\n' + attempt['app_py'] + '\n```')
        elif not compact and isinstance(attempt, dict) and attempt.get('raw_snippet'):
            parts.append('\nExcerpt from previous reply:\n' + str(attempt['raw_snippet']))
        parts.append('\nPrevious attempt failed validation:\n- ' + '\n- '.join(problems[:6]))
        parts.append(
            '\nFix every listed issue and reply ONLY with:\n'
            'SUMMARY: <one plain sentence>\n'
            '```app.json\n<valid JSON manifest>\n```\n'
            '```app.py\n<raw Python 3 code, NOT JSON-escaped>\n```'
        )
    parts.append('\nUser request:\n' + str(prompt or '').strip())
    return '\n'.join(parts).strip()


def _parse_manifest_json(raw_json: str) -> dict[str, Any]:
    text = str(raw_json or '').strip()
    try:
        parsed = json.loads(text)
    except ValueError:
        cleaned = re.sub(r',\s*([}\]])', r'\1', text)
        try:
            parsed = json.loads(cleaned)
        except ValueError as exc:
            raise AuthorError(f'app.json had invalid JSON ({exc}).') from exc
    if not isinstance(parsed, dict):
        raise AuthorError('app.json must be a JSON object.')
    return parsed


def _extract_fenced_blocks(text: str) -> dict[str, Any] | None:
    jm = re.search(r'```(?:app\.json|json)\s*\n(.*?)\n```[ \t]*(?:\n|$)', text, re.I | re.S)
    pm_open = re.search(r'```(?:app\.py|python|py)\s*\n', text, re.I)
    if not jm or not pm_open:
        return None
    py_start = pm_open.end()
    closes = [m.start() for m in re.finditer(r'\n```[ \t]*(?:\n|$)', text[py_start:])]
    if not closes:
        raise AuthorError('The app.py code block was cut off before closing ```.')
    py_code = text[py_start:py_start + closes[-1]]
    manifest = _parse_manifest_json(jm.group(1))
    sm = re.search(r'^\s*(?:SUMMARY|Summary)\s*:\s*(.+)$', text, re.M)
    summary = sm.group(1).strip() if sm else f'Updated {manifest.get("name", "your app")}.'
    return {'manifest': manifest, 'app_py': py_code.rstrip() + '\n', 'summary': summary}


def _extract_json_object(raw: str) -> dict[str, Any]:
    text = re.sub(r'<think>.*?</think>', '', str(raw or ''), flags=re.S).strip()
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


def _normalize_manifest(manifest: dict[str, Any]) -> dict[str, Any]:
    """Repair harmless structural slips (e.g. 2-child `split`, undeclared form keys)."""
    state = manifest.get('state') if isinstance(manifest.get('state'), dict) else None

    def _walk(node: Any) -> None:
        if not isinstance(node, dict):
            return
        if node.get('type') == 'split' and 'sidebar' not in node and 'detail' not in node:
            ch = node.get('children')
            if isinstance(ch, list) and len(ch) == 2 and all(isinstance(c, dict) for c in ch):
                node['sidebar'] = ch[0]
                node['detail'] = ch[1]
                node.pop('children', None)
        if node.get('type') == 'form' and state is not None:
            for fld in node.get('fields') or []:
                if isinstance(fld, dict) and isinstance(fld.get('key'), str) and fld['key']:
                    state.setdefault(fld['key'], '')
        if 'sidebar' in node:
            _walk(node['sidebar'])
        if 'detail' in node:
            _walk(node['detail'])
        if 'child' in node:
            _walk(node['child'])
        for ch in node.get('children') or []:
            _walk(ch)
        for pg in node.get('pages') or []:
            if isinstance(pg, dict) and 'view' in pg:
                _walk(pg['view'])

    _walk(manifest.get('root'))
    return manifest


def parse_author_reply(raw: str) -> dict[str, Any]:
    text = re.sub(r'<think>.*?</think>', '', str(raw or ''), flags=re.S).strip()
    if len(text) > MAX_REPLY_CHARS:
        raise AuthorError('The assistant reply was too large to read.')
    fenced = _extract_fenced_blocks(text)
    if fenced is not None:
        result = fenced
    else:
        data = _extract_json_object(text)
        if 'cannot' in data and isinstance(data['cannot'], str) and data['cannot'].strip():
            return {'cannot': data['cannot'].strip()}
        manifest = data.get('manifest')
        app_py = data.get('app_py')
        if not isinstance(manifest, dict) or not isinstance(app_py, str):
            raise AuthorError('Assistant reply is missing ```app.json``` or ```app.py``` blocks.')
        result = {
            'manifest': manifest,
            'app_py': app_py,
            'summary': str(data.get('summary') or '').strip() or f'Updated {manifest.get("name", "your app")}.',
        }
    try:
        compile(result['app_py'], 'app.py', 'exec')
    except SyntaxError as exc:
        raise AuthorError(f'app.py syntax error on line {exc.lineno}: {exc.msg}') from exc
    if re.search(r'\bapp\.(?:storage|db|state)\b', result['app_py']):
        raise AuthorError(
            '`app` only has `@app.init` and `@app.action(...)`. '
            'Use `ctx.storage`, `ctx.db`, and `ctx.state` inside handler functions, never at module top level.'
        )
    result['manifest'] = _normalize_manifest(result['manifest'])
    return result


def _assistant_config_path() -> Path:
    filename = 'lumenstep-assistant.json'
    try:
        import assistant_broker
        filename = assistant_broker.CONFIG_FILENAME
    except ImportError:
        pass
    return Path(os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config') / filename


def _load_assistant_prefs() -> dict[str, Any]:
    cfg_path = _assistant_config_path()
    if not cfg_path.is_file():
        return {}
    try:
        cfg = json.loads(cfg_path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}
    return cfg if isinstance(cfg, dict) else {}


def save_preferred_author(author_key: str) -> bool:
    """Persist the user's selected App Builder model key (`provider:model`) in assistant prefs."""
    cleaned = str(author_key or '').strip()
    if not cleaned:
        return False
    cfg_path = _assistant_config_path()
    cfg = _load_assistant_prefs()
    cfg['appBuilderAuthor'] = cleaned
    payload = (json.dumps(cfg, indent=2) + '\n').encode('utf-8')
    try:
        cfg_path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix='.lumen-cfg-', dir=str(cfg_path.parent))
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, 'wb') as fh:
                fh.write(payload)
            os.replace(tmp, cfg_path)
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
        return True
    except OSError:
        return False


def _fixture_author() -> dict[str, Any] | None:
    fx = os.environ.get('LUMEN_APP_AUTHOR_FIXTURE', '').strip()
    if not fx:
        return None
    prov_name = os.environ.get('LUMEN_APP_AUTHOR_PROVIDER', '').strip() or 'Fixture Agent'
    model_label = os.environ.get('LUMEN_APP_AUTHOR_MODEL_LABEL', '').strip() or 'Fixture 1'
    return {
        'key': 'fixture:fixture-1',
        'provider_id': 'fixture',
        'provider_name': prov_name,
        'model': 'fixture-1',
        'model_label': model_label,
        'effort': '',
        'fixture_path': fx,
        'spec': {'id': 'fixture', 'name': prov_name, 'binary': 'fixture', 'protocol': 'fixture'},
    }


def _expand_provider_models(
    pid: str,
    pname: str,
    status: dict[str, Any],
    spec: dict[str, Any],
) -> list[dict[str, Any]]:
    def_model = str(status.get('defaultModel') or '')
    def_label = str(status.get('defaultModelLabel') or def_model or 'Default')
    def_effort = str(status.get('defaultEffort') or '')
    raw_models = status.get('models')
    items: list[dict[str, Any]] = []
    seen: set[str] = set()
    if isinstance(raw_models, list):
        for m in raw_models:
            if not isinstance(m, dict) or m.get('disabled'):
                continue
            mid = str(m.get('id') or '').strip()
            if not mid or mid in seen:
                continue
            seen.add(mid)
            items.append({
                'key': f'{pid}:{mid}',
                'provider_id': pid,
                'provider_name': pname,
                'model': mid,
                'model_label': str(m.get('label') or mid),
                'effort': str(m.get('defaultEffort') or def_effort or ''),
                'is_provider_default': (mid == def_model) or (not def_model and not items),
                'spec': spec,
            })
    if not items and def_model:
        items.append({
            'key': f'{pid}:{def_model}',
            'provider_id': pid,
            'provider_name': pname,
            'model': def_model,
            'model_label': def_label,
            'effort': def_effort,
            'is_provider_default': True,
            'spec': spec,
        })
    elif not items and spec.get('protocol') != 'inference':
        items.append({
            'key': f'{pid}:',
            'provider_id': pid,
            'provider_name': pname,
            'model': '',
            'model_label': def_label,
            'effort': def_effort,
            'is_provider_default': True,
            'spec': spec,
        })
    return items


def list_available_authors() -> list[dict[str, Any]]:
    """Return every connected local/inference and signed-in CLI author/model choice."""
    fx = _fixture_author()
    if fx is not None:
        return [fx]
    cfg = _load_assistant_prefs()
    raw_default = cfg.get('defaultProvider') if isinstance(cfg.get('defaultProvider'), str) else cfg.get('default_provider')
    default_pid = raw_default.strip() if isinstance(raw_default, str) and raw_default.strip() else 'claude'
    saved_key = cfg.get('appBuilderAuthor').strip() if isinstance(cfg.get('appBuilderAuthor'), str) else ''

    candidates: list[dict[str, Any]] = []
    # Connected local inference models & Ollama/Snap services.
    try:
        import local_models
        for prov in local_models.providers():
            if prov.get('authState') == 'signed_in' and (prov.get('defaultModel') or prov.get('models')):
                candidates.extend(_expand_provider_models(str(prov['id']), str(prov['name']), prov, prov))
    except Exception:
        pass

    # Signed-in subscription CLI agents.
    try:
        import assistant_drivers
        for spec in assistant_drivers.BUILTIN_PROVIDERS:
            try:
                st = assistant_drivers.probe_provider_status(spec)
            except Exception:
                continue
            if st.get('authState') == 'signed_in':
                candidates.extend(_expand_provider_models(spec['id'], spec['name'], st, spec))
    except ImportError:
        pass

    def _rank(item: dict[str, Any]) -> int:
        if saved_key and item['key'] == saved_key:
            return 0
        if item['provider_id'] == default_pid:
            return 1 if item.get('is_provider_default') else 2
        return 3 if item.get('is_provider_default') else 4

    indexed = list(enumerate(candidates))
    indexed.sort(key=lambda pair: (_rank(pair[1]), pair[0]))
    return [item for _, item in indexed]


def discover_active_author(author_key: str | None = None) -> dict[str, Any] | None:
    """Return the selected or default signed-in Assistant provider/model, or None."""
    authors = list_available_authors()
    if not authors:
        return None
    wanted = str(author_key or '').strip()
    if wanted:
        for item in authors:
            if item.get('key') == wanted:
                return item
        for item in authors:
            if item.get('provider_id') == wanted:
                return item
    return authors[0]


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


def default_ask_fn(
    author: dict[str, Any],
    on_progress: Callable[[int], None] | None = None,
) -> Callable[[str, int], str]:
    if author.get('fixture_path'):
        fx = author['fixture_path']
        return lambda req, idx: _run_fixture_turn(fx, req, idx)
    if author.get('spec', {}).get('protocol') == 'inference':
        import local_models
        pid = str(author['provider_id'])
        mid = str(author['model'])

        def _ask_local(req: str, _idx: int) -> str:
            chars = 0
            last_reported = 0

            def _chunk(delta: str) -> None:
                nonlocal chars, last_reported
                if not delta or on_progress is None:
                    return
                chars += len(delta)
                approx = max(1, chars // 4)
                if approx - last_reported >= 40:
                    last_reported = approx
                    on_progress(approx)

            return local_models.generate(
                pid,
                mid,
                [{'role': 'user', 'content': req}],
                _chunk,
                lambda: False,
                limit=12288,
            )

        return _ask_local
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


def _dry_run_check_init(
    manifest: dict[str, Any],
    source_py: str,
    existing_db_path: Path | str | None = None,
) -> str | None:
    """Run `@app.init` in a disposable dir (and against a copy of existing DB if present)."""
    import sqlite3
    import subprocess
    import sys
    worker_py = Path(__file__).resolve().parent / 'lumen_app_worker.py'
    if not worker_py.is_file():
        return None

    def _run_one(db_copy_src: Path | None) -> str | None:
        with tempfile.TemporaryDirectory(prefix='lumen-init-check-') as tmp:
            tdir = Path(tmp)
            (tdir / 'app.json').write_text(json.dumps(manifest), encoding='utf-8')
            (tdir / 'app.py').write_text(source_py, encoding='utf-8')
            if db_copy_src is not None:
                data_dir = tdir / 'data'
                data_dir.mkdir(parents=True, exist_ok=True)
                dest = data_dir / 'app.sqlite3'
                try:
                    with sqlite3.connect(f'file:{db_copy_src}?mode=ro', uri=True) as src, sqlite3.connect(str(dest)) as dst:
                        src.backup(dst)
                except sqlite3.Error:
                    dest.write_bytes(db_copy_src.read_bytes())
            run_env = dict(os.environ)
            if db_copy_src is not None:
                run_env['LUMEN_APP_DRYRUN_COPY_DB'] = '1'
            try:
                proc = subprocess.run(
                    [sys.executable, '-B', str(worker_py), '--dry-run-init', str(tdir)],
                    capture_output=True, text=True, timeout=15, check=False, env=run_env,
                )
            except (OSError, subprocess.SubprocessError) as exc:
                return f'Could not test startup: {exc}'
            if proc.returncode == 0:
                return None
            try:
                data = json.loads((proc.stdout or '').strip() or '{}')
                err = data.get('error') or {}
                line_no = int(err.get('line') or 0)
                src_lines = source_py.splitlines()
                offending = f' -> `{src_lines[line_no - 1].strip()}`' if 1 <= line_no <= len(src_lines) else ''
                label = ' (on existing database copy)' if db_copy_src is not None else ''
                msg = f"{err.get('exc_type', 'Error')}{label} on line {line_no}: {err.get('message', proc.stderr.strip())}{offending}"
                return msg.strip()
            except ValueError:
                return (proc.stderr or proc.stdout or 'Startup check failed.').strip()[:400]

    err = _run_one(None)
    if err is not None:
        return err
    if existing_db_path is not None:
        edb = Path(existing_db_path)
        try:
            if edb.is_file() and edb.stat().st_size <= 32 * 1024 * 1024:
                return _run_one(edb)
        except OSError:
            pass
    return None


def generate_app_turn(
    prompt: str,
    *,
    author: dict[str, Any] | None = None,
    ask_fn: Callable[[str, int], str] | None = None,
    base_manifest: dict[str, Any] | None = None,
    base_source_py: str | None = None,
    error_context: dict[str, Any] | None = None,
    existing_db_path: Path | str | None = None,
    on_phase: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    """Generate or update a personal app with up to 2 automatic validation/init-repair turns."""
    active = author if author is not None else discover_active_author()
    if active is None and ask_fn is None:
        return {
            'ok': False,
            'error': 'Connect an AI agent or download an on-device model in System Settings → Actions & AI to generate apps.',
            'needs_agent': True,
        }
    label = f"{active['provider_name']} · {active['model_label']}" if active else 'Assistant'
    # Only the managed 4K-context CPU/on-device runtime needs the ultra-compact guide.
    compact = bool(active and active.get('provider_id') == 'local')
    phase_prefix = [f"Building with {label}"]

    def _on_tokens(tokens: int) -> None:
        if on_phase:
            on_phase(f'{phase_prefix[0]} ({tokens} tokens)…')

    caller = ask_fn if ask_fn is not None else default_ask_fn(active, on_progress=_on_tokens)

    attempt: dict[str, Any] | None = None
    problems: list[str] = []
    max_attempts = 3
    for attempt_idx in range(max_attempts):
        if attempt_idx == 0:
            phase_prefix[0] = f"Building with {label}"
        else:
            phase_prefix[0] = f'Fixing a problem (attempt {attempt_idx + 1}/{max_attempts})'
        if on_phase:
            on_phase(f'{phase_prefix[0]}…')
        req = build_author_request(
            prompt,
            compact=compact,
            base_manifest=base_manifest,
            base_source_py=base_source_py,
            attempt=attempt,
            problems=problems,
            error_context=error_context,
        )
        raw = ''
        try:
            raw = caller(req, attempt_idx)
            parsed = parse_author_reply(raw)
        except AuthorError as exc:
            if attempt_idx + 1 < max_attempts:
                problems = [str(exc)]
                attempt = {'error': str(exc), 'raw_snippet': (raw or '')[-600:]}
                continue
            return {'ok': False, 'error': str(exc), 'agent': label, 'attempts': attempt_idx + 1}

        if 'cannot' in parsed:
            return {'ok': False, 'cannot': parsed['cannot'], 'error': parsed['cannot'], 'agent': label, 'attempts': attempt_idx + 1}

        if on_phase:
            on_phase('Checking 4 layouts…')
        report = personal_apps.validate_personal_app(parsed['manifest'], parsed['app_py'], origin='local')
        if report['ok']:
            init_err = _dry_run_check_init(parsed['manifest'], parsed['app_py'], existing_db_path=existing_db_path)
            if init_err is None:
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
            problems = [f'app.py @app.init runtime failure: {init_err}. Fix the startup error and reply with the corrected SUMMARY, app.json, and app.py blocks.']
            attempt = parsed
            continue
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
        'attempts': max_attempts,
    }
