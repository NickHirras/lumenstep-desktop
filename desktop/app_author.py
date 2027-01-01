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

# Kept compact (<= ~940 tokens) so COMPACT_GUIDE + app.json + app.py + remedies + reply <= 4,096 tokens.
COMPACT_GUIDE = """Build a LumenStep Personal App. Reply ONLY with:
SUMMARY: <1 sentence>
NOTE: <optional caveat>
```app.json
<JSON>
```
```app.py
<Python 3>
```
Unsupported locally (cloud sync) or Q&A: CANNOT: <reason+alt> or ANSWER: <text>

app.json:
- "app":1,"name":<=32,"icon":gauge|table|notes|folder|camera|mic|share|chart|contacts|calendar|globe|code|layers|check|plus|search|trash|edit|play|settings|sparkles|box|mail
- "window":{"kind":"utility"|"document","width":360..1440,"height":280..960} + opt appearance:system|light|dark|$k, accent:cobalt|botanical|rose|violet|amber|ocean|coral|mint|#RRGGBB|$k, tinted:bool, text_scale:1..2, chrome:standard|minimal|kiosk
- "menus":[{"title":"File","items":[{"title":"...","action":"fn","key":"e","enabled":"$f"}]}]
- "state":{$keys}; "grants":{}|{"hosts":[],"reminders":bool}; "companion":{"default_mode":"interactive"|"read_only"} (Wi-Fi: args["_client"],"host_only":true)
- "root": unique "id","type" (no frame/rect/top/left; opt "visible":"$f"):
  Containers: split(sidebar,detail), tabs|tab_sidebar(pages:[{id,title,view}],selected:$t), stack(axis:vertical|horizontal,gap,children), group(title,tone,children), scroll(child), toolbar(children)
  Data: form(title,submit_label,action,fields:[{key,label,kind:text|choice|switch|date,options:$o|[],change_action,required,secret,remedy}],pairs:[[a,b]]), table(label,columns:$c,rows:$r,selected:$s,select_action), list(label,items:$r,selected:$s,select_action,checked:$k,change_action,style:rows|chips), reader(label,title,articles:$a,selected:$s,select_action), chart(label,unit,style:area|line|bars,values:$v), stat(label,value:$v,tone), progress(label,value:$v,max,detail:$d,tone), image(label,src:$p,height,fit:contain|cover,fill,caption:$c,placeholder), audio(label,src:$p,size:normal|large,placeholder), card_grid(label,layout:grid|deck,columns:auto|1..4,items:$c,selected:$s,click_action,flip_action)
  Creative: editor(label,value:$t,monospace,change_action), markdown(markdown:$m), html_preview(label,html:$h,preview_url:$u), canvas(label,width,height,background:dots|clean|dark,draggable,items:$b,selected:$s,select_action,click_action,move_action)
  Controls: button(label,icon,role:primary|tonal|outlined|subtle,size:normal|large,destructive,action,enabled), choice(label,value:$v,options:$o,change_action), segments(label,options:[],value:$v,change_action), search(label,value:$q,placeholder,change_action), field(label,value:$v,secret,change_action), switch(label,checked:$b,change_action), text(text:$t,role:caption|label|body|heading|cardTitle|title|display,tone:ink|secondary|accent|success|warning|danger|$t)

app.py (stdlib + lumen, zero pip):
from lumen import App
app = App()
@app.init / @app.action("name") -> def fn(ctx, args): ...
ctx: state, storage, db.query/exec(sql,p), open_file(types), pick_attachment(sub,types,t), save_attachment(n,b,sub), open_attachment(p), save_file(n,d), confirm(t,d,v), print(c,t,sub,fmt,landscape,pdf_only), print_html(h,t), record_audio(t,max_s,sub), play_audio(p), stop_audio(), schedule_reminder(id,t,b,at,rep), cancel_reminder(id), list_reminders(), progress(l,d,tot), toast(m), celebrate("confetti"|"stars"|"sparkles"), focus(id), remedy(f,m), start_timer(a,ms,rep), stop_timer(a), copy_text(t), play_sound("chime"|"bell"|"cheer"|"buzzer"|"tick"), speak(t), http_json(u), ocr(x), ask_ai(p), transcribe(x), send_to_notes(t,b), add_calendar_event(t,d,tm,n), pick_contact(q), compose_mail(to,s,b), notify(t,b), serve_static_preview({"index.html":h}), open_url(u), format_date/time/number.
"""

FULL_GUIDE = COMPACT_GUIDE + """
Rules:
- Optional `SUGGESTIONS: <idea 1> | <idea 2> | <idea 3>` line right after `SUMMARY:` (or `NOTE:`) with 2–3 short domain-specific follow-up ideas tailored to this app (<=48 chars each).
- When updating an existing app, preserve every safeguard, validation, and feature from earlier prompts unless the user explicitly asks to remove it.
- Keep state keys synchronized: every "$key" used in window/root/menus must exist in "state".
- Every action referenced in app.json (action, select_action, click_action, flip_action, change_action, move_action, activate_action) MUST have a matching @app.action("...") function in app.py.
- Every control dispatch includes `args["source_id"]` (the node's `"id"`), so shared handlers can distinguish controls cleanly.
- Give every interactive control a readable "label" or "title" for AT-SPI accessibility.
- Use ctx.db (SQLite) for structured data and seed helpful sample rows only when tables are empty. When seeding related tables, capture parent IDs via `pid = ctx.db.exec('INSERT INTO ...', ...).lastrowid` rather than assuming hardcoded IDs, and delete related child rows when deleting a parent. When updating an existing app, ALWAYS preserve existing tables and data using CREATE TABLE IF NOT EXISTS and safe ALTER TABLE migrations (checking PRAGMA table_info first).
- Use expressive native LumenKit primitives when prompts ask for playful, warm, kid-friendly, visual, or presentation UI:
  * Per-app mood on `window`: `appearance: "dark"|"light"|"system"` (or `"$mode"` to toggle calm dark bedtime mode live), `accent: "botanical"|"rose"|"violet"|"amber"|"ocean"|"coral"|"mint"|"#RRGGBB"`, `tinted: true`, `text_scale: 1.0..2.0` (e.g. `1.6`–`1.8` for low-vision/grandma/TV views), and `chrome: "minimal"|"kiosk"` for distraction-free photo frames or living-room trivia displays.
  * `card_grid`: `layout: "grid"` for visual card collections (houseplants, recipes, decks) or `layout: "deck"` for 1-step kids routines, flashcards, date-night reveals, and trivia. Each item dict supports `{key, title, subtitle, badge, emoji, image, tone, color, back_title, back_body, flipped}` (Noto Color Emoji like 🪴🦄🦕🎉 render natively; setting `back_title`/`back_body` enables smooth flip reveal!).
  * `image`: use `fit: "cover"`, `fill: true`, and `caption: "$caption"` for full-bleed photo frames with high-contrast bottom captions.
  * `canvas`: for custom visual boards & spinning wheels, set `draggable: false`, `background: "clean"|"dark"`, `click_action`, and draw items with `kind: "rect"|"circle"|"wedge"|"pill"|"text"|"emoji"|"image"`, hex `fill`/`stroke`, `rotation` (animated smoothly when updated!), `start_angle`, and `sweep_angle`.
  * `ctx.celebrate("confetti"|"stars"|"sparkles")` for playful completions, trivia wins, and date-night reveals alongside `ctx.play_sound(...)`.
  * `html_preview` renders real styled HTML/CSS/SVG offline via WeasyPrint (supports Flexbox, Grid, tables, inline SVG, and local `assets/`/`data/` images—NO JS). For printable 1-page reports (doctor summaries, invoices, schedules), render styled HTML in `html_preview` AND add a "Print / Save PDF" button calling `ctx.print_html(html, title="...")` or `ctx.print(content, title=..., format="markdown"|"html"|"image", pdf_only=...)` (plus optional `ctx.save_file("report.html", html)`). Use `ctx.serve_static_preview` + `ctx.open_url` only if interactive browser JS is explicitly needed.
- Also use standard native LumenKit controls where they fit best: `progress` for progress/countdown bars, `group` with `tone: "danger"|"warning"|"success"` for prominent banners, `visible: "$flag"` to show/hide sections, `button` `size: "large"` for messy-hands/kid/low-vision targets, `secret: true` for PIN fields, `form` inline field kinds (`kind: "choice"|"switch"|"date"`), `list` multi-select checkboxes (`checked: "$keys"`, `change_action`, `style: "rows"|"chips"`) or optional item `"tone"`, `audio` inline voice players (`size: "large"` for 1-tap playback), `ctx.record_audio()` / `ctx.play_audio()` for voice greetings & memos, `ctx.schedule_reminder()` / `cancel_reminder()` / `list_reminders()` for alerts that fire even while the app is closed (with optional `@app.action("reminder_opened")`), `ctx.start_timer`/`stop_timer`, `ctx.play_sound`/`ctx.speak`, and `ctx.copy_text`.
- Local-LAN phone/tablet companion: Users can opt in via Actions -> Share on Wi-Fi... in the running app to show a QR code so phones/tablets on the SAME Wi-Fi see a live responsive web view synced with this desktop app. Build same-Wi-Fi shared apps (household care log, babysitter dashboard, family trivia buzzers, on-site customer quote, pantry/store lookup) directly, set `"companion": {"default_mode": "read_only"}` for view-first dashboards or `"interactive"` for multi-phone tapping, mark desktop-only controls (trivia answer keys, PIN admin panels) with `"host_only": true`, read `args.get("_client", {}).get("name")` to attribute entries/buzzers, and add a `NOTE:` telling the user to open Actions -> Share on Wi-Fi... to connect phones on the same Wi-Fi.
- Be honest about platform boundaries: LumenStep Personal Apps run privately & locally on this computer (no away-from-home cloud sync over cellular/internet). If a request requires true away-from-home internet cloud sync, reply with `CANNOT:` explaining clearly + offering the local Wi-Fi companion alternative. If a request is mostly buildable with a small caveat (like same-Wi-Fi sharing or CSV export from spreadsheets), build the best local version and add a concise `NOTE:` line explaining the caveat honestly.
- Use the "image" node bound to a relative attachment path (returned by ctx.pick_attachment()) to display attached photos on screen.
- For OCR auto-fill from an image receipt: call att = ctx.pick_attachment(types=["png","jpg","jpeg"]), run text = ctx.ocr(att["rel_path"]), parse values (with regex/dates and optionally ctx.ask_ai(...)), populate the form's state keys, and keep att["rel_path"] in state so saving links the receipt.
- For table rows, include a unique string "key" in every row dict and bind "columns" as [{"key":"col","label":"Label"},...]. For list items, use {"key":"id","title":"...","detail":"...","icon":"...","tone":"..."} (tone optional).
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


LOCAL_CONTEXT_LIMIT = 4096  # without the model's own, from local_models.context()
LOCAL_REPLY_RESERVE = 1150
_AMBITIOUS_HINTS_RE = re.compile(
    r'\b(multi[- ]?(?:tab|page|view|screen)|dashboard|crm|erp|inventory|accounting|'
    r'animated|animation|3d|spinner|wheel|confetti|game|trivia|kanban|calendar|analytics|'
    r'report|pdf|print|ocr|whisper|transcribe|import|export|database|sqlite|charts?)\b',
    re.I,
)


def assess_model_budget(
    provider_id: str,
    protocol: str,
    prompt: str = '',
    *,
    manifest_text: str = '',
    app_py: str = '',
    providers: list[dict[str, Any]] | None = None,
    context: int = LOCAL_CONTEXT_LIMIT,
) -> dict[str, Any]:
    """Assess prompt/app fit for on-device models; cloud models are unconstrained."""
    is_local = (provider_id == 'local') or (protocol == 'inference' and provider_id in ('local', 'on-device'))
    if not is_local:
        return {
            'constrained': False,
            'limit_tokens': 0,
            'used_tokens': 0,
            'room_percent': 100,
            'level': 'unconstrained',
            'message': '',
            'cloud_suggestion': None,
        }

    guide_toks = estimate_tokens(COMPACT_GUIDE)
    app_toks = estimate_tokens(manifest_text) + estimate_tokens(app_py)
    prompt_toks = estimate_tokens(prompt)
    usable = max(512, context - LOCAL_REPLY_RESERVE)
    used = guide_toks + app_toks + prompt_toks
    ratio = used / float(usable)
    room_pct = max(0, min(100, int(round((1.0 - ratio) * 100.0))))

    ambitious_hits = len(set(m.lower() for m in _AMBITIOUS_HINTS_RE.findall(prompt or '')))
    ambitious = ambitious_hits >= 3 or len((prompt or '').split()) >= 55

    cloud_suggestion: dict[str, str] | None = None
    for pr in (providers or []):
        if isinstance(pr, dict) and str(pr.get('protocol') or '') != 'inference' and str(pr.get('id') or '') not in ('local', 'fixture'):
            cloud_suggestion = {
                'provider_id': str(pr.get('id') or ''),
                'provider_name': str(pr.get('name') or ''),
                'model_id': str(pr.get('defaultModel') or ''),
            }
            break

    if ratio >= 0.95:
        level = 'critical'
        if cloud_suggestion:
            msg = (f'Over on-device room ({used:,} / {usable:,} tokens) — '
                   f'switch to {cloud_suggestion["provider_name"]} or trim this edit.')
        else:
            msg = (f'Over on-device room ({used:,} / {usable:,} tokens) — '
                   'trim this request or connect a cloud model for bigger apps.')
    elif ratio >= 0.72 or ambitious:
        level = 'tight'
        if cloud_suggestion:
            msg = (f'Getting ambitious for on-device ({room_pct}% room left) — '
                   f'keep it focused or switch to {cloud_suggestion["provider_name"]}.')
        else:
            msg = (f'Getting ambitious for on-device ({room_pct}% room left) — '
                   'keep it focused or connect a cloud model.')
    else:
        level = 'good'
        msg = f'On-device room: {room_pct}% left (~{used:,} / {usable:,} tokens) · Great for focused apps'

    return {
        'constrained': True,
        'limit_tokens': usable,
        'total_context_tokens': context,
        'used_tokens': used,
        'room_percent': room_pct,
        'ambitious': ambitious,
        'level': level,
        'message': msg,
        'cloud_suggestion': cloud_suggestion,
    }


def estimate_tokens(text: str) -> int:
    return int(math.ceil(len(text or '') / 3.8))


def build_author_request(
    prompt: str,
    *,
    compact: bool = False,
    base_manifest: dict[str, Any] | None = None,
    base_source_py: str | None = None,
    history: list[dict[str, str]] | None = None,
    attempt: dict[str, Any] | None = None,
    problems: list[str] | None = None,
    error_context: dict[str, Any] | None = None,
) -> str:
    parts = [COMPACT_GUIDE if compact else FULL_GUIDE]
    if base_manifest is not None and base_source_py is not None:
        parts.append('\nCurrent app.json:\n' + json.dumps(base_manifest, indent=None if compact else 2))
        parts.append('\nCurrent app.py:\n' + base_source_py)
    if not compact and history:
        recent = [h for h in history if isinstance(h, dict) and str(h.get('prompt') or '').strip()][-6:]
        if recent:
            lines = ['\nEarlier user requests for this app (preserve existing safeguards and features unless asked to remove):']
            for idx, item in enumerate(recent, 1):
                p_txt = ' '.join(str(item.get('prompt') or '').split())[:140]
                s_txt = ' '.join(str(item.get('summary') or '').split())[:120]
                lines.append(f'{idx}. User: {p_txt}' + (f' -> Built: {s_txt}' if s_txt else ''))
            parts.append('\n'.join(lines))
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
    nm = re.search(r'^\s*(?:NOTE|Note)\s*:\s*(.+)$', text, re.M)
    note = nm.group(1).strip() if nm else ''
    sgm = re.search(r'^\s*(?:SUGGESTIONS|Suggestions)\s*:\s*(.+)$', text, re.M)
    suggestions: list[str] = []
    if sgm:
        for chunk in sgm.group(1).split('|'):
            cleaned = chunk.strip(' -•*\t\r\n')[:52].strip()
            if cleaned and cleaned not in suggestions:
                suggestions.append(cleaned)
            if len(suggestions) >= 3:
                break
    return {'manifest': manifest, 'app_py': py_code.rstrip() + '\n', 'summary': summary, 'note': note, 'suggestions': suggestions}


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
                    default_val: Any = False if fld.get('kind') == 'switch' else ''
                    state.setdefault(fld['key'], default_val)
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
        cm = re.match(r'^\s*(?:CANNOT|Cannot)\s*:\s*(.+)$', text, re.S)
        if cm and cm.group(1).strip():
            return {'cannot': cm.group(1).strip(), 'kind': 'cannot'}
        am = re.match(r'^\s*(?:ANSWER|Answer)\s*:\s*(.+)$', text, re.S)
        if am and am.group(1).strip():
            return {'answer': am.group(1).strip(), 'kind': 'answer'}
        data = _extract_json_object(text)
        if 'cannot' in data and isinstance(data['cannot'], str) and data['cannot'].strip():
            return {'cannot': data['cannot'].strip(), 'kind': 'cannot'}
        if 'answer' in data and isinstance(data['answer'], str) and data['answer'].strip():
            return {'answer': data['answer'].strip(), 'kind': 'answer'}
        manifest = data.get('manifest')
        app_py = data.get('app_py')
        if not isinstance(manifest, dict) or not isinstance(app_py, str):
            raise AuthorError('Assistant reply is missing ```app.json``` or ```app.py``` blocks.')
        result = {
            'manifest': manifest,
            'app_py': app_py,
            'summary': str(data.get('summary') or '').strip() or f'Updated {manifest.get("name", "your app")}.',
            'note': str(data.get('note') or '').strip(),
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
    return Path(os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config') / 'lumenstep-assistant.json'


def _load_assistant_prefs() -> dict[str, Any]:
    cfg_path = _assistant_config_path()
    if not cfg_path.is_file():
        return {}
    try:
        cfg = json.loads(cfg_path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}
    return cfg if isinstance(cfg, dict) else {}


def _format_effort_label(effort: str) -> str:
    clean = str(effort or '').strip().lower()
    if not clean:
        return ''
    labels = {
        'low': 'Low',
        'medium': 'Medium',
        'high': 'High',
        'xhigh': 'XHigh',
        'max': 'Max',
        'ultra': 'Ultra',
        'persistent': 'Persistent',
    }
    return labels.get(clean, clean.capitalize())


def save_preferred_author(author_key: str, effort: str | None = None) -> bool:
    """Persist the user's selected App Builder provider, model, and effort in assistant prefs."""
    cleaned = str(author_key or '').strip()
    if not cleaned:
        return False
    pid, _, mid = cleaned.partition(':')
    cfg_path = _assistant_config_path()
    cfg = _load_assistant_prefs()
    cfg['appBuilderAuthor'] = cleaned
    if pid.strip():
        cfg['appBuilderProvider'] = pid.strip()
    cfg['appBuilderModel'] = mid.strip()
    if effort is not None:
        cfg['appBuilderEffort'] = str(effort).strip().lower()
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
            efforts = [str(e).strip().lower() for e in (m.get('efforts') or []) if str(e).strip()]
            items.append({
                'key': f'{pid}:{mid}',
                'provider_id': pid,
                'provider_name': pname,
                'model': mid,
                'model_label': str(m.get('label') or mid),
                'group': str(m.get('group') or ''),
                'efforts': efforts,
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
            'group': '',
            'efforts': [],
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
            'group': '',
            'efforts': [],
            'effort': def_effort,
            'is_provider_default': True,
            'spec': spec,
        })
    return items


def _serialize_provider_models(status: dict[str, Any]) -> list[dict[str, Any]]:
    raw_models = status.get('models')
    out: list[dict[str, Any]] = []
    seen: set[str] = set()
    def_eff = str(status.get('defaultEffort') or '').strip().lower()
    if isinstance(raw_models, list):
        for m in raw_models:
            if not isinstance(m, dict) or m.get('disabled'):
                continue
            mid = str(m.get('id') or '').strip()
            if not mid or mid in seen:
                continue
            seen.add(mid)
            effs = [str(e).strip().lower() for e in (m.get('efforts') or []) if str(e).strip()]
            meff = str(m.get('defaultEffort') or def_eff or '').strip().lower()
            if meff and effs and meff not in effs:
                meff = effs[0]
            out.append({
                'id': mid,
                'label': str(m.get('label') or mid),
                'group': str(m.get('group') or ''),
                'efforts': effs,
                'defaultEffort': meff,
                **({'context': m['context']} if m.get('context') else {}),
            })
    def_model = str(status.get('defaultModel') or '').strip()
    def_label = str(status.get('defaultModelLabel') or def_model or 'Default')
    if not out and def_model:
        out.append({'id': def_model, 'label': def_label, 'group': '', 'efforts': [], 'defaultEffort': def_eff})
    elif not out:
        out.append({'id': '', 'label': def_label, 'group': '', 'efforts': [], 'defaultEffort': def_eff})
    return out


def list_author_providers() -> dict[str, Any]:
    """Return structured 3-tier Agent -> Model (grouped) -> Thinking Level catalog."""
    fx = _fixture_author()
    if fx is not None:
        prov = {
            'id': fx['provider_id'],
            'name': fx['provider_name'],
            'protocol': 'fixture',
            'defaultModel': fx['model'],
            'defaultEffort': fx['effort'],
            'models': [{
                'id': fx['model'],
                'label': fx['model_label'],
                'group': '',
                'efforts': list(fx.get('efforts') or []),
                'defaultEffort': fx['effort'],
            }],
        }
        return {
            'providers': [prov],
            'selected_provider': prov['id'],
            'selected_model': fx['model'],
            'selected_effort': fx['effort'],
        }

    cfg = _load_assistant_prefs()
    raw_default = cfg.get('defaultProvider') if isinstance(cfg.get('defaultProvider'), str) else cfg.get('default_provider')
    default_pid = raw_default.strip() if isinstance(raw_default, str) and raw_default.strip() else 'claude'
    saved_key = cfg.get('appBuilderAuthor').strip() if isinstance(cfg.get('appBuilderAuthor'), str) else ''
    saved_pid = cfg.get('appBuilderProvider').strip() if isinstance(cfg.get('appBuilderProvider'), str) else ''
    saved_mid = cfg.get('appBuilderModel').strip() if isinstance(cfg.get('appBuilderModel'), str) else ''
    saved_eff = cfg.get('appBuilderEffort').strip().lower() if isinstance(cfg.get('appBuilderEffort'), str) else ''
    if not saved_pid and ':' in saved_key:
        sp, _, sm = saved_key.partition(':')
        saved_pid = sp.strip()
        if not saved_mid:
            saved_mid = sm.strip()

    cli_providers: list[dict[str, Any]] = []
    try:
        import assistant_drivers
        for spec in assistant_drivers.BUILTIN_PROVIDERS:
            try:
                st = assistant_drivers.probe_provider_status(spec)
            except Exception:
                continue
            if st.get('authState') == 'signed_in':
                models = _serialize_provider_models(st)
                cli_providers.append({
                    'id': str(spec['id']),
                    'name': str(spec['name']),
                    'protocol': str(spec.get('protocol') or ''),
                    'defaultModel': str(st.get('defaultModel') or models[0]['id']),
                    'defaultEffort': str(st.get('defaultEffort') or models[0]['defaultEffort']),
                    'models': models,
                })
    except ImportError:
        pass

    local_providers: list[dict[str, Any]] = []
    try:
        import local_models
        for prov in local_models.providers():
            if prov.get('authState') == 'signed_in' and (prov.get('defaultModel') or prov.get('models')):
                models = _serialize_provider_models(prov)
                models.sort(key=lambda m: (str(m.get('group') or '').lower(), str(m.get('label') or '').lower()))
                local_providers.append({
                    'id': str(prov['id']),
                    'name': str(prov['name']),
                    'protocol': str(prov.get('protocol') or 'inference'),
                    'defaultModel': str(prov.get('defaultModel') or models[0]['id']),
                    'defaultEffort': str(prov.get('defaultEffort') or ''),
                    'models': models,
                })
    except Exception:
        pass

    providers = cli_providers + local_providers
    if not providers:
        return {'providers': [], 'selected_provider': '', 'selected_model': '', 'selected_effort': ''}

    def _pick_prov(wanted_pid: str) -> dict[str, Any] | None:
        if not wanted_pid:
            return None
        for p in providers:
            if p['id'] == wanted_pid:
                return p
        return None

    chosen_prov = _pick_prov(saved_pid) or _pick_prov(default_pid) or providers[0]
    models = chosen_prov['models']
    chosen_model = next((m for m in models if m['id'] == saved_mid), None)
    if chosen_model is None:
        chosen_model = next((m for m in models if m['id'] == chosen_prov['defaultModel']), models[0])
    effs = chosen_model.get('efforts') or []
    if saved_eff and saved_eff in effs:
        chosen_eff = saved_eff
    else:
        chosen_eff = str(chosen_model.get('defaultEffort') or '')
    return {
        'providers': providers,
        'selected_provider': chosen_prov['id'],
        'selected_model': chosen_model['id'],
        'selected_effort': chosen_eff,
    }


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


def discover_active_author(author_key: str | None = None, effort: str | None = None) -> dict[str, Any] | None:
    """Return the selected or default signed-in Assistant provider/model/effort, or None."""
    authors = list_available_authors()
    if not authors:
        return None
    wanted = str(author_key or '').strip()
    chosen = None
    if wanted:
        for item in authors:
            if item.get('key') == wanted:
                chosen = dict(item)
                break
        if chosen is None:
            for item in authors:
                if item.get('provider_id') == wanted:
                    chosen = dict(item)
                    break
    if chosen is None:
        chosen = dict(authors[0])
    eff_want = str(effort or '').strip().lower()
    if not eff_want:
        cfg = _load_assistant_prefs()
        raw = cfg.get('appBuilderEffort')
        if isinstance(raw, str):
            eff_want = raw.strip().lower()
    allowed_effs = [str(e).lower() for e in (chosen.get('efforts') or [])]
    if eff_want and (not allowed_effs or eff_want in allowed_effs):
        chosen['effort'] = eff_want
    chosen['effort_label'] = _format_effort_label(str(chosen.get('effort') or ''))
    return chosen


def _author_display_label(active: dict[str, Any] | None) -> str:
    if not active:
        return 'Assistant'
    base = f"{active['provider_name']} · {active['model_label']}"
    eff = str(active.get('effort_label') or _format_effort_label(str(active.get('effort') or ''))).strip()
    return f'{base} · {eff}' if eff else base


_APP_NAME_RE = re.compile(r'"name"\s*:\s*"([^"\\\r\n]{1,40})"')
_APP_ICON_RE = re.compile(r'"icon"\s*:\s*"([a-z0-9_-]{1,24})"')
_SUMMARY_LINE_RE = re.compile(r'^\s*SUMMARY:\s*([^\r\n]{3,220})', re.MULTILINE | re.IGNORECASE)
_VIEW_TITLE_RE = re.compile(r'"title"\s*:\s*"([^"\\\r\n]{2,32})"')
_WIDGET_TYPE_RE = re.compile(
    r'"type"\s*:\s*"(split|tabs|tab_sidebar|table|list|form|chart|image|card_grid|stat|progress|canvas|editor|markdown|html_preview|reader|search|segments|choice)"'
)
_SQL_TABLE_RE = re.compile(r'CREATE\s+TABLE(?:\s+IF\s+NOT\s+EXISTS)?\s+["`]?([A-Za-z_][A-Za-z0-9_]*)["`]?', re.IGNORECASE)
_ACTION_RE = re.compile(r'@app\.action\(\s*["\']([^"\']{1,48})["\']\s*\)')


def _unique_keep_order(items: list[str], limit: int) -> list[str]:
    out: list[str] = []
    seen: set[str] = set()
    for it in items:
        s = it.strip()
        if not s or s in seen:
            continue
        seen.add(s)
        out.append(s)
        if len(out) >= limit:
            break
    return out


class _StreamTelemetry:
    """Incrementally extracts live UI/DB/handler landmarks as an AI reply streams in."""

    def __init__(self, agent_label: str, on_event: Callable[[dict[str, Any]], None] | None) -> None:
        self.agent_label = agent_label
        self.on_event = on_event
        self.raw_text = ''
        self.thinking_text = ''
        self.thinking_line = ''
        self.attempt = 1
        self.max_attempts = 3
        self.stage = 'thinking'
        self.stage_index = 0
        self.headline = f'Designing architecture with {agent_label}…'
        self._last_emit = 0.0

    def reset_attempt(self, attempt: int, max_attempts: int, headline: str) -> None:
        self.raw_text = ''
        self.thinking_text = ''
        self.attempt = attempt
        self.max_attempts = max_attempts
        self.stage = 'repairing' if attempt > 1 else 'thinking'
        self.stage_index = 0
        self.headline = headline
        self.emit(force=True)

    def feed_thinking(self, delta: str) -> None:
        if not delta:
            return
        self.thinking_text += delta
        cleaned = re.sub(r'</?[a-zA-Z][^>]*>', '', self.thinking_text[-600:])
        lines = [ln.strip(' *#-`>') for ln in cleaned.splitlines() if ln.strip(' *#-`>')]
        if lines:
            self.thinking_line = lines[-1][:140]
        self.emit(force=False)

    def feed_note(self, text: str) -> None:
        clean = str(text or '').strip()
        if clean:
            self.thinking_line = clean[:140]
            self.emit(force=True)

    def feed_text(self, delta: str) -> None:
        if not delta:
            return
        prev_stage = self.stage
        self.raw_text += delta
        if '```app.py' in self.raw_text or '```python' in self.raw_text:
            self.stage = 'writing_logic'
            self.stage_index = 2
            self.headline = 'Writing app logic & handlers…'
        elif '```app.json' in self.raw_text or '"root"' in self.raw_text:
            self.stage = 'designing_ui'
            self.stage_index = 1
            self.headline = 'Designing native Wayland interface…'
        self.emit(force=(self.stage != prev_stage))

    def set_stage(self, stage: str, stage_index: int, headline: str) -> None:
        self.stage = stage
        self.stage_index = stage_index
        self.headline = headline
        self.emit(force=True)

    def snapshot(self) -> dict[str, Any]:
        text = self.raw_text
        m_name = _APP_NAME_RE.search(text)
        m_icon = _APP_ICON_RE.search(text)
        m_sum = _SUMMARY_LINE_RE.search(text)
        # Skip generic top-level menu labels like "File" when extracting visible view/tab titles.
        skip_titles = {'File', 'Edit', 'View', 'Window', 'Help', 'Actions'}
        raw_views = [v for v in _VIEW_TITLE_RE.findall(text) if v not in skip_titles]
        views = _unique_keep_order(raw_views, 8)
        widgets = _unique_keep_order(_WIDGET_TYPE_RE.findall(text), 12)
        tables = _unique_keep_order(_SQL_TABLE_RE.findall(text), 6)
        actions = _unique_keep_order(_ACTION_RE.findall(text), 12)
        raw_caps: list[str] = []
        if tables or 'ctx.db.' in text:
            raw_caps.append('SQLite Database')
        if 'ctx.open_file' in text or 'ctx.save_file' in text:
            raw_caps.append('File Open/Save')
        if 'ctx.pick_attachment' in text or 'ctx.save_attachment' in text:
            raw_caps.append('Attachments')
        if 'ctx.ocr' in text:
            raw_caps.append('Offline OCR')
        if 'ctx.transcribe' in text:
            raw_caps.append('Voice Transcription')
        if 'ctx.serve_static_preview' in text:
            raw_caps.append('Live Web Preview')
        if 'ctx.http_' in text:
            raw_caps.append('Web Requests')
        if 'ctx.ask_ai' in text:
            raw_caps.append('AI Helper')
        if 'ctx.notify' in text:
            raw_caps.append('Notifications')
        if 'ctx.start_timer' in text:
            raw_caps.append('Live Timers')
        if 'ctx.play_sound' in text or 'ctx.speak' in text:
            raw_caps.append('Sound & Speech')
        if 'ctx.copy_text' in text:
            raw_caps.append('Clipboard')
        if 'ctx.add_calendar_event' in text:
            raw_caps.append('Calendar')
        if 'ctx.pick_contact' in text:
            raw_caps.append('Contacts')
        if 'ctx.compose_mail' in text:
            raw_caps.append('Mail')
        if '"companion"' in text or '"host_only"' in text or '_client' in text:
            raw_caps.append('Wi-Fi Companion')
        if 'ctx.celebrate' in text:
            raw_caps.append('Celebrations')
        if 'ctx.print_html' in text:
            raw_caps.append('Print & PDF')
        if 'card_grid' in widgets:
            raw_caps.append('Visual Cards')
        if 'canvas' in widgets:
            raw_caps.append('2D Canvas')
        if 'chart' in widgets:
            raw_caps.append('Charts')
        if 'markdown' in widgets or 'html_preview' in widgets:
            raw_caps.append('Rich Preview')
        capabilities = _unique_keep_order(raw_caps, 6)
        tail_src = text.splitlines()[-12:] if text else []
        code_tail = [ln.rstrip()[:96] for ln in tail_src if ln.strip() and not ln.strip().startswith('```')][-4:]
        tokens = max(0, (len(text) + len(self.thinking_text)) // 4)
        lines = text.count('\n') + (1 if text else 0)
        return {
            'stage': self.stage,
            'stage_index': self.stage_index,
            'headline': self.headline,
            'agent': self.agent_label,
            'attempt': self.attempt,
            'max_attempts': self.max_attempts,
            'tokens': tokens,
            'lines': lines,
            'thinking_line': self.thinking_line,
            'app_name': m_name.group(1) if m_name else '',
            'app_icon': m_icon.group(1) if m_icon else '',
            'summary': m_sum.group(1).strip() if m_sum else '',
            'views': views,
            'widget_kinds': widgets,
            'tables': tables,
            'capabilities': capabilities,
            'actions': actions,
            'code_tail': code_tail,
        }

    def emit(self, force: bool = False) -> None:
        if self.on_event is None:
            return
        import time
        now = time.monotonic()
        if not force and (now - self._last_emit) < 0.12:
            return
        self._last_emit = now
        self.on_event(self.snapshot())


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
    telemetry: _StreamTelemetry | None = None,
) -> Callable[[str, int], str]:
    if author.get('fixture_path'):
        fx = author['fixture_path']

        def _ask_fx(req: str, idx: int) -> str:
            reply = _run_fixture_turn(fx, req, idx)
            if telemetry is not None:
                telemetry.feed_text(reply)
            return reply

        return _ask_fx
    if author.get('spec', {}).get('protocol') == 'inference':
        import local_models
        pid = str(author['provider_id'])
        mid = str(author['model'])

        def _ask_local(req: str, _idx: int) -> str:
            chars = 0
            last_reported = 0

            def _chunk(delta: str) -> None:
                nonlocal chars, last_reported
                if not delta:
                    return
                if telemetry is not None:
                    telemetry.feed_text(delta)
                if on_progress is not None:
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
        chars = 0
        last_reported = 0

        def _on_text(delta: str) -> None:
            nonlocal chars, last_reported
            if not delta:
                return
            if telemetry is not None:
                telemetry.feed_text(delta)
            if on_progress is not None:
                chars += len(delta)
                approx = max(1, chars // 4)
                if approx - last_reported >= 40:
                    last_reported = approx
                    on_progress(approx)

        def _on_think(delta: str) -> None:
            if delta and telemetry is not None:
                telemetry.feed_thinking(delta)

        def _on_note(note: str) -> None:
            if note and telemetry is not None:
                telemetry.feed_note(note)

        def _on_step(_cid: str, label: str, _state: str, _detail: str, _call: Any) -> None:
            if label and telemetry is not None:
                telemetry.feed_note(str(label))

        with tempfile.TemporaryDirectory(prefix='app-', dir=str(scratch)) as cwd:
            handle = assistant_drivers.BaseTurnHandle()
            turn = assistant_drivers.TurnRequest(
                prompt=request, cwd=cwd, full_access=False, mcp_command='',
                model=str(author.get('model') or ''), effort=str(author.get('effort') or ''),
            )
            callbacks = assistant_drivers.TurnCallbacks(
                on_text_delta=_on_text,
                on_thinking_delta=_on_think,
                on_note=_on_note,
                on_step=_on_step,
                on_permission_request=lambda *_: False,
            )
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
            run_env['LUMEN_APP_DRYRUN_SMOKE'] = '1'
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
                handler_nm = str(err.get('handler') or 'init')
                src_lines = source_py.splitlines()
                offending = f' -> `{src_lines[line_no - 1].strip()}`' if 1 <= line_no <= len(src_lines) else ''
                label = ' (on existing database copy)' if db_copy_src is not None else ''
                where = f' in @app.action("{handler_nm}")' if handler_nm != 'init' else ' in @app.init'
                msg = f"{err.get('exc_type', 'Error')}{where}{label} on line {line_no}: {err.get('message', proc.stderr.strip())}{offending}"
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
    history: list[dict[str, str]] | None = None,
    error_context: dict[str, Any] | None = None,
    existing_db_path: Path | str | None = None,
    on_phase: Callable[[str], None] | None = None,
    on_event: Callable[[dict[str, Any]], None] | None = None,
) -> dict[str, Any]:
    """Generate or update a personal app with up to 2 automatic validation/init-repair turns."""
    active = author if author is not None else discover_active_author()
    if active is None and ask_fn is None:
        return {
            'ok': False,
            'error': 'Connect an AI agent or download an on-device model in System Settings → Actions & AI to generate apps.',
            'needs_agent': True,
        }
    label = _author_display_label(active)
    effort_id = str(active.get('effort') or '').strip().lower() if active else ''
    effort_label = str(active.get('effort_label') or _format_effort_label(effort_id)).strip() if active else ''
    # Only the managed 4K-context CPU/on-device runtime needs the ultra-compact guide.
    compact = bool(active and active.get('provider_id') == 'local')
    phase_prefix = [f"Building with {label}"]
    telemetry = _StreamTelemetry(label, on_event)

    def _on_tokens(tokens: int) -> None:
        if on_phase:
            on_phase(f'{phase_prefix[0]} ({tokens} tokens)…')

    caller = ask_fn if ask_fn is not None else default_ask_fn(active, on_progress=_on_tokens, telemetry=telemetry)

    attempt: dict[str, Any] | None = None
    problems: list[str] = []
    max_attempts = 3
    for attempt_idx in range(max_attempts):
        if attempt_idx == 0:
            phase_prefix[0] = f"Building with {label}"
        else:
            phase_prefix[0] = f'Polishing details automatically (pass {attempt_idx + 1}/{max_attempts})'
        headline = f'{phase_prefix[0]}…'
        if on_phase:
            on_phase(headline)
        telemetry.reset_attempt(attempt_idx + 1, max_attempts, headline)
        req = build_author_request(
            prompt,
            compact=compact,
            base_manifest=base_manifest,
            base_source_py=base_source_py,
            history=history,
            attempt=attempt,
            problems=problems,
            error_context=error_context,
        )
        raw = ''
        try:
            raw = caller(req, attempt_idx)
            if ask_fn is not None and raw and not telemetry.raw_text:
                telemetry.feed_text(raw)
            parsed = parse_author_reply(raw)
        except AuthorError as exc:
            if attempt_idx + 1 < max_attempts:
                problems = [str(exc)]
                attempt = {'error': str(exc), 'raw_snippet': (raw or '')[-600:]}
                continue
            return {'ok': False, 'error': str(exc), 'agent': label, 'attempts': attempt_idx + 1}

        if 'cannot' in parsed:
            return {
                'ok': False,
                'info': True,
                'info_title': 'Not supported on this platform yet',
                'cannot': parsed['cannot'],
                'error': parsed['cannot'],
                'agent': label,
                'attempts': attempt_idx + 1,
            }
        if 'answer' in parsed:
            return {
                'ok': False,
                'info': True,
                'info_title': 'App Builder',
                'answer': parsed['answer'],
                'error': parsed['answer'],
                'agent': label,
                'attempts': attempt_idx + 1,
            }

        if on_phase:
            on_phase('Verifying Light, Dark & Compact layouts…')
        telemetry.set_stage('validating', 3, 'Verifying Light, Dark & Compact layouts…')
        report = personal_apps.validate_personal_app(parsed['manifest'], parsed['app_py'], origin='local')
        if report['ok']:
            if on_phase:
                on_phase('Boot & click-testing app in sandbox…')
            telemetry.set_stage('dry_run', 4, 'Boot & click-testing app in sandbox…')
            init_err = _dry_run_check_init(parsed['manifest'], parsed['app_py'], existing_db_path=existing_db_path)
            if init_err is None:
                return {
                    'ok': True,
                    'manifest': parsed['manifest'],
                    'app_py': parsed['app_py'],
                    'summary': parsed['summary'],
                    'note': str(parsed.get('note') or '').strip(),
                    'suggestions': list(parsed.get('suggestions') or []),
                    'validation': report,
                    'agent': label,
                    'effort': effort_id,
                    'effort_label': effort_label,
                    'attempts': attempt_idx + 1,
                    'repaired': attempt_idx > 0,
                }
            problems = [f'app.py runtime self-test failure: {init_err}']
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
