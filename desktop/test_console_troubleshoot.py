# SPDX-License-Identifier: GPL-2.0-or-later
"""Guided doctor investigations with synthetic readings and a disposable profile."""
import curses
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')

import console_local
import console_plan_guard
import console_plans
import console_services
import console_troubleshoot as guided
from console_plan_view import Planner
from console_rich import width


class Investigations(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), XDG_DATA_HOME=str(self.home/'data')))
        self.status = dict(personal_login=True, sharing=False)
        self.settings = Mock()
        self.desktop = NS(settings=self.settings, switcher=NS(sock=object()),
                          capture=NS(locked=lambda: False), file_manager=NS(_session_modal_blocking=lambda: False))
        self.device = dict(name='Private Keyboard', path='/private/path', paired=True, connected=False)
        self.bt = self.settings.bluetooth_service.state = dict(present=True, powered=True, myDevices=[self.device])
        self.power = self.settings.power_controls.state = dict(
            present=True, profile='performance', profiles=['balanced', 'performance'], profileEditable=True)
        self.settings.power_controls.change_profile.side_effect = lambda value: self.power.update(profile=value)
        self.network = dict(manager=True, device='private', connection='Private SSID', ip='192.0.2.5',
                            deviceType='ethernet', internet='Portal', wireless=False, wifi_editable=True,
                            vpn_profiles=[dict(name='Private VPN', active=True)])
        self.resolver = self.enterContext(patch.object(console_local, '_read', return_value=(
            b'nameserver 192.0.2.4\nnameserver ::1\nsearch private.test\nnameserver invalid\n', False)))
        self.outputs = [dict(name='Private screen', enabled=True, mode='2560 × 1440   75.00 Hz', scale=1.25, x=0, y=0),
                        dict(name='Monitor 2', enabled=False)]
        self.disk = dict(total_bytes=100 * 2**30, free_bytes=2**28)
        self.updates = dict(installed=17, incomplete=1, cached_upgrades=3)
        self.health = dict(sample=False, cpu=86, memory=94, busy=152.1, heat=70, profile='performance', jobs=2)
        self.view = Mock()
        self.view.propose.side_effect = self.propose
        self.view.private_desktop.side_effect = lambda: not self.status['sharing']

    def read(self, argv):
        if argv[0] == '_plan':
            return console_plan_guard.handle(self.desktop, {}, argv[1:])
        if argv == ['bluetooth']:
            return console_services.handle(self.desktop, argv)
        return {('status',): self.status, ('network',): self.network, ('power',): self.power,
                ('health',): dict(snapshot=self.health), ('displays',): dict(outputs=self.outputs),
                ('doctor', 'storage'): dict(checks=dict(storage=self.disk)),
                ('doctor', 'updates'): dict(checks=dict(updates=self.updates))}[tuple(argv)]

    def propose(self, steps, source):
        self.view.planner = Planner(self.read, console_plans.prepare(steps, self.read), source=source)

    def panel(self, topic):
        return guided.Troubleshoot(self.view, topic, self.read)

    def review(self, topic):
        panel = self.panel(topic)
        self.assertEqual(panel.key(self.view, '\n'), 'back')
        panel.close()
        planner = self.view.planner
        self.assertTrue(planner.private)
        planner.key(self.view, '\n')
        self.assertEqual(planner.phase, 'review', planner.note)
        self.assertFalse(self.settings.method_calls)
        return planner

    def approve(self, planner):
        with patch('console_plan_view.time.sleep'):
            planner.key(self.view, 'y')
            while planner.running:
                planner.future.exception(timeout=2)
                planner.tick(self.view)

    def draw(self, panel, w=90, h=30):
        output = []
        def put(y, x, text, style='text'):
            self.assertTrue(0 <= y < h and 0 <= x and x + width(text) < w, (y, x, text))
            output.append(text)
        panel.draw(self.view, put, h, w)
        return '\n'.join(output)

    def test_every_topic_inspect_scroll_refresh_and_privacy(self):
        self.assertEqual(guided.TOPICS, ('audio', 'network', 'bluetooth', 'storage',
                                         'performance', 'displays', 'updates'))
        for topic in guided.TOPICS[1:]:
            with self.subTest(topic=topic):
                self.status['sharing'] = False
                panel = self.panel(topic)
                self.assertIn('Findings', self.draw(panel))
                self.draw(panel, 24, 7)
                y, x = next(cell for cell, key in panel.buttons.items() if key == 'i')
                with patch('curses.getmouse', return_value=(0, x, y, 0, curses.BUTTON1_CLICKED)):
                    panel.key(self.view, curses.KEY_MOUSE)
                self.assertIn('Evidence', self.draw(panel))
                panel.key(self.view, curses.KEY_NPAGE)
                self.draw(panel, 24, 7)
                self.assertGreater(panel.scroll, 0)
                action, draft = panel.key(self.view, 'a')
                self.assertEqual(action, 'chat')
                for private in ('private', '192.0.2', '@bt-', str(self.home)):
                    self.assertNotIn(private, draft.lower())
                panel.key(self.view, 'r')
                self.assertTrue(panel.report)
                self.status['sharing'] = True
                self.assertIsNone(panel.key(self.view, 'a'))
                self.assertIsNone(panel.key(self.view, '\n'))
                self.assertFalse(panel.details or panel.facts or panel.report or panel.next_tick)
                self.assertFalse(self.panel(topic).report)
        self.view.propose.assert_not_called()

    def test_network_no_queries_or_secrets_and_changed_radio(self):
        with patch('socket.getaddrinfo', side_effect=AssertionError), patch('subprocess.run', side_effect=AssertionError):
            panel = self.panel('network')
            self.assertIn('sign-in required', self.draw(panel))
            self.assertIn('2 resolver entries', self.draw(panel))
            self.assertNotIn('Private', self.draw(panel))
            self.assertEqual(panel.key(self.view, '\n'), ('draft', '/network wifi on'))
            self.resolver.return_value = b'search private.test\n', False
            self.network.update(wireless=True, internet='Limited')
            self.assertIsNone(panel.key(self.view, '\n'))
            self.assertIn('changed', panel.note)
            self.assertIn('limited connectivity', self.draw(panel))
            self.assertIn('review DNS settings', self.draw(panel))
            self.assertEqual(panel.key(self.view, '\n'), ('draft', '/network'))
            self.resolver.side_effect = ValueError('Private error')
            self.network.update(manager=False, internet='Full')
            panel.key(self.view, 'r')
            self.assertIn('DNS configuration unavailable', self.draw(panel))
            self.assertNotIn('reports internet access', self.draw(panel))
            self.assertNotIn('Private', self.draw(panel))

    def test_privacy_transition_during_read_and_unavailable_probe_recovery(self):
        def disconnect(argv):
            result = self.read(argv)
            if argv == ['displays']:
                self.status['locked'] = True
            return result

        panel = guided.Troubleshoot(self.view, 'displays', disconnect)
        self.assertFalse(panel.report or panel.details or panel.facts)
        self.assertNotIn('Private', self.draw(panel))
        self.status['locked'] = False
        panel.fetch = lambda argv: self.status if argv == ['status'] else dict(redacted=True, outputs=self.outputs)
        panel.key(self.view, 'r')
        self.assertFalse(panel.report)
        panel.fetch = self.read
        panel.key(self.view, 'r')
        self.assertIn('Private screen', self.draw(panel))
        self.status['personal_login'] = False
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertFalse(panel.report)

    def test_bluetooth_replacement_ambiguity_and_pending(self):
        panel = self.panel('bluetooth')
        self.device['path'] = '/private/new'
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertIn('changed', panel.note)
        self.view.propose.assert_not_called()
        self.bt['myDevices'].append(dict(self.device, path='/other'))
        panel.key(self.view, 'r')
        self.assertFalse(panel.report['steps'])
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/bluetooth'))
        self.device['connecting'] = True
        panel.key(self.view, 'r')
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/watch bluetooth'))
        self.bt['myDevices'].clear()
        panel.key(self.view, 'r')
        self.assertIn('pairing mode', self.draw(panel))
        self.bt.update(powered=False)
        panel.key(self.view, 'r')
        self.assertIn('Turn on Bluetooth', self.draw(panel))
        self.assertFalse(self.settings.method_calls)

    def test_bluetooth_review_verify_and_unconfirmed(self):
        planner = self.review('bluetooth')
        self.assertFalse(planner.plan.steps[0].reversible)
        self.status['sharing'] = True
        planner.key(self.view, 'y')
        self.assertFalse(self.settings.method_calls)
        self.status['sharing'] = False
        self.approve(planner)
        self.settings.bluetooth_service.connect_device.assert_called_once_with('/private/path')
        self.assertEqual(planner.outcomes[0][0], 'Unconfirmed')
        self.device['connected'] = True
        self.assertTrue(planner.verify()['verified'])
        self.status['sharing'] = True
        self.assertFalse(planner.verify()['verified'])

    def test_performance_reversible_and_verified(self):
        self.enterContext(patch('settings.PERSONAL', True))
        self.enterContext(patch('settings.SEAT', True))
        panel = self.panel('performance')
        self.assertIn('Memory use is high', self.draw(panel))
        self.assertIn('152.1% of one core', self.draw(panel))
        planner = self.review('performance')
        self.assertTrue(planner.plan.steps[0].reversible)
        self.approve(planner)
        self.assertEqual(planner.outcomes[0][0], 'Verified')
        self.assertEqual(self.power['profile'], 'balanced')
        planner.key(self.view, 'u')
        self.assertEqual(self.power['profile'], 'balanced')
        self.approve(planner)
        self.assertEqual(self.power['profile'], 'performance')
        self.power['profileEditable'] = False
        panel.key(self.view, 'r')
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/status'))

    def test_storage_skips_links_subfolders_and_pipes(self):
        folder = self.home/'Downloads'
        folder.mkdir()
        with open(folder/'private.bin', 'wb') as stream:
            stream.truncate(200 * 2**20)
        (folder/'other').symlink_to(folder/'private.bin')
        os.mkfifo(folder/'pipe')
        (folder/'subfolder').mkdir()
        trash = self.home/'data/Trash/files'
        trash.mkdir(parents=True)
        (trash/'private').write_bytes(b'old')
        panel = self.panel('storage')
        text = self.draw(panel)
        self.assertIn('Less than 1 GiB free', text)
        self.assertIn('200 MiB', text)
        self.assertIn('3 B', text)
        self.assertNotIn('private', text)
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/files ~/Downloads'))
        self.assertEqual((trash/'private').read_bytes(), b'old')
        with patch('console_troubleshoot_topics.time.monotonic', side_effect=range(10)):
            panel.key(self.view, 'r')
        self.assertIn('Partial', self.draw(panel))
        folder.rename(self.home/'other')
        folder.symlink_to(self.home/'other')
        panel.key(self.view, 'r')
        self.assertNotIn('200 MiB', self.draw(panel))

    def test_displays_physical_and_logical(self):
        panel = self.panel('displays')
        for token in ('75.00 Hz', '1.25×', 'Monitor 2 · Off'):
            self.assertIn(token, self.draw(panel))
        self.outputs[:] = [dict(name='Private', width=800, height=600, enabled=True)]
        panel.refresh()
        self.assertIn('75.00 Hz', self.draw(panel))
        panel.key(self.view, 'r')
        self.assertIn('800 × 600 logical', self.draw(panel))
        self.assertIn('Refresh rate unavailable', self.draw(panel))
        self.outputs.clear()
        panel.key(self.view, 'r')
        self.assertIn('cable', self.draw(panel))
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/displays open'))

    def test_updates_inspection_and_draft_only(self):
        panel = self.panel('updates')
        self.assertIn('1 incomplete', self.draw(panel))
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/packages'))
        self.updates.update(incomplete=0, cached_upgrades=None)
        panel.key(self.view, 'r')
        self.assertIn('count unavailable', self.draw(panel))
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/open Store'))
        self.view.propose.assert_not_called()

    def test_preview_uses_no_local_probes_or_changes(self):
        self.status['personal_login'] = False
        self.health['sample'] = True
        with patch('console_troubleshoot_topics._folder', side_effect=AssertionError), \
             patch('console_troubleshoot_topics._dns', side_effect=AssertionError):
            for topic in guided.TOPICS[1:]:
                panel = self.panel(topic)
                self.assertIn('Sample', self.draw(panel))
                self.assertFalse(panel.report['steps'])
                self.assertNotEqual(panel.report.get('draft'), '/network wifi on')

    def test_shell_reports_keep_only_aggregates(self):
        with patch('console_local.Path.glob', return_value=[Path('local_Packages')]), \
             patch('console_local.subprocess.run') as run:
            run.side_effect = [NS(returncode=0, stdout='lumenstep-private\t123\tunpacked\n'),
                               NS(stdout=b'Listing...\nprivate/stable 1.0 amd64 [upgradable from: 0.9]\n')]
            result = console_local.handle(['doctor', 'updates'], self.read)
            self.assertEqual(result['checks']['updates'], dict(installed=0, incomplete=1, cached_upgrades=1))
            self.assertNotIn('private', json.dumps(result))
            self.assertEqual(run.call_args.args[0][-2:], ['list', '--upgradable'])
            run.side_effect = subprocess.TimeoutExpired('private', 5)
            result = console_local.handle(['doctor', 'updates'], self.read)
            self.assertIsNone(result['checks']['updates']['cached_upgrades'])
            self.assertNotIn('private', json.dumps(result))
        self.status['personal_login'] = False
        result = console_local.handle(['doctor', 'performance'], self.read)
        self.assertTrue(result['checks']['performance']['snapshot']['sample'])
        self.assertNotIn('LumenMusic', json.dumps(result))
        self.status['sharing'] = True
        result = console_local.handle(['doctor', 'performance'], self.read)
        self.assertTrue(result['checks']['performance']['unavailable'])
