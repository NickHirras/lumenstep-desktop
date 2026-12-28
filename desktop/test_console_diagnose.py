# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise local explanations and planner compatibility with disposable devices."""
import curses
import json
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')

import console_diagnose as diagnostics
import console_local
import console_plan_guard
import console_plans
import console_services
import console_monitor
import console_troubleshoot as guided
from console_plan_view import Planner
from console_rich import width


QUESTION = "Why aren't my headphones working?"


class Diagnose(unittest.TestCase):
    def setUp(self):
        self.view = Mock()
        self.status = dict(personal_login=False, sharing=False)
        self.speakers = dict(id='private-output', label='Speakers', volume=40, mute=True)
        self.sink = dict(devices=[self.speakers], selected=self.speakers)
        self.headphones = dict(path='/private-device', name='Studio Headphones', connected=False, paired=True)
        self.bt = dict(present=True, powered=True, myDevices=[self.headphones])
        self.settings = Mock(data=dict(sink=self.sink))
        self.settings.bluetooth_service.state = self.bt
        self.desktop = NS(settings=self.settings, switcher=NS(sock=object()),
                          capture=NS(locked=lambda: False), file_manager=NS(_session_modal_blocking=lambda: False))

    def fetch(self, argv):
        self.assertIn(argv, (['audio'], ['bluetooth'], ['network'], ['power']))
        return console_services.handle(self.desktop, argv)

    def review(self, argv):
        if argv[:2] == ['_plan', 'preview']:
            return console_plan_guard.handle(self.desktop, {}, argv[1:])
        return self.fetch(argv)

    def ask(self, question=QUESTION, action=None):
        report = diagnostics.diagnose(question, self.fetch)
        self.assertTrue(report['lines'])
        self.assertNotIn('private', json.dumps(report))
        if action:
            step, = report['steps']
            self.assertEqual(step[:2], action)
            plan = console_plans.prepare(report['steps'], self.review)
            self.assertTrue(plan.ready, plan.report())
        else:
            self.assertEqual(report['steps'], [])
        self.assertEqual(self.settings.method_calls, [])
        return report

    def test_questions_leave_commands_and_plan_requests_alone(self):
        for text in (QUESTION, QUESTION.replace("'", '’'), 'No sound', 'My headset won’t connect',
                     'My headphones are silent', 'Wi-Fi is not working',
                     'Why is Wi-Fi down?', 'Why am I offline?', 'Why is Bluetooth off?', 'Diagnose printing'):
            self.assertTrue(diagnostics.matches(text), text)
        for text in ('connect my headphones', "don't connect my headphones", 'do not connect my headphones',
                     'mute audio', 'open Network', 'Why is the sky blue?',
                     '/ask Why is Wi-Fi down?', 'Set up my writing environment and connect my headphones.'):
            self.assertFalse(diagnostics.matches(text), text)
        fetch = Mock()
        self.assertFalse(diagnostics.diagnose('unrecognized', fetch)['steps'])
        fetch.assert_not_called()

    def test_slow_device_questions_select_health_without_guessing_at_a_fix(self):
        for question in ('My laptop is running like crap today. Can you figure out why?',
                         'My computer feels sluggish', 'Why is this PC so slow?',
                         'My desktop’s running really slowly', "What’s hogging my CPU?"):
            self.assertTrue(diagnostics.matches(question), question)
            self.assertFalse(guided.guided(question))
            with patch('console_dashboard.Samples.system', side_effect=AssertionError):
                report = diagnostics.diagnose(question, lambda argv: self.status if argv == ['status'] else {})
            self.assertIn('CPU usage', ' '.join(report['lines']))
            self.assertFalse(report['steps'])
        for text in ('Bring up "My laptop is slow.md"', 'Open CPU Monitor', 'The movie is slow',
                     '/ask My laptop is running like crap today.', 'Reduce the volume to 50%'):
            self.assertFalse(diagnostics.matches(text), text)

    def test_bluetooth_verifies_exact_device_only_after_settling(self):
        report = self.ask(action=['bluetooth', 'connect'])
        self.assertIn('disconnected', ' '.join(report['lines']))
        self.assertTrue(report['target'].startswith('@bt-'))
        self.headphones.update(connected=True, connecting=True)
        result = diagnostics.verify(report, self.fetch)
        self.assertFalse(result['verified'])
        self.assertIn('/watch bluetooth', result['lines'][0])
        self.headphones.update(connecting=False)
        self.assertTrue(diagnostics.verify(report, self.fetch)['verified'])
        self.headphones.update(path='/different-device')
        self.assertFalse(diagnostics.verify(report, self.fetch)['verified'])
        self.assertEqual(self.settings.method_calls, [])

    def test_bluetooth_blockers_never_unmute_unrelated_speakers(self):
        for state in (dict(present=False), dict(powered=False), dict(myDevices=[]),
                      dict(myDevices=[self.headphones, dict(self.headphones, path='/second')])):
            self.settings.bluetooth_service.state = dict(self.bt, **state)
            self.ask()
        for state in (dict(connected=True), dict(connecting=True), dict(blocked=True),
                      dict(paired=False), dict(name='Keyboard')):
            self.bt['myDevices'] = [dict(self.headphones, **state)]
            self.settings.bluetooth_service.state = self.bt
            self.ask()
        self.bt['myDevices'] = [self.headphones]
        self.ask('Why are my wired headphones silent?')
        self.ask('Why is Bluetooth not working?')

    def test_wired_route_then_unmute_and_volume_need_separate_reviews(self):
        output = dict(id='private-usb', label='USB Headphones', mute=True, volume=0)
        self.sink['devices'].append(output)
        report = self.ask(action=['audio', 'use'])
        self.assertFalse(diagnostics.verify(report, self.fetch)['verified'])
        self.sink['selected'] = output
        self.assertTrue(diagnostics.verify(report, self.fetch)['verified'])
        report = self.ask(action=['audio', 'unmute'])
        self.assertFalse(diagnostics.verify(report, self.fetch)['verified'])
        output['mute'] = False
        self.assertTrue(diagnostics.verify(report, self.fetch)['verified'])
        report = self.ask(action=['audio', 'volume'])
        output['volume'] = 29
        self.assertFalse(diagnostics.verify(report, self.fetch)['verified'])
        output['volume'] = 30
        self.assertTrue(diagnostics.verify(report, self.fetch)['verified'])
        self.assertIn('Test speakers', ' '.join(self.ask()['lines']))

    def test_stale_missing_and_ambiguous_outputs(self):
        report = self.ask('No sound', ['audio', 'unmute'])
        self.speakers.update(id='replacement', mute=False)
        self.assertFalse(diagnostics.verify(report, self.fetch)['verified'])
        self.sink['devices'].extend(dict(self.speakers, label='Headphones', id=i) for i in ('a', 'b'))
        self.ask()
        self.sink.update(selected=None)
        self.ask('No audio')
        self.sink.update(selected=self.speakers, error='private-service-error')
        self.ask('No audio')

    def test_bluetooth_speaker_and_local_output_are_distinct(self):
        self.headphones.update(name='Studio Speaker')
        self.ask('Why won’t my Bluetooth speaker connect?', ['bluetooth', 'connect'])
        self.ask('Why are my speakers muted?', ['audio', 'unmute'])
        self.ask('Why is Bluetooth audio silent?')
        self.bt.update(powered=False)
        result = self.ask('Why won’t my Bluetooth speaker connect?')
        self.assertIn('Bluetooth is off', ' '.join(result['lines']))

    def test_verification_cannot_dispatch_a_step_from_the_report(self):
        fetch = Mock()
        for steps in ([], [['open', 'Editor']], [['audio', 'unmute'], ['audio', 'mute']]):
            result = diagnostics.verify(dict(steps=steps, target='@sink-example'), fetch)
            self.assertFalse(result['verified'])
        fetch.assert_not_called()

    def test_input_never_proposes_an_output_change(self):
        mic = dict(id='private-mic', label='Mic', mute=True, volume=15)
        self.settings.data['source'] = dict(selected=mic, devices=[mic])
        report = self.ask('Why is my headset microphone silent?')
        self.assertIn('Test microphone', ' '.join(report['lines']))

    def test_network_uses_reported_connectivity_only(self):
        self.settings.data.update(connection='private-ssid', ip='192.0.2.1', wireless=False)
        for manager, internet, message in ((False, 'Full', 'unavailable'), (True, 'Unknown', 'unknown'),
                                           (True, 'Portal', 'sign-in'), (True, 'Limited', 'limited'),
                                           (True, 'Full', 'internet access'), (True, 'None', 'no internet')):
            self.settings.data.update(manager=manager, internet=internet)
            lines = ' '.join(self.ask('Why is my Wi-Fi down?')['lines'])
            self.assertIn(message, lines)
            self.assertIn('Wi-Fi is off', lines)

        self.settings.data.update(vpns=[dict(uuid='private-uuid', name='private-vpn', active=False)])
        self.assertIn('0 of 1 saved VPNs active', ' '.join(self.ask('Why is my VPN down?')['lines']))

    def power(self, **changes):
        for name in ('PERSONAL', 'SEAT'):
            self.enterContext(patch('settings.' + name, True))
        self.state = self.settings.power_controls.state = dict(
            present=True, hasBattery=True, source='On battery', summary='70%', capacity=70, charging=False,
            acOnline=False, powerWatts=24.2, chargeLimit=80, saverActive=False, device='panel', brightness=90,
            editable=True, profiles=['balanced', 'performance'], profile='performance', profileEditable=True,
            stayAwakeMode='off', stayAwakeDuration='indefinite', stayAwakeRemaining=None, effectiveKeepAwake=False,
            autoAwakeReasons=[], activeRuleSource='battery', displayOffSeconds=300, lockDelaySeconds=60,
            sleepDelaySeconds=900) | changes

    def test_battery_drain_proposes_balanced_and_verifies(self):
        self.power()
        for question in ("What's draining my battery?", "My battery's draining really fast",
                         'Which apps drain the most battery?'):
            self.assertTrue(diagnostics.matches(question), question)
            self.assertTrue(guided.guided(question))
        for question in ('Why is my battery draining fast?', 'My laptop won’t sleep', "Why didn't my laptop sleep?",
                         "Why isn't my battery charging?", 'Why is my computer still awake?'):
            self.assertTrue(diagnostics.matches(question), question)
        for request in ('keep awake for two hours', 'switch to power saver', 'allow sleep'):
            self.assertFalse(diagnostics.matches(request), request)
        report = self.ask('Why is my battery draining fast?', ['power', 'profile'])
        self.assertIn('24.2 W', ' '.join(report['lines']))
        self.assertFalse(diagnostics.verify(report, self.fetch)['verified'])
        self.state.update(profile='balanced')
        self.assertTrue(diagnostics.verify(report, self.fetch)['verified'])
        self.assertIn('brightness · 90%', ' '.join(self.ask('Why is my battery draining fast?')['lines']))
        self.state.update(profile='performance', profileEditable=False)
        self.ask('Why is my battery draining fast?')
        self.state.update(profileEditable=True, acOnline=True, source='Plugged in', charging=True)
        self.ask('Why is my battery draining fast?')

    def test_charge_limit_is_explained(self):
        self.power(source='Plugged in', acOnline=True, capacity=80)
        report = self.ask("Why isn't my battery charging past 80%?")
        self.assertIn('Limited to 80%', ' '.join(report['lines']))
        self.assertNotIn('cable', ' '.join(report['lines']))
        self.state.update(capacity=50, chargeLimit=None)
        self.assertIn('charger', ' '.join(self.ask("Why isn't my battery charging?")['lines']))

    def test_sleep_blockers_name_the_cause(self):
        question = "Why didn't my laptop sleep?"
        self.power(stayAwakeMode='awake', stayAwakeDuration='2h', stayAwakeRemaining=600, effectiveKeepAwake=True)
        report = self.ask(question, ['power', 'awake'])
        self.assertIn('Keep Awake', ' '.join(report['lines']))
        self.assertFalse(diagnostics.verify(report, self.fetch)['verified'])
        # Turning off Keep Awake would make this complaint worse.
        self.ask("Why won't my laptop stay awake?")
        self.ask('Why did my laptop go to sleep?')
        self.state.update(stayAwakeMode='unlocked')
        self.assertIn('Keep Unlocked', ' '.join(self.ask(question, ['power', 'awake'])['lines']))
        self.state.update(stayAwakeMode='off', autoAwakeReasons=['Claude Code', 'SSH session'])
        self.assertIn('Still kept awake', ' '.join(diagnostics.verify(report, self.fetch)['lines']))
        self.assertIn('Claude Code, SSH session', ' '.join(self.ask(question)['lines']))
        self.state.update(autoAwakeReasons=[], effectiveKeepAwake=False, sleepDelaySeconds=0)
        self.assertIn('Automatic suspend is off', ' '.join(self.ask(question)['lines']))
        with patch('settings.PERSONAL', False):
            self.assertIn('personal login', ' '.join(self.ask(question)['lines']))

    def test_service_probe_and_lost_session(self):
        def fetch(argv):
            self.assertEqual(argv, ['doctor', 'displays'])
            return console_local.handle(argv, lambda args: dict(lines=['Sample monitor'], outputs=[]))

        report = diagnostics.diagnose('Why is my monitor blank?', fetch)
        self.assertIn('No enabled output', ' '.join(report['lines']))
        offline = Mock(side_effect=RuntimeError('private error'))
        result = diagnostics.diagnose('No sound', offline)
        self.assertFalse(result['steps'])
        self.assertIn('/doctor audio', result['lines'][0])
        self.assertFalse(diagnostics.verify(self.ask(action=['bluetooth', 'connect']), offline)['verified'])

    def panel(self, question='audio'):
        def read(argv):
            return self.status if argv == ['status'] else self.fetch(argv)
        return guided.Troubleshoot(self.view, question, read)

    def draw(self, panel, cols=90, height=24):
        lines = []

        def put(y, x, text, style='text'):
            self.assertTrue(0 <= y < height and 0 <= x and x + width(text) < cols, (y, x, text, cols))
            lines.append(text)

        panel.draw(self.view, put, height, cols)
        return '\n'.join(lines)

    def test_doctor_inspect_draft_and_compact_keyboard_mouse(self):
        self.sink['devices'].append(dict(id='private-usb', label='My Headphones', volume=15, mute=False))
        panel = self.panel()
        for cols in (24, 34, 35, 38, 39, 51, 52, 90):
            self.draw(panel, cols, 12)
        display = self.draw(panel)
        self.assertIn('Switch output to My Headphones', display)
        self.assertIn('Ask Assistant', display)
        self.assertNotIn('private', display)
        y, x = next(cell for cell, key in panel.buttons.items() if key == 'i')
        with patch('curses.getmouse', return_value=(0, x, y, 0, curses.BUTTON1_CLICKED)):
            panel.key(self.view, curses.KEY_MOUSE)
        display = self.draw(panel)
        self.assertIn('My Headphones', display)
        self.assertIn('unsent draft', display)
        self.assertIsNone(panel.key(self.view, '\x1b'))
        self.assertFalse(panel.inspect)
        action, draft = panel.key(self.view, 'a')
        self.assertEqual(action, 'chat')
        self.assertIn('2 available', draft)
        for secret in ('My Headphones', 'Speakers', '@sink-', 'private'):
            self.assertNotIn(secret, draft)
        panel.key(self.view, 'y')
        self.view.propose.assert_not_called()
        self.assertEqual(self.settings.method_calls, [])

    def planner(self, panel):
        def rpc(argv):
            if argv[0] == '_plan':
                return console_plan_guard.handle(self.desktop, {}, argv[1:])
            return self.fetch(argv)

        def propose(steps, source):
            self.view.planner = Planner(rpc, console_plans.prepare(steps, rpc), source=source)

        self.view.propose.side_effect = propose
        self.assertEqual(panel.key(self.view, '\n'), 'back')
        panel.close()
        return self.view.planner

    def run_approved(self, planner):
        with patch('console_plan_view.time.sleep'):
            planner.key(self.view, 'y')
            while planner.running:
                planner.future.exception(timeout=2)
                planner.tick(self.view)

    def test_doctor_switch_verify_and_review_undo(self):
        phones = dict(id='private-usb', label='Headphones', mute=False, volume=25)
        self.sink['devices'].append(phones)

        def select(kind, target):
            self.sink['selected'] = next(d for d in self.sink['devices'] if d['id'] == target)

        self.settings.set_media_device.side_effect = select
        planner = self.planner(self.panel())
        self.assertEqual(planner.phase, 'draft')
        planner.key(self.view, '\n')
        self.assertEqual(planner.phase, 'review')
        self.assertTrue(planner.plan.steps[0].reversible)
        self.settings.set_media_device.assert_not_called()
        self.run_approved(planner)
        status, lines = planner.outcomes[0]
        self.assertEqual(status, 'Verified')
        self.assertIn('Before · Speakers', ' '.join(lines))
        self.assertIn('After  · Headphones', ' '.join(lines))
        self.assertEqual(self.sink['selected'], phones)
        planner.key(self.view, 'u')
        self.assertEqual(planner.phase, 'undo')
        self.assertEqual(self.sink['selected'], phones)
        self.run_approved(planner)
        self.assertEqual(self.sink['selected'], self.speakers)
        self.assertEqual(self.settings.set_media_device.call_count, 2)

    def test_doctor_refuses_replacements_before_and_during_review(self):
        panel = self.panel()
        self.speakers['id'] = 'private-replacement'
        panel.key(self.view, '\n')
        self.assertIn('changed', self.draw(panel))
        self.view.propose.assert_not_called()
        planner = self.planner(panel)
        self.speakers['id'] = 'private-other'
        planner.key(self.view, '\n')
        self.assertEqual(planner.phase, 'draft')
        self.assertIn('changed', planner.note)
        planner = self.planner(self.panel())
        planner.key(self.view, '\n')
        self.speakers['id'] = 'private-another'
        self.run_approved(planner)
        self.assertEqual(planner.phase, 'draft')
        self.assertEqual(self.settings.method_calls, [])

    def test_doctor_ambiguous_missing_and_pending_routes(self):
        self.sink['devices'].extend(dict(self.speakers, label='Headphones', id=i) for i in ('a', 'b'))
        self.assertFalse(self.panel().report['steps'])
        self.sink.update(selected=None, devices=[], error='private-error')
        panel = self.panel()
        self.assertNotIn('private', self.draw(panel))
        self.assertEqual(panel.report['steps'][0][:2], ['bluetooth', 'connect'])
        self.headphones.update(connecting=True)
        pending = diagnostics.verify(panel.report, self.fetch)
        self.assertFalse(pending['verified'])
        self.assertIn('Connection pending', ' '.join(pending['lines']))
        self.assertIn('/watch bluetooth', pending['lines'][0])
        panel.key(self.view, 'r')
        self.assertFalse(panel.report['steps'])

    def test_memory_question_sample_does_not_touch_procfs(self):
        for q in ('What’s using all my memory?', "What's using my RAM?", 'Which apps are using memory?',
                  "What's hogging my RAM?", 'Show me what’s eating up my memory', 'Where did all my RAM go?',
                  'Could you tell me which processes are hogging the most memory?',
                  'Which app uses the most memory?'):
            self.assertTrue(diagnostics.matches(q))
            self.assertTrue(guided.guided(q))
        self.assertFalse(diagnostics.matches('Open memory notes'))
        self.assertFalse(diagnostics.matches('/ask What is using my RAM?'))
        with patch('console_dashboard.Samples.system', side_effect=AssertionError), \
             patch('console_monitor.process_rows', side_effect=AssertionError):
            panel = self.panel('What’s using all my memory?')
            display = self.draw(panel)
            self.assertIn('Sample', display)
            self.assertLess(display.index('LumenShell'), display.index('LumenMusic'))
            self.assertNotIn('LumenShell', panel.key(self.view, 'a')[1])
            self.assertFalse(panel.report['steps'])
            self.draw(panel, 24, 12)
            panel.key(self.view, curses.KEY_NPAGE)
            self.draw(panel, 24, 12)
            self.assertGreater(panel.scroll, 0)

    def test_process_names_stay_in_panel_and_sharing_clears_them(self):
        self.status.update(personal_login=True)
        rows = [console_monitor.Process((2345, 1), 'SecretApp', 'S', 3, 2**31, None)]

        def sample(readings, battery):
            readings.series['Memory'].append(72)

        with patch('console_dashboard.Samples.system', sample), \
             patch('console_monitor.process_rows', return_value=(rows, {}, 'Partial list')):
            panel = self.panel('memory')
            cli = diagnostics.diagnose('memory', lambda _: self.status)
        display = self.draw(panel)
        for term in ('SecretApp', '72%', '2.0 GiB', 'Partial list'):
            self.assertIn(term, display)
        panel.key(self.view, 'i')
        self.assertIn('2345', self.draw(panel))
        for value in (json.dumps(cli), panel.key(self.view, 'a')[1]):
            self.assertNotIn('SecretApp', value)
            self.assertNotIn('2345', value)
            self.assertIn('2.0 GiB', value)
        self.status.update(sharing=True)
        self.assertIsNone(panel.key(self.view, 'a'))
        self.assertNotIn('SecretApp', self.draw(panel))
        self.assertIsNone(panel.next_tick)
        self.assertFalse(panel.details)
        self.assertFalse(panel.processes)

    def test_private_status_required_for_reads_drafts_and_reviews(self):
        panel = self.panel()
        for cause in ('redacted', 'locked', 'offline', 'sharing'):
            self.status = dict(personal_login=True, sharing=False)
            self.status[cause] = True
            with patch('console_dashboard.Samples.system', side_effect=AssertionError):
                self.assertFalse(self.panel('memory').report)
            panel.refresh()
            self.assertFalse(panel.report)
            self.assertIsNone(panel.key(self.view, 'a'))
            self.assertIsNone(panel.key(self.view, '\n'))
        self.view.propose.assert_not_called()
        self.status.update(sharing=False)
        panel.key(self.view, 'r')
        self.assertIn('Speakers', self.draw(panel))

    def test_battery_readings_and_draft_are_grounded(self):
        question = 'Why is my battery draining so quickly?'
        self.status.update(personal_login=True)
        self.assertTrue(guided.guided(question))
        self.assertFalse(guided.guided("Why won't my laptop sleep?"))
        self.power(effectiveKeepAwake=True, autoAwakeReasons=['private-app'])
        panel = self.panel(question)
        self.assertIn('Balanced', self.draw(panel))
        self.assertIn('Keep Awake', self.draw(panel))
        action, draft = panel.key(self.view, 'a')
        self.assertEqual(action, 'chat')
        for term in ('24.2 W', '90%', 'Performance'):
            self.assertIn(term, draft)
        self.assertNotIn('private', draft)
        self.state.update(profile='balanced', powerWatts=None)
        panel.key(self.view, '\n')
        self.assertIn('No power draw', self.draw(panel))
        self.assertNotIn('24.2 W', self.draw(panel))
        self.view.propose.assert_not_called()
        self.state.update(charging=True, acOnline=True, source='Plugged in')
        panel.key(self.view, 'r')
        self.assertIn('No discharge', self.draw(panel))
        self.assertFalse(panel.report['steps'])

    def test_preview_battery_uses_only_sample_health_without_repair(self):
        import console_cli

        def rpc(argv):
            if argv == ['status']:
                return self.status
            self.assertEqual(argv, ['power'])
            return dict(available=False, lines=['Personal login required.'])

        with patch('console_cli.rpc', side_effect=rpc), \
             patch('console_dashboard.Samples.system', side_effect=AssertionError), \
             patch('console_monitor.process_rows', side_effect=AssertionError):
            panel = guided.Troubleshoot(self.view, 'battery drain', console_cli.execute)
            self.assertIn('Sample battery rate · 11.8 W', self.draw(panel))
            self.assertFalse(panel.report['steps'])
            self.assertIn('Sample', panel.key(self.view, 'a')[1])
            self.status.update(personal_login=True)
            panel.key(self.view, 'r')
            self.assertIn('Personal login required', self.draw(panel))
            self.assertNotIn('11.8 W', self.draw(panel))

    def test_unavailable_readback_and_unavailable_memory_are_not_verified(self):
        result = diagnostics.verify(self.panel().report, lambda _: {})
        self.assertFalse(result['verified'])
        self.assertIn('Default output unavailable', ' '.join(result['lines']))
        self.status.update(personal_login=True)

        def missing(readings, battery):
            readings.series['Memory'].append(None)

        with patch('console_dashboard.Samples.system', missing), \
             patch('console_monitor.process_rows', side_effect=OSError('private')):
            display = self.draw(self.panel('memory'))
            self.assertIn('Memory use unavailable', display)
            self.assertIn('Process list unavailable', display)
            self.assertNotIn('private', display)
