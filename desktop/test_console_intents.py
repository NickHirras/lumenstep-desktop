# SPDX-License-Identifier: GPL-2.0-or-later
"""Local request parsing is only a proposal, including every unsupported clause."""
import unittest
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_intents import blocked, parse


class Requests(unittest.TestCase):
    def test_writing_session(self):
        self.assertEqual(
            parse('Set up my writing environment, silence notifications for two hours, '
                  'open my notes and connect my headphones.'),
            [['scene', 'apply', 'writing'], ['quiet', '2h'], ['notes', 'notes'],
             ['bluetooth', 'connect', 'headphones']])

    def test_meeting_requests_do_not_close_apps_or_assume_a_document(self):
        self.assertEqual(
            parse('Could you hide desktop widgets, snooze my notifications for a half hour, '
                  'keep my laptop from going to sleep for an hour and bring up Mail and Calendar?'),
            [['widgets', 'disable'], ['quiet', '30m'], ['power', 'awake', '1h'],
             ['open', 'Mail'], ['open', 'Calendar']])
        self.assertEqual(parse('Show my widgets, unmute my alerts and let my laptop sleep again'),
                         [['widgets', 'enable'], ['quiet', 'off'], ['power', 'awake', 'off']])
        self.assertEqual(parse('Close distractions, silence notifications and keep the screen awake'),
                         [['?', 'Close distractions'], ['quiet', 'on'], ['power', 'awake', 'on']])
        self.assertEqual(parse('Bring up my notes and then fire up Editor'),
                         [['notes', 'notes'], ['open', 'Editor']])
        self.assertEqual(parse('Take me to desk 2 and open up "System Settings"'),
                         [['workspace', 'switch', '2'], ['open', 'System Settings']])

    def test_absolute_levels_only(self):
        self.assertEqual(parse('Turn down the volume to 35% and increase my screen brightness to 70 percent'),
                         [['audio', 'volume', '35'], ['power', 'brightness', '70']])
        self.assertEqual(parse('Reduce the brightness to 20%, then turn up my audio volume to 80%'),
                         [['power', 'brightness', '20'], ['audio', 'volume', '80']])
        for text in ('raise the volume by 20%', 'reduce brightness 5%', 'turn down volume',
                     'turn up my volume 10%', 'lower volume 20', 'turn down screen brightness to 0%'):
            self.assertEqual(parse(text), [['?', text]])

    def test_blocked_requests_do_not_get_reinterpreted(self):
        for text in ('Open Mail while I am away', 'Maybe bring up Calendar', 'Do not turn on battery saver',
                     'Turn down volume to 30% in case I get a call', 'Once I leave, snooze notifications',
                     'Open Mail and then', 'I wouldn’t open Mail', 'Bring up Mail as soon as I get home'):
            self.assertTrue(blocked(text), text)
            self.assertEqual(parse(text), [['?', text]])
        for text in ('close all windows', 'reboot', 'delete the old folders', '/dev build', 'exit | cat',
                     'turn my volume down by 20%', 'keep unlocked', 'turn up the brightness by 15%',
                     'hide these until tomorrow', '', ' ', None, 'x'*4097, 'open "Mail', 'open Mail\nquit'):
            self.assertTrue(blocked(text), text)
        for text in ('Make the desktop easier to see', 'Open "If and When"', 'Launch “Don’t Close”'):
            self.assertFalse(blocked(text), text)

    def test_literal_names_and_conjunctions(self):
        self.assertEqual(
            parse('Could you please restore the “Reading, Tea and Coffee” layout, '
                  'then open "Research and Writing.md" and connect to my Bluetooth Studio Buds?'),
            [['scene', 'apply', 'Reading, Tea and Coffee'], ['notes', 'Research and Writing.md'],
             ['bluetooth', 'connect', 'Studio Buds']])
        self.assertEqual(parse("Open 'A; B' and then run my Work Day workflow, please."),
                         [['open', 'A; B'], ['run', 'Work Day']])
        self.assertEqual(parse("Please, open Mail, Calendar and Contacts. Start Terminal!"),
                         [['open', 'Mail'], ['open', 'Calendar'], ['open', 'Contacts'], ['open', 'Terminal']])
        self.assertEqual(parse('Open "No, thanks!" and "If and When"'),
                         [['open', 'No, thanks!'], ['open', 'If and When']])
        self.assertEqual(parse('Launch “Noël’s  Studio”.'), [['open', 'Noël’s  Studio']])
        self.assertEqual(parse("Open Nora's Song.txt"), [['notes', "Nora's Song.txt"]])
        self.assertEqual(parse('Open document “Field Notes.MD”'), [['notes', 'Field Notes.MD']])

    def test_workflows_scenes_and_workspaces(self):
        for phrase, expected in (
            ('apply scene "Night Shift"', ['scene', 'apply', 'Night Shift']),
            ('restore Writing', ['scene', 'apply', 'Writing']),
            ('set up my studio layout', ['scene', 'apply', 'studio']),
            ('activate my Morning scene', ['scene', 'apply', 'Morning']),
            ('run Focus workflow', ['run', 'Focus']),
            ('start workflow named "Team Sync"', ['run', 'Team Sync']),
            ('run Morning', ['run', 'Morning']),
            ('go to my Work workspace', ['workspace', 'switch', 'Work']),
            ('switch workspaces to Studio', ['workspace', 'switch', 'Studio']),
            ('switch to desk 2', ['workspace', 'switch', '2']),
            ('move to workspace "Deep Work"', ['workspace', 'switch', 'Deep Work']),
        ):
            with self.subTest(phrase=phrase):
                self.assertEqual(parse(phrase), [expected])

    def test_quiet_mode(self):
        for phrase, expected in (
            ('Turn on Do Not Disturb', 'on'),
            ('turn do not disturb off', 'off'),
            ('resume notifications', 'off'),
            ('DND on for the next 30 minutes', '30m'),
            ('pause notifications for thirty minutes', '30m'),
            ('Quiet for 2hrs', '2h'),
            ('quiet for 1440 min', '1440m'),
            ('silence notifications for half an hour', '30m'),
            ('ENABLE QUIET MODE FOR AN HOUR', '1h'),
            ('Don’t disturb me for five minutes', '5m'),
            ('mute my notifications for 24h', '24h'),
        ):
            with self.subTest(phrase=phrase):
                self.assertEqual(parse(phrase), [['quiet', expected]])

    def test_clock_times_allow_only_a_complete_quiet_request(self):
        for text, end in (('Silence notifications until 4pm', '16:00'),
                          ('Could you pause my notifications until 4:05 PM?', '16:05'),
                          ('Do not disturb until 4 p.m.', '16:00'),
                          ('Enable do not disturb till 16:30', '16:30'),
                          ('quiet until midnight', '00:00'), ('DND until noon', '12:00'),
                          ('Mute alerts until 12 am', '00:00'), ('Quiet until 12pm', '12:00')):
            self.assertEqual(parse(text), [['quiet', 'until', end]])
        self.assertEqual(parse('Mute audio and quiet until 4pm'),
                         [['audio', 'mute'], ['quiet', 'until', '16:00']])
        for text in ('Open Mail until 4pm and mute audio', 'mute notifications until 5',
                     'silence notifications until 4pm unless I get a call', 'quiet until 12:99',
                     'quiet until 13pm', 'DND until 24:00', 'DND until 4 pm tomorrow'):
            self.assertEqual(parse(text), [['?', text]])
        self.assertEqual(parse('Open "Until Dawn"'), [['open', 'Until Dawn']])

    def test_window_arrangement_is_one_review(self):
        for text in ('Put Terminal on the right and Editor on the left',
                     'Could you snap the Terminal window to the right and move Editor to the left?',
                     'Place Terminal right, Editor left.', 'Tile Terminal right and tile Editor left'):
            self.assertEqual(parse(text), [['windows', 'tile', 'Terminal', 'right', 'Editor', 'left']])
        self.assertEqual(parse('Move "System Settings" to the left side'),
                         [['windows', 'tile', 'System Settings', 'left']])
        self.assertEqual(parse('Snap @25 to the top and @26 to the bottom'),
                         [['windows', 'tile', '@25', 'top', '@26', 'bottom']])
        self.assertEqual(parse('Move to workspace Left'), [['workspace', 'switch', 'Left']])
        self.assertEqual(parse('Put Editor on the left and delete my notes'),
                         [['windows', 'tile', 'Editor', 'left'], ['?', 'delete my notes']])

    def test_appearance_and_devices(self):
        for phrase, expected in (
            ('switch to dark mode', ['theme', 'dark']),
            ('set my theme to light', ['theme', 'light']),
            ('use automatic appearance', ['theme', 'auto']),
            ('mute audio', ['audio', 'mute']),
            ('unmute my speakers', ['audio', 'unmute']),
            ('set volume to 45%', ['audio', 'volume', '45']),
            ('raise the volume to 100 percent', ['audio', 'volume', '100']),
            ('turn the volume down to 0', ['audio', 'volume', '0']),
            ('switch audio output to my Conference Speakers', ['audio', 'use', 'Conference Speakers']),
            ('use "USB-C" for audio', ['audio', 'use', 'USB-C']),
            ('reconnect to “MX Ergo Mouse”', ['bluetooth', 'connect', 'MX Ergo Mouse']),
            ('disconnect from my Bluetooth headset', ['bluetooth', 'disconnect', 'headset']),
        ):
            with self.subTest(phrase=phrase):
                self.assertEqual(parse(phrase), [expected])

    def test_power(self):
        for phrase, expected in (
            ('keep awake', 'awake on'), ('Keep awake for two hours', 'awake 2h'),
            ('keep my laptop awake for 60 minutes', 'awake 1h'), ('prevent sleep for 30 minutes', 'awake 30m'),
            ('keep awake while agents run', 'awake agents'), ('allow sleep', 'awake off'),
            ('turn off keep awake', 'awake off'), ('switch to power saver', 'profile power-saver'),
            ('set power mode to performance', 'profile performance'), ('balanced power mode', 'profile balanced'),
            ('set brightness to 60 percent', 'brightness 60'), ('dim the screen to 5%', 'brightness 5'),
            ('turn on battery saver', 'saver on'), ('turn battery saver off', 'saver off'),
            ('disable battery saver', 'saver off'),
        ):
            with self.subTest(phrase=phrase):
                self.assertEqual(parse(phrase), [['power', *expected.split()]])
        for text in ('keep unlocked', 'turn on keep unlocked for an hour', 'balanced', 'set brightness to 0%',
                     'set brightness to 101%', 'keep awake until 5', 'keep awake while I read',
                     "don't keep awake", 'set keyboard brightness to 30'):
            with self.subTest(text=text):
                self.assertEqual(parse(text), [['?', text]])
        self.assertEqual(parse('switch to Performance workspace'), [['workspace', 'switch', 'Performance']])

    def test_no_silent_partial_match(self):
        self.assertEqual(parse('Open Editor, delete old notes and then switch to light mode'),
                         [['open', 'Editor'], ['?', 'delete old notes'], ['theme', 'light']])
        self.assertEqual(parse('Open Editor and reboot'), [['open', 'Editor'], ['?', 'reboot']])
        for text in (
            'open Mail and', 'unmute then',
            'Do not open Mail', "don't restore my Writing layout", 'if I get home, launch Editor',
            'Mute audio unless I am on a call', 'Open Mail or Calendar', 'Never mute audio',
            'Turn off notifications until 5', 'quiet for 0m', 'quiet for 25 hours', 'DND for 1441 min',
            'quiet for 1.5h', 'set volume to 200%', 'lower the volume by 5', 'connect to Wi-Fi',
            'open "Mail', 'open “Mail"', 'open ""', 'open --stdin', '$(touch example)',
            'Open Editor && reboot', 'Open Editor | cat', 'open `example`', '/dev build',
        ):
            with self.subTest(text=text):
                self.assertEqual(parse(text), [['?', text]])

    def test_bounds_and_controls(self):
        for value in ('', ' ', 'x'*4097, 'open Mail\nquit', 'open \x1b[1mEditor', 'open \u202efoo', None):
            with self.assertRaises(ValueError):
                parse(value)
