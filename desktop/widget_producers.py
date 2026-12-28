# SPDX-License-Identifier: GPL-2.0-or-later
"""Keep on Desktop cards for Reader feeds, Recorder memos and Mail threads.

Each app pins a few plain-text fields. The card then follows the app's own local
store: Reader's library, Recorder's index or a local mbox file. A store that is
missing, damaged or protected leaves the pinned fields on the card. Nothing here
uses the network, starts a process or writes to a store, except for the unsent
Mail draft that a person makes by dropping files on a message.
"""
from __future__ import annotations

import base64
from copy import deepcopy
from datetime import datetime
import email
import email.header
import email.message
import email.utils
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import tempfile
import time
from typing import Any, Callable
import unicodedata
from urllib.parse import quote
import uuid

from lumen_mcp import (
    _extract_email_plain_body,
    _reader_library_plist_path,
    _recorder_data_dir,
    is_protected_credential_path,
)

KIND_SOURCES = {
    'feed': 'reader.feed',
    'recording': 'recorder.memo',
    'mail_thread': 'mail.thread',
}
SOURCES = frozenset(KIND_SOURCES.values())

READS = {
    'reader.feed': 'Reads one subscription in your Reader library.',
    'recorder.memo': 'Reads recording titles and transcripts in Recorder.',
    'mail.thread': 'Reads one conversation in local Mail, or the message you pinned.',
}
WAKES = {
    'reader.feed': 'Updates when Reader saves its library.',
    'recorder.memo': 'Updates when Recorder saves a recording.',
    'mail.thread': 'Updates when the local mailbox changes.',
}

MAX_STORE_BYTES = 64 * 1024 * 1024
MAX_HEADLINES = 3
# The limits that Mail's composer places on a draft.
MAX_DRAFT_FILES = 20
MAX_DRAFT_BYTES = 5 * 1024 * 1024
MAX_MAILTO_BODY = 2000

_TAG = re.compile(r'<(script|style)\b.*?</\1\s*>|<!--.*?-->|</?[a-z][^<>@]*>', re.IGNORECASE | re.DOTALL)
_ADDRESS = re.compile(r"[A-Za-z0-9._%+'-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
_MESSAGE_ID = re.compile(r'<[^<>\s]+>')


def plain(value: Any, limit: int = 200) -> str:
    """One bounded line of text without markup, control or direction characters."""
    if value is None or isinstance(value, (dict, list, bytes)):
        return ''
    text = _TAG.sub(' ', str(value)[:limit * 20])
    text = ''.join(' ' if unicodedata.category(ch) in ('Cc', 'Zl', 'Zp')
                   else '' if unicodedata.category(ch) in ('Cf', 'Cs') and ch != '\u200d' else ch
                   for ch in text)
    text = ' '.join(text.split())
    return text if len(text) <= limit else text[:limit - 1].rstrip() + '…'


def _count(value: Any) -> int:
    try:
        return max(0, min(99999, int(value)))
    except (TypeError, ValueError, OverflowError):
        return 0


def _address(value: Any) -> str:
    text = str(value or '').strip()
    return text if len(text) <= 254 and _ADDRESS.fullmatch(text) else ''


def _day(timestamp: Any) -> str:
    """A label that stays correct between refreshes, unlike a relative age."""
    try:
        when = datetime.fromtimestamp(float(timestamp))
    except (TypeError, ValueError, OverflowError, OSError):
        return ''
    if when.timestamp() <= 0:
        return ''
    return when.strftime('%b %-d') if when.year == datetime.now().year else when.strftime('%b %Y')


# ---------------------------------------------------------------------------
# Local stores
# ---------------------------------------------------------------------------

def _store_file(raw: Any, home: Path) -> Path | None:
    text = str(raw or '').strip()
    if text.startswith('~/'):
        text = str(home / text[2:])
    if not text.startswith('/') or '\0' in text:
        return None
    path = Path(text)
    if is_protected_credential_path(path) or is_protected_credential_path(path, home):
        return None
    return path


def store_path(source: str, settings: dict[str, Any], home: Path) -> Path | None:
    """The one file a card follows, or None when it only shows pinned fields."""
    if source == 'reader.feed':
        path = _store_file(settings.get('store_path') or _reader_library_plist_path(home), home)
        return path if path is not None and path.name.endswith('.plist') else None
    if source == 'recorder.memo':
        path = _store_file(settings.get('store_path') or _recorder_data_dir(home) / 'index.json', home)
        return path if path is not None and path.name == 'index.json' else None
    if source == 'mail.thread':
        return _store_file(settings.get('mailbox_path'), home)
    return None


def _read_store(path: Path | None) -> bytes | None:
    if path is None:
        return None
    try:
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK)
    except OSError:
        return None
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_STORE_BYTES:
            return None
        try:
            return handle.read(MAX_STORE_BYTES)
        except OSError:
            return None


def _rows(value: Any) -> list[dict[str, Any]]:
    return [row for row in value if isinstance(row, dict)] if isinstance(value, list) else []


def _published(article: dict[str, Any]) -> float:
    raw = article.get('publishedAt')
    if isinstance(raw, datetime):
        return raw.timestamp()
    return float(raw) if isinstance(raw, (int, float)) and not isinstance(raw, bool) else 0.0


def resolve_feed(settings: dict[str, Any], home: Path) -> dict[str, Any]:
    latest = plain(settings.get('latest_title'), 160)
    unread = _count(settings.get('unread_count'))
    out = {
        'title': plain(settings.get('title'), 80) or 'Feed',
        'unread': unread,
        'status': f'{unread} unread' if unread else 'All read',
        'headlines': [{'title': latest, 'detail': ''}] if latest else [],
        'article_id': '',
    }
    data = _read_store(store_path('reader.feed', settings, home))
    if data is None:
        return out
    try:
        library = plistlib.loads(data)
    except Exception:  # plistlib raises several unrelated types for damaged XML.
        return out
    if not isinstance(library, dict):
        return out
    feed_id = str(settings.get('feed_id') or '')
    feed = next((row for row in _rows(library.get('feeds')) if str(row.get('feedId') or '') == feed_id), None)
    if feed is None:
        out['status'] = 'No longer in Reader'
        return out
    articles = sorted(_rows(feed.get('articles')), key=_published, reverse=True)
    unread = sum(1 for article in articles if not article.get('read'))
    out.update({
        'title': plain(feed.get('title'), 80) or out['title'],
        'unread': unread,
        'status': f'{unread} unread' if unread else 'All read',
        'headlines': [{'title': plain(article.get('title'), 160) or 'Untitled', 'detail': _day(_published(article))}
                      for article in articles[:MAX_HEADLINES]],
        'article_id': str(articles[0].get('articleId') or '') if articles else '',
    })
    return out


def _created(recording: dict[str, Any]) -> float:
    raw = recording.get('created_at')
    return float(raw) if isinstance(raw, (int, float)) and not isinstance(raw, bool) else 0.0


def resolve_memo(settings: dict[str, Any], home: Path) -> dict[str, Any]:
    recording_id = str(settings.get('recording_id') or '')
    out = {
        'label': 'Voice memo' if recording_id else 'Quick memo',
        'title': plain(settings.get('title'), 80) or 'Quick Voice Memo',
        'detail': plain(settings.get('duration'), 20) if recording_id else 'Ready to record',
        'excerpt': plain(settings.get('excerpt'), 280),
        'recording_id': recording_id,
    }
    data = _read_store(store_path('recorder.memo', settings, home))
    if data is None:
        return out
    try:
        index = json.loads(data)
    except ValueError:
        return out
    recordings = [row for row in _rows(index.get('recordings') if isinstance(index, dict) else index)
                  if row.get('recording_id')]
    if recording_id:
        memo = next((row for row in recordings if str(row['recording_id']) == recording_id), None)
        if memo is None:
            out.update({'detail': 'No longer in Recorder', 'recording_id': ''})
            return out
    elif recordings:
        memo = max(recordings, key=_created)
        out['label'] = 'Latest memo'
    else:
        return out
    excerpt = ' '.join(filter(None, (plain(row.get('text'), 280) for row in _rows(memo.get('segments'))[:40])))
    out.update({
        'title': plain(memo.get('title'), 80) or 'Voice memo',
        'detail': ' · '.join(filter(None, (plain(memo.get('formatted_duration'), 20), _day(_created(memo))))),
        'excerpt': plain(excerpt, 280) or 'No transcript',
        'recording_id': str(memo['recording_id']),
    })
    return out


def _header(message: email.message.Message, name: str) -> str:
    raw = message.get(name)
    if raw is None:
        return ''
    try:
        return str(email.header.make_header(email.header.decode_header(str(raw))))
    except (LookupError, UnicodeError, ValueError):
        return str(raw)


def _message_time(message: email.message.Message) -> float:
    try:
        return email.utils.parsedate_to_datetime(str(message.get('date') or '')).timestamp()
    except (TypeError, ValueError, OverflowError):
        return 0.0


def _thread_messages(data: bytes, thread_id: str) -> list[email.message.Message]:
    """Messages that carry the pinned Message-ID or share its references."""
    wanted = {thread_id if thread_id.startswith('<') else f'<{thread_id}>'}
    chunks = re.split(rb'(?m)^From [^\n]*\n', data)

    def ids(message: email.message.Message) -> set[str]:
        return set(_MESSAGE_ID.findall(' '.join(
            str(message.get(name) or '') for name in ('message-id', 'in-reply-to', 'references'))))

    found: dict[int, email.message.Message] = {}
    # The pinned message names its ancestors, whose other replies belong too.
    for _pass in range(2):
        needles = [value.encode('utf-8', 'replace') for value in wanted]
        for index, chunk in enumerate(chunks):
            if index in found or not any(needle in chunk for needle in needles):
                continue
            message = email.message_from_bytes(chunk)
            related = ids(message)
            # A body may quote an identifier without joining the conversation.
            if related & wanted:
                found[index] = message
                if len(found) >= 200:
                    break
        for message in list(found.values()):
            wanted |= ids(message)
    return list(found.values())


def resolve_mail(settings: dict[str, Any], home: Path) -> dict[str, Any]:
    out = {
        'subject': plain(settings.get('subject'), 200) or '(No subject)',
        'sender': plain(settings.get('sender'), 120) or plain(settings.get('sender_email'), 120) or 'Unknown sender',
        'snippet': plain(settings.get('snippet'), 280),
    }
    thread_id = str(settings.get('thread_id') or '').strip()
    # Only a Message-ID identifies a conversation in an mbox file. Positions move.
    if '@' not in thread_id or thread_id.startswith('mbox:'):
        return out
    data = _read_store(store_path('mail.thread', settings, home))
    messages = _thread_messages(data, thread_id) if data else []
    if messages:
        latest = max(messages, key=_message_time)
        name, address = email.utils.parseaddr(_header(latest, 'from'))
        out.update({
            'subject': plain(_header(latest, 'subject'), 200) or out['subject'],
            'sender': plain(name or address, 120) or out['sender'],
            'snippet': plain(_extract_email_plain_body(latest), 280) or out['snippet'],
        })
    return out


def resolve(source: str, settings: dict[str, Any], home: Path) -> dict[str, Any]:
    return {
        'reader.feed': resolve_feed,
        'recorder.memo': resolve_memo,
        'mail.thread': resolve_mail,
    }[source](settings, home)


# ---------------------------------------------------------------------------
# Cards
# ---------------------------------------------------------------------------

def _text(value: str, role: str = 'caption', **extra: Any) -> dict[str, Any]:
    return {'type': 'text', 'text': value, 'role': role, **extra}


def _button(label: str, action: str, style: str = 'tonal') -> dict[str, Any]:
    return {'type': 'button', 'label': label, 'style': style, 'action': action}


# Bundle defaults and samples are generic. They travel with an exported card,
# while the pinned fields stay in the placed widget's settings.
_CARDS: dict[str, dict[str, Any]] = {
    'feed': {
        'name': 'Reader Feed',
        'empty': 'Feed unavailable',
        'defaults': {'title': 'Field Notes', 'feed_id': '', 'latest_title': '', 'unread_count': '0', 'store_path': ''},
        'sample': {
            'title': 'Field Notes', 'unread': 3, 'status': '3 unread',
            'headlines': [{'title': 'Winter solstice twilight', 'detail': 'Dec 21'},
                          {'title': 'Counting shorebirds at dawn', 'detail': 'Dec 19'},
                          {'title': 'A quieter camp kitchen', 'detail': 'Dec 16'}],
        },
        'children': [
            _text('$status', tone='accent', icon='bookmark'),
            _text('$title', 'heading'),
            {'type': 'list', 'items': '$headlines', 'max': MAX_HEADLINES, 'emptyText': 'No articles yet'},
            {'type': 'spacer', 'size': 4, 'keep': 4},
            _button('Open Reader', 'reader.open'),
        ],
    },
    'recording': {
        'name': 'Voice Memo',
        'empty': 'Recording unavailable',
        'defaults': {'title': 'Quick Voice Memo', 'recording_id': '', 'duration': '', 'excerpt': '', 'store_path': ''},
        'sample': {
            'label': 'Voice memo', 'title': 'Trail plan', 'detail': '01:24 · Dec 21',
            'excerpt': 'Meet at the north gate at nine, then follow the ridge to the lookout.',
        },
        'children': [
            _text('$label', tone='accent', icon='play'),
            _text('$title', 'heading'),
            _text('$detail', tone='secondary'),
            _text('$excerpt', maxLines=2, keep=2),
            {'type': 'spacer', 'size': 4, 'keep': 4},
            {'type': 'row', 'children': [_button('Open', 'recorder.open'),
                                         _button('New Memo', 'recorder.new_memo', 'primary')]},
        ],
    },
    'mail_thread': {
        'name': 'Mail Thread',
        # Both button labels need the width of the wide card.
        'sizes': ['medium', 'large', 'wide'],
        'empty': 'Message unavailable',
        'defaults': {'subject': 'Weekend plans', 'sender': 'Alex Morgan', 'sender_email': '', 'thread_id': '',
                     'mailbox_path': '', 'snippet': ''},
        'sample': {
            'subject': 'Weekend plans', 'sender': 'Alex Morgan',
            'snippet': 'The cabin is ours from Friday. Can you bring the lantern and the good map?',
        },
        'children': [
            _text('$sender', tone='accent', icon='mail'),
            _text('$subject', 'heading'),
            _text('$snippet', maxLines=2, keep=2),
            {'type': 'spacer', 'size': 4, 'keep': 4},
            {'type': 'dropTarget', 'label': 'Drop files to attach to a reply', 'accept': 'any',
             'action': 'mail.compose_draft', 'keep': 3},
            {'type': 'row', 'children': [_button('Open Mail', 'mail.open'),
                                         _button('Reply Draft', 'mail.compose_draft', 'primary')]},
        ],
    },
}


def build_bundle(kind: str) -> dict[str, Any]:
    card = deepcopy(_CARDS[kind])
    source = KIND_SOURCES[kind]
    return {
        'widget': 1,
        'private': True,
        'name': card['name'],
        'sizes': card.get('sizes', ['small', 'medium', 'large', 'wide']),
        'source': {'type': source},
        'grants': {'local_sources': [source]},
        'settings': {key: {'type': 'text', 'label': key.replace('_', ' ').capitalize(), 'default': value}
                     for key, value in card['defaults'].items()},
        'sample': card['sample'],
        'empty': card['empty'],
        'view': {'type': 'column', 'gap': 4, 'children': card['children']},
    }


def pin(msg: dict[str, Any], home: Path) -> tuple[dict[str, Any], dict[str, str]] | None:
    """Return a card and its private settings for one of the three kinds."""
    kind = msg.get('kind')
    if not isinstance(kind, str) or kind not in _CARDS:
        return None
    bundle = build_bundle(kind)
    if kind == 'feed':
        # The address can carry a private token, so it is never stored or shown.
        settings = {
            'title': plain(msg.get('title'), 80), 'feed_id': plain(msg.get('feed_id'), 200),
            'latest_title': plain(msg.get('latest_title'), 160), 'unread_count': str(_count(msg.get('unread_count'))),
            'store_path': str(msg.get('store_path') or ''),
        }
    elif kind == 'recording':
        # Recorder keeps audio in `recordings/` beside its index.
        audio = _store_file(msg.get('path'), home)
        store = audio.parent.parent if audio is not None and audio.parent.name == 'recordings' else None
        settings = {
            'title': plain(msg.get('title'), 80), 'recording_id': plain(msg.get('recording_id'), 200),
            'duration': plain(msg.get('duration'), 20), 'excerpt': plain(msg.get('excerpt'), 280),
            'store_path': str(store / 'index.json') if store is not None else '',
        }
    else:
        settings = {
            'subject': plain(msg.get('subject'), 200), 'sender': plain(msg.get('sender'), 120),
            'sender_email': _address(msg.get('sender_email')), 'thread_id': str(msg.get('thread_id') or '').strip()[:500],
            'mailbox_path': str(msg.get('mailbox_path') or ''), 'snippet': plain(msg.get('snippet'), 280),
        }
    for key in ('store_path', 'mailbox_path'):
        if settings.get(key) and _store_file(settings[key], home) is None:
            settings[key] = ''
    for key in ('title', 'subject'):
        if key in settings and not settings[key]:
            settings[key] = {'feed': 'Feed', 'recording': 'Quick Voice Memo', 'mail_thread': '(No subject)'}[kind]
    if kind == 'mail_thread' and not settings['sender']:
        settings['sender'] = settings['sender_email'] or 'Unknown sender'
    return bundle, settings


# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

def _reply_subject(subject: str) -> str:
    subject = plain(subject, 200)
    return subject if subject.lower().startswith('re:') else f'Re: {subject}'.strip()


def mail_draft_dir(home: Path) -> Path:
    """Mirror of `+[LMailDraftStore defaultDirectory]` in mail/LMailCore.m."""
    override = os.environ.get('LUMEN_MAIL_DATA_DIR') or ''
    if override.startswith('/'):
        return Path(override) / 'drafts'
    state = os.environ.get('XDG_STATE_HOME') or ''
    root = Path(state) if state.startswith('/') else home / '.local/state'
    return root / 'lumenstep/mail/drafts'


def _draft_files(paths: list[Any], home: Path) -> list[dict[str, Any]]:
    files: list[dict[str, Any]] = []
    total = 0
    for raw in paths:
        path = _store_file(raw, home)
        if path is None:
            raise ValueError('Protected or invalid file path denied.')
        try:
            fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK)
        except OSError as exc:
            raise ValueError(f'Could not read {path.name}.') from exc
        with os.fdopen(fd, 'rb') as handle:
            if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                raise ValueError('Drop files, not folders.')
            data = handle.read(MAX_DRAFT_BYTES - total + 1)
        total += len(data)
        if total > MAX_DRAFT_BYTES or len(files) >= MAX_DRAFT_FILES:
            raise ValueError('A draft holds up to 20 files, 5 MB together.')
        files.append({'name': path.name, 'data': base64.b64encode(data).decode('ascii'), 'size': len(data)})
    return files


def save_mail_draft(record: dict[str, Any], home: Path) -> str:
    """Add one unsent message to Mail's private draft store and return its id."""
    identifier = str(uuid.uuid4())
    directory = mail_draft_dir(home)
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    payload = json.dumps({
        'id': identifier, 'source': '', 'from': '', 'to': record['to'], 'subject': record['subject'],
        'body': record['body'], 'delivery': '', 'reason': '', 'files': record['files'], 'caret': 0,
        'updated': time.time(),
    }).encode('utf-8')
    fd, temporary = tempfile.mkstemp(prefix='.widget-', dir=directory)
    try:
        with os.fdopen(fd, 'wb') as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, directory / f'draft-{identifier}.json')
    except BaseException:
        Path(temporary).unlink(missing_ok=True)
        raise
    return identifier


def perform(
    source: str,
    action: str,
    settings: dict[str, Any],
    data: dict[str, Any],
    *,
    home: Path,
    open_app: Callable[[str, list[str]], None],
    request_app: Callable[[str, str, dict[str, Any], list[str]], None],
    dropped_paths: list[Any] | None = None,
    dropped_text: str | None = None,
) -> dict[str, Any] | None:
    """Run one card action, or return None when the action belongs elsewhere.

    `open_app(app, args)` opens an app. `request_app(app, op, op_args, args)`
    asks a running app first and opens it with `args` when it is not running.
    """
    if source == 'reader.feed' and action == 'reader.open':
        article = str(data.get('article_id') or '')
        open_app('Reader', ['-SelectArticle', article] if article else [])
        return {'ok': True}

    if source == 'recorder.memo' and action == 'recorder.open':
        recording = str(data.get('recording_id') or '')
        if recording:
            request_app('Recorder', 'open_recording', {'recording_id': recording}, ['-SelectRecording', recording])
        else:
            open_app('Recorder', [])
        return {'ok': True}
    if source == 'recorder.memo' and action == 'recorder.new_memo':
        request_app('Recorder', 'start_recording', {'source': 'microphone'},
                    ['-CaptureSource', 'microphone', '-StartRecordingOnLaunch'])
        return {'ok': True}

    if source == 'mail.thread' and action == 'mail.open':
        open_app('Mail', [])
        return {'ok': True}
    # A drop outside the marked target arrives as the host's default copy action.
    if source == 'mail.thread' and action in ('mail.compose_draft', 'files.drop_copy'):
        record = {
            'to': _address(settings.get('sender_email')),
            'subject': _reply_subject(str(data.get('subject') or settings.get('subject') or '')),
            'body': str(dropped_text or '').replace('\0', '').strip()[:100_000] if not dropped_paths else '',
        }
        try:
            record['files'] = _draft_files(dropped_paths or [], home)
            if record['files'] or len(record['body']) > MAX_MAILTO_BODY:
                url = f'lumen-draft:{save_mail_draft(record, home)}'
            else:
                fields = '&'.join(f'{key}={quote(record[key], safe="")}' for key in ('subject', 'body') if record[key])
                url = f"mailto:{quote(record['to'], safe='@')}" + (f'?{fields}' if fields else '')
        except ValueError as exc:
            return {'ok': False, 'error': str(exc)}
        except OSError:
            return {'ok': False, 'error': 'Could not save the draft.'}
        open_app('Mail', [url])
        return {'ok': True, 'draft': {
            'to': record['to'], 'subject': record['subject'], 'body': record['body'], 'unsent': True,
            'attachments': [item['name'] for item in record['files']],
        }}
    return None
