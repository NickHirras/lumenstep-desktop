# SPDX-License-Identifier: GPL-2.0-or-later
"""On-device composer input for Assistant: `@` context mentions and voice prompts.

`MentionCatalog` lists recent files, open windows, shared Notes, Recorder transcripts and local
Calendar events for the `@` list. Listing is a local lookup that calls no model
and sends nothing. Content is read only when the user picks a row. Preview
sessions list open windows only, because the other sources are personal history.

`VoicePrompt` transcribes a push-to-talk recording or an explicitly chosen WAV
with the Whisper engine installed on this computer. The private WAV is unlinked
as soon as the transcript is ready, on cancel, and when the screen locks.

Neither holds anything while `$LUMEN_RUN/locked` exists.
"""
from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
import hashlib
import io
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import threading
import time
import wave

import dictation
from demo_mode import private_window


# --- Context mentions --------------------------------------------------------

KINDS = ('file', 'window', 'event', 'recording', 'note')
MAX_RESULTS = 12
MAX_FILES = 40
MAX_RECORDINGS = 20
UPCOMING_DAYS = 7
# A bare `@` shows a few of each kind. Typing reaches the rest.
_BARE_LIMITS = {'file': 3, 'window': 2, 'event': 2, 'recording': 1, 'note': 2}
_KIND_WORDS = {
    'file': ('recent', 'file'),
    'note': ('notes', 'note', 'canvas'),
    'window': ('window',),
    'event': ('calendar', 'event'),
    'recording': ('recorder', 'recording', 'transcript'),
}
_CACHE_SECONDS = 3.0
_MAX_CONTEXT_BYTES = 64 * 1024
_MAX_REFERENCE = 40

_APP_BUS = {
    'lumeneditor': 'org.lumenstep.editor',
    'lumenpreview': 'org.lumenstep.preview',
    'lumenreader': 'org.lumenstep.reader',
    'lumenterminal': 'org.lumenstep.terminal',
}
_GONE = 'That item is no longer available. Type @ to choose again.'
_LOCKED = 'Session is locked.'


def _one_line(text: object, limit: int = 120) -> str:
    line = ' '.join(''.join(ch if ch.isprintable() else ' ' for ch in str(text or '')).split())
    return line if len(line) <= limit else line[:limit - 1].rstrip() + '…'


def _reference(text: str) -> str:
    """The name written after `@` in the prompt."""
    return _one_line(text.replace('@', ''), _MAX_REFERENCE) or 'Context'


def _key(kind: str, *parts: object) -> str:
    return f'{kind}:' + hashlib.sha256('\0'.join(map(str, parts)).encode('utf-8', 'replace')).hexdigest()[:16]


def _score(query: str, item: dict) -> int | None:
    """Rank one candidate, lowest first, or return None when it does not match."""
    import recall

    query = recall._fold(query)
    title, detail = recall._fold(item['title']), recall._fold(item['detail'])
    words = re.findall(r'[^\W_]+', title)
    if title == query:
        return 0
    if title.startswith(query):
        return 1
    if any(word.startswith(query) for word in words):
        return 2
    if any(word.startswith(query) for word in _KIND_WORDS[item['kind']]):
        return 3
    # A mention has no spaces, so `@harborreview` has to find "Harbor Review".
    bare, squashed = re.sub(r'[\W_]+', '', query), ''.join(words)
    if bare and bare in squashed:
        return 4
    if any(word.startswith(query) for word in re.findall(r'[^\W_]+', detail)):
        return 5
    letters = iter(squashed)
    return 6 if len(bare) > 1 and all(ch in letters for ch in bare) else None


def _window_subject(title: str, *names: str) -> str:
    """Drop the app name from titles such as `Editor — Notes.md` and `~ — Lumen Terminal`."""
    text = _one_line(title)
    for name in filter(None, names):
        for app in (f'Lumen {name}', name):
            if text.casefold() == app.casefold():
                return ''
            for dash in (' — ', ' - ', ' – '):
                if text.casefold().startswith((app + dash).casefold()):
                    return text[len(app + dash):].strip()
                if text.casefold().endswith((dash + app).casefold()):
                    return text[:-len(dash + app)].strip()
    return text


def _event_when(start: datetime, all_day: bool, today: date) -> str:
    days = (start.date() - today).days
    day = '' if days <= 0 else 'Tomorrow' if days == 1 else start.strftime('%a')
    clock = 'All day' if all_day else f'{start.hour % 12 or 12}:{start:%M %p}'
    return f'{day}, {clock}' if day else clock


class MentionCatalog:
    """Local candidates for `@`, and the private snapshot behind each one."""

    def __init__(self, *, home_dir: Path, runtime_dir: Path, personal: bool = False, desktop=None):
        self.home = Path(home_dir)
        self.lock_path = Path(runtime_dir) / 'locked'
        self.personal = bool(personal)
        self.desktop = desktop
        self._lock = threading.Lock()
        self._stored: list[dict] = []
        self._stored_at: float | None = None

    def clear(self) -> None:
        with self._lock:
            self._stored, self._stored_at = [], None

    def search(self, query: str = '') -> list[dict]:
        """Rank candidates for the text after `@`. Always empty while the screen is locked."""
        items = self._candidates()
        query = str(query or '').strip()[:64]
        if query:
            ranked = [(score, i) for i, item in enumerate(items) if (score := _score(query, item)) is not None]
            chosen = [items[i] for _, i in sorted(ranked)[:MAX_RESULTS]]
        else:
            chosen = [item for kind in KINDS
                      for item in [i for i in items if i['kind'] == kind][:_BARE_LIMITS[kind]]]
        if self.lock_path.exists():
            return []
        return [{key: item[key] for key in ('id', 'kind', 'title', 'detail', 'reference')} for item in chosen]

    def snapshot(self, mention_id: str) -> dict:
        """Read what a candidate refers to right now.

        Returns `{'path': …}` for a file. Otherwise returns the title, chip label,
        kind and text to attach. Candidates are listed again first, so an item that
        was closed, forgotten or excluded since the list was drawn is refused.
        """
        self.clear()
        item = next((i for i in self._candidates() if i['id'] == mention_id), None)
        if self.lock_path.exists():
            raise RuntimeError(_LOCKED)
        if item is None:
            raise ValueError(_GONE)
        if item['kind'] == 'file':
            result = {'path': item['path']}
        else:
            result = getattr(self, f'_read_{item["kind"]}')(item)
        if self.lock_path.exists():
            raise RuntimeError(_LOCKED)
        return {**result, 'reference': item['reference']}

    # --- Listing ---

    def _candidates(self) -> list[dict]:
        if self.lock_path.exists():
            self.clear()
            return []
        items = self._windows()
        if self.personal:
            with self._lock:
                now = time.monotonic()
                if self._stored_at is None or now - self._stored_at > _CACHE_SECONDS:
                    self._stored = []
                    for source in (self._files, self._events, self._recordings, self._notes):
                        try:
                            self._stored += source()
                        except Exception:  # one unreadable store must not hide the others
                            continue
                    self._stored_at = now
                items += self._stored
        return sorted(items, key=lambda item: KINDS.index(item['kind']))

    def _files(self) -> list[dict]:
        """Recent documents, under the same history settings as Files and the dock."""
        import recall
        import recent_history
        from assistant_broker import ATTACHMENT_EXTENSIONS

        state = recent_history.recent_state()
        if not state or not state['enabled']:
            return []
        home = recent_history.recent_path(str(self.home))
        mounts = recent_history.blocked_mounts(home)
        since = time.time() - state['days'] * 86400 if state['days'] else 0
        found = []
        for entry in sorted(state['items'], key=lambda e: -e['timestamp']):
            path = Path(entry['path'])
            if (entry['timestamp'] <= since
                    or path.suffix.lower().lstrip('.') not in ATTACHMENT_EXTENSIONS
                    or not recent_history.eligible_path(entry['path'], state, home, mounts)
                    or recall.is_credential_path(path, self.home)
                    or not recent_history.readable_document(entry['path'])):
                continue
            parent = 'Home' if path.parent == self.home else path.parent.name
            found.append({
                'id': _key('file', path), 'kind': 'file', 'title': _one_line(path.name),
                'detail': _one_line(f'Recent · {parent}'), 'reference': _reference(path.name), 'path': str(path),
            })
            if len(found) == MAX_FILES:
                break
        return found

    def _windows(self) -> list[dict]:
        switcher = getattr(self.desktop, 'switcher', None)
        found = []
        for window in list(getattr(switcher, 'live_windows', None) or ()):
            app_id, title = str(window.get('app_id') or ''), str(window.get('title') or '')
            if private_window(app_id, title):
                continue
            app = self._app_name(switcher, app_id, title)
            if app_id.casefold() == 'lumenterminal':
                import terminal_mcp
                title = terminal_mcp.redact_terminal_scrollback(title)
            subject = _window_subject(title, app, app_id)
            found.append((not window.get('focused'), {
                'id': _key('window', window.get('id'), app_id), 'kind': 'window', 'title': subject or app,
                'detail': f'Window · {app}', 'reference': _reference(subject or app),
                'app_id': app_id, 'app': app, 'subject': subject,
            }))
        return [item for _, item in sorted(found, key=lambda pair: pair[0])]

    @staticmethod
    def _app_name(switcher, app_id: str, title: str) -> str:
        try:
            name = _one_line(switcher.resolver.display_name(app_id, title), 40)
        except Exception:  # an incomplete launcher catalog must not hide the window
            name = ''
        return name or _one_line(app_id.rsplit('.', 1)[-1].removeprefix('Lumen'), 40)

    def _notes(self) -> list[dict]:
        import notes_mcp

        if self.home != Path.home() or not notes_mcp.installed():
            return []
        rows = notes_mcp.dispatch('notes_list', {}, timeout=.5)['notes']
        return [dict(id=_key('note', row['id']), kind='note', note_id=row['id'],
                     detail=_one_line(' · '.join(['Notes', *row['collections']])),
                     title=_one_line(row['title']), reference=_reference(row['title'])) for row in rows]

    def _recordings(self) -> list[dict]:
        import lumen_mcp

        found = []
        for rec in lumen_mcp._load_offline_recorder_recordings(self.home):
            if not rec['segment_count']:
                continue
            when = datetime.fromtimestamp(rec['created_at']).strftime('%b %-d') if rec['created_at'] else ''
            title = _one_line(rec['title'])
            found.append({
                'id': _key('recording', rec['recording_id']), 'kind': 'recording', 'title': title,
                'detail': ' · '.join(filter(None, ('Recorder', rec['formatted_duration'], when))),
                'reference': _reference(title), 'recording_id': rec['recording_id'],
            })
            if len(found) == MAX_RECORDINGS:
                break
        return found

    def _events(self) -> list[dict]:
        """Local events from today on, with any that already ended today last."""
        import clock_calendar

        now = datetime.now()
        today = now.date()
        found = []
        for event in clock_calendar.read_local_events_in_range(
                today, today + timedelta(days=UPCOMING_DAYS), home=self.home):
            start, all_day = event['start'], bool(event['allDay'])
            end = start + timedelta(minutes=event['durationMinutes'])
            title = _one_line(event['title'])
            found.append((not all_day and end < now, start, {
                'id': _key('event', event['calendar'], event['title'], start.isoformat()), 'kind': 'event',
                'title': title, 'detail': f'Calendar · {_event_when(start, all_day, today)}',
                'reference': _reference(title), 'event': event,
            }))
        return [item for _, _, item in sorted(found, key=lambda row: row[:2])]

    # --- Reading a picked item ---

    def _read_note(self, item: dict) -> dict:
        import notes_mcp

        note = notes_mcp.dispatch('notes_read', {'id': item['note_id']})['note']
        text = '\n'.join(notes_mcp.lines(note))
        raw = text.encode()
        if len(raw) > _MAX_CONTEXT_BYTES:
            text = raw[:_MAX_CONTEXT_BYTES].decode('utf-8', 'ignore') + '\n[Note cut at 64 KB]'
        return dict(title=item['title'], label=f"Notes · {item['title']} (text)", file_kind='note', text=text)

    def _read_recording(self, item: dict) -> dict:
        import lumen_mcp

        found = lumen_mcp.read_offline_recorder_transcript(
            self.home, recording_id=item['recording_id'], max_bytes=_MAX_CONTEXT_BYTES)
        if not found or found['recording_id'] != item['recording_id'] or not found['transcript']:
            raise ValueError(_GONE)
        text = (f'Recording: {item["title"]}\nLength: {found["formatted_duration"]}\n'
                f'Recorded: {found["created_iso"]}\n\n{found["transcript"]}')
        if found['truncated']:
            text += '\n[Transcript cut at 64 KB]'
        return {'title': item['title'], 'label': f'Recorder · {item["title"]} ({found["formatted_duration"]})',
                'file_kind': 'recording', 'text': text}

    def _read_event(self, item: dict) -> dict:
        import recall

        event, title = item['event'], item['title']
        start = event['start']
        end = start + timedelta(minutes=event['durationMinutes'])
        when = f'{start:%A, %B} {start.day}, {start.year}'
        if event['allDay']:
            when += ', all day'
        else:
            when += f', {start:%H:%M}' + (f' to {end:%H:%M}' if end > start else '')
        lines = [f'Event: {title}', f'When: {when}', f'Calendar: {_one_line(event["calendar"])}']
        if event['location']:
            lines.append('Location: ' + _one_line(recall._strip_url_secrets(event['location'])))
        notes = recall._strip_url_secrets(self._event_notes(event))
        if notes:
            lines += ['', 'Notes:', notes]
        short = _event_when(start, event['allDay'], date.today())
        return {'title': title, 'label': f'Calendar · {title}, {short}', 'file_kind': 'event',
                'text': '\n'.join(lines)}

    def _event_notes(self, event: dict) -> str:
        """The calendar panel's reader leaves out DESCRIPTION, so find the event again."""
        import clock_calendar
        import recall

        store = self.home / 'GNUstep/Library/LumenCalendar/Stores' / f'{event["calendar"]}.ics'
        try:
            rows = recall._components(recall._read_store(store), 'VEVENT')
        except (OSError, ValueError):
            return ''
        series = ''
        for row in rows:
            if (recall._first(row, 'SUMMARY').strip() or '(No title)') != event['title']:
                continue
            start, _ = clock_calendar._parse_ical_date(recall._first(row, 'DTSTART'))
            notes = recall._first(row, 'DESCRIPTION').strip()
            if start == event['start']:
                return notes
            if start and 'RRULE' in row and start.time() == event['start'].time():
                series = notes
        return series

    def _read_window(self, item: dict) -> dict:
        app, subject = item['app'], item['subject']
        kind = item['app_id'].casefold().removeprefix('lumen')
        body = ''
        if item['app_id'].casefold() in _APP_BUS:
            name, body = getattr(self, f'_read_{kind}_window')(_APP_BUS[item['app_id'].casefold()], subject)
            subject = _one_line(name) or subject
        title = f'{app} — {subject}' if subject else app
        text = f'App: {app}\nWindow: {subject or app}'
        text += f'\n\n{body}' if body else '\nOnly the window title is available from this app.'
        return {'title': title, 'label': f'Window · {title}', 'file_kind': 'window', 'text': text}

    def _context(self, bus_id: str) -> dict:
        mcp = getattr(self.desktop, 'mcp', None)
        context = mcp._dbus_app_mcp_get_context(bus_id) if mcp is not None else None
        return context if isinstance(context, dict) and context.get('ok', True) else {}

    def _refuse_credentials(self, path: str) -> None:
        import recall

        if path and recall.is_credential_path(Path(path), self.home):
            raise PermissionError('That window shows a protected credential file and cannot be attached.')

    @staticmethod
    def _bounded(text: object, cut: bool = False) -> str:
        import lumen_mcp

        body, clipped = lumen_mcp._bound_utf8_text(str(text or '').replace('\0', ''), _MAX_CONTEXT_BYTES)
        return body + '\n[Text cut]' if cut or clipped else body

    def _read_editor_window(self, bus_id: str, subject: str) -> tuple[str, str]:
        context = self._context(bus_id)
        tabs = [t for t in context.get('tabs') or () if isinstance(t, dict)]
        if context.get('window_count') == 1:
            tabs = [t for t in tabs if t.get('active')]
        else:
            # The window list names each window's front note. Never guess between two alike.
            tabs = [t for t in tabs if subject in (os.path.basename(str(t.get('path') or '')), t.get('title'))]
            if len(tabs) > 1:
                raise ValueError(f'More than one open note is named “{subject}”. Attach the file instead.')
        if not tabs:
            return subject, ''
        tab = tabs[0]
        self._refuse_credentials(str(tab.get('path') or ''))
        text, cut = tab.get('content_excerpt'), tab.get('truncated')
        if text is None:
            reply = self.desktop.mcp._dbus_app_mcp_perform(bus_id, 'read_tab', {'tab_id': tab.get('tab_id')}) or {}
            text, cut = reply.get('content'), reply.get('truncated')
        name = os.path.basename(str(tab.get('path') or '')) or str(tab.get('title') or '')
        return name, self._bounded(text, bool(cut))

    def _read_preview_window(self, bus_id: str, subject: str) -> tuple[str, str]:
        import lumen_mcp

        context = self._context(bus_id)
        if context.get('locked'):
            raise PermissionError('That PDF is locked. Unlock it in Preview and export a copy, then attach that.')
        path, name = str(context.get('path') or ''), str(context.get('filename') or '') or subject
        self._refuse_credentials(path)
        page = int(context.get('current_page') or 0)
        if context.get('kind') != 'pdf' or not path or page < 1:
            return name, ''
        try:
            total, pages = lumen_mcp.extract_pdf_pages_text(Path(path), start_page=page, end_page=page)
        except PermissionError as exc:
            raise PermissionError('That PDF is password-protected and cannot be attached.') from exc
        except (OSError, ValueError, subprocess.SubprocessError):
            return name, ''
        text = '\n'.join(body for _, body in pages).strip()
        return name, f'Showing page {page} of {total}.\n\n[Page {page}]\n' + (
            self._bounded(text) if text else 'This page has no selectable text.')

    def _read_reader_window(self, bus_id: str, subject: str) -> tuple[str, str]:
        article = self._context(bus_id).get('selected_article')
        if not isinstance(article, dict) or not article.get('title'):
            return subject, ''
        lines = [f'Article: {_one_line(article["title"], 300)}']
        lines += [f'{name}: {_one_line(article[key], 300)}' for name, key in
                  (('Feed', 'feed_title'), ('Author', 'author'), ('Published', 'published'), ('Link', 'link'))
                  if article.get(key)]
        return str(article['title']), '\n'.join(lines) + '\n\n' + self._bounded(
            article.get('text') or article.get('excerpt'), bool(article.get('truncated')))

    def _read_terminal_window(self, bus_id: str, subject: str) -> tuple[str, str]:
        """Goes through `terminal_read_scrollback`, which redacts and refuses password prompts."""
        import terminal_mcp

        context = self._context(bus_id)
        if not context:
            return subject, ''
        panes = [p for p in context.get('sessions') or () if isinstance(p, dict)]
        if context.get('window_count') == 1:
            panes = [p for p in panes if p.get('active')]
        else:
            panes = [p for p in panes if _window_subject(
                terminal_mcp.redact_terminal_scrollback(p.get('title')), 'Terminal') == subject]
            panes = [p for p in panes if p.get('active')] or panes
        if len(panes) != 1:
            raise ValueError('Click the Terminal window you mean, then choose it again.')
        mcp = self.desktop.mcp
        reply = terminal_mcp.dispatch_terminal_mcp_tool(
            'terminal_read_scrollback', {'session_id': str(panes[0].get('session_id') or '')},
            dbus_get_context=mcp._dbus_app_mcp_get_context, dbus_perform=mcp._dbus_app_mcp_perform,
            lock_path=self.lock_path, home_dir=self.home,
            full_access=True)  # picking this window is the grant, and credential folders stay blocked
        return subject, 'Recent output, with credentials removed:\n\n' + self._bounded(
            reply['text'], bool(reply.get('truncated')))


# --- Voice prompts -----------------------------------------------------------

VOICE_DIR = 'lumen-assistant-voice'
MIC_MARKER = 'lumen-assistant-mic.json'
VOICE_FIXTURE_FILE = 'lumen-assistant-voice-fixture.txt'
VOICE_LEASE = 'assistant-voice'
VOICE_SECONDS = 120.0
CPU_THREADS = 6
_STATUS_SECONDS = 30.0
_TRANSCRIBE_SECONDS = 180.0
_WAV_HEADER_BYTES = 44
MAX_AUDIO_FILE_BYTES = 24 * 1024 * 1024
_IMPORT_RATES = (16000, 44100, 48000)
_SETTINGS = 'System Settings → Input Devices → Dictation'


def _voice_fixture(runtime_dir: Path) -> str | None:
    """Text that stands in for the microphone and Whisper in headless tests."""
    text = os.environ.get('LUMEN_ASSISTANT_VOICE_FIXTURE')
    if text is not None:
        return text
    try:
        return (runtime_dir / VOICE_FIXTURE_FILE).read_text(encoding='utf-8')[:4096]
    except (OSError, UnicodeDecodeError):
        return None


def whisper_command(backend: dict, wav: Path) -> tuple[list[str], dict]:
    """Dictation's Whisper command, held to six threads at low priority."""
    env = dict(os.environ)
    config = backend.get('config') or {}
    if backend['backend'] == 'whisper_vulkan':
        command = dictation.build_whisper_cli_command(
            backend['binary'], backend['model_path'], wav, use_gpu=bool(config.get('use_gpu', True)))
        command[command.index('-t') + 1] = str(CPU_THREADS)
        if config.get('use_gpu') and config.get('vk_visible_devices'):
            env.setdefault('GGML_VK_VISIBLE_DEVICES', str(config['vk_visible_devices']))
        return ['nice', '-n', '15', *command], env
    command = dictation.build_faster_whisper_command(wav, backend['model'])
    command[-2] = json.dumps({**dictation.faster_whisper_config(backend['model']), 'cpu_threads': CPU_THREADS})
    return command, env


class _Cancelled(Exception):
    pass


class _InvalidAudio(ValueError):
    pass


@dataclass(eq=False)
class _Take:
    """One recording or import, until its private WAV is gone."""
    thread_id: str
    path: Path
    fd: int
    backend: dict
    fixture: str | None = None
    started: float = field(default_factory=time.monotonic)
    state: str = 'recording'
    cancelled: bool = False
    stop: threading.Event = field(default_factory=threading.Event)
    capture: subprocess.Popen | None = None
    imported: bool = False


class VoicePrompt:
    """Transcribes one recording or file at a time for an unsent draft."""

    def __init__(self, runtime_dir: Path, *, personal: bool = False, desktop=None,
                 on_main=lambda fn: fn(), on_change=lambda: None,
                 on_text=lambda thread_id, text: None, on_error=lambda thread_id, message: None):
        self.runtime_dir = Path(runtime_dir)
        self.folder = self.runtime_dir / VOICE_DIR
        self.marker = self.runtime_dir / MIC_MARKER
        self.lock_path = self.runtime_dir / 'locked'
        self.personal = bool(personal)
        self.desktop = desktop
        self.on_main, self.on_change = on_main, on_change
        self.on_text, self.on_error = on_text, on_error
        self._lock = threading.RLock()
        self._take: _Take | None = None
        self._mic_open = False
        self._status: dict | None = None
        self._status_at = 0.0
        self._checking = False
        self._wipe()  # a crash can leave a buffer behind

    # --- Availability ---

    def _speech_backend(self) -> dict:
        config = dictation.DictationConfig.load(dictation.default_pref_path(), personal=self.personal)
        return dictation.discover_backend(config.model)

    def _probe(self) -> dict:
        if _voice_fixture(self.runtime_dir) is not None:
            return {'available': True, 'hint': '', 'muted': False, 'source': '', 'backend': {'backend': 'fixture'}}
        backend = self._speech_backend()
        source, muted, found = dictation.probe_default_source()
        hint = ''
        if backend['backend'] not in ('whisper_vulkan', 'faster_whisper'):
            hint = f'Voice input needs a speech model on this computer. Install one in {_SETTINGS}.'
        elif not found or dictation.shutil.which('parec') is None:
            hint = 'No microphone was found.'
        return {'available': not hint, 'hint': hint, 'muted': muted, 'source': source, 'backend': backend}

    def _refresh(self) -> dict:
        try:
            status = self._probe()
        except Exception:  # a broken audio or model setup is the same as none
            status = {'available': False, 'hint': f'Voice input is unavailable. Check {_SETTINGS}.',
                      'muted': False, 'source': '', 'backend': {}}
        with self._lock:
            changed = self._status is None or any(self._status[k] != status[k] for k in ('available', 'hint'))
            self._status, self._status_at, self._checking = status, time.monotonic(), False
        if changed:
            self.on_change()
        return status

    def snapshot(self, *, refresh: bool = True) -> dict:
        """State for the composer. A stale availability check runs in the background."""
        with self._lock:
            take, status = self._take, self._status
            stale = status is None or time.monotonic() - self._status_at > _STATUS_SECONDS
            check = refresh and stale and not self._checking and not (take and take.imported)
            self._checking = self._checking or check
        if check:
            threading.Thread(target=self._refresh, daemon=True).start()
        return {
            'available': bool(status and status['available']),
            'hint': status['hint'] if status else 'Checking for a microphone…',
            'state': take.state if take else 'idle',
            'thread_id': take.thread_id if take else '',
            'elapsed': round(time.monotonic() - take.started, 2) if take else 0,
        }

    # --- Recording ---

    def toggle(self, thread_id: str) -> None:
        """Start recording for `thread_id`, or finish the recording in progress."""
        with self._lock:
            take = self._take
        if take is None:
            self.start(thread_id)
        elif take.imported:
            raise RuntimeError('An audio file is already being transcribed.')
        else:
            take.stop.set()

    def start(self, thread_id: str) -> None:
        with self._lock:
            self._require_idle()
        status = self._refresh()
        if not status['available']:
            raise RuntimeError(status['hint'])
        if status['muted']:
            raise RuntimeError('The microphone is muted. Unmute it, then try again.')
        with self._lock:
            self._require_idle()
            self._wipe()
            path, fd = self._create_wav()
            take = _Take(thread_id, path, fd, status['backend'], _voice_fixture(self.runtime_dir))
            self._take = take
            try:
                self._open_mic()  # ask for the privacy pill before the first sample
                if take.fixture is not None:
                    os.write(fd, bytes(dictation.SAMPLE_RATE * dictation.SAMPLE_WIDTH // 5))
                else:
                    take.capture = subprocess.Popen(
                        self._capture_command(status['source']),
                        stdin=subprocess.DEVNULL, stdout=fd, stderr=subprocess.DEVNULL)
            except OSError as exc:
                self._discard(take)
                raise RuntimeError('The microphone could not be opened.') from exc
        threading.Thread(target=self._run, args=(take,), daemon=True).start()
        self.on_change()

    def _require_idle(self) -> None:
        if self.lock_path.exists():
            raise RuntimeError(_LOCKED)
        if self._take is not None:
            raise RuntimeError('Assistant is already recording or transcribing audio.')

    def transcribe_file(self, thread_id: str, name: str, raw: bytes,
                        on_transcript: Callable[[str, str, str], None]) -> None:
        """Transcribe a picked WAV asynchronously and deliver (thread_id, name, text).

        Refusals before starting raise ValueError or RuntimeError. The worker calls
        on_error for processing failures and drops results on cancel or screen lock.
        """
        with self._lock:
            self._require_idle()
            if len(raw) > MAX_AUDIO_FILE_BYTES:
                raise ValueError('Choose a WAV file that is 24 MiB or smaller.')
            try:
                path, fd = self._create_wav()
                os.close(fd)
            except OSError as exc:
                raise RuntimeError('Assistant could not prepare the audio file for transcription.') from exc
            take = _Take(thread_id, path, -1, {}, state='transcribing', imported=True)
            self._take = take
        self.on_change()
        try:
            threading.Thread(target=self._run_import, args=(take, name, raw, on_transcript), daemon=True).start()
        except RuntimeError:
            self._discard(take)
            self.on_change()
            raise

    def _run_import(self, take: _Take, name: str, raw: bytes,
                    on_transcript: Callable[[str, str, str], None]) -> None:
        text, error = '', ''
        try:
            self._check(take)
            self._prepare_import(take, raw)
            self._check(take)
            take.backend = self._speech_backend()
            self._check(take)
            if (take.backend['backend'] not in ('whisper_vulkan', 'faster_whisper')
                    or not take.backend.get('selected_ready', True)):
                error = f'Install the selected speech model in {_SETTINGS}, then try again.'
            else:
                text = self._transcribe(take)
                if not text:
                    error = 'No speech was heard in this audio file.'
        except _Cancelled:
            return
        except _InvalidAudio as exc:
            error = str(exc)
        except Exception:  # backend details could contain private data
            error = f'This audio file could not be transcribed. Check the speech model in {_SETTINGS}.'
        finally:
            with self._lock:
                deliver = not take.cancelled and not self.lock_path.exists()
                self._discard(take)
        try:
            if deliver:
                if error:
                    self.on_error(take.thread_id, error)
                else:
                    on_transcript(take.thread_id, name, text)
        finally:
            self.on_change()

    def _prepare_import(self, take: _Take, raw: bytes) -> None:
        try:
            with wave.open(io.BytesIO(raw), 'rb') as wav:
                channels, rate, frames = wav.getnchannels(), wav.getframerate(), wav.getnframes()
                if (wav.getsampwidth() != 2 or channels not in (1, 2) or rate not in _IMPORT_RATES):
                    raise _InvalidAudio('Choose a 16-bit PCM WAV with one or two channels at 16, 44.1 or 48 kHz.')
                if frames > rate * VOICE_SECONDS:
                    raise _InvalidAudio('Choose a WAV file that is 2 minutes or shorter.')
                pcm = wav.readframes(frames + 1)
                if not frames or len(pcm) != frames * channels * 2:
                    raise _InvalidAudio('This WAV file is empty or incomplete.')
        except (wave.Error, EOFError) as exc:
            raise _InvalidAudio('Choose a valid 16-bit PCM WAV file.') from exc
        if (channels, rate) != (dictation.CHANNELS, dictation.SAMPLE_RATE):
            # Feed only validated PCM to FFmpeg. The pipe can carry at most two minutes of audio.
            command = ['ffmpeg', '-nostdin', '-v', 'error', '-protocol_whitelist', 'pipe',
                       '-f', 's16le', '-ar', str(rate), '-ac', str(channels), '-i', 'pipe:0',
                       '-threads', '2', '-ac', str(dictation.CHANNELS), '-ar', str(dictation.SAMPLE_RATE),
                       '-f', 's16le', 'pipe:1']
            try:
                pcm = self._run_audio_process(take, command, timeout=15, data=pcm)
            except (OSError, subprocess.SubprocessError) as exc:
                raise _InvalidAudio('Assistant could not convert this WAV for transcription.') from exc
        self._check(take)
        with take.path.open('r+b') as wav:
            wav.write(dictation._build_wav_header(len(pcm)))
            wav.write(pcm)

    def cancel(self) -> bool:
        """Stop at once and drop the audio. Nothing reaches the composer."""
        with self._lock:
            take = self._take
            if take is None:
                return False
            self._discard(take)
        self.on_change()
        return True

    def _create_wav(self) -> tuple[Path, int]:
        self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.chmod(self.folder, 0o700)
        path = self.folder / f'voice-{secrets.token_hex(12)}.wav'
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
        try:
            os.write(fd, dictation._build_wav_header(0))
        except OSError:
            os.close(fd)
            dictation.cleanup_wav(path)
            raise
        return path, fd

    @staticmethod
    def _capture_command(source: str) -> list[str]:
        # parec appends samples straight to the WAV, so audio never passes through this process.
        command = ['parec', '--format=s16le', f'--rate={dictation.SAMPLE_RATE}', f'--channels={dictation.CHANNELS}',
                   '--latency-msec=40', '--client-name=Assistant', '--stream-name=Voice Input',
                   '--property=application.id=org.lumenstep.assistant', '--property=application.name=Assistant']
        return [*command, f'--device={source}'] if source else command

    def _open_mic(self) -> None:
        self._mic_open = True
        payload = {'pid': os.getpid(), 'app_id': 'org.lumenstep.assistant', 'app_name': 'Assistant'}
        dictation._atomic_write_private(self.marker, json.dumps(payload).encode('utf-8'))
        privacy = getattr(self.desktop, 'privacy', None)
        if privacy is not None:
            self.on_main(lambda: privacy.acquire_lease(
                VOICE_LEASE, capability='mic', app_id='org.lumenstep.assistant', app_name='Assistant'))

    def _close_mic(self, take: _Take) -> None:
        """Stop capture, complete the WAV and drop the privacy lease. Safe to call again."""
        with self._lock:
            if take.fd < 0:
                return
            if take.capture is not None and take.capture.poll() is None:
                take.capture.terminate()
                try:
                    take.capture.wait(1.5)
                except subprocess.TimeoutExpired:
                    take.capture.kill()
                    take.capture.wait()
            try:
                dictation.finalize_wav_header(take.fd, max(0, os.fstat(take.fd).st_size - _WAV_HEADER_BYTES))
            finally:
                os.close(take.fd)
                take.fd = -1
                if self._mic_open:
                    self._mic_open = False
                    self.marker.unlink(missing_ok=True)
                    privacy = getattr(self.desktop, 'privacy', None)
                    if privacy is not None:
                        self.on_main(lambda: privacy.release_lease(VOICE_LEASE))

    def _discard(self, take: _Take) -> None:
        with self._lock:
            take.cancelled = True
            take.stop.set()
            if self._take is take:
                self._take = None
            dictation.cleanup_wav(take.path)
            self._close_mic(take)

    def _wipe(self) -> None:
        """Remove buffers and a marker that no recording owns."""
        self.marker.unlink(missing_ok=True)
        try:
            for leftover in self.folder.iterdir():
                leftover.unlink(missing_ok=True)
        except OSError:
            pass

    def _check(self, take: _Take) -> None:
        if self.lock_path.exists() or take.cancelled:
            if not take.cancelled:
                with self._lock:
                    self._discard(take)
                self.on_change()
            raise _Cancelled

    def _run(self, take: _Take) -> None:
        text, error = '', ''
        try:
            while not take.stop.wait(0.1):
                self._check(take)
                if time.monotonic() - take.started >= VOICE_SECONDS:
                    break
                if take.capture is not None and take.capture.poll() is not None:
                    break  # the device went away, so keep what was heard
            self._check(take)
            self._close_mic(take)
            take.state = 'transcribing'
            self.on_change()
            text = self._transcribe(take)
            self._check(take)
            error = '' if text else 'No speech was heard. Try again closer to the microphone.'
        except _Cancelled:
            return
        except Exception:  # never report details, which could hold the transcript
            if take.cancelled:
                return
            error = f'Your speech could not be transcribed. Check the speech model in {_SETTINGS}.'
        finally:
            self._discard(take)
        if error:
            self.on_error(take.thread_id, error)
        else:
            self.on_text(take.thread_id, text)

    def _transcribe(self, take: _Take) -> str:
        dictation._verify_private_wav(take.path)
        if take.fixture is not None:
            return _one_line(take.fixture, 4096)
        if not dictation.wav_has_speech_energy(take.path):
            return ''
        command, env = whisper_command(take.backend, take.path)
        if take.imported:
            env['HF_HUB_OFFLINE'] = '1'
        out = self._run_audio_process(take, command, timeout=_TRANSCRIBE_SECONDS, env=env)
        return _one_line(dictation.clean_whisper_raw_output(out.decode('utf-8', 'replace')), 16384)

    def _run_audio_process(self, take: _Take, command: list[str], *, timeout: float,
                           env: dict | None = None, data: bytes | None = None) -> bytes:
        self._check(take)
        deadline = time.monotonic() + timeout
        with subprocess.Popen(command, stdin=subprocess.PIPE if data is not None else subprocess.DEVNULL,
                              stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, env=env) as proc:
            try:
                while True:
                    try:
                        out, _ = proc.communicate(input=data, timeout=0.2)
                        break
                    except subprocess.TimeoutExpired:
                        data = None  # communicate retains any input still waiting to be sent
                        self._check(take)
                        if time.monotonic() > deadline:
                            raise
            except BaseException:
                proc.kill()
                raise
        if proc.returncode:
            raise subprocess.CalledProcessError(proc.returncode, command[:1])
        return out
