# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Stocks & Finance widget.

Provides a deterministic offline mock market watchlist covering major equities,
an index ETF, and crypto with 1D/1W/1M price series, delta badges, ticker
stepping, and inline add/remove/reset watchlist controls.
"""
from __future__ import annotations

import re
from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('finance.stocks',)
ACTION_PREFIXES: tuple[str, ...] = ('stocks.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'polled',
    'interval_seconds': 300,
    'coalesce_seconds': 120,
}

READS: dict[str, str] = {
    'finance.stocks': (
        'Uses a deterministic offline market feed (AAPL, GOOGL, MSFT, NVDA, BTC, AMZN, SPY, TSLA) '
        'and stores watchlist edits in widget state only.'
    ),
}
WAKES: dict[str, str] = {
    'finance.stocks': 'Polled every 5 minutes (coalesced within 120 s); no background threads or network calls.',
}

RANGES: tuple[str, ...] = ('1D', '1W', '1M')
_RANGE_LABELS: dict[str, str] = {
    '1D': '1D · Today',
    '1W': '1W · 7 days',
    '1M': '1M · 30 days',
}
_RANGE_SHORT_LABELS: dict[str, str] = {
    '1D': 'Past 1D',
    '1W': 'Past 1W',
    '1M': 'Past 1M',
}

DEFAULT_WATCHLIST: tuple[str, ...] = ('AAPL', 'GOOGL', 'MSFT', 'NVDA', 'BTC')
MAX_WATCHLIST = 8
_SYMBOL_RE = re.compile(r'^[A-Z][A-Z0-9.-]{0,5}$')

MARKET_FEED: dict[str, dict[str, Any]] = {
    'AAPL': {
        'name': 'Apple Inc.',
        'price': 192.42,
        'series': {
            '1D': [189.70, 190.10, 189.85, 190.40, 190.95, 190.60, 191.20, 191.55, 191.30, 191.90, 192.15, 192.42],
            '1W': [186.20, 187.00, 186.80, 188.10, 187.50, 189.00, 189.80, 190.30, 190.10, 191.20, 191.85, 192.42],
            '1M': [195.80, 194.60, 193.90, 194.20, 192.70, 191.80, 190.90, 191.40, 190.60, 191.50, 192.00, 192.42],
        },
    },
    'GOOGL': {
        'name': 'Alphabet',
        'price': 174.18,
        'series': {
            '1D': [175.65, 175.40, 175.80, 175.10, 174.90, 175.20, 174.75, 174.50, 174.80, 174.40, 174.30, 174.18],
            '1W': [170.50, 171.20, 172.10, 171.80, 172.90, 173.40, 174.00, 173.70, 174.50, 174.90, 174.60, 174.18],
            '1M': [168.40, 169.10, 167.80, 169.50, 170.90, 171.60, 172.80, 173.20, 172.50, 173.90, 174.45, 174.18],
        },
    },
    'MSFT': {
        'name': 'Microsoft',
        'price': 428.60,
        'series': {
            '1D': [425.10, 425.60, 424.90, 425.80, 426.30, 426.10, 426.90, 427.20, 427.60, 427.95, 428.25, 428.60],
            '1W': [432.40, 431.80, 430.90, 431.20, 430.10, 429.50, 429.80, 429.00, 428.70, 429.20, 428.90, 428.60],
            '1M': [412.00, 414.50, 413.80, 416.20, 418.90, 420.40, 421.10, 423.50, 425.00, 426.40, 427.80, 428.60],
        },
    },
    'NVDA': {
        'name': 'NVIDIA',
        'price': 138.75,
        'series': {
            '1D': [134.80, 135.20, 134.95, 135.80, 136.40, 136.10, 136.95, 137.30, 137.05, 137.85, 138.30, 138.75],
            '1W': [131.40, 132.10, 131.90, 133.50, 134.20, 133.80, 135.40, 136.10, 136.80, 137.50, 138.10, 138.75],
            '1M': [126.90, 128.40, 127.60, 129.80, 131.50, 130.90, 133.20, 134.70, 135.60, 136.90, 137.80, 138.75],
        },
    },
    'BTC': {
        'name': 'Bitcoin',
        'price': 96420.0,
        'series': {
            '1D': [94850.0, 95120.0, 94940.0, 95380.0, 95610.0, 95490.0, 95820.0, 96040.0, 95910.0, 96180.0, 96310.0, 96420.0],
            '1W': [98200.0, 97850.0, 97400.0, 97620.0, 96980.0, 97150.0, 96820.0, 96590.0, 96710.0, 96540.0, 96480.0, 96420.0],
            '1M': [89400.0, 90250.0, 91100.0, 90850.0, 92300.0, 93150.0, 94200.0, 93800.0, 94950.0, 95600.0, 96050.0, 96420.0],
        },
    },
    'AMZN': {
        'name': 'Amazon',
        'price': 211.34,
        'series': {
            '1D': [213.10, 212.90, 213.25, 212.60, 212.30, 212.45, 212.05, 211.80, 211.95, 211.60, 211.48, 211.34],
            '1W': [207.80, 208.40, 208.10, 209.00, 209.60, 209.30, 210.10, 210.50, 210.20, 210.90, 211.15, 211.34],
            '1M': [202.50, 203.90, 204.60, 203.80, 205.40, 206.80, 207.90, 208.60, 209.40, 210.10, 210.85, 211.34],
        },
    },
    'SPY': {
        'name': 'S&P 500 ETF',
        'price': 598.12,
        'series': {
            '1D': [595.40, 595.80, 595.65, 596.10, 596.40, 596.25, 596.80, 597.10, 597.35, 597.60, 597.90, 598.12],
            '1W': [591.20, 592.00, 591.75, 593.10, 593.80, 594.40, 594.90, 595.60, 596.20, 597.00, 597.65, 598.12],
            '1M': [584.50, 586.20, 585.40, 588.10, 589.60, 591.00, 592.40, 593.80, 594.90, 596.10, 597.25, 598.12],
        },
    },
    'TSLA': {
        'name': 'Tesla',
        'price': 342.90,
        'series': {
            '1D': [351.20, 350.40, 349.80, 350.10, 348.60, 347.90, 346.80, 347.20, 345.60, 344.80, 343.75, 342.90],
            '1W': [334.50, 336.80, 335.90, 338.20, 340.10, 339.40, 341.80, 343.50, 342.10, 344.20, 343.60, 342.90],
            '1M': [318.00, 321.50, 324.20, 322.80, 327.60, 331.40, 334.90, 336.20, 339.10, 341.50, 342.20, 342.90],
        },
    },
}


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'polled',
        'interval_seconds': 300,
        'coalesce_seconds': 120,
        'effective_mode': 'polled',
    }


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if bool(state.get('_preview')) or bool(getattr(broker, 'is_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    return isinstance(preview_map, dict) and any(v is state for v in preview_map.values())


def _normalize_symbol(raw: Any) -> str:
    return str(raw or '').strip().lstrip('$').upper()


def _normalize_range(raw: Any, fallback: str = '1D') -> str:
    val = str(raw or '').strip().upper()
    if val in RANGES:
        return val
    return fallback if fallback in RANGES else '1D'


def _normalize_chart_style(raw: Any) -> str:
    val = str(raw or 'area').strip().lower()
    return val if val in ('area', 'line') else 'area'


def _live_quotes(broker: Any, state: dict[str, Any]) -> tuple[dict[str, dict[str, Any]] | None, str]:
    if _is_preview(broker, state):
        return None, 'Offline mock feed · Refreshes every 5 min'
    getter = getattr(broker, 'get_stocks_cached', None)
    if not callable(getter):
        return None, 'Offline mock feed · Refreshes every 5 min'
    try:
        cached = getter()
    except Exception:
        return None, 'Offline mock feed · Refreshes every 5 min'
    if not isinstance(cached, dict) or not isinstance(cached.get('quotes'), dict) or not cached['quotes']:
        return None, 'Offline mock feed · Refreshes every 5 min'
    merged: dict[str, dict[str, Any]] = {}
    for raw_sym, entry in cached['quotes'].items():
        sym = _normalize_symbol(raw_sym)
        if not _SYMBOL_RE.match(sym) or not isinstance(entry, dict):
            continue
        series = entry.get('series') if isinstance(entry.get('series'), dict) else {}
        if not all(isinstance(series.get(rk), list) and series.get(rk) for rk in RANGES):
            continue
        merged[sym] = entry
    if not merged:
        return None, 'Offline mock feed · Refreshes every 5 min'
    caption = 'Live quotes · Market hours' if cached.get('live') else 'Cached quotes · Offline'
    return merged, caption


def _live_enabled(broker: Any, state: dict[str, Any]) -> bool:
    if _is_preview(broker, state):
        return False
    fn = getattr(broker, 'stocks_live_configured', None)
    return bool(callable(fn) and fn())


def _parse_symbol_list(raw: Any, known: dict[str, dict[str, Any]] | None = None, *, allow_any: bool = False) -> list[str]:
    pool = known if known is not None else MARKET_FEED
    items = raw if isinstance(raw, list) else str(raw or '').split(',')
    out: list[str] = []
    seen: set[str] = set()
    for item in items:
        sym = _normalize_symbol(item)
        valid = bool(_SYMBOL_RE.match(sym)) if allow_any else (sym in pool)
        if valid and sym not in seen:
            out.append(sym)
            seen.add(sym)
            if len(out) >= MAX_WATCHLIST:
                break
    return out


def _default_watchlist(settings: dict[str, Any], known: dict[str, dict[str, Any]] | None = None) -> list[str]:
    parsed = _parse_symbol_list(settings.get('default_symbols'), known)
    return parsed if parsed else list(DEFAULT_WATCHLIST)


def _watchlist(
    settings: dict[str, Any],
    state: dict[str, Any],
    known: dict[str, dict[str, Any]] | None = None,
    *,
    allow_any: bool = False,
) -> list[str]:
    if 'watchlist' in state and isinstance(state['watchlist'], list):
        # Preserve an intentionally emptied list until the user adds or resets.
        return _parse_symbol_list(state['watchlist'], known, allow_any=allow_any)
    return _default_watchlist(settings, known)


def _active_range(settings: dict[str, Any], state: dict[str, Any]) -> str:
    fallback = _normalize_range(settings.get('default_range'), fallback='1D')
    if 'active_range' in state:
        return _normalize_range(state.get('active_range'), fallback=fallback)
    return fallback


def _focus_index(watchlist: list[str], state: dict[str, Any]) -> int:
    if not watchlist:
        return 0
    raw = state.get('focus_index', 0)
    try:
        idx = int(raw)
    except (TypeError, ValueError):
        idx = 0
    return idx % len(watchlist)


def _format_price(value: float, compact: bool = False) -> str:
    if value >= 1000.0:
        return f'${value:,.0f}' if compact else f'${value:,.0f}'
    if compact:
        return f'${value:.0f}'
    return f'${value:,.2f}'


def _series_metrics(symbol: str, range_key: str, quotes_map: dict[str, dict[str, Any]] | None = None) -> dict[str, Any]:
    pool = quotes_map if quotes_map is not None else MARKET_FEED
    entry = pool[symbol]
    series = [float(v) for v in entry['series'][range_key]]
    start = series[0]
    current = series[-1]
    pct = ((current - start) / start * 100.0) if start else 0.0
    is_up = pct >= 0.0
    sign = '+' if is_up else ''
    return {
        'symbol': symbol,
        'name': str(entry['name']),
        'price': current,
        'price_text': _format_price(current),
        'price_compact': _format_price(current, compact=True),
        'series': series,
        'pct': round(pct, 2),
        'is_up': is_up,
        'delta_text': f'{sign}{pct:.2f}%',
        'delta_short': f'{sign}{pct:.1f}%',
        'delta_tone': 'success' if is_up else 'danger',
        'open_text': _format_price(start),
        'high_text': _format_price(max(series)),
        'low_text': _format_price(min(series)),
    }


def _build_watchlist_rows(
    watchlist: list[str],
    range_key: str,
    quotes_map: dict[str, dict[str, Any]] | None = None,
) -> tuple[list[dict[str, str]], list[dict[str, str]]]:
    rows: list[dict[str, str]] = []
    compact_rows: list[dict[str, str]] = []
    for sym in watchlist:
        m = _series_metrics(sym, range_key, quotes_map)
        rows.append({
            'title': f"{sym} {m['price_text']}",
            'detail': m['delta_text'],
        })
        compact_rows.append({
            'title': f"{sym} {m['price_compact']}",
            'detail': m['delta_short'],
        })
    return rows, compact_rows


def _available_text(watchlist: list[str], quotes_map: dict[str, dict[str, Any]] | None = None) -> str:
    pool = quotes_map if quotes_map is not None else MARKET_FEED
    remaining = [sym for sym in pool if sym not in watchlist]
    if not remaining:
        return f'All {len(pool)} mock symbols added'
    return 'Available: ' + ', '.join(remaining)


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    live_map, offline_caption = _live_quotes(broker, state)
    quotes_map = {**MARKET_FEED, **live_map} if live_map is not None else MARKET_FEED
    allow_any = _live_enabled(broker, state)
    watchlist = _watchlist(settings, state, quotes_map, allow_any=allow_any)
    watchlist = [sym for sym in watchlist if sym in quotes_map]
    active_range = _active_range(settings, state)
    chart_style = _normalize_chart_style(settings.get('chart_style'))
    use_area = chart_style == 'area'
    rows, compact_rows = _build_watchlist_rows(watchlist, active_range, quotes_map)
    range_subtitle = _RANGE_LABELS[active_range]
    available_text = _available_text(watchlist, quotes_map)
    feedback = str(state.get('feedback') or '').strip()

    if watchlist:
        focus_idx = _focus_index(watchlist, state)
        focus_sym = watchlist[focus_idx]
        m = _series_metrics(focus_sym, active_range, quotes_map)
        is_up = m['is_up']
        has_focus = True
        no_focus = False
        focus_name = m['name']
        focus_label = f"{focus_sym} · {focus_name}"
        focus_price = m['price_text']
        focus_price_compact = m['price_compact']
        focus_price_line = f"{focus_sym} {m['price_text']}"
        focus_delta = m['delta_text']
        focus_delta_short = m['delta_short']
        focus_delta_tone = m['delta_tone']
        focus_delta_badge = f"{active_range} {m['delta_text']}"
        focus_series = m['series']
        focus_min = round(min(focus_series) * 0.996, 2)
        focus_max = round(max(focus_series) * 1.004, 2)
        focus_stats_line = f"O {m['open_text']} · H {m['high_text']} · L {m['low_text']}"
        focus_hl_line = f"H {m['high_text']} · L {m['low_text']}"
        focus_open_text = f"Open {m['open_text']}"
        focus_high_text = f"High {m['high_text']}"
        focus_low_text = f"Low {m['low_text']}"
        range_price_caption = f"{focus_sym} {m['price_text']} · {active_range}"
        remove_label = f'Remove {focus_sym}'
        default_feedback = f'{len(watchlist)}/{MAX_WATCHLIST} tickers · Offline'
    else:
        focus_idx = 0
        focus_sym = '--'
        is_up = True
        has_focus = False
        no_focus = True
        focus_name = 'No ticker'
        focus_label = 'Empty watchlist'
        focus_price = '--'
        focus_price_compact = '--'
        focus_price_line = 'No ticker'
        focus_delta = '0.00%'
        focus_delta_short = '0.0%'
        focus_delta_tone = 'secondary'
        focus_delta_badge = f'{active_range} --'
        focus_series = []
        focus_min = 0.0
        focus_max = 1.0
        focus_stats_line = 'Add a symbol on Edit'
        focus_hl_line = 'Add a symbol on Edit'
        focus_open_text = 'Open --'
        focus_high_text = 'High --'
        focus_low_text = 'Low --'
        range_price_caption = 'Watchlist empty'
        remove_label = 'Remove'
        default_feedback = 'Watchlist empty · Add a symbol'

    movers_up = sum(1 for sym in watchlist if _series_metrics(sym, active_range, quotes_map)['is_up'])
    movers_down = len(watchlist) - movers_up
    market_subtitle = f'{active_range} · {movers_up} up, {movers_down} down' if watchlist else f'{active_range} · Watchlist empty'

    return {
        'active_range': active_range,
        'range_button_label': f'Range: {active_range}',
        'range_short_label': _RANGE_SHORT_LABELS[active_range],
        'range_summary_text': f'{range_subtitle} · {focus_idx + 1 if watchlist else 0} of {len(watchlist)}',
        'market_subtitle': market_subtitle,
        'watchlist': watchlist,
        'watchlist_count': len(watchlist),
        'watchlist_rows': rows,
        'watchlist_rows_compact': compact_rows,
        'has_focus': has_focus,
        'no_focus': no_focus,
        'focus_index': focus_idx,
        'focus_symbol': focus_sym,
        'focus_name': focus_name,
        'focus_label': focus_label,
        'focus_price': focus_price,
        'focus_price_compact': focus_price_compact,
        'focus_price_line': focus_price_line,
        'focus_delta': focus_delta,
        'focus_delta_short': focus_delta_short,
        'focus_delta_tone': focus_delta_tone,
        'focus_delta_badge': focus_delta_badge,
        'focus_is_up': has_focus and is_up,
        'focus_is_down': has_focus and not is_up,
        'focus_area_up': has_focus and use_area and is_up,
        'focus_area_down': has_focus and use_area and not is_up,
        'focus_line_up': has_focus and (not use_area) and is_up,
        'focus_line_down': has_focus and (not use_area) and not is_up,
        'focus_series': focus_series,
        'focus_min': focus_min,
        'focus_max': focus_max,
        'focus_stats_line': focus_stats_line,
        'focus_hl_line': focus_hl_line,
        'focus_open_text': focus_open_text,
        'focus_high_text': focus_high_text,
        'focus_low_text': focus_low_text,
        'range_price_caption': range_price_caption,
        'remove_focus_label': remove_label,
        'available_symbols_text': available_text,
        'edit_feedback': feedback or default_feedback,
        'offline_caption': offline_caption,
    }


def on_action(
    broker: Any,
    action: str,
    args: dict[str, Any],
    settings: dict[str, Any],
    state: dict[str, Any],
    *,
    dropped_paths: list[str] | None = None,
    dropped_text: str | None = None,
) -> dict[str, Any] | None:
    allow_any = _live_enabled(broker, state)
    live_map, _ = _live_quotes(broker, state)
    quotes_map = {**MARKET_FEED, **live_map} if live_map is not None else MARKET_FEED
    watchlist = _watchlist(settings, state, quotes_map, allow_any=allow_any)

    if action == 'stocks.cycle_range':
        requested = str(args.get('range') or '').strip().upper()
        if requested:
            if requested not in RANGES:
                return {'ok': False, 'error': f'Unsupported range {requested!r}. Use 1D, 1W, or 1M.'}
            nxt = requested
        else:
            cur = _active_range(settings, state)
            nxt = RANGES[(RANGES.index(cur) + 1) % len(RANGES)]
        state['active_range'] = nxt
        state['feedback'] = f'Showing {nxt} performance'
        return {'ok': True, 'range': nxt}

    if action == 'stocks.next_ticker':
        if not watchlist:
            return {'ok': False, 'error': 'Watchlist is empty.'}
        nxt = (_focus_index(watchlist, state) + 1) % len(watchlist)
        state['focus_index'] = nxt
        sym = watchlist[nxt]
        state['feedback'] = f'Focused {sym}'
        return {'ok': True, 'focus_index': nxt, 'symbol': sym}

    if action == 'stocks.prev_ticker':
        if not watchlist:
            return {'ok': False, 'error': 'Watchlist is empty.'}
        prv = (_focus_index(watchlist, state) - 1) % len(watchlist)
        state['focus_index'] = prv
        sym = watchlist[prv]
        state['feedback'] = f'Focused {sym}'
        return {'ok': True, 'focus_index': prv, 'symbol': sym}

    if action == 'stocks.add_ticker':
        raw = args.get('text')
        if raw is None or str(raw).strip() == '':
            raw = args.get('symbol')
        if raw is None or str(raw).strip() == '':
            raw = dropped_text
        sym = _normalize_symbol(raw)
        if not _SYMBOL_RE.match(sym):
            msg = 'Enter a valid ticker symbol (1-6 letters).'
            state['feedback'] = msg
            return {'ok': False, 'error': msg}
        if not allow_any and sym not in quotes_map:
            msg = f'Unknown symbol {sym}. Try AMZN, SPY, TSLA, or AAPL.'
            state['feedback'] = msg
            return {'ok': False, 'error': msg}
        if sym in watchlist:
            msg = f'{sym} is already in watchlist'
            state['feedback'] = msg
            return {'ok': False, 'error': msg}
        if len(watchlist) >= MAX_WATCHLIST:
            msg = f'Watchlist limit reached ({MAX_WATCHLIST} symbols).'
            state['feedback'] = msg
            return {'ok': False, 'error': msg}
        updated = [*watchlist, sym]
        state['watchlist'] = updated
        state['focus_index'] = len(updated) - 1
        state['feedback'] = f'Added {sym} to watchlist'
        return {'ok': True, 'symbol': sym, 'focus_index': len(updated) - 1, 'watchlist': updated}

    if action == 'stocks.remove_ticker':
        if not watchlist:
            msg = 'Watchlist is already empty.'
            state['feedback'] = msg
            return {'ok': False, 'error': msg}
        updated = list(watchlist)
        if 'symbol' in args and args.get('symbol') is not None:
            sym = _normalize_symbol(args.get('symbol'))
            if sym not in updated:
                msg = f'{sym} is not in watchlist.'
                state['feedback'] = msg
                return {'ok': False, 'error': msg}
            removed_sym = sym
            updated.remove(sym)
        elif 'index' in args and args.get('index') is not None:
            try:
                idx = int(args['index'])
            except (TypeError, ValueError):
                return {'ok': False, 'error': 'Invalid ticker index.'}
            if not (0 <= idx < len(updated)):
                return {'ok': False, 'error': 'Ticker index out of range.'}
            removed_sym = updated.pop(idx)
        else:
            idx = _focus_index(updated, state)
            removed_sym = updated.pop(idx)
        state['watchlist'] = updated
        state['focus_index'] = min(_focus_index(updated, state), len(updated) - 1) if updated else 0
        state['feedback'] = f'Removed {removed_sym}'
        return {'ok': True, 'removed': removed_sym, 'watchlist': updated}

    if action == 'stocks.reset_watchlist':
        restored = _default_watchlist(settings)
        rng = _normalize_range(settings.get('default_range'), fallback='1D')
        state['watchlist'] = restored
        state['focus_index'] = 0
        state['active_range'] = rng
        state['feedback'] = 'Watchlist reset to defaults'
        return {'ok': True, 'watchlist': restored, 'range': rng}

    return None
