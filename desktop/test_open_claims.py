# SPDX-License-Identifier: GPL-2.0-or-later
"""When the shell asks lumen-open to rewrite its hidden entry, and what it never shows of it."""
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from gi.repository import Gio, GLib

from open_claims import Claims, ENTRY


def settle(milliseconds=120):
    loop = GLib.MainLoop()
    GLib.timeout_add(milliseconds, loop.quit)
    loop.run()


class Writer:
    """Stands in for lumen-open: remembers what it was asked and can be left running."""

    def __init__(self):
        self.asked = []
        self.busy = False

    def __call__(self, arguments, **_options):
        self.asked.append(arguments)
        return self

    def poll(self):
        return None if self.busy else 0


class Rewrites(unittest.TestCase):
    def setUp(self):
        self.writer = Writer()
        self.claims = Claims(folder='/run/sample/open', opener='/bin/true', spawn=self.writer, delay=20)

    def test_a_burst_of_changes_is_one_rewrite(self):
        for _change in range(5):
            self.claims.refresh(None)
        self.assertEqual(self.writer.asked, [])
        settle()
        self.assertEqual(self.writer.asked, [['/bin/true', '--claims', '/run/sample/open']])
        # The rewrite is itself a change to the apps: asked once more, and no further.
        self.claims.refresh(None)
        settle()
        self.assertEqual(len(self.writer.asked), 2)
        settle()
        self.assertEqual(len(self.writer.asked), 2)

    def test_a_change_during_a_rewrite_waits_for_it(self):
        self.claims.refresh()
        settle()
        self.writer.busy = True
        self.claims.refresh()
        settle()
        self.assertEqual(len(self.writer.asked), 1)
        self.writer.busy = False
        settle()
        self.assertEqual(len(self.writer.asked), 2)

    def test_nothing_outside_the_installed_session(self):
        # Preview and the nested desktop name no folder, and a computer may lack the opener.
        for claims in (Claims(folder='', opener='/bin/true', spawn=self.writer, delay=20),
                       Claims(folder='/run/sample/open', opener='/nonexistent/lumen-open', spawn=self.writer,
                              delay=20)):
            claims.refresh()
        settle()
        self.assertEqual(self.writer.asked, [])

    def test_an_opener_that_cannot_start_is_tried_again_at_the_next_change(self):
        def refuse(*_arguments, **_options):
            raise OSError('sample')
        claims = Claims(folder='/run/sample/open', opener='/bin/true', spawn=refuse, delay=20)
        claims.refresh()
        settle()
        claims.spawn = self.writer
        claims.refresh()
        settle()
        self.assertEqual(len(self.writer.asked), 1)


class Hidden(unittest.TestCase):
    def test_the_entry_is_no_app_to_show(self):
        # The entry as lumen-open writes it, beside an ordinary app.
        with tempfile.TemporaryDirectory() as folder:
            for name, extra in (('org.lumenstep.open', 'NoDisplay=true\n'), ('org.example.sample', '')):
                with open(os.path.join(folder, f'{name}.desktop'), 'w', encoding='utf-8') as entry:
                    entry.write('[Desktop Entry]\nType=Application\nName=Find an App\nExec=/bin/true -- %f\n'
                                f'{extra}MimeType=application/msword;\n')
            hidden = Gio.DesktopAppInfo.new_from_filename(os.path.join(folder, 'org.lumenstep.open.desktop'))
            shown = Gio.DesktopAppInfo.new_from_filename(os.path.join(folder, 'org.example.sample.desktop'))
            # All Apps and search list what should_show allows (catalog.py), and
            # the Dock's stacks leave NoDisplay out. Default Apps names every app
            # GIO gives for a kind, so it leaves this one out by name.
            from preferences import _should_exclude_choice
            self.assertEqual(hidden.get_id(), ENTRY)
            self.assertFalse(hidden.should_show())
            self.assertTrue(_should_exclude_choice(hidden, {shown.get_id()}))
            self.assertTrue(shown.should_show())
            self.assertFalse(_should_exclude_choice(shown, {shown.get_id()}))

    def test_one_name_in_the_shell_and_in_the_apps(self):
        header = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'kit', 'LumenOpen.h')
        with open(header, encoding='utf-8') as source:
            self.assertIn(f'#define LMOpenerDesktopID "{ENTRY}"', source.read())


if __name__ == '__main__':
    unittest.main()
