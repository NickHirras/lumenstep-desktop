# SPDX-License-Identifier: GPL-2.0-or-later
"""No sentence in System Settings names the service behind a control.

A person reads what happened and what to do. NetworkManager, power-profiles-daemon and the rest
are named in the session log, where someone looking for the cause will look. A package is named in
one place only: where it is missing and installing it is what there is to do, as "Install NAME
from Store". Actions & AI keeps stdio and ACP, which that page's readers know.
This reads the sources and runs none of them.
"""
import os
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from test_saved_passwords import NATIVE, ROOT, sentences

# System Settings, and what speaks through its pages and through the panel's own network list.
PYTHON = ('desktop/settings.py', 'desktop/backups.py', 'desktop/backup_secrets.py', 'desktop/file_history.py', 'desktop/online_accounts.py', 'desktop/wifi.py', 'desktop/displays.py',
          'desktop/appearance.py', 'desktop/input_devices.py', 'desktop/user_profile.py', 'desktop/printers.py',
          'desktop/bluetooth.py', 'desktop/casting.py', 'desktop/casting_protocols.py', 'desktop/hardware_report.py',
          'desktop/problem_report.py', 'desktop/crash_reports.py', 'desktop/usage_pulse.py', 'desktop/osk.py', 'desktop/autorotate.py',
          'google/hub.py', 'google/profiles.py', 'google/drive_mount.py', 'google/library_eds.py', 'google/sign_in.py')
SERVICES = re.compile(
    r'(?<![\w/.~_-])(?:NetworkManager|power-profiles-daemon|AccountsService|GNOME Online Accounts|Evolution|'
    r'polkit|systemd|D-Bus|UDisks2?|BlueZ|PipeWire|WirePlumber|rclone|GVfs|labwc|compositor|APT|CUPS|'
    r'Btrfs|snapper|LUKS2?|cryptsetup)(?![\w/_-])')
# A Debian package by its own name: lower case with a hyphen, or one of the two that have none.
PACKAGE = re.compile(r'(?<![\w/.~_-])(?:[a-z][a-z0-9]+(?:-[a-z0-9]+)+|cups)(?![\w/_-])')
WORDS = {'built-in', 'sign-in', 'on-device', 'read-only', 'plug-in', 'full-screen', 'right-click', 'two-finger',
         'one-time', 'pop-up', 'in-app', 'on-screen', 'e-mail', 'wi-fi', 'third-party', 'hands-free', 'opt-in',
         'top-level', 'well-known', 'long-press', 'drag-and-drop', 'up-to-date', 'out-of-date'}


def spoken(text):
    """A sentence or a label, not a key, a path or a list of names a program matches against."""
    return ' ' in text and (text[:1].isupper() or re.search(r'[.!?…]$', text)) and not text.startswith(('/', 'org.'))


def trouble(text):
    if not spoken(text):
        return None
    if SERVICES.search(text):
        return 'names a service'
    packages = [name for name in PACKAGE.findall(text) if name not in WORDS]
    if packages and text[:1].isupper() and re.search(r'\bInstall\b', text) and not text.endswith('from Store.'):
        return 'names a package without saying to install it from Store'
    return None


class ServiceNames(unittest.TestCase):
    def test_python_says_what_happened(self):
        found = []
        for name in PYTHON:
            for text in sentences((ROOT / name).read_text(encoding='utf-8')):
                why = trouble(' '.join(text.split()))
                if why:
                    found.append((name, why, text[:120]))
        self.assertEqual(found, [], 'say what happened and what to do, and log the service')

    def test_settings_says_what_happened(self):
        found = []
        for path in ('desktop/LumenSettings.m', 'desktop/NativeBackupsControls.inc'):
            text = (ROOT / path).read_text(encoding='utf-8', errors='replace')
            text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
            for line in text.splitlines():
                code = line.split('//')[0] if '@"' not in line.partition('//')[2] else line
                for literal in NATIVE.findall(code):
                    why = trouble(literal)
                    if why:
                        found.append((path, why, literal[:120]))
        self.assertEqual(found, [], 'say what happened and what to do')

    def test_assistants_control_for_apps_says_what_it_does(self):
        """In Assistant's window the control for working with apps, its help and its menu use the
        setting's words, and an action leaves out the name of the server it came through."""
        source = (ROOT / 'desktop/LumenAssistant.m').read_text(encoding='utf-8')
        control = source[source.index('[mcpStatusBtn configure:'):]
        said = re.findall(r'@"([^"]*)"', control[:control.index(';')])
        self.assertEqual(len(said), 7, said)
        self.assertEqual([text for text in said if 'MCP' in text], [])
        self.assertLessEqual({'Apps · On', 'Apps · Turn On', 'Let Assistant work with open apps & windows'}, set(said))
        menu = re.search(r'addItemWithTitle:@"([^"]*)" action:@selector\(enableMCP:\)', source)
        self.assertEqual(menu.group(1), 'Work with Open Apps & Windows')
        # Nothing a person reads in that window says MCP: the one string left is what a stored label
        # starts with, which is taken off before a label is shown, in the work log and in a reply from before it.
        log = (ROOT / 'desktop/AssistantWorkLog.inc').read_text(encoding='utf-8')
        named = [text for text in re.findall(r'@"((?:[^"\\]|\\.)*)"', source + log)
                 if re.search(r'mcp', text, re.I) and ' ' in text]
        self.assertEqual(named, ['lumen-mcp · '])
        labels = [line.strip() for line in log.splitlines() if re.search(r'dictStr\(\w+, @"label"\)', line)]
        self.assertEqual(len(labels), 2, labels)
        for line in labels:
            self.assertIn('toolChipWords(', line)
        self.assertIn('actions in your apps (including sending mail and moving files)', source)

    def test_settings_search_names_a_section_as_its_heading_does(self):
        source = (ROOT / 'desktop/LumenSettings.m').read_text(encoding='utf-8')
        heading = re.search(r'\[self heading:@"(External [^"]*)"\]', source).group(1)
        listed = re.search(r'@"assistant\.externalMcp",@"([^"]*)"', source).group(1)
        self.assertEqual(listed, heading)

    def settings_words(self):
        """(shown, searched): what the pages say, and the name and other words each search result has."""
        source = (ROOT / 'desktop/LumenSettings.m').read_text(encoding='utf-8')
        tables = source[:source.index('typedef struct { int page; NSString *key, *name, *aliases; int tab; } Destination;')]
        entries = re.findall(r'^    \{(\d+),\s*@"([^"]*)",\s*@"([^"]*)",\s*@"([^"]*)"', source, re.M)
        body = source[source.index('static const Destination destinations[]'):]
        body = body[body.index('\n};'):]
        titles = re.findall(r'^    \{\d+, \w+, @"([^"]*)", @"([^"]*)"', tables, re.M)
        return ([text for pair in titles for text in pair] + NATIVE.findall(body),
                {key: (name, f'{name} {more}'.lower()) for _, key, name, more in entries})

    def test_suspend_has_one_name_and_two_ways_to_find_it(self):
        """The session menu says Suspend, so every page does. Someone looking for sleep finds it too."""
        shown, searched = self.settings_words()
        shown += NATIVE.findall((ROOT / 'desktop/NativePowerControls.inc').read_text(encoding='utf-8'))
        shown += sentences((ROOT / 'desktop/power.py').read_text(encoding='utf-8'))
        self.assertEqual([text for text in shown if spoken(text) and re.search(r'\bsleep', text, re.I)
                          and '\n' not in text and not text.startswith('LumenStep ')], [])
        for key in ('sleepDelay', 'lidAction', 'criticalAction', 'hibernateAfter'):
            name, words = searched[key]
            self.assertNotIn('sleep', name.lower())
            self.assertIn('sleep', words, key)
            self.assertIn('suspend', words, key)

    def test_sound_displays_and_keyboard_use_everyday_words(self):
        """The old names are still found by a search, and none of them is on a page or in the panel."""
        shown, searched = self.settings_words()
        for name in ('NativeControls.inc', 'NativeQuickSettings.inc', 'NativeOSK.inc'):
            shown += NATIVE.findall((ROOT / 'desktop' / name).read_text(encoding='utf-8'))
        shown += [name for name, _ in searched.values()]
        self.assertEqual([text for text in shown if re.search(r'linux modifier|modifier row|auto-level|calibrate|\band rate\b', text, re.I)], [])
        for key, old in (('osk.modifierRow', 'linux modifier row'), ('source.autoLevel', 'auto-level'), ('display.rate', 'refresh rate')):
            self.assertIn(old, searched[key][1])

    def test_a_switch_is_named_for_what_it_turns_on(self):
        """“Enable Wi-Fi” reads as an order. The switch already says on or off, so its label is the thing."""
        shown, searched = self.settings_words()
        order = re.compile(r'^(?:Enable|Disable|Scan|Stop Scanning|Scanning)\b')
        kept = {'Enable Full Access', 'Enable Full Access (Unsupervised Mode)?'}    # a decision, in a confirmation
        self.assertEqual([text for text in shown if order.match(text) and text not in kept and '%@' not in text], [])
        self.assertEqual([name for name, _ in searched.values() if order.match(name)], [])
        for key, words in {'wireless': 'enable', 'scan': 'scan', 'bluetooth.power': 'enable', 'bluetooth.scan': 'scan',
                           'casting.scan': 'scan', 'continuity.enabled': 'enable'}.items():
            self.assertIn(words, searched[key][1], key)

    def test_marks_the_typeface_lacks_are_drawn(self):
        """Google Sans Flex has no check mark or dot. One from another font has its own size and weight. LMDrawIcon draws them."""
        for name in ('desktop/LumenSettings.m', 'desktop/NativeBackupsControls.inc', 'desktop/NativePanel.inc', 'desktop/NativeQuickSettings.inc',
                     'desktop/NativeConnectivity.inc', 'theme/Lumen.m'):
            source = (ROOT / name).read_text(encoding='utf-8')
            self.assertEqual([text for text in NATIVE.findall(source) if re.search('[✓✔●☑★]', text)], [], name)

    def test_the_rule_reads_what_it_should(self):
        self.assertEqual(trouble('Contacting NetworkManager…'), 'names a service')
        self.assertEqual(trouble('Could not change power mode. Check power-profiles-daemon permissions.'), 'names a service')
        self.assertEqual(trouble('Install lumenstep-inference through APT to run models on this computer.'), 'names a service')
        self.assertEqual(trouble('Install lumenstep-terminal to open this folder here.'),
                         'names a package without saying to install it from Store')
        self.assertIsNone(trouble('Opening this folder here needs Terminal. Install lumenstep-terminal from Store.'))
        self.assertIsNone(trouble("The power mode couldn't be changed. Try again."))
        self.assertIsNone(trouble('Use the built-in sign-in for this account.'))
        self.assertIsNone(trouble('nm-connection-editor'))


if __name__ == '__main__':
    unittest.main()
