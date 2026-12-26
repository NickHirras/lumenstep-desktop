# SPDX-License-Identifier: GPL-2.0-or-later
"""Run with /usr/bin/python3 desktop/test_online_accounts.py. Uses a stand-in hub and no real account."""
import ast
import contextlib
import io
import json
import os
from pathlib import Path
import stat
import tempfile
import time
import unittest
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import online_accounts as O

# A stand-in for hub.py. It records each request and answers from a canned account list.
FAKE_HUB = '''
import json, os, sys
request = json.load(sys.stdin)
log = os.environ["FAKE_HUB_LOG"]
with open(log, "a") as out:
    out.write(json.dumps(request) + "\\n")
state = json.load(open(log + ".state"))
op = request["op"]
if op == "toggle" and request["service"] == "contacts":
    print(json.dumps({"error": "That didn't work. Try again."}))
    sys.exit(0)
elif op == "toggle" and request["enabled"] and state.get("browser"):
    # A Drive sign-in that waits for the browser, and can be told to stop.
    import signal, time
    def stop(*_):
        if state["browser"] == "silent":
            # Stopped in the moment after Drive was turned on, too late to say so.
            for a in state["accounts"]:
                a["enabled"] = a["enabled"] + ["files"]
            json.dump(dict(state, browser=0), open(log + ".state", "w"))
            os._exit(1)
        print(json.dumps({"stopped": True}), flush=True)
        os._exit(0)
    signal.signal(signal.SIGTERM, stop)
    open(log + ".waiting", "w").close()
    if state["browser"] == "cancel":
        print(json.dumps({"note": "Drive wasn't turned on."}))
        sys.exit(0)
    if state["browser"] == "cut off":
        # Ended from outside in the moment after Drive was turned on, with nothing said.
        for a in state["accounts"]:
            a["enabled"] = a["enabled"] + ["files"]
        json.dump(dict(state, browser=0), open(log + ".state", "w"))
        os._exit(1)
    time.sleep(30 if state["browser"] == "silent" else state["browser"])
    for a in state["accounts"]:
        a["enabled"] = a["enabled"] + ["files"]
elif op == "toggle":
    for a in state["accounts"]:
        if a["id"] == request["id"]:
            a["enabled"] = [s for s in a["enabled"] if s != request["service"]] + (
                [request["service"]] if request["enabled"] else [])
elif op == "remove":
    state["accounts"] = [a for a in state["accounts"] if a["id"] != request["id"]]
elif op == "add":
    if request["password"] == "wrong":
        print(json.dumps({"error": "Could not sign in."}))
        sys.exit(0)
    state["accounts"].append(dict(id="new", email=request["email"], provider=request["protocol"].upper(),
        enabled=["mail"], available=["mail"], attention=False, status="Syncing…"))
json.dump(state, open(log + ".state", "w"))
print(json.dumps(state))
'''
ACCOUNT = dict(id='google:1', email='robin@example.invalid', provider='Google', enabled=['mail'],
               available=['mail', 'calendar', 'contacts', 'files'], attention=False, status='Up to date')
FORM = dict(email='robin@example.invalid', username='', protocol='imap', host='imap.example.invalid',
            port='', smtp_host='smtp.example.invalid', smtp_port='', password='secret value')


class Fixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.hub = root / 'hub.py'
        self.hub.write_text(FAKE_HUB)
        self.log = root / 'log'
        Path(str(self.log) + '.state').write_text(json.dumps(dict(accounts=[ACCOUNT])))
        os.environ['FAKE_HUB_LOG'] = str(self.log)
        self.addCleanup(os.environ.pop, 'FAKE_HUB_LOG')
        self.published = 0

    def requests(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def model(self, enabled=True):
        def publish():
            self.published += 1
        model = O.OnlineAccounts(enabled, lambda fn, *args: fn(*args), publish, hub=str(self.hub), consent='absent-cmd')
        self.addCleanup(model.close)
        return model

    def settle(self, model):
        # The worker has one thread. A read queued last finishes after every earlier request.
        model.pool.submit(lambda: None).result(5)

    def browser(self, does, registered=True):
        """Turn Drive on for a hub whose sign-in waits for the browser, and wait until it does."""
        Path(str(self.log) + '.state').write_text(json.dumps(dict(accounts=[ACCOUNT], registered=registered, browser=does)))
        model = self.model()
        model.action('refresh', '')
        self.settle(model)
        model.action('toggle', [ACCOUNT['id'], 'files', True])
        waiting = Path(str(self.log) + '.waiting')
        for _ in range(200):
            if waiting.exists():
                return model
            time.sleep(0.02)
        raise AssertionError('the sign-in never began')


class HubTests(Fixture):
    def test_every_reason_the_account_service_gives_for_drive_reaches_the_log(self):
        reasons = []
        for name in ('drive_mount.py', 'profiles.py'):
            for call in ast.walk(ast.parse((Path(__file__).resolve().parents[1] / 'google' / name).read_text())):
                if isinstance(call, ast.Call) and getattr(call.func, 'id', '') == 'log' and call.args:
                    reasons += [part.value for part in ast.walk(call.args[0])
                                if isinstance(part, ast.Constant) and isinstance(part.value, str)]
        self.assertGreater(len(reasons), 12)
        for reason in reasons:
            # As the service writes it: the part, why, and the kind of error when there was one.
            line = ' '.join(['Online Accounts drive', reason.replace('%s', '503'), 'SSLCertVerificationError'])
            self.assertTrue(O.LOG_LINE.fullmatch(line), line)

    def test_reply_and_failures(self):
        self.assertEqual(O.hub_call(dict(op='list'), 5, str(self.hub))['accounts'][0]['id'], 'google:1')
        self.assertEqual(O.hub_call(dict(op='list'), 5, '/nonexistent/hub.py')['error'], O.UNAVAILABLE)
        broken = Path(self.tmp.name) / 'broken.py'
        broken.write_text('import sys; print("[1]"); sys.exit(3)')
        self.assertEqual(O.hub_call(dict(op='list'), 5, str(broken))['error'], O.FAILED)
        slow = Path(self.tmp.name) / 'slow.py'
        slow.write_text('import time; time.sleep(5)')
        self.assertEqual(O.hub_call(dict(op='list'), .3, str(slow))['error'], O.FAILED)

    def test_only_the_hubs_own_log_lines_reach_the_log(self):
        noisy = Path(self.tmp.name) / 'noisy.py'
        noisy.write_text('import sys\n'
                         'print("Online Accounts drive could not start rclone mount: check FUSE OSError", file=sys.stderr)\n'
                         'print("Online Accounts settings KeyError", file=sys.stderr)\n'
                         'print("Online Accounts drive failed for robin@example.invalid", file=sys.stderr)\n'
                         'print("Traceback: password hunter2-unique", file=sys.stderr)\n'
                         'print("{\\"error\\": \\"Drive stays off.\\"}")\n')
        said = io.StringIO()
        with contextlib.redirect_stderr(said):
            reply = O.hub_call(dict(op='toggle'), 5, str(noisy))
        # The person reads the hub's sentence. The log reads why, and nothing that names anyone.
        self.assertEqual(reply, dict(error='Drive stays off.'))
        self.assertEqual(said.getvalue().splitlines(), [
            'Online Accounts drive could not start rclone mount: check FUSE OSError',
            'Online Accounts settings KeyError'])
        # A hub that never answers still leaves its reason behind.
        slow = Path(self.tmp.name) / 'slow-and-said.py'
        slow.write_text('import sys, time\n'
                        'print("Online Accounts drive waiting for the browser", file=sys.stderr, flush=True)\n'
                        'time.sleep(5)\n')
        said = io.StringIO()
        with contextlib.redirect_stderr(said):
            self.assertEqual(O.hub_call(dict(op='toggle'), .5, str(slow))['error'], O.FAILED)
        self.assertEqual(said.getvalue(), 'Online Accounts drive waiting for the browser\n')

    def test_password_stays_off_argv_and_environment(self):
        spy = Path(self.tmp.name) / 'spy.py'
        spy.write_text('import json, os, sys\nraw = sys.stdin.read()\n'
                       'open(os.environ["FAKE_HUB_LOG"], "w").write(json.dumps(dict(argv=sys.argv, env=dict(os.environ))))\n'
                       'print("{}")')
        O.hub_call(dict(op='add', password='hunter2-unique'), 5, str(spy))
        seen = self.log.read_text()
        self.assertNotIn('hunter2-unique', seen)
        self.assertIn('control', json.loads(seen)['argv'])


class ValidationTests(unittest.TestCase):
    def test_account_rows_are_cleaned(self):
        row = O.clean_account(dict(id='x', email='a@b.invalid', provider='IMAP', enabled=['mail', 'bogus'],
                                   available='nope', attention=1, status='s' * 500))
        self.assertEqual((row['enabled'], row['available'], row['attention']), (['mail'], [], True))
        self.assertEqual(len(row['status']), 160)
        # What Drive says about itself comes apart from the account's own line.
        self.assertEqual(row['drive'], dict(status='', attention=False))
        row = O.clean_account(dict(id='x', drive=dict(status='d' * 500, attention=1, more='x')))
        self.assertEqual(row['drive'], dict(status='d' * 160, attention=True))
        self.assertEqual(O.clean_account(dict(id='x', drive='text'))['drive'], dict(status='', attention=False))
        self.assertIsNone(O.clean_account(dict(email='no id')))
        self.assertIsNone(O.clean_account('text'))

    def test_form_defaults_and_errors(self):
        request = O.mail_request(dict(FORM))
        self.assertEqual((request['port'], request['smtp_port'], request['username']), (993, 587, 'robin@example.invalid'))
        self.assertEqual(O.mail_request(dict(FORM, protocol='POP'))['port'], 995)
        for change in (dict(email='nobody'), dict(email='a b@c'), dict(protocol='ftp'), dict(host=''),
                       dict(smtp_host='a b'), dict(password=''), dict(port='0'), dict(smtp_port='70000'),
                       dict(host='user@host'), dict(port='9x'), dict(host='https://imap.example.invalid'),
                       dict(password='line\nbreak')):
            with self.assertRaises(ValueError, msg=change):
                O.mail_request(dict(FORM, **change))
        with self.assertRaises(ValueError):
            O.mail_request('text')


class ModelTests(Fixture):
    def test_disabled_model_ignores_everything(self):
        model = self.model(enabled=False)
        model.action('refresh', '')
        model.action('add', dict(FORM))
        self.assertFalse(self.log.exists() and self.requests())
        self.assertFalse(model.snapshot()['loaded'])

    def test_refresh_toggle_and_remove(self):
        model = self.model()
        model.action('refresh', '')
        self.settle(model)
        self.assertTrue(model.snapshot()['loaded'])
        model.action('toggle', [ACCOUNT['id'], 'calendar', True])
        # The switch moves before the service answers.
        self.assertEqual(model.snapshot()['accounts'][0]['enabled'], ['mail', 'calendar'])
        self.settle(model)
        self.assertEqual(model.snapshot()['accounts'][0]['enabled'], ['mail', 'calendar'])
        self.assertEqual(self.requests()[-1], dict(op='toggle', id='google:1', service='calendar', enabled=True))
        model.action('toggle', [ACCOUNT['id'], 'calendar', 0])
        self.settle(model)
        self.assertEqual(model.snapshot()['accounts'][0]['enabled'], ['mail'])
        # Drive has a sign-in of its own in the browser. Until it is over the page says what is
        # happening and what to do, in the order it happens.
        # It is about that one switch, so it is for under that switch and not for the page.
        model.action('toggle', [ACCOUNT['id'], 'files', True])
        waiting = model.snapshot()
        self.assertEqual(waiting['row'], dict(id=ACCOUNT['id'], service='files', error=False, text=(
            'Google asks once more in your browser, to show Drive in Files. Choose the same account.')))
        self.assertEqual((waiting['note'], waiting['error'], waiting['busy']), ('', '', True))
        self.assertNotIn('rclone', waiting['row']['text'])
        self.settle(model)
        done = model.snapshot()
        self.assertEqual((done['row'], done['note'], done['error']), ({}, '', ''))
        self.assertIn('files', done['accounts'][0]['enabled'])
        # Switching Drive off asks nothing of anyone.
        model.action('toggle', [ACCOUNT['id'], 'files', False])
        self.assertEqual((model.snapshot()['row'], model.snapshot()['note']), ({}, ''))
        self.settle(model)
        # A switch that could not be changed says so under itself, and keeps saying it after the list is read again.
        model.action('toggle', [ACCOUNT['id'], 'contacts', True])
        self.settle(model)
        self.settle(model)
        refused = model.snapshot()
        self.assertEqual(refused['row'], dict(id=ACCOUNT['id'], service='contacts', error=True,
                                              text="That didn't work. Try again."))
        self.assertEqual((refused['error'], refused['note']), ('', ''))
        self.assertNotIn('contacts', refused['accounts'][0]['enabled'])
        # A list that cannot be read is about the page. What the switch said stays under the switch.
        hub = self.hub.read_text()
        self.hub.write_text('import sys\nsys.exit(1)\n')
        model.action('refresh', '')
        self.settle(model)
        self.assertEqual((model.snapshot()['error'], model.snapshot()['row']['text']), (O.FAILED, "That didn't work. Try again."))
        # An account that could not be disconnected says so under its own Disconnect button.
        model.action('remove', ACCOUNT['id'])
        self.settle(model)
        self.settle(model)
        self.assertEqual(model.snapshot()['row'], dict(id=ACCOUNT['id'], service='remove', error=True, text=O.FAILED))
        self.assertEqual(len(model.snapshot()['accounts']), 1)
        self.hub.write_text(hub)
        model.action('refresh', '')
        self.settle(model)
        self.assertEqual(model.snapshot()['error'], '')
        for bad in ([ACCOUNT['id'], 'weather', True], ['other', 'mail', True], [ACCOUNT['id'], 'mail', 'yes']):
            with self.assertRaises(ValueError):
                model.action('toggle', bad)
        model.action('remove', ACCOUNT['id'])
        self.settle(model)
        self.assertEqual(model.snapshot()['accounts'], [])
        # What is said about the account as a whole is for the page.
        self.assertEqual((model.snapshot()['note'], model.snapshot()['row']), ('Account disconnected from LumenStep.', {}))
        with self.assertRaises(ValueError):
            model.action('remove', ACCOUNT['id'])

    def test_a_drive_sign_in_of_ours_can_be_turned_off_while_it_waits(self):
        model = self.browser(30)
        waiting = model.snapshot()
        # Everything on the page waits, but this account's Drive switch can still be used.
        self.assertEqual((waiting['busy'], waiting['signIn']), (True, ACCOUNT['id']))
        # Any other switch is left alone until the browser is done.
        model.action('toggle', [ACCOUNT['id'], 'calendar', True])
        self.assertEqual(model.snapshot()['accounts'][0]['enabled'], ['mail', 'files'])
        began = time.monotonic()
        model.action('toggle', [ACCOUNT['id'], 'files', False])
        stopped = model.snapshot()
        self.assertEqual((stopped['signIn'], stopped['row'], stopped['accounts'][0]['enabled']), ('', {}, ['mail']))
        self.settle(model)
        self.settle(model)
        self.assertLess(time.monotonic() - began, 5)
        after = model.snapshot()
        self.assertEqual((after['busy'], after['row'], after['error'], after['note']), (False, {}, '', ''))
        self.assertEqual(after['accounts'][0]['enabled'], ['mail'])
        # Nothing was asked of the hub but the sign-in that was stopped, and the list afterwards.
        self.assertEqual([r['op'] for r in self.requests()], ['list', 'toggle', 'list'])

    def test_a_stopped_sign_in_that_ended_without_a_word_is_turned_off_again(self):
        model = self.browser('silent')
        model.action('toggle', [ACCOUNT['id'], 'files', False])
        for _ in range(3):
            self.settle(model)
        after = model.snapshot()
        self.assertEqual((after['busy'], after['row'], after['error'], after['accounts'][0]['enabled']),
                         (False, {}, '', ['mail']))
        # Nobody knows what it turned on before it went, so Drive is turned off for certain.
        self.assertEqual([(r['op'], r.get('enabled')) for r in self.requests()][1:], [('toggle', True), ('toggle', False)])

    def test_turned_off_before_its_turn_a_sign_in_never_starts(self):
        model = self.browser(30)
        for on in (False, True, False, True, False):
            model.action('toggle', [ACCOUNT['id'], 'files', on])
        self.settle(model)
        self.settle(model)
        self.assertEqual((model.snapshot()['busy'], model.snapshot()['accounts'][0]['enabled']), (False, ['mail']))
        # The two that were turned off before the first had gone never reached the hub.
        self.assertEqual([r['op'] for r in self.requests()].count('toggle'), 1)

    def test_what_the_person_chose_not_to_do_is_said_plainly_under_the_switch(self):
        model = self.browser('cancel')
        self.settle(model)
        self.settle(model)
        after = model.snapshot()
        self.assertEqual(after['row'], dict(id=ACCOUNT['id'], service='files', error=False, text="Drive wasn't turned on."))
        self.assertEqual((after['error'], after['busy'], after['accounts'][0]['enabled']), ('', False, ['mail']))

    def test_a_sign_in_that_was_cut_off_is_said_and_turned_off_again(self):
        model = self.browser('cut off')
        for _ in range(3):
            self.settle(model)
        after = model.snapshot()
        # The person reads that it did not work, under the switch, and goes on reading it.
        self.assertEqual(after['row'], dict(id=ACCOUNT['id'], service='files', error=True, text=O.FAILED))
        self.assertEqual((after['busy'], after['accounts'][0]['enabled']), (False, ['mail']))
        # Nobody knows what it saved before it went, so Drive is turned off for certain.
        self.assertEqual([(r['op'], r.get('enabled')) for r in self.requests()][1:], [('toggle', True), ('toggle', False)])

    def test_without_a_registration_the_drive_switch_waits_as_before(self):
        model = self.browser(0.6, registered=False)
        waiting = model.snapshot()
        # Nothing on the page can be used while the other program has the browser.
        self.assertEqual((waiting['busy'], waiting['signIn']), (True, ''))
        # Asked all the same, off stops nothing and waits its turn behind the sign-in.
        model.action('toggle', [ACCOUNT['id'], 'files', False])
        self.assertEqual(model.snapshot()['busy'], True)
        self.settle(model)
        self.assertEqual((model.snapshot()['busy'], model.snapshot()['accounts'][0]['enabled']), (False, ['mail']))
        self.assertEqual([(r['op'], r.get('enabled')) for r in self.requests()], [('list', None), ('toggle', True), ('toggle', False)])

    def test_add_sends_password_once_and_reports_success(self):
        model = self.model()
        model.action('refresh', '')
        self.settle(model)
        form = dict(FORM)
        model.action('add', form)
        self.assertNotIn('password', form)
        self.assertEqual(model.snapshot()['row'], dict(id='', service='add', error=False, text='Checking the mail server…'))
        self.settle(model)
        sent = [r for r in self.requests() if r['op'] == 'add'][0]
        self.assertEqual((sent['host'], sent['port'], sent['smtp_port'], sent['password']),
                         ('imap.example.invalid', 993, 587, 'secret value'))
        snap = model.snapshot()
        # The form closes when the account is added, so that is said to the page.
        self.assertEqual((snap['added'], snap['row'], snap['error'], snap['note']), (1, {}, '', 'Account added.'))
        self.assertEqual([a['id'] for a in snap['accounts']], ['google:1', 'new'])

    def test_add_failure_and_local_validation(self):
        model = self.model()
        model.action('refresh', '')
        self.settle(model)
        model.action('add', dict(FORM, password='wrong'))
        self.settle(model)
        self.settle(model)  # The reload queued by the failed add
        snap = model.snapshot()
        # Why the account was not added answers Add Account, so it is for under that button.
        refused = dict(id='', service='add', error=True, text='Could not sign in.')
        self.assertEqual((snap['added'], snap['row'], snap['error'], snap['note']), (0, refused, '', ''))
        # The error survives the reload that follows it, and the list is current.
        self.assertEqual([r['op'] for r in self.requests()][-2:], ['add', 'list'])
        self.assertEqual(len(snap['accounts']), 1)
        model.action('refresh', '')
        self.settle(model)
        self.assertEqual(model.snapshot()['row'], refused)
        model.action('add', dict(FORM, email='bad'))
        self.assertEqual(model.snapshot()['row'], dict(refused, text='Enter a complete email address.'))
        self.assertEqual(len([r for r in self.requests() if r['op'] == 'add']), 1)

    def test_stale_read_is_dropped(self):
        model = self.model()
        model.action('refresh', '')
        model.writes += 1  # A write started after the read began.
        self.settle(model)
        self.assertFalse(model.snapshot()['loaded'])

    def test_refresh_waits_for_writes_and_unavailable_hub(self):
        model = self.model()
        model.hub = '/nonexistent/hub.py'
        model.action('refresh', '')
        self.settle(model)
        snap = model.snapshot()
        self.assertTrue(snap['loaded'])
        self.assertEqual((snap['accounts'], snap['error']), ([], O.UNAVAILABLE))

    def test_consent_without_the_tool(self):
        model = self.model()
        model.action('consent', '')
        said = model.snapshot()['row']
        self.assertIn('gnome-online-accounts-gtk', said['text'])
        self.assertEqual((said['id'], said['service'], said['error']), ('', 'consent', True))
        self.assertFalse(model.snapshot()['consent'])

    def test_consent_runs_one_window_and_refreshes_after_it_closes(self):
        tool = Path(self.tmp.name) / 'fake-consent'
        tool.write_text('#!/bin/sh\nsleep .4\n')
        tool.chmod(tool.stat().st_mode | stat.S_IXUSR)
        model = self.model()
        model.consent_command = str(tool)
        model.action('consent', '')
        first = model.consent_process
        self.assertTrue(model.snapshot()['consent'])
        model.action('consent', '')
        self.assertIs(model.consent_process, first)
        first.wait(5)
        for _ in range(50):
            if model.snapshot()['loaded']:
                break
            self.settle(model)
            import time
            time.sleep(.05)
        self.assertTrue(model.snapshot()['loaded'])


if __name__ == '__main__':
    unittest.main()
