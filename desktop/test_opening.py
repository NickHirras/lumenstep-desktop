# SPDX-License-Identifier: GPL-2.0-or-later
"""Opening a search result or a chip in an app that hangs: the desktop goes on, says what it waits for, and gives up."""
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from gi.repository import Gio, GLib

import assistant_broker
from assistant_broker import AssistantBroker
import lumen_mcp
from opening import Opening

MCP = Gio.DBusNodeInfo.new_for_xml('''<node><interface name="org.lumenstep.MCP">
<method name="GetContext"><arg type="s" direction="out"/></method>
<method name="Perform"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="out"/></method>
</interface></node>''').interfaces[0]
TURN = .1       # the longest the desktop may go without turning


class App:
    """An app on the session bus, on a thread of its own. It takes every question and answers when told to."""

    def __init__(self, bus_id):
        self.asked, self.held, self.answers = [], [], True
        self.context = GLib.MainContext()
        self.loop = GLib.MainLoop(self.context)
        ready = threading.Event()

        def run():
            self.context.push_thread_default()
            self.bus = Gio.DBusConnection.new_for_address_sync(
                os.environ['DBUS_SESSION_BUS_ADDRESS'],
                Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
            self.bus.register_object_with_closures2('/' + bus_id.replace('.', '/'), MCP, self.called, None, None)
            self.bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
                               GLib.Variant('(su)', (bus_id, 0)), None, Gio.DBusCallFlags.NONE, -1, None)
            ready.set()
            self.loop.run()
        self.thread = threading.Thread(target=run, daemon=True)
        self.thread.start()
        assert ready.wait(5)

    def called(self, _bus, _sender, _path, _interface, _method, args, call):
        self.asked.append(args.unpack())
        if self.answers:
            self.reply(call)
        else:
            self.held.append(call)

    @staticmethod
    def reply(call):
        call.return_value(GLib.Variant('(s)', (json.dumps({'ok': True}),)))

    def quit(self):
        self.bus.close_sync(None)
        self.context.invoke_full(0, self.loop.quit)
        self.thread.join(5)


class OpeningTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.lock = Path(folder.name) / 'locked'
        self.opened, self.errors, self.said = [], [], []
        mcp = lumen_mcp.MCPController.__new__(lumen_mcp.MCPController)  # only its questions to apps
        self.desktop = SimpleNamespace(
            mcp=mcp, open=lambda app, args=None: self.opened.append((app, args)),
            settings=SimpleNamespace(error=self.errors.append),
            layers=SimpleNamespace(show_osd=lambda state, _ms: self.said.append((state.title, state.subtitle))))
        self.opening = Opening(self.desktop, self.lock)

    def app(self, bus_id, answers):
        app = App(bus_id)
        app.answers = answers
        self.addCleanup(app.quit)
        return app

    def pump(self, ready, seconds=6):
        """Turn the desktop's loop. Return the longest time it stood still."""
        context, begun, longest = GLib.MainContext.default(), time.monotonic(), 0
        while not ready():
            turn = time.monotonic()
            self.assertLess(turn - begun, seconds, 'Timed out')
            context.iteration(False)
            longest = max(longest, time.monotonic() - turn)
            time.sleep(.002)
        return longest

    @patch('opening.subprocess.run')
    def test_note_capture_fails_once_and_stays_local(self, run):
        run.return_value = SimpleNamespace(stdout=b'{"ok":false,"error":"Copy text or an image first."}', returncode=1)
        self.opening.note_capture('clipboard', 'Clipboard')
        self.pump(lambda: not self.opening.busy)
        self.assertEqual(self.errors, ['Copy text or an image first.'])
        self.assertEqual(run.call_args.args[0], ['/usr/bin/lumen-notes', '--json'])
        self.assertEqual(json.loads(run.call_args.kwargs['input']),
                         dict(action='capture', kind='clipboard', source='Clipboard'))
        self.lock.touch()
        self.opening.note_capture('text', 'Editor', text='private')
        self.pump(lambda: not self.opening.busy)
        run.assert_called_once()

    def test_an_app_that_never_answers(self):
        app = self.app('org.lumenstep.dictionary', answers=False)
        begun = time.monotonic()
        self.opening.word('harbor')
        self.assertLess(time.monotonic() - begun, TURN)
        self.assertLess(self.pump(lambda: self.said), TURN)
        self.assertEqual(self.said, [('Dictionary', 'Waiting for it to answer…')])
        self.assertEqual(self.errors, [])
        self.assertLess(self.pump(lambda: not self.opening.busy), TURN)
        self.assertEqual(self.errors, ['Dictionary isn’t answering. Wait a moment, then try again.'])
        self.assertEqual(self.opened, [], 'a second Dictionary must not be started beside the one that hangs')
        self.assertEqual(len(app.asked), 1)

    def test_an_app_that_answers_says_nothing(self):
        app = self.app('org.lumenstep.dictionary', answers=True)
        self.opening.word('harbor')
        self.pump(lambda: not self.opening.busy)
        self.pump(lambda: self.opened)
        self.assertEqual(app.asked, [('open_word', '{"word": "harbor"}')])
        self.assertEqual(self.opened, [('Dictionary', [])])     # brought forward
        self.assertEqual((self.said, self.errors), ([], []))

    def test_an_app_that_is_not_running_is_opened(self):
        self.opening.word('harbor')
        self.pump(lambda: self.opened)
        self.assertEqual(self.opened, [('Dictionary', ['-Define', 'harbor'])])
        self.assertEqual((self.said, self.errors), ([], []))

    def test_a_late_answer_does_not_pass_a_newer_choice(self):
        app = self.app('org.lumenstep.dictionary', answers=False)
        self.opening.word('harbor')
        self.pump(lambda: app.held)
        app.answers = True
        self.opening.word('haven')
        self.pump(lambda: self.opened)
        app.reply(app.held.pop())
        self.pump(lambda: not self.opening.busy)
        for _ in range(20):
            GLib.MainContext.default().iteration(False)
        self.assertEqual(self.opened, [('Dictionary', [])])     # once, for the newer one
        self.assertEqual((self.said, self.errors), ([], []))

    def test_an_answer_behind_the_lock_screen_is_dropped(self):
        app = self.app('org.lumenstep.dictionary', answers=False)
        self.opening.word('harbor')
        self.pump(lambda: app.held)
        self.lock.touch()
        app.reply(app.held.pop())
        self.pump(lambda: not self.opening.busy)
        for _ in range(20):
            GLib.MainContext.default().iteration(False)
        self.assertEqual((self.opened, self.said, self.errors), ([], [], []))


class AssistantChipTest(unittest.TestCase):
    """The window's messages arrive on one thread. A chip that waits must not hold the next, such as Stop."""

    setUp = OpeningTest.setUp
    app = OpeningTest.app

    def broker(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        home = Path(folder.name)
        self.note = home / 'note.txt'
        self.note.write_text('A note.\n')
        broker = AssistantBroker(self.desktop, root=Path('/'), out_dir=home, runtime_dir=home, home_dir=home,
                                 pref_path=home / 'assistant.json', threads_path=home / 'threads.json')
        self.addCleanup(broker.shutdown)
        self.states = []
        broker._broadcast_state = lambda: self.states.append(broker.threads[0].get('status'))
        broker.threads = [{'id': 't', 'status': '', 'messages': []}]
        return broker

    def open(self, broker, **outcome):
        broker._dispatch_ui_op({'op': 'open_outcome', 'thread_id': 't', 'outcome': outcome}, None)

    def wait(self, ready, seconds=6):
        until = time.monotonic() + seconds
        while not ready():
            self.assertLess(time.monotonic(), until, f'Timed out: {self.states}')
            time.sleep(.005)

    def test_an_app_that_never_answers(self):
        app = self.app('org.lumenstep.files', answers=False)
        broker = self.broker()
        begun = time.monotonic()
        self.open(broker, action='reveal_file', app='Files', path=str(self.note))
        self.assertLess(time.monotonic() - begun, TURN)
        self.wait(lambda: self.states)
        self.assertEqual(self.states, ['Waiting for Files to answer…'])
        self.wait(lambda: len(self.states) > 1)
        self.assertEqual(self.states[-1], 'Files isn’t answering. Wait a moment, then try again.')
        self.assertEqual((self.opened, len(app.asked)), ([], 1))

    def test_the_wait_ends_when_it_answers(self):
        app = self.app('org.lumenstep.files', answers=False)
        broker = self.broker()
        self.open(broker, action='reveal_file', app='Files', path=str(self.note))
        self.wait(lambda: self.states)
        app.reply(app.held.pop())
        self.wait(lambda: self.states[-1] == '')
        self.assertEqual((self.opened, self.errors), ([], []))

    def test_a_newer_chip_takes_the_line_over(self):
        app = self.app('org.lumenstep.files', answers=False)
        broker = self.broker()
        with patch.object(assistant_broker, 'OPEN_SAY_AFTER', .05):
            self.open(broker, action='reveal_file', app='Files', path=str(self.note))
            self.wait(lambda: self.states)
        self.open(broker, action='reveal_file', app='Files', path=str(self.note.parent / 'gone.txt'))
        self.wait(lambda: 'gone.txt' in self.states[-1])
        said = self.states[-1]
        app.reply(app.held.pop())
        time.sleep(.2)
        self.assertEqual(self.states[-1], said)


if __name__ == '__main__':
    unittest.main()
