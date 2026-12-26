# SPDX-License-Identifier: GPL-2.0-or-later
"""Welcome's helper, against stand-ins for everything it would reach.

Each run gets a home, a system bus, an account service, an account hub, a
sign-in window, a sender, a form for reports and a Settings opener of its own,
in a temporary folder. Nothing here can reach a real account, bus or service.
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
HELPER = HERE / 'helper'
PICTURE = HERE / 'pictures/fox.png'

# Stands in for the shell's setup-network: what it was asked, what it was given, and one answer each.
NETWORK = '''#!/bin/sh
echo "$*" >>{work}/network.log
case $1 in
status) [ ! -f {work}/network.slow ] || exec sleep 30
    cat {work}/network.status ;;
scan) echo '{{"event": "networks", "networks": [{{"ssid": "Harbor House", "signal": 86, "bars": 4, "mode": "password"}}]}}' ;;
join) cat >{work}/network.request
    echo '{{"event": "joined"}}' ;;
esac
'''

HUB = '''import json, sys
assert sys.argv[1] == 'control'
request = json.load(sys.stdin)
assert request == {'op': 'list'}, request
try:
    print(open(sys.argv[0] + '.accounts').read())
except OSError:
    print('{"error": "The account service did not answer."}')
'''


def script(path, text):
    path.write_text(text)
    path.chmod(0o755)
    return str(path)


class Helper(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        cls.shared = Path(folder.name)
        # A bus of the test's own stands in for the system bus.
        cls.bus = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address=1',
                                    f'--address=unix:path={cls.shared}/bus'], stdout=subprocess.PIPE, text=True)
        cls.addClassCleanup(cls.stop, cls.bus)
        cls.address = cls.bus.stdout.readline().strip()
        assert cls.address.startswith('unix:path=' + str(cls.shared)), cls.address
        (cls.shared / 'icons').mkdir()
        (cls.shared / 'alex').mkdir()
        cls.service = subprocess.Popen(
            [sys.executable, '-B', str(HERE / 'test/fake-accounts-service'), str(cls.shared / 'icons'),
             str(cls.shared / 'alex')],
            env=dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=cls.address), stdout=subprocess.PIPE, text=True)
        cls.addClassCleanup(cls.stop, cls.service)
        assert cls.service.stdout.readline().strip() == 'ready'

    @staticmethod
    def stop(process):
        process.terminate()
        process.wait(5)
        process.stdout.close()

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        (self.work / 'home').mkdir()
        self.hub = script(self.work / 'hub.py', HUB)
        tool = script(self.work / 'sign-in', f'#!/bin/sh\necho opened >>{self.work}/sign-in.log\n'
                      f'[ ! -f {self.work}/after ] || cp {self.work}/after {self.hub}.accounts\n')
        opener = script(self.work / 'show-apps', f'#!/bin/sh\necho "$@" >>{self.work}/settings.log\n')
        # Only what the helper needs. Nothing of the session that runs the test comes along.
        self.env = dict(PATH='/usr/bin:/bin', HOME=str(self.work / 'home'), LANG='C.UTF-8',
                        DBUS_SYSTEM_BUS_ADDRESS=self.address, DBUS_SESSION_BUS_ADDRESS=self.address,
                        XDG_RUNTIME_DIR=str(self.work), GSETTINGS_BACKEND='memory', GIO_USE_VFS='local',
                        LUMEN_WELCOME_HUB=self.hub, LUMEN_WELCOME_CONSENT=tool, LUMEN_WELCOME_SETTINGS=opener,
                        LUMEN_WELCOME_SENDER=str(self.work / 'sender'),
                        # No test's report can go to the real form, whichever sender runs.
                        LUMEN_WELCOME_FORM=str(self.work / 'form.json'),
                        LUMEN_WELCOME_ASSISTANT=str(self.work / 'assistant'),
                        # Never this computer's own network. A test that wants one makes a stand-in here.
                        LUMEN_WELCOME_NETWORK=str(self.work / 'network'),
                        LUMEN_WELCOME_ROOT=str(self.work / 'computer'),
                        # The computer that runs the test is not asked about its cameras.
                        LUMEN_MEDIA_TEST_WEBCAMS='[]')

    def ask(self, *arguments, text=None, env=None, status=0):
        done = subprocess.run([str(HELPER), *arguments], input=text, capture_output=True, text=True,
                              env=env or self.env, timeout=60)
        self.assertEqual(done.returncode, status, done.stderr)
        answers = [json.loads(line) for line in done.stdout.splitlines()]
        self.assertEqual(len(answers), 0 if status == 2 else 1, done.stdout + done.stderr)
        return answers[0] if answers else None

    def accounts(self, *emails, into=None, enabled=('mail',), available=('mail', 'calendar')):
        rows = [dict(id=f'id-{email}', email=email, provider='Google', enabled=list(enabled),
                     available=list(available), token='never shown') for email in emails]
        (into or Path(self.hub + '.accounts')).write_text(json.dumps(dict(accounts=rows)))

    def test_state_offers_only_the_steps_this_computer_can_do(self):
        # No sender, no assistant, and no session to open Settings in.
        answer = self.ask('state')
        self.assertEqual((answer['event'], answer['name'], answer['initial'], answer['picture'], answer['photo']),
                         ('state', 'Alex', 'A', False, ''))
        self.assertEqual(answer['pages'], ['picture', 'accounts'])
        self.assertFalse(answer['settings'])
        script(self.work / 'sender', '#!/bin/sh\ncat >/dev/null\n')
        (self.work / 'assistant').touch()
        answer = self.ask('state', env=dict(self.env, LUMEN_RUN=str(self.work)))
        self.assertEqual(answer['pages'], ['picture', 'accounts', 'assistant', 'report'])
        self.assertTrue(answer['settings'])
        # Without the account service or the account hub, those steps are left out.
        answer = self.ask('state', env=dict(self.env, DBUS_SYSTEM_BUS_ADDRESS=f'unix:path={self.work}/none',
                                            LUMEN_WELCOME_HUB=str(self.work / 'none.py')))
        self.assertEqual(answer['pages'], ['report'])
        self.assertEqual(answer['initial'], answer['initial'].upper())

    def test_state_names_the_camera_a_photo_would_be_taken_with(self):
        self.assertEqual(self.ask('state')['camera'], '')
        cameras = json.dumps([dict(device='/dev/video7', name='Integrated Camera')])
        self.assertEqual(self.ask('state', env=dict(self.env, LUMEN_MEDIA_TEST_WEBCAMS=cameras))['camera'],
                         '/dev/video7')
        # Only a camera of this computer will do. A source that is not a device is not offered.
        pretend = json.dumps([dict(device='testsrc2', name='Test Webcam')])
        self.assertEqual(self.ask('state', env=dict(self.env, LUMEN_MEDIA_TEST_WEBCAMS=pretend))['camera'], '')
        # Without the picture step there is nothing to take a photo for.
        answer = self.ask('state', env=dict(self.env, LUMEN_MEDIA_TEST_WEBCAMS=cameras,
                                            DBUS_SYSTEM_BUS_ADDRESS=f'unix:path={self.work}/none'))
        self.assertNotIn('picture', answer['pages'])
        self.assertEqual(answer['camera'], '')

    def connection(self, **status):
        script(self.work / 'network', NETWORK.format(work=self.work))
        (self.work / 'network.status').write_text(
            json.dumps(dict(dict(event='status', online=False, wifi=True, connection='', kind=''), **status)) + '\n')

    def test_a_network_is_offered_only_offline_and_with_wifi_to_join_one(self):
        self.connection()
        self.assertEqual(self.ask('state')['pages'], ['picture', 'accounts', 'internet'])
        self.assertEqual((self.work / 'network.log').read_text(), 'status\n')
        # Online by a cable or a network joined earlier, or with no Wi-Fi: nothing to ask.
        for status in (dict(online=True, kind='ethernet'), dict(online=True, kind='wifi', connection='Harbor House'),
                       dict(wifi=False), dict(online=True, wifi=False), dict(event='failed'), dict(online='no')):
            self.connection(**status)
            self.assertEqual(self.ask('state')['pages'], ['picture', 'accounts'], status)
        # An answer that makes no sense, or none in time, is no reason to hold Welcome up.
        (self.work / 'network.status').write_text('Error: NetworkManager is not running.\n')
        self.assertEqual(self.ask('state')['pages'], ['picture', 'accounts'])
        (self.work / 'network.status').write_text('')
        self.assertEqual(self.ask('state')['pages'], ['picture', 'accounts'])
        self.connection()
        (self.work / 'network.slow').touch()
        started = time.time()
        self.assertEqual(self.ask('state')['pages'], ['picture', 'accounts'])
        self.assertLess(time.time() - started, 4.5)

    def test_network_requests_go_to_the_shells_helper_which_joins_as_the_person(self):
        # Where the shell's helper is not installed there is nothing to ask.
        self.assertEqual(self.ask('network', 'status', status=1), dict(event='problem', code='network'))
        self.connection()
        self.assertEqual(self.ask('network', 'status'), dict(event='status', online=False, wifi=True, connection='',
                                                             kind=''))
        self.assertEqual(self.ask('network', 'scan')['networks'][0]['ssid'], 'Harbor House')
        # The request reaches it as it was written, password and all, and no other way.
        request = json.dumps(dict(ssid='Harbor House', password='correct horse'))
        self.assertEqual(self.ask('network', 'join', text=request), dict(event='joined'))
        self.assertEqual((self.work / 'network.request').read_text(), request)
        self.assertEqual((self.work / 'network.log').read_text(), 'status\nscan\njoin --as person\n')
        # Only what the page asks. The time zone and the other ways to join are not Welcome's.
        for action in ('zone', 'join --as usb', '--as', ''):
            self.assertEqual(self.ask('network', action, status=1), dict(event='problem', code='network'))
        self.assertEqual((self.work / 'network.log').read_text().count('\n'), 3)

    def test_a_picture_is_set_as_the_sign_in_screen_needs_it_and_removed(self):
        kept = self.shared / 'icons/alex'
        self.assertEqual(self.ask('picture', str(PICTURE)), dict(event='picture'))
        # The sign-in screen shows only a 256 × 256 PNG.
        self.assertEqual(subprocess.run(['file', '-b', str(kept)], capture_output=True, text=True).stdout.split(',')[1].strip(),
                         '256 x 256')
        answer = self.ask('state')
        self.assertTrue(answer['picture'] and len(answer['photo']) > 1000)
        text = self.work / 'notes.png'
        text.write_text('not a picture')
        self.assertEqual(self.ask('picture', str(text), status=1), dict(event='problem', code='unreadable'))
        self.assertEqual(self.ask('picture', 'relative.png', status=1), dict(event='problem', code='unreadable'))
        self.assertTrue(kept.exists())
        self.assertEqual(self.ask('picture', '--remove'), dict(event='picture'))
        self.assertFalse(kept.exists())
        self.assertFalse(self.ask('state')['picture'])
        refused = dict(self.env, DBUS_SYSTEM_BUS_ADDRESS=f'unix:path={self.work}/none')
        self.assertEqual(self.ask('picture', str(PICTURE), env=refused, status=1), dict(event='problem', code='refused'))

    def test_the_face_every_new_account_is_given_is_not_their_picture(self):
        # Debian gives a new account a ~/.face. The sign-in screen does not show it.
        face = self.shared / 'alex/.face'
        shutil.copyfile(PICTURE, face)
        self.addCleanup(face.unlink)
        answer = self.ask('state')
        self.assertEqual((answer['picture'], answer['photo']), (False, ''))
        self.assertIn('picture', answer['pages'])
        # One the person chose is theirs, and removing it goes back to the initial.
        self.ask('picture', str(PICTURE))
        self.assertTrue(self.ask('state')['picture'])
        self.ask('picture', '--remove')
        self.assertFalse(self.ask('state')['picture'])

    def test_seen_is_recorded_for_the_account(self):
        self.assertEqual(self.ask('seen'), dict(event='seen'))
        record = json.loads((self.work / 'home/.config/lumenstep-welcome.json').read_text())
        self.assertEqual(record, dict(version=1, state='seen'))

    def test_accounts_are_listed_without_anything_secret(self):
        self.assertEqual(self.ask('accounts', status=1), dict(event='problem', code='accounts'))
        self.accounts('alex@example.com')
        answer = self.ask('accounts')
        self.assertEqual(answer, dict(event='accounts', accounts=[
            dict(id='id-alex@example.com', email='alex@example.com', provider='Google', drive='')]))
        # That account is not offered Google Drive, as on a build without a registration with Google: nothing
        # is said about it. Where it is offered it is there to turn on, and says so once it is on.
        for available, enabled, drive in ((['mail', 'files'], ['mail'], 'off'), (['mail', 'files'], ['files'], 'on')):
            self.accounts('alex@example.com', available=available, enabled=enabled)
            self.assertEqual(self.ask('accounts')['accounts'][0]['drive'], drive)

    def test_adding_an_account_opens_the_services_own_window_then_lists(self):
        self.accounts()
        self.accounts('alex@example.com', into=self.work / 'after')
        answer = self.ask('add-account')
        self.assertEqual((self.work / 'sign-in.log').read_text(), 'opened\n')
        self.assertEqual([account['email'] for account in answer['accounts']], ['alex@example.com'])
        missing = dict(self.env, LUMEN_WELCOME_CONSENT=str(self.work / 'none'))
        self.assertEqual(self.ask('add-account', env=missing, status=1), dict(event='problem', code='consent'))

    def test_the_report_is_what_would_be_sent_and_is_sent_only_when_asked(self):
        (self.work / 'computer/proc/sys/kernel').mkdir(parents=True)
        (self.work / 'computer/proc/sys/kernel/osrelease').write_text('6.12.0-test\n')
        text = self.ask('report')['text']
        self.assertTrue(text.startswith('LumenStep hardware report 2\n\nComputer: unknown\n'))
        self.assertIn('\nKernel: 6.12.0-test\n', text)
        # With no sender there is nothing to send with.
        self.assertEqual(self.ask('send', text=text, status=1), dict(event='problem', code='send'))
        script(self.work / 'sender', f'#!/bin/sh\ncat >{self.work}/sent\n')
        self.assertFalse((self.work / 'sent').exists())
        self.assertEqual(self.ask('send', text=text), dict(event='sent'))
        self.assertEqual((self.work / 'sent').read_text(), text)
        self.assertEqual(self.ask('send', text=' \n', status=1), dict(event='problem', code='send'))
        script(self.work / 'sender', '#!/bin/sh\ncat >/dev/null\nexit 7\n')
        self.assertEqual(self.ask('send', text=text, status=1), dict(event='problem', code='send'))

    def test_the_sender_that_ships_posts_the_report_to_the_form(self):
        form = subprocess.Popen([sys.executable, '-IB', str(HERE / 'test/fake-form'), str(self.work)],
                                stdout=subprocess.PIPE, text=True)
        self.addCleanup(self.stop, form)
        self.assertEqual(form.stdout.readline().strip(), 'ready')
        (self.work / 'computer/proc/sys/kernel').mkdir(parents=True)
        (self.work / 'computer/proc/sys/kernel/osrelease').write_text('6.12.0-test\n')
        env = dict(self.env, LUMEN_WELCOME_SENDER=str(HERE / 'send-report'))
        self.assertIn('report', self.ask('state', env=env)['pages'])
        text = self.ask('report', env=env)['text']
        self.assertEqual(self.ask('send', text=text, env=env), dict(event='sent'))
        (post,) = [json.loads(line) for line in (self.work / 'posts').read_text().splitlines()]
        lines = dict(line.split(': ', 1) for line in text.splitlines() if ': ' in line)
        self.assertEqual(post['answers'], {'entry.101': [lines['Computer']], 'entry.202': [lines['LumenStep']],
                                           'entry.303': [text]})
        # A form that has gone away is a report not sent, and nothing more.
        (self.work / 'answer').write_text('refuse')
        self.assertEqual(self.ask('send', text=text, env=env, status=1), dict(event='problem', code='send'))

    def test_a_sent_report_is_remembered_until_the_computer_or_lumenstep_changes(self):
        import datetime
        (self.work / 'computer/sys/class/dmi/id').mkdir(parents=True)
        (self.work / 'computer/sys/class/dmi/id/product_name').write_text('Aurora 14\n')
        script(self.work / 'sender', '#!/bin/sh\ncat >/dev/null\n')
        record = self.work / 'home/.config/lumenstep-hardware-report.json'
        asked = self.ask('report')
        self.assertEqual((asked['sent'], asked['sender']), ('', True))
        self.assertIn('report', self.ask('state')['pages'])
        # A send that fails leaves nothing behind.
        script(self.work / 'sender', '#!/bin/sh\ncat >/dev/null\nexit 1\n')
        self.ask('send', text=asked['text'], status=1)
        self.assertFalse(record.exists())
        script(self.work / 'sender', '#!/bin/sh\ncat >/dev/null\n')
        self.assertEqual(self.ask('send', text=asked['text']), dict(event='sent'))
        # The day and the two lines the form lists reports by, and nothing else of the report.
        today = datetime.date.today().isoformat()
        lines = dict(line.split(': ', 1) for line in asked['text'].splitlines() if ': ' in line)
        self.assertEqual(json.loads(record.read_text()),
                         dict(sent=today, computer='Aurora 14', lumenstep=lines['LumenStep']))
        self.assertEqual(self.ask('report')['sent'], today)
        self.assertNotIn('report', self.ask('state')['pages'])
        # Seeing Welcome again does not forget it.
        self.ask('seen')
        self.assertEqual(self.ask('report')['sent'], today)
        # Another computer, as when the drive moves to one, or another LumenStep: offered again.
        (self.work / 'computer/sys/class/dmi/id/product_name').write_text('Aurora 16\n')
        self.assertEqual(self.ask('report')['sent'], '')
        self.assertIn('report', self.ask('state')['pages'])
        (self.work / 'computer/sys/class/dmi/id/product_name').write_text('Aurora 14\n')
        self.assertEqual(self.ask('report')['sent'], today)
        record.write_text(json.dumps(dict(sent=today, computer='Aurora 14', lumenstep='0.0.1')))
        self.assertEqual(self.ask('report')['sent'], '')
        self.assertIn('report', self.ask('state')['pages'])
        # A note nobody can read means only that the report is offered.
        for damaged in ('', '[]', '"sent"', '{"sent": 7}', '{"sent": "yesterday", "computer": "Aurora 14"}'):
            record.write_text(damaged)
            self.assertEqual(self.ask('report')['sent'], '', damaged)
            self.assertIn('report', self.ask('state')['pages'])

    def test_a_note_that_cannot_be_kept_does_not_unsend_the_report(self):
        script(self.work / 'sender', f'#!/bin/sh\ncat >{self.work}/sent\n')
        # Something that is not a folder stands where the account's settings would go.
        (self.work / 'home/.config').write_text('')
        text = self.ask('report')['text']
        self.assertEqual(self.ask('send', text=text), dict(event='sent'))
        self.assertEqual((self.work / 'sent').read_text(), text)
        self.assertEqual(self.ask('report')['sent'], '')

    def test_without_a_sender_the_report_says_so(self):
        self.assertEqual(self.ask('report')['sender'], False)

    def test_settings_opens_only_the_pages_welcome_names(self):
        self.assertEqual(self.ask('settings', 'ai'), dict(event='opened', page='ai'))
        self.assertEqual((self.work / 'settings.log').read_text(), '--settings ai\n')
        self.assertEqual(self.ask('settings', 'network; reboot', status=1), dict(event='problem', code='settings'))
        self.assertEqual((self.work / 'settings.log').read_text(), '--settings ai\n')
        script(self.work / 'show-apps', '#!/bin/sh\nexit 1\n')
        self.assertEqual(self.ask('settings', 'users', status=1), dict(event='problem', code='settings'))

    def test_online_reports_at_once_and_ends_when_told(self):
        watcher = subprocess.Popen([str(HELPER), 'online'], stdout=subprocess.PIPE, text=True, env=self.env)
        try:
            first = json.loads(watcher.stdout.readline())
            self.assertEqual(first['event'], 'online')
            self.assertIsInstance(first['online'], bool)
            self.assertIsNone(watcher.poll())
        finally:
            watcher.send_signal(signal.SIGTERM)
            self.assertEqual(watcher.wait(10), -signal.SIGTERM)
            watcher.stdout.close()

    def test_anything_else_is_refused(self):
        for arguments in ((), ('erase',), ('picture',), ('state', 'extra'), ('settings',), ('network',),
                          ('network', 'join', '--as', 'usb')):
            self.ask(*arguments, status=2)


if __name__ == '__main__':
    assert shutil.which('dbus-daemon'), 'These tests need dbus-daemon for a bus of their own.'
    unittest.main()
