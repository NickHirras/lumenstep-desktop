# SPDX-License-Identifier: GPL-2.0-or-later
"""Assistant `@` context mentions and voice prompts: unit tests and a headless Wayland run.

`wayland /shots [mentions|voice]` runs inside the nested desktop that desktop/assistant-test starts.
"""
from __future__ import annotations

from collections import defaultdict
from datetime import datetime, timedelta
import io
import json
import os
from pathlib import Path
import socket
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] == ['wayland'])

import assistant_broker
from assistant_broker import AssistantBroker
import assistant_mentions
from assistant_mentions import MentionCatalog, VoicePrompt

FIXTURE = 'Summarize the harbor tide notes'
SECRET = 'ghp_' + 'A1b2C3d4' * 5


def write_history(home: Path, items: list[tuple[Path, float]], **prefs) -> None:
    folder = home / '.local/state/lumenstep/recents'
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    folder.chmod(0o700)
    rows = [{'path': str(path), 'timestamp': when, 'app': 'Editor', 'apps': {'Editor': when}} for path, when in items]
    path = folder / 'history.json'
    path.write_text(json.dumps({'enabled': True, 'days': 30, 'excluded': [], 'items': rows, **prefs}), encoding='utf-8')
    path.chmod(0o600)


def write_recordings(home: Path) -> None:
    folder = home / 'GNUstep/Library/LumenRecorder'
    folder.mkdir(parents=True, exist_ok=True)
    (folder / 'index.json').write_text(json.dumps({'recordings': [
        {'recording_id': 'rec-1', 'title': 'Harbor Review', 'created_at': time.time() - 86400, 'duration_seconds': 95,
         'segments': [{'start_seconds': 0, 'end_seconds': 4, 'speaker': 'Speaker 1', 'text': 'The ferry leaves at noon.'},
                      {'start_seconds': 61, 'end_seconds': 65, 'speaker': 'Speaker 2', 'text': 'Move the buoy first.'}]},
        {'recording_id': 'rec-2', 'title': 'Untranscribed', 'created_at': time.time(), 'duration_seconds': 9,
         'segments': []},
    ]}), encoding='utf-8')


def write_calendar(home: Path, start: datetime) -> None:
    folder = home / 'GNUstep/Library/LumenCalendar/Stores'
    folder.mkdir(parents=True, exist_ok=True)
    (folder / 'Work.ics').write_text('\r\n'.join([
        'BEGIN:VCALENDAR', 'VERSION:2.0', 'BEGIN:VEVENT', 'UID:tide-1', 'SUMMARY:Tide Planning',
        f'DTSTART:{start:%Y%m%dT%H%M%S}', f'DTEND:{start + timedelta(minutes=45):%Y%m%dT%H%M%S}',
        'LOCATION:Pier 4', r'DESCRIPTION:Bring the chart.\nhttps://meet.example/x?token=abc123secret',
        'END:VEVENT', 'END:VCALENDAR', '']), encoding='utf-8')


def soon() -> datetime:
    return (datetime.now() + timedelta(days=1)).replace(hour=14, minute=30, second=0, microsecond=0)


class FakeMCP:
    """Answers the app D-Bus calls that a pick makes."""

    def __init__(self, contexts: dict, replies: dict | None = None):
        self.contexts, self.replies = contexts, replies or {}
        self.config = SimpleNamespace(enabled=True)

    def snapshot(self):
        return {'enabled': True}

    def _dbus_app_mcp_get_context(self, bus_id):
        return self.contexts.get(bus_id)

    def _dbus_app_mcp_perform(self, _bus_id, op, args=None, **_kw):
        reply = self.replies.get(op)
        return reply(args or {}) if callable(reply) else reply


def fake_desktop(windows: list[tuple[str, str]], contexts=None, replies=None):
    names = {'LumenEditor': 'Editor', 'LumenPreview': 'Preview', 'LumenReader': 'Reader',
             'LumenTerminal': 'Terminal', 'firefox': 'Firefox'}
    live = [{'id': str(i), 'app_id': app, 'title': title, 'focused': i == 0} for i, (app, title) in enumerate(windows)]
    leases = []
    return SimpleNamespace(
        switcher=SimpleNamespace(live_windows=live, resolver=SimpleNamespace(
            display_name=lambda app_id, title: names.get(app_id, app_id))),
        mcp=FakeMCP(contexts or {}, replies), leases=leases,
        privacy=SimpleNamespace(
            acquire_lease=lambda lease, **kw: leases.append(('acquire', lease, kw['app_name'], kw['capability'])),
            release_lease=lambda lease: leases.append(('release', lease))))


class MentionCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home, self.run_dir = Path(tmp.name) / 'home', Path(tmp.name) / 'run'
        for folder in (self.home / 'Documents', self.run_dir):
            folder.mkdir(parents=True)
        self.run_dir.chmod(0o700)
        self.enterContext(patch.dict(os.environ, {
            'HOME': str(self.home), 'XDG_STATE_HOME': str(self.home / '.local/state'), 'LUMEN_ASSISTANT_TEST': '1'}))
        os.environ.pop('LUMEN_RECORDER_DATA_DIR', None)
        os.environ.pop('LUMEN_ASSISTANT_VOICE_FIXTURE', None)

    def catalog(self, *, personal=True, desktop=None) -> MentionCatalog:
        return MentionCatalog(home_dir=self.home, runtime_dir=self.run_dir, personal=personal, desktop=desktop)

    def note(self, name='ProjectNotes.md', text='# Harbor\nFerry at noon.\n') -> Path:
        path = self.home / 'Documents' / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
        return path

    def pick(self, catalog: MentionCatalog, query: str) -> dict:
        return catalog.snapshot(catalog.search(query)[0]['id'])

    def wait(self, check, timeout=6.0):
        end = time.monotonic() + timeout
        while not check():
            self.assertLess(time.monotonic(), end, 'timed out')
            time.sleep(0.01)


class MentionCatalogTests(MentionCase):
    def test_recent_files_follow_history_privacy(self):
        now = time.time()
        good, private = self.note(), self.note('Private/plan.md')
        key, binary, old = self.note('id_rsa.txt'), self.note('tool.bin'), self.note('old.md')
        link = self.home / 'Documents/link.md'
        link.symlink_to(good)
        self.note('gone.md').unlink()
        aws = self.home / '.aws/config.json'
        aws.parent.mkdir()
        aws.write_text('{}')
        paths = [good, private, key, binary, link, self.home / 'Documents/gone.md', aws]
        write_history(self.home, [(p, now - i - 1) for i, p in enumerate(paths)] + [(old, now - 40 * 86400)],
                      excluded=[str(private.parent)])
        items = self.catalog().search('')
        self.assertEqual([(i['title'], i['kind'], i['detail']) for i in items],
                         [('ProjectNotes.md', 'file', 'Recent · Documents')])
        self.assertNotIn('path', items[0], 'the list must not carry full paths')
        write_history(self.home, [(good, now)], enabled=False)
        self.assertEqual(self.catalog().search('project'), [])

    def test_forgotten_file_is_refused_on_pick(self):
        write_history(self.home, [(self.note(), time.time())])
        catalog = self.catalog()
        item = catalog.search('notes')[0]
        write_history(self.home, [])
        with self.assertRaisesRegex(ValueError, 'no longer available'):
            catalog.snapshot(item['id'])

    def test_ranking_and_kind_words(self):
        write_history(self.home, [(self.note(n), time.time() - i) for i, n in
                                  enumerate(['Quarterly harbor.md', 'harbor.md', 'Wind.csv'])])
        write_recordings(self.home)
        write_calendar(self.home, soon())
        catalog = self.catalog(desktop=fake_desktop([('firefox', 'Tides — Firefox')]))
        titles = lambda q: [i['title'] for i in catalog.search(q)]
        self.assertEqual(titles('harbor')[:3], ['harbor.md', 'Harbor Review', 'Quarterly harbor.md'])
        self.assertEqual(titles('HarborReview'), ['Harbor Review'])
        self.assertEqual(titles('rec')[-1], 'Harbor Review')
        self.assertEqual(titles('cal'), ['Tide Planning'])
        self.assertIn('Tides', titles('window'))
        self.assertEqual(titles('zzz'), [])
        self.assertEqual({i['kind'] for i in catalog.search('')}, {'file', 'window', 'event', 'recording'})

    def test_lock_and_preview_isolation(self):
        write_history(self.home, [(self.note(), time.time())])
        write_recordings(self.home)
        desktop = fake_desktop([('LumenEditor', 'Editor — Sample.md')])
        self.assertEqual([i['kind'] for i in self.catalog(personal=False, desktop=desktop).search('')], ['window'])
        catalog = self.catalog(desktop=desktop)
        item = catalog.search('')[0]
        (self.run_dir / 'locked').touch()
        self.assertEqual(catalog.search(''), [])
        with self.assertRaisesRegex(RuntimeError, 'locked'):
            catalog.snapshot(item['id'])

    def test_one_broken_source_keeps_the_others(self):
        write_history(self.home, [(self.note(), time.time())])
        with patch('clock_calendar.read_local_events_in_range', side_effect=RuntimeError):
            self.assertEqual([i['title'] for i in self.catalog().search('')], ['ProjectNotes.md'])

    def test_windows_leave_out_private_and_redact_terminal(self):
        items = self.catalog(desktop=fake_desktop([
            ('LumenAssistant', 'New Thread — Assistant'), ('org.keepassxc.KeePassXC', 'Vault'),
            ('firefox', 'Bank — Mozilla Firefox Private Browsing'), ('LumenReader', 'Feed (Private)'),
            ('LumenTerminal', f'export TOKEN={SECRET} — Lumen Terminal'), ('firefox', 'Tides — Firefox'),
        ])).search('')
        self.assertEqual([i['detail'] for i in items], ['Window · Terminal', 'Window · Firefox'])
        self.assertNotIn(SECRET, json.dumps(items))

    def test_recording_and_event_text(self):
        write_recordings(self.home)
        write_calendar(self.home, soon())
        catalog = self.catalog()
        self.assertEqual([i['title'] for i in catalog.search('recorder')], ['Harbor Review'])
        found = self.pick(catalog, 'rec')
        self.assertEqual((found['file_kind'], found['reference']), ('recording', 'Harbor Review'))
        self.assertIn('Recorder · Harbor Review', found['label'])
        self.assertIn('[01:01]', found['text'])
        self.assertIn('Move the buoy first.', found['text'])
        self.assertEqual(catalog.search('cal')[0]['detail'], 'Calendar · Tomorrow, 2:30 PM')
        found = self.pick(catalog, 'cal')
        for expected in ('Tide Planning', '14:30 to 15:15', 'Calendar: Work', 'Location: Pier 4', 'Bring the chart.'):
            self.assertIn(expected, found['text'])
        self.assertNotIn('abc123secret', found['text'])

    def test_editor_window_text_and_refusals(self):
        bus = 'org.lumenstep.editor'
        tab = lambda i, title, path='', **kw: {'tab_id': i, 'title': title, 'path': path, 'active': False, **kw}
        contexts = {bus: {'ok': True, 'window_count': 1, 'tabs': [
            tab(1, 'Other.md'), tab(2, 'Notes.md', str(self.home / 'Notes.md'), active=True, content_excerpt='Fog at nine')]}}
        catalog = self.catalog(desktop=fake_desktop([('LumenEditor', 'Editor — Notes.md')], contexts))
        found = self.pick(catalog, 'notes')
        self.assertEqual(found['label'], 'Window · Editor — Notes.md')
        self.assertIn('Fog at nine', found['text'])
        contexts[bus]['tabs'][1]['path'] = str(self.home / '.ssh/id_ed25519')
        with self.assertRaisesRegex(PermissionError, 'credential'):
            self.pick(catalog, 'notes')
        contexts[bus] = {'ok': True, 'window_count': 2, 'tabs': [tab(1, 'Notes.md'), tab(2, 'Notes.md')]}
        with self.assertRaisesRegex(ValueError, 'More than one'):
            self.pick(catalog, 'notes')

    def test_preview_reader_and_plain_windows(self):
        from test_assistant_drivers import AssistantDriversUnitTests
        pdf = self.home / 'Documents/tides.pdf'
        pdf.write_bytes(AssistantDriversUnitTests._make_pdf(['High tide 06:12', 'Low tide 12:31']))
        contexts = {
            'org.lumenstep.preview': {'ok': True, 'path': str(pdf), 'filename': 'tides.pdf', 'kind': 'pdf',
                                      'current_page': 2, 'page_count': 2, 'locked': False},
            'org.lumenstep.reader': {'ok': True, 'selected_article': {
                'title': 'Spring tides', 'feed_title': 'Coast Weekly', 'excerpt': 'Water rises.'}}}
        catalog = self.catalog(desktop=fake_desktop(
            [('LumenPreview', 'tides.pdf'), ('LumenReader', 'Lumen Reader'), ('firefox', 'Charts — Firefox')], contexts))
        found = self.pick(catalog, 'tides')
        self.assertIn('Low tide 12:31', found['text'])
        self.assertNotIn('High tide', found['text'])
        self.assertIn('Water rises.', self.pick(catalog, 'reader')['text'])
        self.assertIn('Only the window title', self.pick(catalog, 'charts')['text'])
        contexts['org.lumenstep.preview']['locked'] = True
        with self.assertRaisesRegex(PermissionError, 'locked'):
            self.pick(catalog, 'tides')

    def test_terminal_output_is_redacted_and_password_prompts_refused(self):
        pane = {'session_id': 's1', 'title': 'build', 'active': True, 'cwd': str(self.home), 'password_prompt_active': False}
        contexts = {'org.lumenstep.terminal': {'ok': True, 'window_count': 1, 'sessions': [pane]}}
        reply = {'ok': True, 'text': f'make: done\nexport TOKEN={SECRET}\n', 'session_id': 's1', 'title': 'build',
                 'cwd': str(self.home), 'password_prompt_active': False}
        performed = []
        def perform(args):
            performed.append(args)
            return reply
        desktop = fake_desktop([('LumenTerminal', 'build — Lumen Terminal')], contexts)
        desktop.mcp._dbus_app_mcp_perform = lambda _bus, _op, args=None, **_kw: perform(args)
        catalog = self.catalog(desktop=desktop)
        found = self.pick(catalog, 'build')
        self.assertIn('make: done', found['text'])
        self.assertNotIn(SECRET, found['text'])
        performed.clear()
        pane['password_prompt_active'] = True
        with self.assertRaises((PermissionError, RuntimeError, ValueError)):
            self.pick(catalog, 'build')
        self.assertEqual(performed, [], 'a pane at a password prompt is never read')


class BrokerMentionTests(MentionCase):
    def broker(self, desktop=None, *, personal=True) -> AssistantBroker:
        self.enterContext(patch.object(assistant_broker, 'GLib', None))
        broker = AssistantBroker(desktop, runtime_dir=self.run_dir, out_dir=self.run_dir, home_dir=self.home,
                                 pref_path=self.home / 'pref.json', threads_path=self.home / 'threads.json',
                                 personal=personal)
        self.addCleanup(broker.shutdown)
        return broker

    def connect(self, broker) -> tuple[socket.socket, object]:
        sock = socket.socket(socket.AF_UNIX)
        self.addCleanup(sock.close)
        sock.connect(str(broker.socket_path))
        sock.settimeout(6)
        lines = sock.makefile('r', encoding='utf-8')
        self.addCleanup(lines.close)

        def ask(op, **fields):
            sock.sendall((json.dumps({'op': op, **fields}) + '\n').encode())

        def until(op, check=lambda m: True):
            while True:
                msg = json.loads(lines.readline())
                if msg.get('op') == op and check(msg):
                    return msg
        return SimpleNamespace(ask=ask, until=until, sock=sock)

    def test_pick_stages_private_copy_without_sending(self):
        write_history(self.home, [(self.note(), time.time())])
        broker = self.broker()
        tid = broker.active_thread_id
        ui = self.connect(broker)
        ui.ask('query_mentions', query='notes', request=7)
        reply = ui.until('mentions')
        self.assertEqual((reply['request'], reply['items'][0]['reference']), (7, 'ProjectNotes.md'))
        for request in (1, 2):  # a second pick refreshes the first
            ui.ask('pick_mention', thread_id=tid, mention_id=reply['items'][0]['id'], request=request)
            self.assertTrue(ui.until('mention_staged')['ok'])
        thread = broker._find_thread_locked(tid)
        att, = thread['attachments']
        copy = Path(att['file_path'])
        self.assertEqual(stat.S_IMODE(copy.stat().st_mode), 0o600)
        self.assertEqual(len(list(copy.parent.glob('attach-*'))), 1)
        self.assertEqual((thread['messages'], att['mention_ref']), ([], 'ProjectNotes.md'))
        broker.remove_attachment(tid, att['id'])
        self.assertFalse(copy.exists())

    def test_failed_pick_is_reported(self):
        broker = self.broker()
        ui = self.connect(broker)
        ui.ask('pick_mention', thread_id=broker.active_thread_id, mention_id='file:gone', request=3)
        self.assertFalse(ui.until('mention_staged')['ok'])
        thread = broker.threads[0]
        self.assertIn('no longer available', thread['status'])
        ui.ask('save_draft', thread_id=thread['id'], text='', keep_notice=True)
        ui.ask('query_mentions', query='', request=4)
        ui.until('mentions')
        self.assertIn('no longer available', thread['status'])

    def test_send_with_only_a_mention_and_quoted_names(self):
        write_history(self.home, [(self.note(), time.time())])
        broker = self.broker()
        prompts = []
        self.enterContext(patch.object(broker._pool, 'submit', lambda *a, **kw: prompts.append((a, kw))))
        def send(text):
            tid = broker._create_thread_locked()['id']
            broker.stage_mention(broker.mentions.search('notes')[0]['id'], thread_id=tid)
            broker.send_prompt(tid, text)
            return broker._find_thread_locked(tid), repr(prompts.pop())
        thread, prompt = send('@ProjectNotes.md')
        self.assertIn('Review the attached file', prompt)
        self.assertNotIn('@ProjectNotes.md', prompt)
        self.assertEqual((thread['title'], thread['messages'][0]['text']), ('ProjectNotes.md', '@ProjectNotes.md'))
        _, prompt = send('Compare @ProjectNotes.md, then mail me@ProjectNotes.md')
        self.assertIn('Compare "ProjectNotes.md", then mail me@ProjectNotes.md', prompt)

    def test_window_snapshot_fields_reach_the_prompt(self):
        broker = self.broker(fake_desktop([('firefox', 'Charts — Firefox')]), personal=False)
        result = broker.stage_mention(broker.mentions.search('')[0]['id'], thread_id=broker.active_thread_id)
        self.assertEqual((result['attachment']['label'], result['attachment']['file_kind']),
                         ('Window · Firefox — Charts', 'window'))
        self.assertIn('Summarize what this window shows', assistant_broker.starter_prompts_for_thread(broker.threads[0]))

    # --- Voice ---

    def test_voice_text_waits_in_the_draft(self):
        os.environ['LUMEN_ASSISTANT_VOICE_FIXTURE'] = FIXTURE
        broker = self.broker()
        ui = self.connect(broker)
        ui.until('state', lambda m: m['voice']['available'])
        tid = broker.active_thread_id
        ui.ask('save_draft', thread_id=tid, text='Hello.')
        ui.ask('voice_toggle', thread_id=tid)
        state = ui.until('state', lambda m: m['voice']['state'] == 'recording')
        self.assertEqual(state['voice']['thread_id'], tid)
        ui.ask('voice_toggle', thread_id=tid)
        state = ui.until('state', lambda m: m['voice']['state'] == 'idle' and m['threads'][0].get('draft_revision'))
        self.assertEqual(state['threads'][0]['draft_text'], f'Hello. {FIXTURE}')
        self.assertEqual(state['threads'][0]['messages'], [])

    def test_voice_ends_with_its_window_thread_and_lock(self):
        os.environ['LUMEN_ASSISTANT_VOICE_FIXTURE'] = FIXTURE
        broker = self.broker()
        def start():
            broker.voice.start(broker.active_thread_id)
            self.assertEqual(len(list(broker.voice.folder.iterdir())), 1)
        def ended():
            return broker.voice.snapshot()['state'] == 'idle' and not list(broker.voice.folder.iterdir()) \
                and not broker.voice.marker.exists()
        start()
        broker.on_lock()
        self.assertTrue(ended())
        start()
        broker._dispatch_ui_op({'op': 'close_thread', 'thread_id': broker.active_thread_id})
        self.assertTrue(ended())
        ui = self.connect(broker)
        ui.until('state')
        start()
        ui.sock.shutdown(socket.SHUT_RDWR)
        self.wait(ended)
        self.assertEqual([t['draft_text'] for t in broker.threads], [''])


class VoicePromptTests(MentionCase):
    def voice(self, desktop=None) -> VoicePrompt:
        self.texts, self.errors = [], []
        voice = VoicePrompt(self.run_dir, desktop=desktop, on_text=lambda t, text: self.texts.append((t, text)),
                            on_error=lambda t, message: self.errors.append(message))
        self.addCleanup(voice.cancel)
        return voice

    def fixture(self):
        (self.run_dir / 'lumen-assistant-voice-fixture.txt').write_text(FIXTURE + '\n', encoding='utf-8')

    def assertClean(self, voice):
        self.assertEqual(voice.snapshot()['state'], 'idle')
        self.assertFalse(voice.marker.exists())
        self.assertEqual(list(voice.folder.iterdir()), [])

    @staticmethod
    def audio_wav(rate=16000, channels=1, width=2, *, silent=False):
        data = io.BytesIO()
        with wave.open(data, 'wb') as wav:
            wav.setparams((channels, width, rate, 0, 'NONE', 'not compressed'))
            sample = bytes(width) if silent else (9000).to_bytes(width, 'little', signed=True)
            wav.writeframes(sample * (rate // 5 * channels))
        return data.getvalue()

    def test_private_buffer_marker_and_lease(self):
        import privacy
        self.fixture()
        desktop = fake_desktop([])
        voice = self.voice(desktop)
        voice.toggle('t-1')
        wav, = voice.folder.iterdir()
        self.assertEqual([stat.S_IMODE(p.stat().st_mode) for p in (voice.folder, wav, voice.marker)], [0o700, 0o600, 0o600])
        self.assertEqual(json.loads(voice.marker.read_text())['pid'], os.getpid())
        access, = privacy.probe_runtime_mic_marker(self.run_dir, resolver=privacy.DesktopAppResolver(desktop_dirs=[]))
        self.assertEqual((access.app_name, access.capability), ('Assistant', privacy.CAP_MIC))
        self.assertEqual(desktop.leases, [('acquire', 'assistant-voice', 'Assistant', 'mic')])
        with self.assertRaises(RuntimeError):
            voice.start('t-2')
        voice.toggle('t-1')
        self.wait(lambda: self.texts)
        self.assertEqual((self.texts, self.errors), ([('t-1', FIXTURE)], []))
        self.assertEqual(desktop.leases[1:], [('release', 'assistant-voice')])
        self.assertClean(voice)

    def test_cancel_lock_and_time_limit(self):
        self.fixture()
        voice = self.voice()
        voice.start('t-1')
        self.assertTrue(voice.cancel())
        self.assertFalse(voice.cancel())
        self.assertClean(voice)
        voice.start('t-1')
        (self.run_dir / 'locked').touch()
        self.wait(lambda: voice.snapshot()['state'] == 'idle')
        self.assertClean(voice)
        with self.assertRaisesRegex(RuntimeError, 'locked'):
            voice.start('t-1')
        (self.run_dir / 'locked').unlink()
        self.assertEqual(self.texts, [])
        self.assertEqual(assistant_mentions.VOICE_SECONDS, 120)
        with patch.object(assistant_mentions, 'VOICE_SECONDS', 0.2):
            voice.start('t-1')
            self.wait(lambda: self.texts)
        self.assertClean(voice)

    def test_leftovers_from_a_crash_are_wiped(self):
        folder = self.run_dir / 'lumen-assistant-voice'
        folder.mkdir()
        (folder / 'voice-old.wav').write_bytes(b'x')
        (self.run_dir / 'lumen-assistant-mic.json').write_text('{}')
        self.assertClean(self.voice())

    def test_unavailable_hint(self):
        voice = self.voice()
        with patch('dictation.discover_backend', return_value={'backend': 'unavailable'}), \
                patch('dictation.probe_default_source', return_value=('mic', False, True)):
            with self.assertRaisesRegex(RuntimeError, 'speech model'):
                voice.start('t-1')
            self.assertFalse(voice.snapshot()['available'])
        with patch('dictation.discover_backend', return_value={'backend': 'faster_whisper'}), \
                patch('dictation.probe_default_source', return_value=('', False, False)):
            with self.assertRaisesRegex(RuntimeError, 'No microphone'):
                voice.start('t-1')
        self.assertFalse(voice.marker.exists())

    def engine(self, whisper_body: str) -> VoicePrompt:
        """Real capture and transcription processes, with stand-ins for parec and whisper-cli."""
        bin_dir = self.home / 'bin'
        bin_dir.mkdir()
        scripts = {
            'parec': 'import struct, sys, time\n'
                     'while True:\n'
                     '    sys.stdout.buffer.write(b"".join(struct.pack("<h", 9000 if i // 20 % 2 else -9000)'
                     ' for i in range(3200)))\n    sys.stdout.flush()\n    time.sleep(0.05)\n',
            'whisper-cli': 'import json, os, sys, wave\n'
                           'wav = sys.argv[sys.argv.index("-f") + 1]\n'
                           f'log = {str(self.home / "whisper.json")!r}\n'
                           'with wave.open(wav) as reader:\n'
                           '    channels, width, rate, frames = reader.getparams()[:4]\n'
                           'json.dump({"argv": sys.argv, "nice": os.nice(0), "frames": frames,'
                           ' "format": [channels, width, rate], "mode": os.stat(wav).st_mode & 0o777,'
                           ' "offline": os.getenv("HF_HUB_OFFLINE"),'
                           ' "marker": os.path.exists(os.path.join(os.path.dirname(wav), "..", "lumen-assistant-mic.json"))},'
                           ' open(log, "w"))\n' + whisper_body,
        }
        for name, body in scripts.items():
            (bin_dir / name).write_text(f'#!{sys.executable}\n{body}', encoding='utf-8')
            (bin_dir / name).chmod(0o755)
        self.enterContext(patch.dict(os.environ, {'PATH': f'{bin_dir}:{os.environ["PATH"]}'}))
        backend = {'backend': 'whisper_vulkan', 'binary': str(bin_dir / 'whisper-cli'), 'model_path': 'model.bin',
                   'config': {'use_gpu': False}}
        self.enterContext(patch('dictation.discover_backend', return_value=backend))
        self.enterContext(patch('dictation.probe_default_source', return_value=('mic', False, True)))
        return self.voice()

    @unittest.skipUnless(shutil.which('ffmpeg'), 'FFmpeg is needed to resample WAVs')
    def test_file_transcription_normalizes_real_pcm_and_uses_offline_whisper(self):
        voice = self.engine('print(" The ferry leaves at noon. ")\n')
        desktop = fake_desktop([])
        voice.desktop = desktop
        transcripts = []
        with patch.object(voice, '_probe', side_effect=AssertionError('microphone probe')) as probe:
            for count, (rate, channels) in enumerate(((16000, 1), (44100, 2), (48000, 1)), start=1):
                with self.subTest(rate=rate, channels=channels):
                    voice.transcribe_file('t-1', 'Tide Notes.wav', self.audio_wav(rate, channels),
                                          lambda *result: transcripts.append(result))
                    self.wait(lambda: len(transcripts) == count or self.errors)
                    self.assertEqual(self.errors, [])
                    self.assertEqual(transcripts[-1], ('t-1', 'Tide Notes.wav', 'The ferry leaves at noon.'))
                    ran = json.loads((self.home / 'whisper.json').read_text())
                    self.assertEqual((ran['format'], ran['frames'], ran['mode']), ([1, 2, 16000], 3200, 0o600))
                    self.assertEqual(ran['offline'], '1')
                    self.assertFalse(ran['marker'])
                    self.assertEqual(list(voice.folder.iterdir()), [])
            probe.assert_not_called()
        self.assertEqual((self.texts, desktop.leases), ([], []))
        self.assertClean(voice)

    def test_file_refusals_and_silence(self):
        voice = self.voice()
        transcripts = []
        callback = lambda *result: transcripts.append(result)
        with patch.object(assistant_mentions, 'MAX_AUDIO_FILE_BYTES', 1):
            with self.assertRaisesRegex(ValueError, '24 MiB'):
                voice.transcribe_file('t-1', 'Long.wav', b'xx', callback)
        with patch.object(assistant_mentions, 'VOICE_SECONDS', 0.1), \
                patch.object(voice, '_speech_backend') as backend:
            for raw, error in ((b'bad RIFF', 'valid'), (self.audio_wav(rate=22050), '48 kHz'),
                               (self.audio_wav(width=3), '16-bit'), (self.audio_wav(), '2 minutes')):
                voice.transcribe_file('t-1', 'Invalid.wav', raw, callback)
                self.wait(lambda: self.errors)
                self.assertIn(error, self.errors.pop())
            backend.assert_not_called()
        with patch.object(voice, '_speech_backend', return_value={'backend': 'unavailable'}):
            voice.transcribe_file('t-1', 'Missing.wav', self.audio_wav(), callback)
            self.wait(lambda: self.errors)
            self.assertIn('Install the selected speech model', self.errors.pop())
        with patch.object(voice, '_speech_backend', return_value={'backend': 'whisper_vulkan'}):
            voice.transcribe_file('t-1', 'Silent.wav', self.audio_wav(silent=True), callback)
            self.wait(lambda: self.errors)
            self.assertIn('No speech', self.errors.pop())
        self.assertEqual(transcripts, [])
        self.assertClean(voice)

    def test_file_transcription_is_busy_and_ends_on_cancel_or_lock(self):
        self.fixture()
        voice = self.engine('import time\ntime.sleep(30)\n')
        raw = self.audio_wav()
        transcripts = []
        callback = lambda *result: transcripts.append(result)
        voice.start('recording')
        with self.assertRaisesRegex(RuntimeError, 'already'):
            voice.transcribe_file('import', 'Tides.wav', raw, callback)
        voice.cancel()
        for lock in (False, True):
            ran = self.home / 'whisper.json'
            ran.unlink(missing_ok=True)
            voice.transcribe_file('import', 'Tides.wav', raw, callback)
            self.wait(ran.exists)
            self.assertEqual(voice.snapshot()['state'], 'transcribing')
            self.assertEqual(voice.snapshot()['thread_id'], 'import')
            with self.assertRaisesRegex(RuntimeError, 'already'):
                voice.toggle('recording')
            with self.assertRaisesRegex(RuntimeError, 'already'):
                voice.transcribe_file('import', 'Second.wav', raw, callback)
            worker, = [t for t in threading.enumerate() if t.name.endswith('(_run_import)')]
            if lock:
                voice.lock_path.touch()
                with self.assertRaisesRegex(RuntimeError, 'locked'):
                    voice.transcribe_file('import', 'Locked.wav', raw, callback)
            else:
                self.assertTrue(voice.cancel())
            worker.join(3)
            self.assertFalse(worker.is_alive())
            self.assertClean(voice)
        self.assertEqual((transcripts, self.texts, self.errors), ([], [], []))

    def test_capture_and_transcription_processes(self):
        voice = self.engine('print(" The tide turns. ")\n')
        voice.start('t-1')
        wav, = voice.folder.iterdir()
        self.wait(lambda: wav.stat().st_size > 16000)
        capture = voice._take.capture
        voice.toggle('t-1')
        self.wait(lambda: self.texts or self.errors)
        self.assertEqual((self.texts, self.errors), ([('t-1', 'The tide turns.')], []))
        self.assertIsNotNone(capture.poll())
        ran = json.loads((self.home / 'whisper.json').read_text())
        self.assertEqual(ran['argv'][ran['argv'].index('-t') + 1], '6')
        self.assertGreaterEqual(ran['nice'], 15)
        self.assertGreater(ran['frames'], 3000)
        self.assertFalse(ran['marker'], 'the microphone closes before transcription starts')
        self.assertClean(voice)

    def test_cancel_stops_transcription_and_failure_is_plain(self):
        voice = self.engine('import time\ntime.sleep(30)\n')
        voice.start('t-1')
        self.wait(lambda: next(voice.folder.iterdir()).stat().st_size > 16000)
        voice.toggle('t-1')
        self.wait(lambda: (self.home / 'whisper.json').exists())
        self.assertEqual(voice.snapshot()['state'], 'transcribing')
        workers = [t for t in threading.enumerate() if t.name.endswith('(_run)')]
        voice.cancel()
        self.assertClean(voice)
        for worker in workers:
            worker.join(3)
            self.assertFalse(worker.is_alive(), 'the transcriber is killed with its thread')
        self.assertEqual((self.texts, self.errors), ([], []))
        (self.home / 'bin/whisper-cli').write_text(f'#!{sys.executable}\nraise SystemExit("private words")\n')
        voice.start('t-1')
        self.wait(lambda: next(voice.folder.iterdir()).stat().st_size > 16000)
        voice.toggle('t-1')
        self.wait(lambda: self.errors)
        self.assertIn('could not be transcribed', self.errors[0])
        self.assertNotIn('private words', self.errors[0])
        self.assertClean(voice)

    def test_faster_whisper_settings(self):
        command, _ = assistant_mentions.whisper_command({'backend': 'faster_whisper', 'model': 'small.en'}, Path('/x.wav'))
        config = json.loads(command[-2])
        self.assertEqual(command[:3], ['nice', '-n', '15'])
        self.assertEqual((config['cpu_threads'], config['compute_type'], config['local_files_only']), (6, 'int8', True))


# --- Headless Wayland --------------------------------------------------------

def run_wayland(shots: Path, part: str = '') -> None:
    import shell
    import test_notifications as harness
    from test_assistant_drivers import AssistantDriversUnitTests

    home = Path.home()
    docs = home / 'Documents'
    docs.mkdir(parents=True, exist_ok=True)
    note = docs / 'ProjectNotes.md'
    note.write_text('# Harbor\n\n- Fog clears by nine\n- Ferry leaves at noon\n', encoding='utf-8')
    (docs / 'tide-table.pdf').write_bytes(AssistantDriversUnitTests._make_pdf(['High tide 06:12']))
    (docs / 'mooring.csv').write_text('berth,boat\n4,Tern\n', encoding='utf-8')
    now = time.time()
    write_history(home, [(note, now - 60), (docs / 'tide-table.pdf', now - 120), (docs / 'mooring.csv', now - 180)])
    write_recordings(home)
    write_calendar(home, soon())

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()
    broker = desktop.assistant
    # The nested desktop is not a personal session. Its home holds only the samples above.
    broker.personal = broker.mentions.personal = True
    run_dir = broker.runtime_dir
    voice = broker.voice
    log = lambda text: print(f'ok: {text}', flush=True)

    def ctx() -> defaultdict:
        found = desktop.mcp._dbus_app_mcp_get_context('org.lumenstep.assistant')
        return defaultdict(str, found if isinstance(found, dict) else {})

    def perform(op, **args):
        return desktop.mcp._dbus_app_mcp_perform('org.lumenstep.assistant', op, args)

    def keys(*args):
        subprocess.run(['wtype', '-s', '60', *args], check=True)
        harness.pump(0.1)

    def chord(key, *mods):
        keys(*[a for m in mods for a in ('-M', m)], '-k', key, *[a for m in reversed(mods) for a in ('-m', m)])

    def shot(name):
        subprocess.run(['grim', str(shots / f'{name}.png')], check=True)

    def both_shots(name):
        harness.pump(0.35)
        shot(f'{name}-light')
        desktop.settings.appearance.set_mode('dark')
        harness.pump(0.6)
        shot(f'{name}-dark')
        desktop.settings.appearance.set_mode('light')
        harness.pump(0.5)

    def wait_for(check, what, timeout=6):
        try:
            harness.wait(check, timeout=timeout)
        except AssertionError:
            shot('failure')
            raise AssertionError(f'{what}: {json.dumps(ctx(), indent=1)}') from None
        log(what)

    def focused(app_id):
        return any(w.get('app_id') == app_id and w.get('focused') for w in desktop.switcher.live_windows)

    def frame(name):
        probe = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('test_assistant_drivers.py')),
                                  'extents', 'Assistant', name], stdout=subprocess.PIPE, text=True)
        harness.wait(lambda: probe.poll() is not None, timeout=8)
        assert probe.returncode == 0, f'{name!r} is not available to assistive technology'
        x, y, w, h = json.loads(probe.stdout.read())
        win = next(w for w in json.loads((run_dir / 'lumen-windows').read_text()) if w['app_id'] == 'LumenAssistant')
        return win['x'] + x, win['y'] + y, w, h

    pointer = subprocess.Popen([sys.executable, str(Path(__file__).with_name('pointer.py'))],
                               stdin=subprocess.PIPE, text=True)

    def click(x, y):
        for command in (f'{round(x * 1600 / 1440)} {round(y * 1000 / 900)}', 'down', 'up'):
            print(command, file=pointer.stdin, flush=True)
            harness.pump(0.08)

    def attachments():
        return broker._find_thread_locked(ctx()['active_thread_id'])['attachments']

    def clear():
        chord('a', 'ctrl')
        keys('-k', 'BackSpace')
        wait_for(lambda: ctx().get('composer_text') == '', 'composer cleared')

    def check_mentions():
        # --- The list: every source, keyboard, Escape ---
        keys('Review @')
        wait_for(lambda: {s.split(', ')[1].split(' · ')[0] for s in ctx().get('mention_suggestions', [])}
                 == {'Recent', 'Window', 'Calendar', 'Recorder'}, 'a bare @ lists every kind')
        both_shots('assistant-mentions')
        first = ctx()['mention_selected']
        keys('-k', 'Down')
        wait_for(lambda: ctx()['mention_selected'] not in ('', first), 'Down moves the selection')
        keys('-k', 'Up')
        wait_for(lambda: ctx()['mention_selected'] == first, 'Up moves back')
        keys('-k', 'Escape')
        wait_for(lambda: ctx()['mention_suggestions'] == [] and ctx()['composer_text'] == 'Review @', 'Escape keeps the text')
        keys('no')
        harness.pump(0.3)
        assert ctx()['mention_suggestions'] == [], 'a dismissed word stays closed'
        clear()

        # --- Keyboard pick: chip, clean text, nothing sent ---
        keys('Review @notes')
        wait_for(lambda: ctx()['mention_selected'].startswith('ProjectNotes.md'), 'typing filters the list')
        keys('-k', 'Return')
        wait_for(lambda: len(ctx()['attachment_labels']) == 1 and ctx()['composer_text'] == 'Review @ProjectNotes.md ',
                 'Return attaches the file and completes its name')
        copy = Path(attachments()[0]['file_path'])
        assert stat.S_IMODE(copy.stat().st_mode) == 0o600 and ctx()['message_count'] == 0
        keys('and @cal')
        wait_for(lambda: ctx()['mention_selected'].startswith('Tide Planning'), '@cal finds the event')
        keys('-k', 'Tab')
        wait_for(lambda: len(ctx()['attachment_labels']) == 2, 'Tab attaches the event')
        keys('with @harborreview')
        wait_for(lambda: ctx()['mention_selected'].startswith('Harbor Review'), '@ finds a transcript by name')
        x, y, w, h = frame('Context')
        click(x + w / 2, y + 17)
        wait_for(lambda: len(ctx()['attachment_labels']) == 3, 'a click attaches the transcript')
        assert ctx()['composer_focused'], 'focus stays in the composer'
        keys('beside @editor')
        wait_for(lambda: 'Window · Editor' in ctx()['mention_selected'], '@editor finds the open window')
        keys('-k', 'Return')
        wait_for(lambda: len(ctx()['attachment_labels']) == 4, 'the window snapshot is attached')
        assert 'Ferry leaves at noon' in Path(attachments()[3]['file_path']).read_text(), 'the open note is in the snapshot'
        assert ctx()['message_count'] == 0
        both_shots('assistant-mention-chips')

        # --- Removing a chip unlinks its copy and takes its name out of the prompt ---
        perform('remove_attachment', index=0)
        wait_for(lambda: len(ctx()['attachment_labels']) == 3 and '@ProjectNotes.md and' not in ctx()['composer_text'],
                 'removing the chip cleans the prompt')
        assert not copy.exists(), 'the private copy is unlinked'
        while attachments():
            before = len(attachments())
            perform('remove_attachment', index=0)
            harness.wait(lambda: len(ctx()['attachment_labels']) == before - 1)
        clear()

        # --- Send with nothing but a typed name ---
        (run_dir / 'lumen-assistant-test.json').write_text(json.dumps({'reply': 'The ferry leaves at noon.'}))
        keys('@ProjectNotes.md')
        wait_for(lambda: ctx()['mention_suggestions'], 'the full name is listed')
        chord('Return', 'ctrl')
        wait_for(lambda: ctx()['message_count'] == 2 and not ctx()['running'], 'Send attaches a fully typed name and sends')
        assert ctx()['composer_text'] == '' and ctx()['attachment_labels'] == []
        perform('new_thread')
        wait_for(lambda: ctx()['message_count'] == 0, 'new conversation')

    def check_voice():
        # --- Voice: off, on, listening, text in the composer ---
        wait_for(lambda: not ctx()['voice_button_enabled'] and 'unavailable' in ctx()['voice_button_help'],
                 'the button explains why voice input is off')
        shot('assistant-voice-unavailable-light')
        chord('d', 'ctrl', 'shift')
        wait_for(lambda: 'speech model' in ctx()['notice_text'] or 'microphone' in ctx()['notice_text'],
                 'the shortcut explains it too')
        (run_dir / 'lumen-assistant-voice-fixture.txt').write_text(FIXTURE)
        voice._refresh()
        wait_for(lambda: ctx()['voice_button_enabled'] and ctx()['voice_button_label'] == 'Mic', 'the button turns on')
        keys('Please')
        chord('d', 'ctrl', 'shift')
        wait_for(lambda: ctx()['voice_state'] == 'recording', 'Ctrl+Shift+D starts recording')
        marker = json.loads(voice.marker.read_text())
        assert (marker['pid'], marker['app_name']) == (os.getpid(), 'Assistant')
        wav, = voice.folder.iterdir()
        assert stat.S_IMODE(wav.stat().st_mode) == 0o600 and stat.S_IMODE(voice.folder.stat().st_mode) == 0o700
        active = lambda: [(s.app_name, s.capability) for s in desktop.privacy.tracker.snapshot['active_streams']]
        wait_for(lambda: ('Assistant', 'mic') in active(), 'the privacy pill shows Assistant')
        wait_for(lambda: ctx()['voice_button_label'] == 'Stop 0:02', 'the button counts seconds')
        both_shots('assistant-voice')
        chord('d', 'ctrl', 'shift')
        wait_for(lambda: ctx()['composer_text'] == f'Please {FIXTURE}', 'the words join the draft')
        assert ctx()['message_count'] == 0 and ctx()['composer_focused'], 'nothing is sent and focus stays'
        assert not voice.marker.exists() and not list(voice.folder.iterdir()), 'marker and buffer are gone'
        wait_for(lambda: ('Assistant', 'mic') not in active(), 'the microphone is released')
        assert any(e['app_name'] == 'Assistant' for e in desktop.privacy.tracker._recent.values()), 'the pill lingers'
        shot('assistant-voice-done-light')

        # --- Pointer start, Escape cancels ---
        x, y, w, h = frame('Dictate a prompt (Ctrl+Shift+D)')
        click(x + w / 2, y + h / 2)
        wait_for(lambda: ctx()['voice_state'] == 'recording', 'the button starts recording')
        keys('-k', 'Escape')
        wait_for(lambda: ctx()['voice_state'] == 'idle' and not list(voice.folder.iterdir()), 'Escape cancels')
        assert ctx()['composer_text'] == f'Please {FIXTURE}'

        # --- Narrow window ---
        chord('Right', 'logo')
        harness.pump(0.4)
        chord('d', 'ctrl', 'shift')
        wait_for(lambda: ctx()['voice_state'] == 'recording', 'recording in a tiled window')
        keys(' @')
        wait_for(lambda: ctx()['mention_suggestions'], 'the list opens while recording')
        both_shots('assistant-tiled')
        keys('-k', 'Escape')
        assert ctx()['voice_state'] == 'recording', 'the first Escape closes only the list'

        # --- Closing the window ends a recording ---
        subprocess.run(['wlrctl', 'toplevel', 'close', 'app_id:LumenAssistant'], check=False)
        harness.wait(lambda: voice.snapshot()['state'] == 'idle', timeout=6)
        assert not voice.marker.exists() and not list(voice.folder.iterdir())
        log('closing the window ends the recording')

    try:
        harness.wait(lambda: desktop.clipboard.available, timeout=8)
        desktop.open('Editor', args=[str(note)])
        harness.wait(lambda: focused('LumenEditor'), timeout=8)
        chord('a', 'logo')
        harness.wait(lambda: focused('LumenAssistant'), timeout=8)
        harness.pump(0.5)
        if part != 'voice':
            check_mentions()
        if part != 'mentions':
            check_voice()
    finally:
        pointer.kill()
        desktop.assistant.shutdown()
        desktop.mcp.shutdown()
        desktop.clipboard.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    if sys.argv[1:2] == ['wayland']:
        run_wayland(Path(sys.argv[2]), *sys.argv[3:4])
        print('WAYLAND_MENTIONS_SUITE_OK')
        raise SystemExit(0)
    unittest.main()
