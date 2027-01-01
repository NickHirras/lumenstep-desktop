# SPDX-License-Identifier: GPL-2.0-or-later
"""Consent, resource use and cross-client Recall behavior in a disposable home."""
import json
import os
from pathlib import Path
import sqlite3
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import ambient
import local_runtime
import recall
import recent_history
from test_recall import RecallFixture


class AmbientTests(RecallFixture):
    def setUp(self):
        super().setUp()
        self.control = ambient.Ambient(True, self.run_dir)
        self.addCleanup(self.control.shutdown)
        self.reader = self.index()
        self.settings = self.state / 'lumenstep/ambient.json'
        self.enterContext(patch.dict(os.environ, XDG_DATA_HOME=str(self.home / '.local/share')))

    def finish(self):
        for _ in range(20):
            self.control.tick()
            if not self.control.worker:
                return
            self.control.worker.join(2)
        self.fail('Background work did not settle')

    def enable(self, *features):
        self.control.change('enabled', True)
        self.control.change('sources', False)
        for key in features:
            self.control.change(key, True)
        self.finish()

    def cached_text(self):
        return b''.join(p.read_bytes() for p in self.settings.parent.glob('recall.sqlite3*'))

    def test_shared_notes_require_an_independent_grant_and_never_enter_the_index(self):
        def search():
            return self.reader.search_actions('turbine', limit=3)

        result = dict(notes=[dict(id='drawing', title='Private sketch')])
        with patch.object(recall.notes_mcp, 'dispatch', return_value=result) as call:
            self.assertFalse(search())  # Legacy keyword Recall.
            self.enable('documents')
            old = json.loads(self.settings.read_text())
            del old['notes']
            self.settings.write_text(json.dumps(old))
            prefs = ambient.preferences(self.settings.parent)
            self.assertTrue(prefs['documents'])
            self.assertFalse(prefs['notes'])
            self.assertFalse(search())
            self.control.change('notes', True)
            self.assertFalse(self.control.snapshot()['cleanup'])
            self.assertFalse(self.index(personal=False).search_actions('turbine', limit=3))
            self.assertFalse(self.reader.search_actions('find mail about turbine', limit=3))
            self.assertFalse(self.reader.search('turbine', cached_only=True))
            self.assertFalse(self.reader.search('turbine', semantic=False))
            self.fill(self.reader)
            call.assert_not_called()
            hit, = search()
            self.assertEqual(hit['title'], 'Private sketch')
            call.assert_called_once_with('notes_search', {'query': 'turbine'}, agent=True, timeout=0.1)
            call.reset_mock()
            for marker in ('locked', 'sharing', 'presenting'):
                flag = self.run_dir / marker
                flag.touch()
                with self.assertRaises(PermissionError):
                    search()
                with self.assertRaises(PermissionError):
                    self.reader.open_shared_note(hit)
                flag.unlink()
            self.control.change('paused', True)
            self.assertFalse(search())
            self.assertFalse(self.reader.open_shared_note(hit)['ok'])
            self.control.change('paused', False)
            self.assertFalse(self.reader.open_shared_note(hit)['ok'])
            self.control.change('notes', False)
            self.assertFalse(search())
            call.assert_not_called()
            self.assertNotIn(b'Private sketch', self.cached_text())

    def test_live_notes_exclusions_revocation_and_failure(self):
        self.write('Documents/a.md', 'turbine')
        self.enable('documents', 'notes')

        def revoke(*args, **kw):
            self.control.change('notes', False)
            return dict(notes=[dict(id='drawing', title='Revoked')])

        with patch.object(recall.notes_mcp, 'dispatch', side_effect=revoke):
            self.assertFalse(self.reader.search_actions('turbine', limit=3))
        self.control.change('notes', True)
        with patch.object(recall.notes_mcp, 'dispatch', side_effect=RuntimeError('timeout')) as call:
            hit, = self.reader.search_actions('turbine', limit=3)
            self.assertEqual(hit['title'], 'a.md')
            call.assert_called_once()
            call.reset_mock()
            folder = self.home / '.local/share/lumenstep/notes'
            folder.mkdir(parents=True)
            self.assertTrue(recent_history.set_recent_preferences(
                dict(recent_history.recent_preferences(), excluded=[str(folder)])))
            self.assertEqual(self.reader.search_actions('turbine', limit=3), [hit])
            call.assert_not_called()

    def test_consent_and_erasure_across_live_readers_and_restart(self):
        self.write('Documents/journey.md', 'Hotel and airline tickets for Sequoia.')
        self.write_recording()
        self.assertFalse(self.control.allowed('notifications'))
        self.control.tick()
        self.assertFalse(self.settings.exists() or self.reader.db_path.exists())
        self.assertEqual(self.reader.search('vacation'), [])
        self.assertTrue(self.reader.search('turbine'))
        self.control.change('enabled', True)
        snap = self.control.snapshot()
        for src in ambient.SOURCES:
            self.assertTrue(snap[src], src)
        for opt_in in ('notes', 'background', 'notifications', 'writing', 'meetings'):
            self.assertFalse(snap[opt_in], opt_in)
        self.assertFalse(self.reader.search('turbine', cached_only=True))
        self.assertTrue(ambient.preferences(self.settings.parent)['cleanup'])
        self.finish()
        self.assertNotIn(b'turbine', self.cached_text())
        # Pre-enabled standard sources work right away after the legacy cache clears.
        self.assertTrue(self.reader.search('Sequoia'))
        self.control.change('sources', False)
        self.finish()
        self.assertFalse(any(self.control.snapshot()[s] for s in ambient.ALL_SOURCES))
        self.assertFalse(self.reader.search('Sequoia'))
        self.control.change('sources', True)
        self.assertTrue(all(self.control.snapshot()[s] for s in ambient.ALL_SOURCES))
        self.control.change('local_tools', True)
        self.assertTrue(self.control.allowed('writing') and self.control.allowed('meetings'))
        self.control.change('local_tools', False)
        self.assertFalse(self.control.allowed('writing') or self.control.allowed('meetings'))
        self.enable('documents')
        self.assertEqual(self.settings.stat().st_mode & 0o777, 0o600)
        self.assertFalse(self.reader.search('turbine'))
        self.assertNotIn(b'turbine', self.cached_text())
        hit, = self.reader.search('Find my notes about a vacation')
        self.assertEqual(hit['category'], 'Travel')
        self.assertIn('Documents/Travel', hit['suggestion'])
        self.assertFalse((self.home / 'Documents/Travel').exists())
        self.assertEqual(self.reader.search('show me emails about a trip'), [])
        self.assertFalse(self.reader.search('hotel', allowed_roots=[]))
        self.assertFalse(self.reader.search('vacation', semantic=False))
        self.assertNotIn('category', self.reader.search('hotel', semantic=False)[0])
        self.assertIn(b'Sequoia', self.cached_text())
        self.control.change('paused', 1)
        self.assertFalse(self.reader.search('hotel', cached_only=True))
        self.assertIn(b'Sequoia', self.cached_text())
        self.control.change('paused', 0)
        self.assertTrue(self.reader.search('vacation', cached_only=True))
        self.control.change('clear', None)
        self.assertFalse(self.reader.search('hotel'))
        # Quit before the cleanup starts. The pending deletion must survive.
        self.control.shutdown()
        self.control = ambient.Ambient(True, self.run_dir)
        self.addCleanup(self.control.shutdown)
        self.finish()
        self.assertNotIn(b'Sequoia', self.cached_text())
        self.assertTrue(self.control.snapshot()['paused'])
        self.control.change('paused', False)
        # A live reader that missed both the clear and the pause must refresh too.
        self.assertTrue(self.reader.search('Sequoia'))
        self.control.change('enabled', False)
        self.finish()
        self.assertFalse(self.control.snapshot()['documents'])
        self.assertNotIn(b'Sequoia', self.cached_text())
        self.assertFalse(self.index().search('airline'))

    def test_exclusions_symlinks_and_secrets(self):
        self.enable('documents')
        hidden = self.write('Documents/Personal/diary.md', 'needleword')
        self.write('Documents/bank-passwords.md', 'credentialword')
        self.write('LumenStep/other.md', 'outofscope')
        self.write('Documents/safe.md', 'happyword')
        (self.docs / 'alias.md').symlink_to(hidden)
        self.assertTrue(self.reader.search('needleword'))
        self.assertTrue(recent_history.set_recent_preferences(
            dict(recent_history.recent_preferences(), excluded=[str(hidden.parent)])))
        self.assertFalse(self.reader.search('needleword', cached_only=True))
        self.control.exclusions_changed()
        self.finish()
        self.assertTrue(self.index().search('happyword'))
        for word in (b'needleword', b'credentialword', b'outofscope'):
            self.assertNotIn(word, self.cached_text())

    def test_local_mail_and_contacts_never_read_the_shared_account_cache(self):
        db = self.home / '.local/share/lumenstep/library/sample/library.sqlite'
        db.parent.mkdir(parents=True)
        with sqlite3.connect(db) as conn:
            conn.execute('CREATE TABLE pages(source TEXT, reply TEXT)')
            conn.execute('INSERT INTO pages VALUES(?, ?)', ('a9b8c7', json.dumps(
                dict(rows=[dict(title='HiddenAccountPage', id='test')]))))
        conn.close()
        self.write('GNUstep/Library/LumenContacts/AddressBook.vcf',
                   'BEGIN:VCARD\nUID:c1\nFN:Octavian\nEND:VCARD\n')
        self.write('.local/state/lumenstep/mail/drafts/draft-1.json',
                   json.dumps(dict(id='1', subject='Zirconium', body='Sample message')))
        self.enable('contact')
        self.assertTrue(self.reader.search('find the contact Octavian'))
        self.assertNotIn(b'Zirconium', self.cached_text())
        self.control.change('contact', False)
        self.control.change('mail', True)
        self.finish()
        self.assertTrue(self.index().search('show my emails about Zirconium'))
        self.assertNotIn(b'Octavian', self.cached_text())
        self.assertNotIn(b'HiddenAccountPage', self.cached_text())

    def test_unattended_indexing_requires_power_resources_and_a_source(self):
        self.write_recording()
        self.enable('recording')
        self.control.power_ok = True
        self.finish()
        self.assertFalse(self.reader.db_path.exists())
        self.control.change('background', True)
        self.control.power_ok = False
        self.finish()
        self.assertIn('AC power', self.control.status)
        self.control.power_ok = True
        with patch.object(local_runtime, '_free_ram', return_value=512):
            self.finish()
        self.assertIn('resources', self.control.status)
        self.assertFalse(self.reader.db_path.exists())
        with patch.object(local_runtime, '_free_ram', return_value=4096):
            for guard in (patch.object(local_runtime, '_idle', 0), local_runtime._gate,
                          patch('local_models.performance', return_value='battery')):
                self.control.next_run = 0
                with guard:
                    self.finish()
                self.assertEqual(self.control.result, 'deferred')
                self.assertFalse(self.reader.db_path.exists())
        self.control.next_run = 0
        self.control.private = lambda: True
        self.finish()
        self.assertFalse(self.reader.db_path.exists())
        self.control.private = lambda: False
        with patch.object(local_runtime, '_free_ram', return_value=4096):
            self.finish()
        self.assertIn('complete', self.control.status)
        hit, = self.reader.search('find the recording about turbine', cached_only=True)
        self.assertEqual(hit['seek_seconds'], 19.4)
        self.assertFalse(self.control.tick())
        self.assertIsNone(self.control.worker)

    def test_failed_cleanup_blocks_reads_until_retry(self):
        self.write('Documents/pending.md', 'pendingsecret')
        self.enable('documents')
        self.assertTrue(self.reader.search('pendingsecret'))
        self.control.change('documents', False)
        with patch.object(recall.RecallIndex, 'erase', side_effect=PermissionError):
            self.finish()
        self.assertIn('Retrying', self.control.status)
        self.assertTrue(self.control.snapshot()['cleanup'])
        self.assertFalse(self.reader.search('pendingsecret', cached_only=True))
        self.control.next_run = 0
        self.finish()
        self.assertFalse(self.control.snapshot()['cleanup'])
        self.assertNotIn(b'pendingsecret', self.cached_text())

    def test_lock_or_revocation_during_parse_rolls_back(self):
        self.write('Documents/test.md', 'uncommittedword')
        self.enable('documents', 'writing')
        for cancel in (self.lock, lambda: self.control.change('paused', True)):
            def interrupt(*args):
                cancel()
                return recall._parse_note(*args)
            with patch.dict(recall._PARSERS, note=interrupt), self.assertRaises(PermissionError):
                self.reader.refresh()
            self.assertFalse(self.control.allowed('writing'))
            self.assertNotIn(b'uncommittedword', self.cached_text())
            (self.run_dir / 'locked').unlink(missing_ok=True)
        self.control.change('paused', False)
        self.assertTrue(self.reader.search('uncommittedword'))

    def test_fail_closed_and_preview(self):
        preview = ambient.Ambient(False, self.run_dir)
        with self.assertRaises(PermissionError):
            preview.change('enabled', True)
        self.assertEqual(preview.snapshot(), {})
        self.assertFalse(preview.tick() or self.settings.exists())
        self.enable('documents', 'meetings')
        self.write('Documents/letter.md', 'Confidential')
        self.assertTrue(self.reader.search('confidential'))
        (self.run_dir / 'sharing').touch()
        with self.assertRaises(PermissionError):
            self.reader.search('confidential', cached_only=True)
        (self.run_dir / 'sharing').unlink()
        self.settings.write_text('{"enabled":"true"}')
        self.assertFalse(self.reader.search('confidential', cached_only=True))
        self.assertFalse(ambient.Ambient(True, self.run_dir).allowed('meetings'))
