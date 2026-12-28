# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise explicit chat context with disposable, privacy-sensitive snapshots."""
import unittest
from unittest.mock import Mock, call
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_context as context
from console_composer import completion, matches
import console_refs


class DesktopContext(unittest.TestCase):
    def setUp(self):
        self.status = dict(window_count=3, job_count=1, appearance='dark', dnd=True, sharing=False,
                           lines=['private'], workspace='private', device='private')
        self.data = {'status': self.status}
        self.fetch = Mock(side_effect=lambda argv: self.data[argv[0]])

    def summary(self, topic):
        text = context.summary('@context:' + topic, self.fetch)
        self.assertTrue(text.isprintable())
        self.assertNotIn('private', text)
        return text

    def test_local_picker_and_explicit_insertion(self):
        self.assertIn('@context:', console_refs.KINDS)
        self.assertEqual(completion('Help @con', '@context:', True), 'Help @context:')
        catalog = console_refs.message('@context:', self.fetch)
        word, _ = matches(catalog, 'status')[0]
        self.assertEqual(word, '@context:status')
        with self.assertRaises(ValueError):
            context.summary('@context:open', self.fetch)
        self.fetch.assert_not_called()
        text = self.summary('status')
        self.assertEqual(text, '[Status · 3 windows · 1 activity · dark appearance · Do Not Disturb on]')
        self.assertEqual(completion('Help @context:sta', text, True), 'Help ' + text + ' ')
        self.fetch.assert_called_once_with(['status'])
        self.status.update(dnd=False)
        self.assertIn('Do Not Disturb off', self.summary('status'))

    def test_workspace_is_local_to_current_desk_and_omits_titles(self):
        self.data['workspace'] = dict(active=2, workspaces=[dict(name='private')])
        self.data['windows'] = dict(windows=[
            dict(app_id=app, app='private', title='private', workspace=desk)
            for desk, app in [(2, 'LumenEditor'), (2, 'LumenEditor'), (1, 'LumenFiles'),
                              (2, 'private'), (2, 'LumenTerminal')]])
        self.assertEqual(self.summary('workspace'), '[Workspace · Workspace 2 · 4 windows · Editor, Terminal · 1 other window]')
        self.assertEqual(self.fetch.call_args_list, [
            call(['status']), call(['workspace']), call(['windows']), call(['status'])])

    def test_outputs_and_activities_exclude_device_and_job_data(self):
        output = dict(label='private', target='private', selected=True, available=True, volume=0, mute=True)
        self.data['audio'] = dict(outputs=[output, dict(output, selected=False, volume=98)], inputs=[output])
        self.assertEqual(self.summary('audio'), '[Audio · default output 0% · muted]')
        self.data['audio'].update(outputs_error='private')
        with self.assertRaisesRegex(ValueError, '/audio'):
            self.summary('audio')
        job = dict(app='private', label='private', status='private', percent=27, stopping=False)
        self.data['jobs'] = dict(jobs=[job, dict(job, percent=None, stopping=True)])
        self.assertEqual(self.summary('jobs'), '[Jobs · 2 activities · 1 canceling · reported progress 27%]')

    def test_network_and_power_omit_freeform_labels(self):
        self.data['network'] = dict(deviceType='wifi', wireless=True, internet='Portal', manager=True,
                                    connection='private', device='private', ip='private', gateway='private',
                                    vpns=['private'], lines=['private'])
        self.assertEqual(self.summary('network'), '[Network · Wi-Fi link · sign-in required · 1 active VPN]')
        self.data['network'].update(deviceType='private', internet='private', wireless=False, vpns=[])
        self.assertEqual(self.summary('network'), '[Network · Wi-Fi off]')
        self.data['power'] = dict(available=True, present=True, capacity=41, profile='balanced',
                                  saverActive=True, source='private', summary='private')
        self.assertEqual(self.summary('power'), '[Power · battery 41% · battery saver on · balanced profile]')
        self.data['power'].update(hasBattery=True, acOnline=False, powerWatts=11.6, stayAwakeMode='awake',
                                  stayAwakeRemaining=90, autoAwakeReasons=['private'], effectiveKeepAwake=True)
        self.assertEqual(self.summary('power'), '[Power · battery 41% · on battery · 12 W · battery saver on · '
                                                'balanced profile · keep awake on]')
        self.data['power'].update(hasBattery=False, acOnline=True, powerWatts='private', saverActive=False,
                                  stayAwakeMode='unlocked')
        self.assertEqual(self.summary('power'), '[Power · no battery detected · plugged in · balanced profile · '
                                                'keep unlocked on]')
        self.data['power'].update(available=False)
        with self.assertRaisesRegex(ValueError, '/power'):
            self.summary('power')

    def test_privacy_change_or_lost_session_refuses_insertion(self):
        for initial in (dict(sharing=True), dict(redacted=True), {}):
            self.fetch.side_effect = [initial]
            with self.assertRaisesRegex(ValueError, 'sharing'):
                self.summary('network')
        for responses in ([self.status, dict(redacted=True)],
                          [self.status, dict(jobs=[]), dict(sharing=True)],
                          [self.status, dict(jobs=[]), RuntimeError('private')],
                          [OSError('private')], [None]):
            self.fetch.side_effect = responses
            with self.assertRaises(ValueError) as caught:
                self.summary('jobs')
            self.assertNotIn('private', str(caught.exception))

    def test_malformed_measurements_never_become_message_text(self):
        self.status.update(window_count='private')
        with self.assertRaises(ValueError):
            self.summary('status')
        self.data['audio'] = dict(outputs=[dict(selected=True, available=True, mute='private', volume=110)])
        with self.assertRaises(ValueError):
            self.summary('audio')
        self.data['jobs'] = dict(jobs=[dict(label='private', percent='private')])
        self.assertEqual(self.summary('jobs'), '[Jobs · 1 activity]')

    def test_real_broker_starters_stay_visible_and_editable(self):
        from assistant_broker import starter_prompts_for_thread
        prompts = starter_prompts_for_thread({}, ['LumenWatch'])
        rows = context.starters(dict(mode='safe', starters=prompts))
        self.assertEqual([word for word, _ in rows], prompts)
        self.assertIn('Watch', rows[0][0])
        self.fetch.assert_not_called()

    def test_starters_are_for_empty_writable_chats_only(self):
        state = dict(mode='safe', starters=['Try this', 'Another idea', 'Third', 'Fourth'])
        self.assertEqual(context.starters(state), [(s, 'Starter') for s in state['starters'][:3]])
        for override in (dict(mode='full'), dict(problem='Existing draft'), dict(messages=[{}]),
                         dict(older=True), dict(running=True), dict(sharing=True),
                         dict(starters=['\x1b[2J', '', None]), dict(starters='private')):
            self.assertFalse(context.starters(dict(state, **override)))
        self.fetch.assert_not_called()
