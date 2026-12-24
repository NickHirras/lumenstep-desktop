# SPDX-License-Identifier: GPL-2.0-or-later
"""Zero-compile Python 3 stdlib helper and sandbox bootstrap for LumenStep Widgets.

Widget authors may either:
1. Define `def load(ctx): return {...}` (and optional `def on_action(ctx, action, args): ...`)
   directly in `source.py` with zero imports, or
2. Use the decorator API:

    from lumen_widget import Widget
    w = Widget()

    @w.refresh
    def refresh(ctx):
        return {"value": str(ctx.state.get("count", 0))}

    @w.action("increment")
    def increment(ctx, args):
        count = int(ctx.state.get("count", 0)) + 1
        return {"state": {"count": count}, "data": {"value": str(count)}}

The one-shot Bubblewrap sandbox has no external network access, user HOME
files, Wayland display, D-Bus bus or lumen-mcp socket. Declared `https://` hosts are
fetched by the outside broker and read with `ctx.http_text(url)` or
`ctx.http_json(url)`. `ctx.format_time(value)` writes a wall time on the user's
12-hour or 24-hour clock; `ctx.time_format` and `ctx.use_24h` report the choice.
`ctx.place` is the owner's town when the widget is granted `"place": true`. A key the
owner entered for the widget's data source never enters the sandbox.
"""
from __future__ import annotations

import importlib.util
import json
import os
import sys
from types import MappingProxyType
from typing import Any, Callable
from urllib.parse import urlparse

# `python3 -I` leaves the helper's own folder off the path.
sys.path.append(os.path.dirname(os.path.abspath(__file__)))
import clock_format  # noqa: E402


class WidgetContext:
    """Immutable one-shot execution context passed to a sandboxed widget source."""

    def __init__(self, payload: dict[str, Any]) -> None:
        raw_settings = payload.get('settings')
        raw_state = payload.get('state')
        raw_http = payload.get('http')
        raw_cache = payload.get('http_cache')
        raw_hosts = payload.get('hosts')
        self.widget_id: str = str(payload.get('widget_id') or '')
        self.size: str = str(payload.get('size') or 'small')
        self.appearance: str = str(payload.get('appearance') or 'light')
        self.action: str | None = payload.get('action') if isinstance(payload.get('action'), str) else None
        self.args: dict[str, Any] = dict(payload.get('args')) if isinstance(payload.get('args'), dict) else {}
        self.settings = MappingProxyType(dict(raw_settings) if isinstance(raw_settings, dict) else {})
        self.state = MappingProxyType(dict(raw_state) if isinstance(raw_state, dict) else {})
        self._http: dict[str, Any] = dict(raw_http) if isinstance(raw_http, dict) else {}
        self._http_cache: dict[str, str] = (
            {url: body for url, body in raw_cache.items() if isinstance(body, str)}
            if isinstance(raw_cache, dict) else {}
        )
        self.allowed_hosts: tuple[str, ...] = tuple(
            str(h).strip().lower() for h in (raw_hosts if isinstance(raw_hosts, list) else ()) if str(h).strip()
        )
        self.now_iso: str = str(payload.get('now_iso') or '')
        raw_time_format = payload.get('time_format')
        self.time_format: str = raw_time_format if raw_time_format in ('12h', '24h') else '24h'
        raw_place = payload.get('place')
        # The owner's town, for a widget granted `"place": true`: name, region, country, country_code,
        # latitude, longitude and timezone. None when it was not granted or no place is set.
        self.place = MappingProxyType(dict(raw_place)) if isinstance(raw_place, dict) else None

    @property
    def use_24h(self) -> bool:
        return self.time_format == '24h'

    def format_time(self, value: Any, *, seconds: bool = False) -> str:
        """`5:15 PM` or `17:15`, as the user prefers, from a datetime, epoch seconds, ISO string or `HH:MM`."""
        shown = clock_format.format_value(value, mode=self.time_format, seconds=seconds)
        if shown is None:
            raise ValueError(f'Not a time: {value!r}')
        return shown

    def get_text(self, url: str) -> str:
        # A cache key is itself a broker approval for this exact URL.
        if url in self._http_cache:
            return self._http_cache[url]
        parsed = urlparse(str(url or ''))
        host = (parsed.hostname or '').lower()
        if parsed.scheme != 'https' or not host:
            raise PermissionError(f'Only declared https:// URLs are permitted: {url!r}')
        if host not in self.allowed_hosts:
            raise PermissionError(
                f'Host {host!r} is not declared in widget grants.hosts ({list(self.allowed_hosts)})'
            )
        entry = self._http.get(url)
        if isinstance(entry, dict):
            if entry.get('error'):
                raise RuntimeError(str(entry['error']))
            return str(entry.get('body') or '')
        if isinstance(entry, str):
            return entry
        raise LookupError(f'URL {url!r} was not prefetched in source.urls')

    def get_json(self, url: str) -> Any:
        text = self.get_text(url)
        return json.loads(text)

    def http_text(self, url: str, default: str = '') -> str:
        return self._http_cache.get(url, default)

    def fetched(self, url: str) -> bool:
        """Whether a declared address was read for this run. One that waits on `{state.key}` is not, at first."""
        return url in self._http_cache

    def http_json(self, url: str) -> Any:
        return self.get_json(url)


class Widget:
    """Ergonomic decorator wrapper for zero-compile Python widget sources."""

    def __init__(self) -> None:
        self._refresh_fn: Callable[[WidgetContext], dict[str, Any] | None] | None = None
        self._actions: dict[str, Callable[[WidgetContext, dict[str, Any]], dict[str, Any] | None]] = {}

    def refresh(self, fn: Callable[[WidgetContext], dict[str, Any] | None]):
        self._refresh_fn = fn
        return fn

    def action(self, name: str):
        key = str(name or '').strip()

        def _wrap(fn: Callable[[WidgetContext, dict[str, Any]], dict[str, Any] | None]):
            if key:
                self._actions[key] = fn
            return fn

        return _wrap

    def execute(self, ctx: WidgetContext) -> dict[str, Any]:
        if ctx.action and ctx.action in self._actions:
            res = self._actions[ctx.action](ctx, dict(ctx.args))
            return _normalize_output(res, ctx)
        if self._refresh_fn is not None:
            res = self._refresh_fn(ctx)
            return _normalize_output(res, ctx)
        return {'data': {}, 'state': dict(ctx.state)}

    def run(self) -> None:
        raw = sys.stdin.read()
        payload = json.loads(raw) if raw.strip() else {}
        ctx = WidgetContext(payload if isinstance(payload, dict) else {})
        out = self.execute(ctx)
        sys.stdout.write(json.dumps(out, ensure_ascii=False))
        sys.stdout.flush()


def _normalize_output(res: Any, ctx: WidgetContext) -> dict[str, Any]:
    if res is None:
        return {'data': None, 'state': dict(ctx.state)}
    if not isinstance(res, dict):
        raise TypeError(f'Widget provider must return a dict or None, got {type(res).__name__}')
    if 'data' in res and ('state' in res or set(res.keys()) <= {'data', 'state'}):
        data_val = res.get('data')
        if data_val is not None and not isinstance(data_val, dict):
            raise TypeError('Widget result "data" must be a dict or None')
        state_val = res.get('state', dict(ctx.state))
        if not isinstance(state_val, dict):
            raise TypeError('Widget result "state" must be a dict')
        return {'data': data_val, 'state': state_val}
    return {'data': res, 'state': dict(ctx.state)}


def _bootstrap_main(script_path: str) -> int:
    sys.modules.setdefault('lumen_widget', sys.modules[__name__])
    raw = sys.stdin.read()
    payload = json.loads(raw) if raw.strip() else {}
    ctx = WidgetContext(payload if isinstance(payload, dict) else {})

    spec = importlib.util.spec_from_file_location('widget_source', script_path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f'Cannot load widget script: {script_path}')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)

    # Support either a `Widget()` instance on the module or plain `load(ctx)` / `on_action(ctx, action, args)`.
    for attr_name in dir(module):
        obj = getattr(module, attr_name)
        if isinstance(obj, Widget):
            out = obj.execute(ctx)
            sys.stdout.write(json.dumps(out, ensure_ascii=False))
            sys.stdout.flush()
            return 0

    if ctx.action and callable(getattr(module, 'on_action', None)):
        res = module.on_action(ctx, ctx.action, dict(ctx.args))
        out = _normalize_output(res, ctx)
    elif callable(getattr(module, 'load', None)):
        res = module.load(ctx)
        out = _normalize_output(res, ctx)
    else:
        raise RuntimeError('source.py must define load(ctx) or a lumen_widget.Widget() instance')

    sys.stdout.write(json.dumps(out, ensure_ascii=False))
    sys.stdout.flush()
    return 0


if __name__ == '__main__':
    if len(sys.argv) >= 3 and sys.argv[1] == '--run':
        raise SystemExit(_bootstrap_main(sys.argv[2]))
