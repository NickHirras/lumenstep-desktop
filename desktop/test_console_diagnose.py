# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise local explanations and planner compatibility with disposable devices."""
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


QUESTION = "Why aren't my headphones working?"


class Diagnose(unittest.TestCase):
    def setUp(self):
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
        self.assertIn('Automatic sleep is off', ' '.join(self.ask(question)['lines']))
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
