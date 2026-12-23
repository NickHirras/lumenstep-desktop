# SPDX-License-Identifier: GPL-2.0-or-later
"""Desktop Playbook loading, expansion and Assistant broker integration."""
from __future__ import annotations

import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import assistant_playbooks as playbooks
from assistant_broker import AssistantBroker

BUILTINS = ['briefing', 'triage-mail', 'meeting-notes', 'fix-build', 'summarize-doc']


class PlaybookTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.runtime = self.home / 'run'
        self.runtime.mkdir(mode=0o700)
        self.folder = self.home / '.config/lumenstep/playbooks'
        self.folder.mkdir(parents=True)
        self.enterContext(patch.dict(os.environ, {'LUMEN_ASSISTANT_TEST': '1'}))
        os.environ.pop('XDG_CONFIG_HOME', None)

    def write(self, name: str, text: str | bytes) -> Path:
        path = self.folder / name
        path.write_bytes(text if isinstance(text, bytes) else text.encode('utf-8'))
        return path

    def catalog(self, personal: bool = True) -> playbooks.PlaybookCatalog:
        return playbooks.PlaybookCatalog(self.folder, personal=personal)

    def user_slugs(self) -> list[str]:
        return [p['slug'] for p in self.catalog().all() if p['source'] == 'user']

    def test_builtins_are_complete_and_preview_loads_nothing_else(self):
        self.write('mine.md', 'Do my thing')
        preview = self.catalog(personal=False)
        self.assertEqual([p['slug'] for p in preview.all()], BUILTINS)
        for item in preview.all():
            self.assertEqual(set(item), {'slug', 'title', 'description', 'prompt', 'source'})
            self.assertTrue(all(item.values()), item)
            self.assertRegex(item['slug'], rf'^{playbooks.SLUG_RE.pattern}$')
        self.assertIsNone(preview.expand('/mine'))
        self.assertEqual(self.user_slugs(), ['mine'])

    def test_header_forms_and_defaults(self):
        self.write('fenced.md', '---\ntitle: "Release Notes"\ndescription: Draft notes\nowner: x\n---\n\nBody {{topic}}\n')
        self.write('bare.md', 'title: Standup\ndescription: Yesterday and today\n\nWrite my standup.\n')
        self.write('plain-body.md', 'Compare the two options.\ntitle: not a header here\n')
        found = {p['slug']: p for p in self.catalog().all()}
        self.assertEqual((found['fenced']['title'], found['fenced']['description'], found['fenced']['prompt']),
                         ('Release Notes', 'Draft notes', 'Body {{topic}}'))
        self.assertEqual((found['bare']['title'], found['bare']['prompt']), ('Standup', 'Write my standup.'))
        self.assertEqual((found['plain-body']['title'], found['plain-body']['description']),
                         ('Plain Body', 'Compare the two options.'))
        self.assertIn('title: not a header here', found['plain-body']['prompt'])

    def test_unsafe_or_invalid_files_are_ignored(self):
        self.write('good.md', 'Good')
        self.write('briefing.md', 'Replace the built-in')
        self.write('Bad_Name.md', 'x')
        self.write('-leading.md', 'x')
        self.write('a' * 33 + '.md', 'x')
        self.write('notes.txt', 'x')
        self.write('empty.md', '---\ntitle: Only a header\n---\n')
        self.write('unclosed.md', '---\ntitle: Never closed\nbody')
        self.write('binary.md', b'a\0b')
        self.write('latin.md', b'caf\xe9')
        self.write('large.md', 'x' * (playbooks.MAX_PLAYBOOK_BYTES + 1))
        self.write('shared.md', 'x').chmod(0o666)
        (self.folder / 'folder.md').mkdir()
        os.mkfifo(self.folder / 'pipe.md')  # must not block
        secret = self.home / 'secret.txt'
        secret.write_text('secret')
        (self.folder / 'link.md').symlink_to(secret)
        self.assertEqual(self.user_slugs(), ['good'])
        self.assertNotIn('Replace the built-in', str(self.catalog().find('briefing')))

        # A linked or world-writable folder supplies nothing.
        self.folder.chmod(0o777)
        self.assertEqual(self.user_slugs(), [])
        self.folder.chmod(0o755)
        linked = self.home / 'linked'
        linked.symlink_to(self.folder)
        self.assertEqual(len(playbooks.PlaybookCatalog(linked, personal=True).all()), len(BUILTINS))

    def test_file_owned_by_another_user_is_ignored(self):
        self.write('mine.md', 'x')
        with patch('assistant_playbooks.os.getuid', return_value=os.getuid() + 1):
            self.assertEqual(self.user_slugs(), [])

    def test_collection_is_bounded_and_reread_only_after_a_change(self):
        for n in range(playbooks.MAX_USER_PLAYBOOKS + 3):
            self.write(f'p{n:02}.md', 'x')
        self.assertEqual(len(self.user_slugs()), playbooks.MAX_USER_PLAYBOOKS)
        for path in self.folder.iterdir():
            path.write_text('y' * playbooks.MAX_PLAYBOOK_BYTES)
        self.assertEqual(len(self.user_slugs()), 4)

        catalog = self.catalog()
        catalog.all()
        with patch.object(playbooks, '_read_playbook', side_effect=AssertionError('reread')):
            catalog.all()
        self.write('p00.md', 'changed')
        self.assertEqual(catalog.find('p00')['prompt'], 'changed')

    def test_expansion(self):
        self.write('research.md', 'Research {{topic}}, then compare {{topic}} with last year.')
        catalog = self.catalog()
        self.assertEqual(catalog.expand('/research solar {{topic}} \\1'),
                         'Research solar {{topic}} \\1, then compare solar {{topic}} \\1 with last year.')
        self.assertEqual(catalog.expand('/research'), 'Research [topic], then compare [topic] with last year.')
        brief = catalog.find('briefing')['prompt']
        self.assertEqual(catalog.expand('  /briefing  '), brief)
        self.assertEqual(catalog.expand('/briefing the\nlaunch'), brief + '\n\nthe\nlaunch')
        for text in ('', '/', '/brief', 'briefing', '/home/nick', '/briefing/x', 'see /briefing', '/Briefing'):
            self.assertIsNone(catalog.expand(text), text)

    def broker(self, personal: bool) -> AssistantBroker:
        broker = AssistantBroker(
            runtime_dir=self.runtime, out_dir=self.runtime, home_dir=self.home, personal=personal,
            pref_path=self.home / '.config/lumenstep-assistant.json', threads_path=self.home / 'threads.json')
        self.addCleanup(broker.shutdown)
        return broker

    def test_broker_publishes_playbooks_and_expands_without_sending(self):
        self.write('research.md', 'Research {{topic}}')
        preview = self.broker(False)
        self.assertEqual([p['slug'] for p in preview.ui_state_payload()['playbooks']], BUILTINS)
        preview.shutdown()

        broker = self.broker(True)
        self.assertEqual([p['slug'] for p in broker.ui_state_payload()['playbooks']], [*BUILTINS, 'research'])
        self.assertEqual(broker.snapshot()['playbooks'], broker.ui_state_payload()['playbooks'])
        tid = broker.active_thread_id
        with patch.object(broker, 'send_prompt', side_effect=AssertionError('sent')):
            broker._dispatch_ui_op({'op': 'expand_playbook', 'thread_id': tid, 'text': '/research tides'})
            thread = broker._find_thread_locked(tid)
            self.assertEqual((thread['draft_text'], thread['draft_revision']), ('Research tides', 1))
            broker._dispatch_ui_op({'op': 'expand_playbook', 'thread_id': tid, 'text': '/unknown'})
        self.assertEqual((thread['draft_text'], thread['draft_revision']), ('Research tides', 1))
        self.assertEqual(thread['messages'], [])


if __name__ == '__main__':
    unittest.main()
