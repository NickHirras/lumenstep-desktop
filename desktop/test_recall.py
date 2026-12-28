# SPDX-License-Identifier: GPL-2.0-or-later
"""Privacy, source, query-safety and integration tests for on-device cross-app recall."""
from datetime import datetime, timezone
import json
import mailbox
import os
from pathlib import Path
import plistlib
import socket
import stat
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import ambient
from actions_broker import ActionsBroker, RECALL_PREFIX
from assistant_broker import AssistantBroker
import lumen_mcp
from lumen_mcp import MCPController, TIER_READ, TOOL_BY_NAME, outcomes_for_mcp_tool
import recall
from recall import RecallIndex, _build_fts_query, search_desktop_recall
from test_lumen_mcp import _build_test_pdf

DATA_OVERRIDES = ('LUMEN_READER_DATA_DIR', 'LUMEN_RECORDER_DATA_DIR', 'LUMEN_MAIL_LOCAL_DIR')


class RecallFixture(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.home, self.run_dir = self.base / 'home', self.base / 'run'
        self.state = self.home / '.local/state'
        self.docs = self.home / 'LumenStep/Documents'
        self.docs.mkdir(parents=True)
        self.run_dir.mkdir(mode=0o700)
        self.enterContext(patch.dict(os.environ, {
            'HOME': str(self.home), 'XDG_STATE_HOME': str(self.state),
            'LUMEN_RUN': str(self.run_dir), 'XDG_RUNTIME_DIR': str(self.run_dir)}))
        for name in DATA_OVERRIDES:
            os.environ.pop(name, None)

    def write(self, relative, content):
        path = self.home / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content if isinstance(content, bytes) else content.encode())
        return path

    def index(self, personal=True):
        index = RecallIndex(home_dir=self.home, runtime_dir=self.run_dir, personal=personal)
        self.addCleanup(index.close)
        return index

    def test_nothing_is_found_while_the_shell_says_the_screen_is_shared(self):
        # A browser that shares the screen leaves no marker. Only the shell sees it.
        self.write('LumenStep/Documents/Plan.txt', 'the harbor plan')
        shared = []
        index = RecallIndex(home_dir=self.home, runtime_dir=self.run_dir, personal=True, private=lambda: bool(shared))
        self.addCleanup(index.close)
        self.assertTrue(self.fill(index).search('harbor'))
        shared.append(1)
        with self.assertRaisesRegex(PermissionError, 'private'):
            index.search('harbor')

    def fill(self, index):
        for _ in range(200):
            if index.refresh()['complete']:
                return index
        self.fail('The index never finished a pass.')

    def lock(self):
        (self.run_dir / 'locked').touch()

    def write_recording(self):
        self.write('GNUstep/Library/LumenRecorder/index.json', json.dumps({'recordings': [{
            'recording_id': 'rec-7', 'title': 'Design Review', 'created_at': 1766400000,
            'duration_seconds': 40, 'source': 'meeting', 'segments': [
                {'start_seconds': 2, 'text': 'Welcome everyone to the review', 'speaker': 'You'},
                {'start_seconds': 19.4, 'text': 'The turbine housing needs a chamfer', 'speaker': 'System'},
                {'start_seconds': 33, 'text': 'Send the turbine drawing', 'speaker': 'You'}]}]}))


class RecallStorageTests(RecallFixture):
    def test_personal_database_is_owner_only(self):
        self.write('LumenStep/Documents/a.md', 'zephyr')
        previous = os.umask(0)
        try:
            index = self.fill(self.index())
            self.assertEqual(len(index.search('zephyr')), 1)
        finally:
            os.umask(previous)
        folder = self.state / 'lumenstep'
        self.assertEqual(stat.S_IMODE(folder.stat().st_mode), 0o700)
        files = sorted(path.name for path in folder.iterdir())
        self.assertEqual(files, ['recall.sqlite3', 'recall.sqlite3-shm', 'recall.sqlite3-wal'])
        for name in files:
            self.assertEqual(stat.S_IMODE((folder / name).stat().st_mode), 0o600, name)
        self.assertEqual(index._conn.execute('PRAGMA journal_mode').fetchone()[0], 'wal')
        self.assertEqual(index._conn.execute('PRAGMA synchronous').fetchone()[0], 1)

    def test_preview_never_touches_disk(self):
        self.write('LumenStep/Documents/a.md', 'zephyr')
        before = sorted(self.base.rglob('*'))
        index = self.fill(self.index(personal=False))
        self.assertEqual(len(index.search('zephyr')), 1)
        self.assertEqual(index._conn.execute('PRAGMA database_list').fetchone()[2], '')
        self.assertEqual(len(search_desktop_recall('zephyr', home_dir=self.home, runtime_dir=self.run_dir)), 1)
        self.assertEqual(sorted(self.base.rglob('*')), before)

    def test_locked_session_rejects_everything(self):
        index = self.fill(self.index())
        self.lock()
        for call in (lambda: index.search('zephyr'), index.refresh, index.refresh_if_stale):
            with self.assertRaisesRegex(PermissionError, 'Desktop session is locked'):
                call()

    def test_damaged_database_is_rebuilt(self):
        self.write('LumenStep/Documents/a.md', 'zephyr')
        self.write('.local/state/lumenstep/recall.sqlite3', b'not a database' * 400)
        self.assertEqual(len(self.fill(self.index()).search('zephyr')), 1)

    def test_deleted_text_leaves_the_database_file(self):
        note = self.write('LumenStep/Documents/a.md', 'xylophonesecret')
        database = self.state / 'lumenstep/recall.sqlite3'
        index = self.fill(self.index())
        index.close()
        self.assertIn(b'xylophonesecret', database.read_bytes())
        note.unlink()
        self.fill(index)
        index.close()
        self.assertNotIn(b'xylophonesecret', database.read_bytes())


class RecallSourceTests(RecallFixture):
    def only(self, query, **options):
        hits = self.fill(self.index()).search(query, **options)
        self.assertEqual(len(hits), 1, hits)
        return hits[0]

    def test_note(self):
        path = self.write('Documents/Trips/plan.md', '# Café\nBook the ferry to Überlingen.')
        hit = self.only('uberlingen cafe')
        self.assertEqual((hit['kind'], hit['title'], hit['path'], hit['app']),
                         ('note', 'plan.md', str(path), 'Editor'))
        self.assertIn('ferry', hit['snippet'])

    def test_top_level_notes_are_not_recursive(self):
        self.write('LumenStep/inbox.txt', 'zephyr')
        self.write('LumenStep/Assistant/t1/scratch.md', 'zephyr')
        self.assertEqual(self.only('zephyr')['title'], 'inbox.txt')

    def test_pdf_page_citation(self):
        path = self.write('Documents/report.pdf', _build_test_pdf(['Intro', 'Middle', 'Turbine tolerances']))
        hit = self.only('turbine')
        self.assertEqual((hit['kind'], hit['page'], hit['path']), ('pdf', 3, str(path)))
        self.assertEqual(hit['subtitle'], 'Preview · Page 3')
        self.assertTrue(hit['snippet'].startswith('[Page 3] '))

    def test_encrypted_pdf_is_never_opened(self):
        self.write('Documents/secret.pdf', _build_test_pdf(['Turbine tolerances'], encrypted=True))
        with patch.object(lumen_mcp, 'extract_pdf_pages_text', side_effect=AssertionError('opened')) as extract:
            self.assertEqual(self.fill(self.index()).search('turbine'), [])
        extract.assert_not_called()

    def test_only_recent_pdfs_are_kept(self):
        for number in range(4):
            path = self.write(f'Documents/{number}.pdf', _build_test_pdf(['Turbine']))
            os.utime(path, (1000 + number, 1000 + number))
        with patch.object(recall, 'MAX_PDFS', 2):
            index = self.fill(self.index())
            self.assertEqual({hit['title'] for hit in index.search('turbine')}, {'2.pdf', '3.pdf'})
            os.utime(self.home / 'Documents/0.pdf', (5000, 5000))
            self.fill(index)
            self.assertEqual({hit['title'] for hit in index.search('turbine')}, {'0.pdf', '3.pdf'})

    def test_recording_seeks_to_earliest_best_segment(self):
        self.write_recording()
        hit = self.only('turbine')
        self.assertEqual((hit['kind'], hit['item_id'], hit['seek_seconds']), ('recording', 'rec-7', 19.4))
        self.assertEqual(hit['subtitle'], 'Recorder · 00:19')
        self.assertIn('chamfer', hit['snippet'])
        self.assertEqual(hit['path'], '')
        self.assertEqual(self.only('turbine drawing')['seek_seconds'], 33.0)

    def test_article_drops_html_and_feed_tokens(self):
        self.write('GNUstep/Library/LumenReader/Library.plist', plistlib.dumps({'feeds': [{
            'feedId': 'f1', 'title': 'Field Notes',
            'feedURL': 'https://user:hunter2@example.invalid/feed.xml?token=SUPERSECRET',
            'articles': [{
                'articleId': 'art-1', 'title': 'Glacier survey',
                'publishedAt': datetime(2026, 12, 1, tzinfo=timezone.utc),
                'contentHTML': '<p>Moraine <b>samples</b> <a href="#">https://example.invalid/a?key=SUPERSECRET</a></p>'
                               '<script>stealcookies()</script>'}]}]}))
        hit = self.only('moraine')
        self.assertEqual((hit['kind'], hit['item_id'], hit['subtitle']), ('article', 'art-1', 'Reader · Field Notes'))
        self.assertNotIn('<', hit['snippet'])
        for secret in ('supersecret', 'hunter2', 'stealcookies'):
            self.assertEqual(self.index().search(secret), [], secret)
        for path in (self.state / 'lumenstep').iterdir():
            self.assertNotIn(b'SUPERSECRET', path.read_bytes())

    def test_calendar_event(self):
        self.write('GNUstep/Library/LumenCalendar/Stores/Work.ics',
                   'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:ev-1\r\nSUMMARY:Turbine\\, phase 2\r\n'
                   'DTSTART;TZID=Europe/Paris:20261224T143000\r\nLOCATION:Hall 9\r\n'
                   'DESCRIPTION:Bring the gas\r\n ket samples\r\nBEGIN:VALARM\r\nDESCRIPTION:Alarmtext\r\n'
                   'END:VALARM\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n')
        hit = self.only('gasket')
        self.assertEqual((hit['kind'], hit['title'], hit['item_id']), ('event', 'Turbine, phase 2', 'ev-1'))
        self.assertEqual(hit['subtitle'], 'Calendar · 2026-12-24 14:30')
        self.assertEqual(self.index().search('alarmtext'), [])
        self.assertEqual(len(self.index().search('2026-12-24 hall')), 1)

    def test_contacts_from_vcard_and_address_book(self):
        self.write('GNUstep/Library/LumenContacts/AddressBook.vcf',
                   'BEGIN:VCARD\nUID:c1\nFN:Ada Moore\nORG:Acme;R&D\nTITLE:Metallurgist\n'
                   'EMAIL;TYPE=INTERNET:ada@example.invalid\nTEL:+1 555 0100\nEND:VCARD\n')
        # The layout LMAddresses writes.
        self.write('GNUstep/Library/LumenContacts/AddressBook.plist', plistlib.dumps({'version': 1, 'people': [{
            'UID': 'c2', 'FirstName': 'Grace', 'LastName': 'Lin', 'JobTitle': 'Surveyor',
            'Email': [{'Label': 'Work', 'Value': 'grace@example.invalid'}]}]}, fmt=plistlib.FMT_BINARY))
        hit = self.only('metallurgist')
        self.assertEqual((hit['kind'], hit['title'], hit['item_id'], hit['subtitle']),
                         ('contact', 'Ada Moore', 'c1', 'Contacts · Acme R&D'))
        self.assertEqual(self.only('grace@example')['title'], 'Grace Lin')

    def test_mailbox_ids_match_the_mail_reader(self):
        path = self.home / 'Mailboxes/Inbox'
        path.parent.mkdir()
        box = mailbox.mbox(str(path))
        for subject, body in (('Lunch', 'noon'), ('Turbine quote', 'Reset at https://example.invalid/r?code=SECRETCODE')):
            message = mailbox.mboxMessage()
            message['From'], message['Subject'] = 'Ada <ada@example.invalid>', subject
            message.set_payload(body)
            box.add(message)
        box.close()
        hit = self.only('turbine')
        self.assertEqual((hit['kind'], hit['title']), ('mail', 'Turbine quote'))
        self.assertEqual(lumen_mcp.read_mail_message_by_id(self.home, hit['item_id'])['subject'], 'Turbine quote')
        self.assertEqual(self.index().search('secretcode'), [])

    def test_mailbox_positions_follow_mail_not_the_mailbox_module(self):
        path = self.home / 'Mailboxes/Team: news'
        path.parent.mkdir()
        first = ('From a@example.invalid Mon Dec 14 10:00:00 2026\nSubject: Lunch\nMessage-ID: <one@example.invalid>\n\n'
                 'Noon.\nFrom the desk of nobody\n\n')
        empty = 'From c@example.invalid Mon Dec 14 10:30:00 2026\n'
        last = ('From b@example.invalid Mon Dec 14 11:00:00 2026\nSubject: =?utf-8?q?Caf=C3=A9_turbine?=\n'
                'Message-ID: <two@example.invalid>\n\nzephyr\n')
        path.write_text(first + empty + last, encoding='utf-8')
        hit = self.only('zephyr')
        self.assertEqual((hit['title'], hit['item_id']), ('Café turbine', 'mbox:Team: news:2'))
        listed = lumen_mcp.search_mail_stores(self.home, query='zephyr')
        self.assertEqual([(row['id'], row['subject']) for row in listed], [('mbox:Team: news:2', 'Café turbine')])
        for message_id in (hit['item_id'], '<two@example.invalid>', 'two@example.invalid'):
            message = lumen_mcp.read_mail_message_by_id(self.home, message_id)
            self.assertEqual((message['id'], message['body']), ('mbox:Team: news:2', 'zephyr'))
        (self.home / 'secret').write_text(first)
        for message_id in ('mbox:../secret:0', f'mbox:{self.home}/secret:0', 'mbox:Team: news:9', 'mbox::0', 'none@example.invalid'):
            self.assertIsNone(lumen_mcp.read_mail_message_by_id(self.home, message_id))
        # Only the end of a large mailbox is read, so its position is unknown.
        with patch('recall.MAX_MAILBOX_TAIL', len(empty + last) + 20):
            path.touch()
            self.assertEqual(self.index(personal=False).search('zephyr')[0]['item_id'],
                             '<two@example.invalid>')

    def test_mail_drafts_but_not_token_files(self):
        self.write('.local/state/lumenstep/mail/drafts/draft-1.json',
                   json.dumps({'id': '1', 'to': 'ada@example.invalid', 'subject': 'Turbine', 'body': 'Hi'}))
        self.write('.local/state/lumenstep/mail/drafts/draft-token.json',
                   json.dumps({'id': '2', 'subject': 'Turbine token', 'body': 'x'}))
        self.assertEqual(self.only('turbine')['subtitle'], 'Mail · Draft to ada@example.invalid')

    def test_damaged_sources_do_not_stop_the_others(self):
        self.write('GNUstep/Library/LumenReader/Library.plist', b'\xff broken')
        self.write('GNUstep/Library/LumenRecorder/index.json', '{')
        self.write('Documents/broken.pdf', b'%PDF-1.4 nothing')
        self.write('Documents/ok.md', 'zephyr')
        self.assertEqual(self.only('zephyr')['title'], 'ok.md')


class RecallRefreshTests(RecallFixture):
    def test_unchanged_files_are_not_read_again(self):
        note = self.write('Documents/a.md', 'alpha')
        self.write('Documents/b.md', 'bravo')
        index = self.fill(self.index())
        with patch.object(recall, '_read_regular', side_effect=AssertionError('read')):
            self.assertEqual(index.refresh()['read'], 0)
        note.write_text('charlie')
        os.utime(note, ns=(1, 1))
        self.assertEqual(index.refresh()['read'], 1)
        self.assertEqual(index.search('alpha', refresh=False), [])
        self.assertEqual(len(index.search('charlie', refresh=False)), 1)

    def test_deleted_file_leaves_no_ghost(self):
        note = self.write('Documents/a.md', 'alpha')
        index = self.fill(self.index())
        note.unlink()
        # Even before the next refresh runs.
        self.assertEqual(index.search('alpha', refresh=False), [])
        self.assertEqual(index.refresh()['pruned'], 1)
        for table in ('sources', 'docs', 'fts'):
            self.assertEqual(index._conn.execute(f'SELECT count(*) FROM {table}').fetchone()[0], 0)

    def test_caps_resume_until_complete(self):
        for number in range(7):
            self.write(f'Documents/{number}.md', 'alpha')
        index = self.index()
        reads = [index.refresh(max_files=3)['read'] for _ in range(3)]
        self.assertEqual(reads, [3, 3, 1])
        self.assertTrue(index.complete)
        self.write('Documents/long.md', 'a' * 100 + ' omega')
        index.refresh(max_bytes_per_file=50)
        self.assertEqual(index.search('omega', refresh=False), [])
        self.assertFalse(self.index(personal=False).refresh(time_budget_ms=0)['complete'])

    def test_throttle_and_battery_saver(self):
        index = self.fill(self.index())
        base = index._refreshed_at
        clock = self.enterContext(patch.object(recall.time, 'monotonic'))

        def refreshed(after):
            index._refreshed_at, index.complete = base, True
            clock.return_value = base + after
            return index.refresh_if_stale() is not None

        self.assertFalse(refreshed(9.9))
        self.assertTrue(refreshed(10.1))
        (self.run_dir / 'power-session.json').write_text('{"saver_active": true}')
        self.assertFalse(refreshed(59))
        self.assertTrue(refreshed(61))

    def test_warm_query_is_fast(self):
        for number in range(300):
            self.write(f'Documents/{number}.md', f'alpha number {number} ' + 'filler words here ' * 50)
        index = self.fill(self.index())
        index.search('alpha')
        samples = []
        for _ in range(15):
            start = time.perf_counter()
            self.assertEqual(len(index.search('alpha number 7', limit=3)), 3)
            samples.append(time.perf_counter() - start)
        self.assertLess(sorted(samples)[len(samples) // 2], 0.010)


class RecallQueryTests(RecallFixture):
    def test_builder(self):
        self.assertEqual(_build_fts_query('budget "Q3'), '"budget"* "Q3"*')
        for empty in ('', '   ', '"*()^:-', '\0', None):
            self.assertEqual(_build_fts_query(empty), '')

    def test_adversarial_queries_never_raise(self):
        self.write('Documents/a.md', 'alpha')
        index = self.fill(self.index())
        for query in ('unclosed "quote', "it's", 'NEAR/3 * (AND OR NOT) : ^ -', 'title:alpha', '{title body}: x',
                      "'; DROP TABLE docs; --", '" OR 1=1 --', 'a\0b', '\ud800', '😀', 'x² ② ह\u094d',
                      '\u0301', '-- /* */ ; %', 'alpha* + beta', 'x' * 10240, 'word ' * 2048, '"' * 10240):
            for wrapped in (query, f'alpha {query}'):
                with self.subTest(query=wrapped[:40]):
                    self.assertIsInstance(index.search(wrapped, refresh=False), list)
        self.assertEqual(len(index.search('alpha', refresh=False)), 1)


class RecallScopeTests(RecallFixture):
    def test_roots_limit_files_but_not_app_stores(self):
        self.write('Documents/Project/in.md', 'turbine')
        self.write('Documents/Project-other/out.md', 'turbine')
        self.write('Documents/out.pdf', _build_test_pdf(['turbine']))
        self.write_recording()
        index = self.fill(self.index())

        def titles(**options):
            return {hit['title'] for hit in index.search('turbine', limit=20, **options)}

        project = self.home / 'Documents/Project'
        self.assertEqual(titles(allowed_roots=[project]), {'in.md', 'Design Review'})
        self.assertEqual(titles(allowed_roots=[project], allow_app_stores=False), {'in.md'})
        self.assertEqual(titles(allowed_roots=[]), {'Design Review'})
        self.assertEqual(titles(allowed_roots=[self.home]),
                         {'in.md', 'out.md', 'out.pdf', 'Design Review'})
        self.assertEqual(titles(kinds=['pdf']), {'out.pdf'})

    def test_replacing_a_file_with_an_escaping_link_hides_it(self):
        note = self.write('Documents/Project/in.md', 'turbine')
        outside = self.write('Documents/out.md', 'other')
        index = self.fill(self.index())
        note.unlink()
        note.symlink_to(outside)
        self.assertEqual(index.search('turbine', allowed_roots=[note.parent], refresh=False), [])

    def test_credentials_hidden_and_binary_files_are_never_indexed(self):
        outside = self.base / 'outside.md'
        outside.write_text('zephyr')
        key = self.write('.ssh/id_rsa', 'zephyr')
        for path in ('Documents/.env', 'Documents/.env.local.txt', 'Documents/.hidden/a.md',
                     'Documents/keyrings/a.txt', 'Documents/password-store/a.txt', 'Documents/id_rsa.txt',
                     '.aws/a.txt', '.config/gcloud/a.txt', '.netrc'):
            self.write(path, 'zephyr')
        self.write('Documents/binary.txt', b'zephyr\0\1')
        (self.home / 'Documents/key.txt').symlink_to(key)
        (self.home / 'Documents/escape.md').symlink_to(outside)
        os.mkfifo(self.home / 'Documents/pipe.txt')
        index = self.fill(self.index())
        for safe_mode in (True, False):
            self.assertEqual(index.search('zephyr', allowed_roots=[self.home], safe_mode=safe_mode), [])


class RecallActionsTests(RecallFixture):
    def broker(self, personal=True):
        self.opened = []
        desktop = SimpleNamespace(open=lambda app, args=None: self.opened.append((app, args)))
        # Exercise the real activation path the Assistant chips use.
        desktop.assistant = AssistantBroker(
            desktop, runtime_dir=self.run_dir, home_dir=self.home, personal=False)
        self.addCleanup(desktop.assistant.shutdown)
        self.enterContext(patch('actions_broker.GLib', None))
        self.enterContext(patch('assistant_broker.GLib', None))
        broker = ActionsBroker(desktop, Path('/'), self.run_dir, '', personal)
        self.addCleanup(broker.shutdown)
        return broker

    def settle(self, broker):
        """An app is asked on a thread. A later choice would drop one that is still on its way."""
        from gi.repository import GLib
        until = time.monotonic() + 5
        while broker.opening.busy:
            self.assertLess(time.monotonic(), until, 'Timed out')
            GLib.MainContext.default().iteration(False)
            time.sleep(.002)

    def test_rows_open_their_target(self):
        pdf = self.write('Documents/report.pdf', _build_test_pdf(['Intro', 'Turbine tolerances']))
        note = self.write('Documents/todo.md', 'turbine order')
        self.write_recording()
        broker = self.broker()
        rows = broker.recall_actions('turbine')
        self.assertEqual(len(rows), 3)
        self.assertTrue(all(row['id'].startswith(RECALL_PREFIX) and row['location'] == 'local' for row in rows))
        providers = {row['label']: row['provider'] for row in rows}
        self.assertTrue(providers['Open “report.pdf”'].startswith('Recall · Preview · Page 2 — [Page 2] '))
        self.assertTrue(providers['Open “Design Review”'].startswith('Recall · Recorder · 00:19 — '))
        self.assertTrue(providers['Open “todo.md”'].startswith('Recall · Editor — '))
        for with_assistant in (True, False):
            self.opened.clear()
            if not with_assistant:
                broker.desktop.assistant = None
            for row in broker.recall_actions('turbine'):
                broker.recall_actions('turbine')
                broker._handle_message({'op': 'invoke_command', 'id': row['id'], 'group': 'Recall'})
                self.settle(broker)
            self.assertCountEqual(self.opened, [
                ('Preview', ['-Document', str(pdf), '-Page', '2']),
                ('Editor', [str(note)]),
                ('Recorder', ['-SelectRecording', 'rec-7', '-SeekSeconds', '19.40'])])
        broker._handle_message({'op': 'invoke_command', 'id': RECALL_PREFIX + 'unknown', 'group': 'Recall'})
        self.assertEqual(len(self.opened), 3)

    def test_live_notes_run_on_workers_and_recheck_sharing_at_open(self):
        self.enterContext(patch.dict(os.environ, XDG_DATA_HOME=str(self.home / 'data')))
        settings = self.write('.local/state/lumenstep/ambient.json',
                              json.dumps(dict(ambient.OFF, enabled=True, notes=True)))
        settings.chmod(0o600)
        broker = self.broker()
        errors, requests = [], []
        broker.desktop.settings = SimpleNamespace(error=errors.append)
        shared = [dict(id='canvas-1', title='Turbine\nhttps://example.org/a?token=secret',
                       revision='v1', collections=['Private collection'])]

        def request(argv, *, input, timeout, **kwargs):
            payload = json.loads(input)
            requests.append((payload, threading.current_thread(), timeout))
            if payload['action'] == 'search':
                data = dict(ok=True, notes=shared)
            else:
                data = dict(ok=True) if shared else dict(ok=False, error='Sharing stopped.')
            return SimpleNamespace(returncode=0, stdout=json.dumps(data).encode())

        self.enterContext(patch.object(recall.notes_mcp, 'installed', return_value=True))
        self.enterContext(patch('notes_mcp.subprocess.run', side_effect=request))
        for revoke in (False, True):
            ours, theirs = socket.socketpair()
            self.addCleanup(theirs.close)
            theirs.settimeout(5)
            broker.channel = ours
            broker._handle_message(dict(op='recall_query', query='find my notes about turbine', seq=1))
            with theirs.makefile() as stream:
                row, = json.loads(stream.readline())['items']
            self.assertEqual((row['label'], row['provider']),
                             ('Open “Turbine https://example.org/a”', 'Recall · Notes'))
            self.assertNotIn('Turbine', str(broker.recall_targets))
            self.assertNotIn('canvas-1', str(row))
            if revoke:
                shared.clear()
            broker._handle_message(dict(op='invoke_command', id=row['id'], group='Recall'))
            self.settle(broker)
            self.assertEqual(errors, ['Sharing stopped.'] if revoke else [])
            self.assertEqual(broker.recall_targets, {})
        self.assertEqual([p for p, _, _ in requests], [
            dict(action='search', query='turbine', agent=True), dict(action='open', id='canvas-1', agent=True)] * 2)
        self.assertTrue(all(worker != threading.current_thread() for _, worker, _ in requests))
        self.assertLessEqual(requests[0][2], 0.1)
        self.assertFalse(broker.recall_actions('turbine'))
        self.assertFalse(self.opened or broker._recall_index.db_path.exists())

    def seed_records(self):
        self.write('GNUstep/Library/LumenCalendar/Stores/Work.ics',
                   'BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:ev-1\nSUMMARY:Turbine review\n'
                   'DTSTART:20261224T143000\nEND:VEVENT\nEND:VCALENDAR\n')
        self.write('GNUstep/Library/LumenContacts/AddressBook.plist', plistlib.dumps({'version': 1, 'people': [
            {'UID': 'c2', 'FirstName': 'Grace', 'LastName': 'Lin', 'JobTitle': 'Turbine surveyor'}]}))
        self.write('Mailboxes/Inbox', 'From a@example.invalid Mon Dec 14 10:00:00 2026\nSubject: Turbine quote\n\nHi\n')

    def test_records_open_exactly(self):
        self.seed_records()
        broker = self.broker()
        launches = [('Calendar', ['-SelectEvent', 'ev-1', '-SelectDate', '2026-12-24']),
                    ('Contacts', ['-SelectContact', 'c2']), ('Mail', ['-SelectMessage', 'mbox:Inbox:0'])]

        def invoke():
            self.opened.clear()
            for row in broker.recall_actions('turbine') or rows:
                broker.recall_actions('turbine')  # Invoking a row closes Actions.
                broker._handle_message({'op': 'invoke_command', 'id': row['id'], 'group': 'Recall'})
                self.settle(broker)

        rows = broker.recall_actions('turbine')
        self.assertEqual(len(rows), 3)
        invoke()
        self.assertCountEqual(self.opened, launches)
        # A running application selects the record itself.
        calls, answer = [], {'ok': True}
        broker.desktop.mcp = SimpleNamespace(
            _dbus_app_mcp_perform=lambda app, operation, args: calls.append((app, operation, args)) or answer)
        invoke()
        self.assertEqual(self.opened, [])
        self.assertCountEqual(calls, [
            ('org.lumenstep.calendar', 'open_event', {'event_id': 'ev-1', 'query': 'Turbine review', 'date': '2026-12-24'}),
            ('org.lumenstep.contacts', 'open_contact', {'contact_id': 'c2', 'query': 'Grace Lin'}),
            ('org.lumenstep.mail', 'open_message', {'message_id': 'mbox:Inbox:0', 'query': 'Turbine quote'})])
        answer = None
        invoke()
        self.assertCountEqual(self.opened, launches)
        self.lock()
        invoke()
        self.assertEqual(self.opened, [])

    def test_deep_link_errors(self):
        opened = []
        desktop = SimpleNamespace(open=lambda app, args=None: opened.append((app, args)), mcp=SimpleNamespace(
            _dbus_app_mcp_perform=lambda *_args: {'ok': False, 'error': 'Event not found.'}))
        chip = recall.event_outcome('gone', 'Old review', 'Calendar · 2026-12-24 14:30')
        lock = self.run_dir / 'locked'
        result = recall.activate_deep_link_outcome(chip, desktop=desktop, lock_path=lock)
        self.assertEqual((result['ok'], result['error'], opened), (False, 'Event not found.', [('Calendar', [])]))
        opened.clear()
        for bad in ({'action': 'open_editor'}, {'action': 'open_mail'}, {}):
            self.assertFalse(recall.activate_deep_link_outcome(bad, desktop=desktop, lock_path=lock)['ok'])
        self.assertFalse(recall.activate_deep_link_outcome(chip, lock_path=lock)['ok'])
        lock.touch()
        self.assertIn('locked', recall.activate_deep_link_outcome(chip, desktop=desktop, lock_path=lock)['error'])
        self.assertEqual(opened, [])

    def test_gates(self):
        self.write('Documents/a.md', 'turbine')
        broker = self.broker()
        self.assertEqual(broker.recall_actions(' t u '), [])
        self.assertEqual(len(broker.recall_actions('tur')), 1)
        broker.selection_meta = {'protected': True}
        self.assertEqual(broker.recall_actions('turbine'), [])
        broker.selection_meta = {}
        self.lock()
        self.assertEqual(broker.recall_actions('turbine'), [])
        (self.run_dir / 'locked').unlink()
        preview = self.broker(personal=False)
        self.assertEqual(preview.recall_actions('turbine'), [])
        self.assertIsNone(preview._recall_index)

    def test_ipc_reply_carries_the_sequence_and_stops_on_dismiss(self):
        self.write('Documents/a.md', 'turbine')
        broker = self.broker()
        ours, theirs = socket.socketpair()
        self.addCleanup(theirs.close)
        theirs.settimeout(5)
        broker.channel = ours
        broker._handle_message({'op': 'recall_query', 'query': 'turbine', 'seq': 4})
        reply = json.loads(theirs.makefile().readline())
        self.assertEqual((reply['op'], reply['seq'], len(reply['items'])), ('recall_results', 4, 1))
        self.assertIn(reply['items'][0]['id'], broker.recall_targets)
        stale = broker._recall_epoch
        broker._handle_message({'op': 'recall_query', 'query': 'unmatched', 'seq': 5})
        broker._deliver_recall('turbine', 4, stale, reply['items'], {'x': {}})
        self.assertEqual(broker.recall_targets, {})
        with theirs.makefile() as stream:
            current = json.loads(stream.readline())
        self.assertEqual((current['seq'], current['items']), (5, []))
        stale = broker._recall_epoch
        broker.dismiss()
        broker._deliver_recall('turbine', 5, stale, reply['items'], {'x': {}})
        self.assertEqual(broker.recall_targets, {})


class DesktopSearchToolTests(RecallFixture):
    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(lumen_mcp, 'GLib', None))
        self.controller = MCPController(
            None, runtime_dir=self.run_dir, pref_path=self.home / 'mcp.json', home_dir=self.home, personal=True)
        self.addCleanup(self.controller.shutdown)
        self.controller.set_enabled(True)
        self.outcomes, self.folders, self.mode = [], [], 'safe'
        self.token = self.controller.register_session(
            thread_id='t1', mode_getter=lambda: self.mode, folders_getter=lambda: self.folders,
            outcome_recorder=self.outcomes.append)

    def call(self, **args):
        return self.controller.execute_tool('desktop_search', args, session_token=self.token)

    def test_scope_outcomes_and_validation(self):
        self.assertEqual(TOOL_BY_NAME['desktop_search']['tier'], TIER_READ)
        pdf = self.write('Documents/Project/report.pdf', _build_test_pdf(['Intro', 'Turbine']))
        self.write('Documents/private.md', 'turbine')
        self.write_recording()
        self.assertEqual([hit['kind'] for hit in self.call(query='turbine')['results']], ['recording'])
        self.outcomes.clear()
        self.folders = [str(pdf.parent)]
        result = self.call(query='turbine', limit=99)
        self.assertTrue(result['complete'])
        self.assertEqual({hit['kind'] for hit in result['results']}, {'recording', 'pdf'})
        chips = {chip['label']: chip for chip in self.outcomes}
        self.assertEqual((chips['Open p. 2 in Preview']['path'], chips['Open p. 2 in Preview']['page']), (str(pdf), 2))
        self.assertEqual(chips['Open in Recorder']['seek_seconds'], 19.4)
        self.assertEqual(len(self.call(query='turbine', limit=0)['results']), 1)
        self.mode = 'full_access'
        self.assertEqual(len(self.call(query='turbine')['results']), 3)
        for bad in ({'query': ' '}, {'query': 'x', 'kinds': ['shell']}, {'query': 'x', 'kinds': 'note'}):
            with self.assertRaises(ValueError):
                self.call(**bad)

    def test_lock_and_read_tier_gate(self):
        self.controller.set_tier_read(False)
        with self.assertRaises(PermissionError):
            self.call(query='turbine')
        self.controller.set_tier_read(True)
        self.lock()
        with self.assertRaises(PermissionError):
            self.call(query='turbine')

    def test_chips_are_deduplicated_and_capped(self):
        def event(number):
            return {'kind': 'event', 'title': str(number), 'app': 'Calendar'}
        notes = [{'kind': 'note', 'title': f'{n}.md', 'path': f'/{n}.md', 'app': 'Editor'} for n in range(4)]
        chips = outcomes_for_mcp_tool('desktop_search', {}, {'ok': True, 'results': [event(1), event(2), *notes]})
        self.assertEqual([chip['label'] for chip in chips],
                         ['Open 1 in Calendar', 'Open 2 in Calendar', 'Open 0.md in Editor'])
        # Two hits for one record make one chip, also when their dates differ.
        same = [{**event(1), 'item_id': 'uid-1', 'subtitle': f'Calendar · 2026-12-2{day} 09:00'} for day in (4, 5)]
        chips = outcomes_for_mcp_tool('desktop_search', {}, {'ok': True, 'results': same})
        self.assertEqual([(chip['event_id'], chip['date']) for chip in chips], [('uid-1', '2026-12-24')])
        mail = [{'kind': 'mail', 'title': f'Subject {n}', 'item_id': f'mbox:Inbox:{n}', 'app': 'Mail'} for n in range(2)]
        self.assertEqual([chip['label'] for chip in outcomes_for_mcp_tool('desktop_search', {}, {'results': mail})],
                         ['Open Subject 0 in Mail', 'Open Subject 1 in Mail'])

    def test_concurrent_indexes_share_one_database(self):
        for number in range(40):
            self.write(f'Documents/{number}.md', 'turbine')
        errors = []

        def search():
            index = RecallIndex(home_dir=self.home, runtime_dir=self.run_dir, personal=True)
            try:
                for _ in range(5):
                    index.refresh()
                    index.search('turbine')
            except Exception as exc:
                errors.append(exc)
            finally:
                index.close()

        threads = [threading.Thread(target=search) for _ in range(3)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(errors, [])


if __name__ == '__main__':
    unittest.main()
