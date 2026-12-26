# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's News & RSS widget.

Provides a deterministic, offline news & RSS digest across Tech, Science, and
Design categories with category filtering, story paging, HTTPS-only article
open hooks (preview-safe), and user-managed HTTPS RSS feed entries. Zero
network calls, zero background threads, zero disk writes.
"""
from __future__ import annotations

from typing import Any
from urllib.parse import urlsplit


SOURCE_TYPES: tuple[str, ...] = ('news.rss_digest',)
ACTION_PREFIXES: tuple[str, ...] = ('newsrss.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'polled',
    'interval_seconds': 900,
    'coalesce_seconds': 300,
}

READS: dict[str, str] = {
    'news.rss_digest': 'Reads a deterministic offline news & RSS digest and user-managed feed list.',
}
WAKES: dict[str, str] = {
    'news.rss_digest': 'Polled every 15 minutes (coalesced within 300 s) to refresh headline digests.',
}

CATEGORIES: tuple[str, ...] = ('All', 'Tech', 'Science', 'Design')
FEED_CATEGORIES: tuple[str, ...] = ('Tech', 'Science', 'Design')
MAX_FEEDS = 8
MAX_URL_LENGTH = 240

DEFAULT_FEEDS: tuple[dict[str, Any], ...] = (
    {
        'id': 'feed-systems',
        'name': 'Systems',
        'category': 'Tech',
        'url': 'https://systemsdispatch.example/rss.xml',
        'enabled': True,
    },
    {
        'id': 'feed-openweb',
        'name': 'Open Web',
        'category': 'Tech',
        'url': 'https://openwebweekly.example/feed.xml',
        'enabled': True,
    },
    {
        'id': 'feed-orbital',
        'name': 'Orbital',
        'category': 'Science',
        'url': 'https://orbitalreview.example/rss.xml',
        'enabled': True,
    },
    {
        'id': 'feed-grid',
        'name': 'Form & Grid',
        'category': 'Design',
        'url': 'https://formandgrid.example/feed.xml',
        'enabled': True,
    },
)

DEFAULT_STORIES: tuple[dict[str, str], ...] = (
    {
        'id': 'story-1',
        'feed_id': 'feed-systems',
        'category': 'Tech',
        'source': 'Systems',
        'age': '12m',
        'icon': 'bolt',
        'title': 'Wayland cuts frame lag across laptops',
        'summary': 'New scheduling hints trim queued buffers on laptop displays, lowering latency without raising idle power draw.',
        'url': 'https://systemsdispatch.example/articles/wayland-frame-pacing',
    },
    {
        'id': 'story-2',
        'feed_id': 'feed-orbital',
        'category': 'Science',
        'source': 'Orbital',
        'age': '28m',
        'icon': 'sparkle',
        'title': 'Infrared survey maps young star disks',
        'summary': 'Sharp spectra show layered carbon rings forming earlier than predicted inside nearby molecular clouds.',
        'url': 'https://orbitalreview.example/articles/infrared-sky-survey',
    },
    {
        'id': 'story-3',
        'feed_id': 'feed-grid',
        'category': 'Design',
        'source': 'Form & Grid',
        'age': '44m',
        'icon': 'star',
        'title': 'Why tabular numerals steady dense cards',
        'summary': 'Consistent digit widths keep live counters and timestamps locked so glancing eyes track changes fast.',
        'url': 'https://formandgrid.example/articles/tabular-numerals-cards',
    },
    {
        'id': 'story-4',
        'feed_id': 'feed-openweb',
        'category': 'Tech',
        'source': 'Open Web',
        'age': '1h',
        'icon': 'bolt',
        'title': 'RSS readers favor local-first caching',
        'summary': 'Coalesced 15-minute polls protect battery life while keeping news digests predictable and private.',
        'url': 'https://openwebweekly.example/articles/local-first-rss-polling',
    },
    {
        'id': 'story-5',
        'feed_id': 'feed-orbital',
        'category': 'Science',
        'source': 'Orbital',
        'age': '2h',
        'icon': 'sparkle',
        'title': 'Ocean sensors map acoustic highways',
        'summary': 'A year of hydrophone logs outlines shifting migration routes tied to surface temperature bands.',
        'url': 'https://orbitalreview.example/articles/ocean-acoustic-highways',
    },
    {
        'id': 'story-6',
        'feed_id': 'feed-grid',
        'category': 'Design',
        'source': 'Form & Grid',
        'age': '3h',
        'icon': 'star',
        'title': 'Contrast tokens keep captions legible',
        'summary': 'Keeping ratios above 4.5:1 stops muted metadata from fading on translucent dark surfaces.',
        'url': 'https://formandgrid.example/articles/adaptive-contrast-tokens',
    },
)


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'polled',
        'interval_seconds': 900,
        'coalesce_seconds': 300,
        'effective_mode': 'polled',
    }


def _validate_https_url(raw: Any) -> str | None:
    """Accept only clean https:// URLs with a non-empty host and no whitespace/control chars."""
    if not isinstance(raw, str):
        return None
    url = raw.strip()
    if not url or len(url) > MAX_URL_LENGTH:
        return None
    if any(ch.isspace() or ord(ch) < 0x20 or ord(ch) == 0x7F for ch in url):
        return None
    try:
        parts = urlsplit(url)
    except ValueError:
        return None
    if parts.scheme.lower() != 'https':
        return None
    if not parts.netloc or not parts.hostname:
        return None
    if '.' not in parts.hostname and parts.hostname.lower() != 'localhost':
        return None
    return url


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if bool(state.get('_preview')):
        return True
    if bool(getattr(broker, 'is_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return True
    placed = getattr(broker, '_placed', None)
    if isinstance(placed, dict) and not any(getattr(w, 'state', None) is state for w in placed.values()):
        return True
    return False


def _normalize_category(raw: Any, *, allow_all: bool = True) -> str | None:
    txt = str(raw or '').strip().lower()
    allowed = CATEGORIES if allow_all else FEED_CATEGORIES
    for cat in allowed:
        if cat.lower() == txt:
            return cat
    return None


def _active_category(settings: dict[str, Any], state: dict[str, Any]) -> str:
    chosen = _normalize_category(state.get('category'))
    if chosen is not None:
        return chosen
    from_settings = _normalize_category(settings.get('default_category'))
    return from_settings if from_settings is not None else 'All'


def _max_headlines(settings: dict[str, Any]) -> int:
    try:
        val = int(settings.get('max_headlines', 3))
    except (TypeError, ValueError):
        return 3
    return max(2, min(4, val))


def _feeds(state: dict[str, Any]) -> list[dict[str, Any]]:
    raw = state.get('feeds')
    if isinstance(raw, list):
        out: list[dict[str, Any]] = []
        for idx, item in enumerate(raw[:MAX_FEEDS]):
            if not isinstance(item, dict):
                continue
            url = _validate_https_url(item.get('url'))
            if not url:
                continue
            cat = _normalize_category(item.get('category'), allow_all=False) or 'Tech'
            name = str(item.get('name') or _feed_name_from_url(url)).strip()[:24]
            fid = str(item.get('id') or f'feed-custom-{idx + 1}').strip()[:32]
            out.append({
                'id': fid,
                'name': name,
                'category': cat,
                'url': url,
                'enabled': bool(item.get('enabled', True)),
            })
        return out
    return [dict(f) for f in DEFAULT_FEEDS]


def _feed_name_from_url(url: str) -> str:
    host = (urlsplit(url).hostname or 'Feed').lower()
    if host.startswith('www.'):
        host = host[4:]
    label = host.split('.', 1)[0].replace('-', ' ').replace('_', ' ').strip()
    return label.title()[:20] if label else 'Custom Feed'


def _live_stories(broker: Any, state: dict[str, Any]) -> tuple[list[dict[str, str]] | None, str]:
    if _is_preview(broker, state) or isinstance(state.get('stories'), list):
        return None, 'Polled every 15 min · Coalesced 5 min'
    getter = getattr(broker, 'get_news_rss_cached', None)
    if not callable(getter):
        return None, 'Polled every 15 min · Coalesced 5 min'
    try:
        cached = getter()
    except Exception:
        return None, 'Polled every 15 min · Coalesced 5 min'
    if not isinstance(cached, dict) or not isinstance(cached.get('stories'), list) or not cached['stories']:
        return None, 'Polled every 15 min · Coalesced 5 min'
    out: list[dict[str, str]] = []
    for idx, item in enumerate(cached['stories']):
        if not isinstance(item, dict):
            continue
        url = _validate_https_url(item.get('url'))
        if not url:
            continue
        cat = _normalize_category(item.get('category'), allow_all=False) or 'Tech'
        icon = item.get('icon') if item.get('icon') in ('bolt', 'sparkle', 'star', 'bookmark') else 'bookmark'
        out.append({
            'id': str(item.get('id') or f'story-{idx + 1}').strip(),
            'feed_id': str(item.get('feed_id') or '').strip(),
            'category': cat,
            'source': str(item.get('source') or 'RSS Feed').strip(),
            'age': str(item.get('age') or '').strip(),
            'icon': str(icon),
            'title': str(item.get('title') or 'Untitled story').strip(),
            'summary': str(item.get('summary') or '').strip(),
            'url': url,
        })
    if not out:
        return None, 'Polled every 15 min · Coalesced 5 min'
    label = 'Live RSS · 15 min' if cached.get('live') else 'Cached RSS · Offline'
    return out, label


def _stories(state: dict[str, Any], broker: Any = None) -> list[dict[str, str]]:
    raw = state.get('stories')
    if isinstance(raw, list):
        out: list[dict[str, str]] = []
        for idx, item in enumerate(raw):
            if not isinstance(item, dict):
                continue
            url = _validate_https_url(item.get('url'))
            if not url:
                continue
            cat = _normalize_category(item.get('category'), allow_all=False) or 'Tech'
            icon = item.get('icon') if item.get('icon') in ('bolt', 'sparkle', 'star', 'bookmark') else 'bookmark'
            out.append({
                'id': str(item.get('id') or f'story-{idx + 1}').strip(),
                'feed_id': str(item.get('feed_id') or '').strip(),
                'category': cat,
                'source': str(item.get('source') or 'RSS Feed').strip(),
                'age': str(item.get('age') or '').strip(),
                'icon': str(icon),
                'title': str(item.get('title') or 'Untitled story').strip(),
                'summary': str(item.get('summary') or '').strip(),
                'url': url,
            })
        return out
    live, _ = _live_stories(broker, state)
    if live is not None:
        return live
    return [dict(s) for s in DEFAULT_STORIES]


def _visible_stories(
    settings: dict[str, Any],
    state: dict[str, Any],
    broker: Any = None,
) -> tuple[list[dict[str, str]], list[dict[str, Any]], str]:
    feeds = _feeds(state)
    enabled_ids = {f['id'] for f in feeds if f['enabled']}
    cat = _active_category(settings, state)
    all_stories = _stories(state, broker=broker)
    visible = [
        s for s in all_stories
        if (not s['feed_id'] or s['feed_id'] in enabled_ids)
        and (cat == 'All' or s['category'] == cat)
    ]
    return visible, feeds, cat


def _selected_index(state: dict[str, Any], total: int) -> int:
    if total <= 0:
        return 0
    try:
        idx = int(state.get('story_index', 0))
    except (TypeError, ValueError):
        return 0
    return idx % total


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    _, refresh_label = _live_stories(broker, state)
    visible, feeds, cat = _visible_stories(settings, state, broker=broker)
    limit = _max_headlines(settings)
    active_feeds = sum(1 for f in feeds if f['enabled'])
    story_count = len(visible)
    story_word = 'story' if story_count == 1 else 'stories'
    feed_word = 'feed' if active_feeds == 1 else 'feeds'

    headlines_rows = [
        {
            'title': s['title'],
            'detail': s['age'] or s['category'],
            'icon': s['icon'],
            'action': 'newsrss.open_article',
            'target': s['id'],
        }
        for s in visible[:limit]
    ]

    if visible:
        idx = _selected_index(state, story_count)
        sel = visible[idx]
        selected_id = sel['id']
        selected_pos = f'{idx + 1} / {story_count}'
        selected_category = sel['category']
        selected_source_short = f"{sel['source']} · {sel['age']}" if sel['age'] else sel['source']
        selected_source_line = f"{sel['category']} · {selected_source_short}"
        selected_title = sel['title']
        selected_summary = sel['summary'] or 'Open in Browser to read the full article.'
        selected_url = sel['url']
        selected_url_display = (urlsplit(sel['url']).hostname or sel['url'])
    else:
        selected_id = ''
        selected_pos = '0 / 0'
        selected_category = cat
        selected_source_short = 'No active stories'
        selected_source_line = f'{cat} · 0 active stories'
        selected_title = 'No matching stories'
        selected_summary = 'Enable a feed or switch category to view headlines.'
        selected_url = ''
        selected_url_display = ''

    last_url = str(state.get('last_opened_url') or '').strip()
    last_title = str(state.get('last_opened_title') or '').strip()
    if last_url and last_title:
        last_opened_label = f'Opened: {last_title}'
    elif last_url:
        last_opened_label = f'Opened: {last_url}'
    else:
        last_opened_label = 'Opened: None yet'

    def feed_slot(i: int) -> dict[str, Any]:
        if i < len(feeds):
            f = feeds[i]
            return {'present': True, 'id': f['id'], 'label': f['name'], 'enabled': bool(f['enabled'])}
        return {'present': False, 'id': '', 'label': '', 'enabled': False}

    f1, f2, f3, f4 = feed_slot(0), feed_slot(1), feed_slot(2), feed_slot(3)
    default_ids = {d['id'] for d in DEFAULT_FEEDS}
    custom_feeds = [f for f in feeds if f['id'] not in default_ids]
    custom_feeds_rows = [
        {
            'title': f['name'],
            'detail': 'On' if f['enabled'] else 'Off',
            'icon': 'check' if f['enabled'] else 'minus',
        }
        for f in custom_feeds
    ]
    feed_error = str(state.get('feed_error') or '').strip()
    has_feed_error = bool(feed_error)

    return {
        'category': cat,
        'category_label': cat,
        'is_cat_all': cat == 'All',
        'not_cat_all': cat != 'All',
        'is_cat_tech': cat == 'Tech',
        'not_cat_tech': cat != 'Tech',
        'is_cat_science': cat == 'Science',
        'not_cat_science': cat != 'Science',
        'is_cat_design': cat == 'Design',
        'not_cat_design': cat != 'Design',
        'digest_meta': f'{cat} · {story_count} {story_word} · {active_feeds} {feed_word}',
        'story_count_label': f'{story_count} {story_word}',
        'has_stories': bool(visible),
        'no_stories': not bool(visible),
        'headlines_rows': headlines_rows,
        'selected_id': selected_id,
        'selected_pos': selected_pos,
        'selected_category': selected_category,
        'selected_source_short': selected_source_short,
        'selected_source_line': selected_source_line,
        'selected_title': selected_title,
        'selected_summary': selected_summary,
        'selected_url': selected_url,
        'selected_url_display': selected_url_display,
        'last_opened_url': last_url,
        'last_opened_title': last_title,
        'last_opened_label': last_opened_label,
        'feeds_count': len(feeds),
        'active_feeds_count': active_feeds,
        'feeds_summary': f'{active_feeds} / {len(feeds)} feeds active',
        'feeds_rows': [
            {
                'title': f['name'],
                'detail': f"{f['category']} · {'On' if f['enabled'] else 'Off'}",
                'icon': 'check' if f['enabled'] else 'minus',
            }
            for f in feeds
        ],
        'has_feed_1': f1['present'],
        'feed_1_label': f1['label'],
        'feed_1_on': f1['enabled'],
        'has_feed_2': f2['present'],
        'feed_2_label': f2['label'],
        'feed_2_on': f2['enabled'],
        'has_feed_3': f3['present'],
        'feed_3_label': f3['label'],
        'feed_3_on': f3['enabled'],
        'has_feed_4': f4['present'],
        'feed_4_label': f4['label'],
        'feed_4_on': f4['enabled'],
        'custom_feeds_rows': custom_feeds_rows,
        'feed_error': feed_error,
        'has_feed_error': has_feed_error,
        'no_feed_error': not has_feed_error,
        'refresh_label': refresh_label,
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
    if action == 'newsrss.cycle_category':
        cur = _active_category(settings, state)
        nxt = CATEGORIES[(CATEGORIES.index(cur) + 1) % len(CATEGORIES)]
        state['category'] = nxt
        state['story_index'] = 0
        return {'ok': True, 'category': nxt}

    if action == 'newsrss.set_category':
        target = _normalize_category(args.get('category'))
        if target is None:
            return {'ok': False, 'error': f'Category must be one of: {", ".join(CATEGORIES)}.'}
        state['category'] = target
        state['story_index'] = 0
        return {'ok': True, 'category': target}

    if action in ('newsrss.prev_story', 'newsrss.next_story'):
        visible, _, _ = _visible_stories(settings, state, broker=broker)
        if not visible:
            state['story_index'] = 0
            return {'ok': True, 'story_index': 0, 'story_id': None}
        step = 1 if action == 'newsrss.next_story' else -1
        new_idx = (_selected_index(state, len(visible)) + step) % len(visible)
        state['story_index'] = new_idx
        return {'ok': True, 'story_index': new_idx, 'story_id': visible[new_idx]['id']}

    if action == 'newsrss.open_article':
        visible, _, _ = _visible_stories(settings, state, broker=broker)
        all_stories = _stories(state, broker=broker)
        explicit_url = args.get('url') if 'url' in args else None
        if explicit_url is not None:
            url = _validate_https_url(explicit_url)
            if url is None:
                return {'ok': False, 'error': 'Only https:// article URLs are allowed.'}
            title = str(args.get('title') or '').strip()
            if not title:
                match = next((s for s in all_stories if s['url'] == url), None)
                title = match['title'] if match is not None else (urlsplit(url).hostname or url)
        else:
            req_id = str(args.get('story_id') or args.get('id') or args.get('target') or '').strip()
            story: dict[str, str] | None = None
            if req_id:
                story = next((s for s in all_stories if s['id'] == req_id), None)
            elif visible:
                story = visible[_selected_index(state, len(visible))]
            if story is None:
                return {'ok': False, 'error': 'No story available to open.'}
            url = _validate_https_url(story['url'])
            if url is None:
                return {'ok': False, 'error': 'Only https:// article URLs are allowed.'}
            title = story['title']

        launched = False
        if not _is_preview(broker, state):
            launcher = getattr(broker, '_launch_desktop_target', None)
            if callable(launcher):
                try:
                    launcher('Browser', [url])
                    launched = True
                except OSError as exc:
                    return {'ok': False, 'error': f'Could not open Browser: {exc}'}

        state['last_opened_url'] = url
        state['last_opened_title'] = title
        return {
            'ok': True,
            'url': url,
            'title': title,
            'last_opened_url': url,
            'last_opened_title': title,
            'launched': launched,
        }

    if action == 'newsrss.add_feed':
        raw = args.get('url') if 'url' in args else (args.get('text') or dropped_text or '')
        url = _validate_https_url(raw)
        if url is None:
            msg = 'Use a valid https:// RSS feed URL.'
            state['feed_error'] = msg
            return {'ok': False, 'error': msg}
        feeds = _feeds(state)
        if any(f['url'].lower() == url.lower() for f in feeds):
            msg = 'Feed is already in your list.'
            state['feed_error'] = msg
            return {'ok': False, 'error': msg}
        if len(feeds) >= MAX_FEEDS:
            msg = f'Maximum of {MAX_FEEDS} feeds reached.'
            state['feed_error'] = msg
            return {'ok': False, 'error': msg}
        cat = _normalize_category(args.get('category'), allow_all=False) or 'Tech'
        name = str(args.get('name') or _feed_name_from_url(url)).strip()[:24]
        new_feed = {
            'id': f'feed-custom-{len(feeds) + 1}',
            'name': name,
            'category': cat,
            'url': url,
            'enabled': True,
        }
        feeds.append(new_feed)
        state['feeds'] = feeds
        state['feed_error'] = ''
        return {'ok': True, 'feed': new_feed, 'feeds_count': len(feeds)}

    if action == 'newsrss.toggle_feed':
        feeds = _feeds(state)
        req_id = str(args.get('id') or '').strip()
        target_idx: int | None = None
        if req_id:
            target_idx = next((i for i, f in enumerate(feeds) if f['id'] == req_id), None)
        elif 'index' in args:
            try:
                cand = int(args['index'])
            except (TypeError, ValueError):
                cand = -1
            if 0 <= cand < len(feeds):
                target_idx = cand
        if target_idx is None:
            return {'ok': False, 'error': 'Feed not found.'}
        feeds[target_idx]['enabled'] = not bool(feeds[target_idx]['enabled'])
        state['feeds'] = feeds
        state['story_index'] = 0
        state['feed_error'] = ''
        return {
            'ok': True,
            'feed_id': feeds[target_idx]['id'],
            'enabled': feeds[target_idx]['enabled'],
            'active_feeds': sum(1 for f in feeds if f['enabled']),
        }

    if action == 'newsrss.reset_feeds':
        state['feeds'] = [dict(f) for f in DEFAULT_FEEDS]
        state['story_index'] = 0
        state['feed_error'] = ''
        return {'ok': True, 'feeds_count': len(DEFAULT_FEEDS)}

    return None
