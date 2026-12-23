# SPDX-License-Identifier: GPL-2.0-or-later
"""Local request parsing is only a proposal, including every unsupported clause."""
import unittest

from console_intents import parse


class Requests(unittest.TestCase):
    def test_writing_session(self):
        self.assertEqual(
            parse('Set up my writing environment, silence notifications for two hours, '
                  'open my notes and connect my headphones.'),
            [['scene', 'apply', 'writing'], ['quiet', '2h'], ['notes', 'notes'],
             ['bluetooth', 'connect', 'headphones']])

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
