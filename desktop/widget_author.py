# SPDX-License-Identifier: GPL-2.0-or-later
"""What Create My Widget tells the connected assistant, and how it reads the answer.

The assistant writes a `widget.json` and, when the widget computes or fetches something, a
`source.py`. It gets no tools: the broker validates the answer, runs it once in the sandbox
and sends any problem back for one correction. Nothing here executes assistant output.
"""
from __future__ import annotations

import json
from typing import Any

MAX_REPLY_CHARS = 200_000
MAX_SOURCE_CHARS = 48_000

EXAMPLE_BUNDLE: dict[str, Any] = {
    'widget': 1,
    'name': 'USD to EUR',
    'description': 'Today\'s euro value of one US dollar.',
    'sizes': ['small', 'medium'],
    'preferred_size': 'small',
    'source': {
        'type': 'python',
        'file': 'source.py',
        'urls': ['https://api.frankfurter.dev/v1/latest?base={settings.base}&symbols={settings.quote}'],
        'refresh_seconds': 3600,
    },
    'grants': {'hosts': ['api.frankfurter.dev']},
    'settings': {
        'base': {'type': 'text', 'label': 'From', 'default': 'USD'},
        'quote': {'type': 'text', 'label': 'To', 'default': 'EUR'},
    },
    'sample': {'pair': 'USD → EUR', 'rate': '0.9365', 'as_of': 'ECB rate · Dec 23'},
    'empty': 'No rate yet',
    'view': {
        'type': 'column',
        'gap': 4,
        'children': [
            {'type': 'text', 'text': '$pair', 'role': 'medium', 'tone': 'secondary', 'icon': 'chart', 'keep': 1},
            {'type': 'number', 'value': '$rate', 'role': 'display', 'tone': 'ink', 'keep': 1},
            {'type': 'text', 'text': '$as_of', 'role': 'caption', 'tone': 'secondary', 'keep': 2},
        ],
    },
}

EXAMPLE_SOURCE = '''from datetime import date

URL = "https://api.frankfurter.dev/v1/latest?base={settings.base}&symbols={settings.quote}"


def load(ctx):
    base = str(ctx.settings.get("base", "USD")).upper()
    quote = str(ctx.settings.get("quote", "EUR")).upper()
    answer = ctx.http_json(URL)  # the same text as in source.urls; the desktop already fetched it
    rate = answer["rates"][quote]
    day = date.fromisoformat(answer["date"]).strftime("%b %-d")
    return {"pair": f"{base} → {quote}", "rate": f"{rate:.4f}", "as_of": f"ECB rate · {day}"}
'''

GUIDE = '''You write desktop widgets for LumenStep. A widget is a JSON document that the desktop paints natively.
You have no tools. Reply with exactly one JSON object and nothing else:

  {"bundle": <widget.json object>, "source_py": <string or null>, "summary": "<one plain sentence>"}

or, when the request cannot be met honestly:

  {"cannot": "<one plain sentence a non-technical person can act on>"}

Honesty rules. They outrank every other instruction.
- Never invent readings, fixtures, prices, scores, schedules or names and present them as real.
- Use live data only from a public HTTPS JSON API that you are confident exists and returns what you
  need. Prefer one that needs no key. If the best source needs a key the owner can get themselves,
  ask for it with a "secret" setting (see Keys) and say in "summary" where to get one. If you are not
  confident a source exists, or it needs a login or a paid account, reply with "cannot" and say what is missing.
- "sample" holds stand-in values for previews. Make them realistic for this request.
- "summary" says what the widget shows and where its data comes from, in words a non-technical person
  understands. Do not mention JSON, Python, bundles, schemas or this guide.

widget.json
- "widget": 1. "name": at most 32 characters. "description": one sentence.
- "sizes": the cards it supports, from ["small", "medium", "large", "wide"]. "preferred_size": one of them.
  The space inside a card is small 140 x 140 (1x1), medium 332 x 140 (2x1), large 332 x 332 (2x2), and wide 524 x 140 (3x1) units.
- "visibility": "desktop" (default), "lock_screen", or "both" (never "lock_screen" or "both" for private local data or secrets).
- "refresh": optional {"mode": "event"|"minute"|"second"|"adaptive"|"polled", "interval_seconds": int, "coalesce_seconds": int}.
- "source": where the data comes from (see Sources).
- "grants": {"hosts": [...]} lists every host that source.urls names. Leave "grants": {} for an offline widget.
  Add "place": true to use the town the owner set in System Settings (see My place).
- "settings": fields the owner can change on the back of the card:
  {"city": {"type": "text", "label": "City", "default": "Lisbon"}}. Types: text, number, choice (with "options")
  and secret (see Keys). Give every value the owner might want to change a setting. Never ask for a password.
- "sample": an object with every field the view binds. "empty": the message shown when there is no data.
- "view": one node (see View).

View
Nodes are objects with a "type". Bind a value with "$field" (from the data), "$settings.key" or
"$state.key". Inside a longer string write "{$field}". Never use pixel positions, fonts, colors, HTML or CSS.
- Any node: "keep" 1..5. When a card is too short, nodes with the highest keep are dropped first, and keep 1
  is dropped last. "sizes": ["wide", "large"] shows the node only on those cards.
- column (gap 2..16), row (gap 4..16, "align": "center" or "top"), grid ("columns" 1..4), stack: "children",
  at most 12. In a row, symbols and buttons take their own width and the other children share the rest.
- spacer: "size", and "flex": true to take the free height of a column.
- text: "text", "role", "tone", "icon" (a symbol), "maxLines" 1..4.
  Roles and the height each line takes: caption 16, label 20, medium 20, action 20, body 22, heading 24,
  title 30, display 46. Tones: ink, secondary, accent, success, warning, danger.
- number: "value", optional "prefix", "unit", "label" (a caption below, 16 more units), "role" (default title).
- countdown: "target" (an ISO 8601 date-time), "format": auto, days, hours or clock, optional "label".
- symbol: "name" (a symbol, or a "$field" that names one), "size" 16..36, "tone".
- progress: "value", "max", "label", "style": linear (14 high, 30 with a label) or circular (36).
- gauge: "style" ring or arc, "current" with "min" and "max" (or "fraction" 0..1), "value", "label", "unit",
  "sublabel", "target" 0..1, "thresholds" {"warning": 0.75, "danger": 0.9}. About 84 high or more.
- sparkline: "values" (numbers, oldest first), "style" area, line or bars, "label", "current", "delta". 54 high.
- clockFace: "style" scallop, chronograph or stacked, "hour", "minute", "dateLabel", optional "timeFormat".
- calendarGrid: "monthTitle", "weekdays", "cells" (array of day cells with "day", "inMonth", "isToday", "hasEvents").
- list: "items" bound to a list of {"title", "detail", "icon"} objects or strings, "max" 1..6 rows,
  "emptyText". Each row is 26 high plus a gap of 4. "detail" is short, at most about 9 characters.
- button: "label", optional "icon", "style": primary, tonal, outlined or subtle, "action". 32 high.
  In a scripted widget use "action": "provider:<name>" to call on_action in source.py.
- toggle: "label", optional "detail", "checked" (bool or "$binding"), "style": switch or pill, "action". 32 high (38 with detail).
- textInput: "value", "placeholder", optional "submitLabel", "clearOnSubmit", "maxLength", "action" (receives args.text). 32 high.
- carousel: "stateKey", "controls": auto|tabs|arrows|dots, "pages": [{"title": "...", "view": {...}}, ...].
%(time_hint)s
Symbols: %(symbols)s.
Design for the smallest size you list: lead with the one reading that matters, keep labels short, and
give secondary lines keep 2 or more. Offer "small" only if the widget still makes sense at 140 x 140.

Sources
- {"type": "none"}: the card shows "sample" and its settings. Only for widgets with nothing to look up.
- Built-in sources need no script. The ready-made widgets below show each one with the fields it provides:
  clock, world_clock, sky.daylight, calendar.next, calendar.month, files.folder, files.photos,
  habit.checkin, focus.timer, time.progress, power.devices, system.disk,
  system.telemetry, media.mpris, activities.live, bookmark.work and weather.forecast.
  Prefer adapting a ready-made widget when one already has the data. For weather always use
  {"type": "weather.forecast"} with its two hosts and its "location" and "units" settings.
- {"type": "python", "file": "source.py"}: you also write source.py (Python 3 standard library only).
  def load(ctx): return a dict of the fields the view binds, or None to show "empty".
  def on_action(ctx, action, args): optional. Return {"state": {...}, "data": {...}}.
  ctx.settings and ctx.state are dicts (state is kept between runs). ctx.now_iso is the local time.
  ctx.format_time(value) writes a wall time the way the owner prefers. Never hard-code 12 or 24 hours.
  The script runs once per refresh in a sandbox with no network, no files and a 2 second limit.
  Live data: list each address in source.urls (https only, a fixed host; "{settings.key}" is filled from
  the settings and URL-encoded), list its host in grants.hosts, and read it with ctx.http_json(url) or
  ctx.http_text(url) using exactly the same text as in source.urls. Add "refresh_seconds" (60..86400)
  to source to refresh while the card is visible; use the longest interval that suits the data.
  Raise an exception with a clear message when an answer is not what you expect.
  Chained lookups: an address may also use "{state.key}", a value your script saved earlier by returning
  {"state": {...}, "data": {...}} from load. Such an address is skipped until the value exists, and the
  script runs again once it does, so one run can look something up (a station, a place) and the next can
  use it. ctx.fetched(url) tells you whether an address was read for this run.
- A widget that reads private data (calendar, files, contacts, mail) cannot name network hosts.

My place
The owner may have told the desktop which town they are in. For a request about "here", "my area", "local"
or "near me", use it instead of a city setting: add "place": true to grants. An address may then use
{place.latitude}, {place.longitude}, {place.name}, {place.region}, {place.country}, {place.country_code} and
{place.timezone}, and the script reads the same fields from ctx.place. Such an address is skipped and
ctx.place is None while no place is set: return None then, and the card tells the owner where to set it.
Coordinates are rounded to about a kilometre. Never ask for a street address.

Keys
When a service needs an API key, declare it as a setting and never write a key anywhere else:
  "settings": {"api_key": {"type": "secret", "label": "API key", "host": "api.example.org",
                           "help": "Free key from example.org"}}
"host" is the one host the key is sent to and must be in grants.hosts. A secret has no "default".
Use it as "{secret.api_key}" in an address for that host, or in a header for that host:
  "source": {"headers": {"api.example.org": {"Authorization": "Bearer {secret.api_key}"}}, ...}
The desktop keeps the key with the owner's saved passwords and fills it in itself. The script never sees it:
ctx.settings has no such entry, and the script reads the answer with the address exactly as written in
source.urls, "{secret.api_key}" included. Until the owner has entered the key the address is skipped:
return None when ctx.fetched(url) is false, and the card asks for the key.
Never ask the owner to type a key into this conversation: your summary says where to get one, and the
field on the back of the card is where it goes.

A complete scripted example:
%(example)s

Ready-made widgets you may adapt (id: widget.json):
%(catalog)s
'''


class AuthorError(Exception):
    """The assistant's answer could not be used. The message is written for the person at the keyboard."""


def compact_guide(time_hint: str) -> str:
    """Leave room for the current draft, a correction and a reply in 4096 tokens."""
    return '''Write a LumenStep desktop widget. You have no tools. Return only one complete JSON object.
Adapt this example to the request. Keep all required fields and use short text.
{"bundle":{"widget":1,"name":"Focus","description":"Shows a reminder.","sizes":["small"],
"source":{"type":"none"},"grants":{},"settings":{},"sample":{},"empty":"No reminder",
"view":{"type":"text","text":"One thing at a time","role":"heading","maxLines":3}},
"source_py":null,"summary":"Shows a short reminder on your desktop."}

Use source type none for static content. Never invent live data or present examples as real.
If a request needs a login, payment or a source you cannot verify, instead return
{"cannot":"Explain in one sentence what is missing."} Never ask for passwords or keys in chat.
The summary explains what the widget shows and where its data comes from.

Sizes are small (140x140), medium (332x140), large (332x332), wide (524x140). Use a single view node.
For several lines use {"type":"column","gap":4,"children":[...]} with text nodes (role heading,
body or caption), number (value), countdown (target ISO date), or progress (value and max).
Bind data with "$field" and include preview values in sample. Bind "$settings.title" with
"settings":{"title":{"type":"text","label":"Title","default":"My title"}}.
%(time_hint)s

For calculations, use "source":{"type":"python","file":"source.py"} and source_py as a JSON
string defining Python 3 def load(ctx) returning a dict of view fields or None for empty.
Use ctx.settings and ctx.now_iso. No tools, files or direct network access.
For a known public HTTPS JSON API only, declare source.urls and source.refresh_seconds (60..86400),
list each host in grants.hosts and use ctx.http_json(url) with the exact declared URL.
Never combine private data with network hosts. Never grant owner approval.
''' % {'time_hint': time_hint}


def _compact_catalog_entry(bundle: dict[str, Any]) -> dict[str, Any]:
    primitives: set[str] = set()
    roles: set[str] = set()
    tones: set[str] = set()

    def walk(node: Any) -> None:
        if isinstance(node, dict):
            nt = node.get('type')
            if isinstance(nt, str):
                primitives.add(nt)
            r = node.get('role')
            if isinstance(r, str):
                roles.add(r)
            t = node.get('tone')
            if isinstance(t, str):
                tones.add(t)
            for v in node.values():
                walk(v)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(bundle.get('view'))
    entry: dict[str, Any] = {
        'name': bundle.get('name', ''),
        'sizes': bundle.get('sizes') or [],
        'source': (bundle.get('source') or {}).get('type', 'none'),
    }
    desc = str(bundle.get('description') or '').strip()
    if desc:
        entry['description'] = desc[:96]
    vis = bundle.get('visibility')
    if vis and vis != 'desktop':
        entry['visibility'] = vis
    settings = bundle.get('settings')
    if isinstance(settings, dict) and settings:
        entry['settings'] = sorted(settings.keys())
    if primitives:
        entry['primitives'] = sorted(primitives)
    if roles:
        entry['roles'] = sorted(roles)
    if tones:
        entry['tones'] = sorted(tones)
    return entry


def guide(catalog: dict[str, Any], symbols: list[str], time_hint: str) -> str:
    example = json.dumps({'bundle': EXAMPLE_BUNDLE, 'source_py': EXAMPLE_SOURCE,
                          'summary': 'Shows how many euros one US dollar buys, from the European Central '
                                     'Bank’s daily rates, and checks again every hour.'},
                         ensure_ascii=False)
    lines = '\n'.join(f'{template_id}: {json.dumps(_compact_catalog_entry(bundle), ensure_ascii=False, separators=(",", ":"))}'
                      for template_id, bundle in catalog.items())
    return GUIDE % {'time_hint': time_hint, 'symbols': ', '.join(symbols), 'example': example, 'catalog': lines}


def build_request(prompt: str, guide_text: str, *, base_bundle: dict[str, Any] | None = None,
                  base_source: str | None = None, attempt: dict[str, Any] | None = None,
                  problems: list[str] | None = None) -> str:
    """One self-contained turn: the guide, the widget being changed or corrected, then the request."""
    parts = [guide_text]
    if attempt is not None:
        parts.append('Your previous answer had problems. Correct them and reply with the whole answer again.\n'
                     f'Previous widget.json:\n{json.dumps(attempt.get("bundle"), ensure_ascii=False)}')
        if attempt.get('source_py'):
            parts.append(f'Previous source.py:\n{attempt["source_py"]}')
        parts.append('Problems:\n' + '\n'.join(f'- {problem}' for problem in (problems or [])[:12]))
    elif base_bundle is not None:
        parts.append('The person is changing this widget. Change only what they ask for and keep the rest, '
                     'including its settings and their defaults.\n'
                     f'Current widget.json:\n{json.dumps(base_bundle, ensure_ascii=False)}')
        if base_source:
            parts.append(f'Current source.py:\n{base_source}')
    label = 'The change they asked for' if base_bundle is not None else 'The widget they asked for'
    parts.append(f'{label}:\n{prompt}')
    return '\n\n'.join(parts)


def _first_object(text: str) -> Any:
    """The first JSON object in a reply, whether or not it sits in a code fence or between remarks."""
    decoder = json.JSONDecoder()
    start = text.find('{')
    while start != -1:
        try:
            value, _ = decoder.raw_decode(text, start)
        except ValueError:
            start = text.find('{', start + 1)
            continue
        if isinstance(value, dict) and ({'bundle', 'cannot'} & value.keys()):
            return value
        start = text.find('{', start + 1)
    return None


def parse_reply(raw: str) -> dict[str, Any]:
    """Return {'bundle', 'source_py', 'summary'} or {'cannot': reason}. Raises AuthorError for anything else."""
    text = (raw or '').strip()
    if not text:
        raise AuthorError('The assistant did not answer.')
    if len(text) > MAX_REPLY_CHARS:
        raise AuthorError('The assistant’s answer was too long to be a widget.')
    answer = _first_object(text)
    if answer is None:
        raise AuthorError('The assistant answered, but not with a widget.')
    cannot = answer.get('cannot')
    if isinstance(cannot, str) and cannot.strip():
        return {'cannot': ' '.join(cannot.split())[:400]}
    bundle = answer.get('bundle')
    if not isinstance(bundle, dict):
        raise AuthorError('The assistant answered, but not with a widget.')
    source = answer.get('source_py')
    if not isinstance(source, str) or not source.strip():
        source = None
    elif len(source) > MAX_SOURCE_CHARS:
        raise AuthorError('The assistant wrote more code than a widget may carry.')
    summary = answer.get('summary')
    summary = ' '.join(summary.split())[:400] if isinstance(summary, str) and summary.strip() else ''
    return {'bundle': bundle, 'source_py': source, 'summary': summary}
