# SPDX-License-Identifier: GPL-2.0-or-later
"""Run with /usr/bin/python3 desktop/test_settings_accounts.py. Needs PyGObject, never a real session."""
import os
from pathlib import Path
import re
import tempfile
import time
import unittest
from unittest.mock import call, MagicMock, patch

os.environ.setdefault('XDG_RUNTIME_DIR', tempfile.mkdtemp())
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
import launcher
import settings


class SettingsAccountsTest(unittest.TestCase):
    def stub(self):
        stub = settings.Settings.__new__(settings.Settings)
        stub.channel, stub.last, stub.note = object(), None, ''
        stub.note_page = 0
        stub.folio_state = dict(folios=[], folioRevision=0)
        stub.undo, stub.redo = [], []
        stub.desktop = MagicMock()
        stub.appearance, stub.inputs = MagicMock(), None
        stub.online, stub.publish = MagicMock(), MagicMock()
        stub.popover, stub.process = MagicMock(), MagicMock()
        stub.process.poll.return_value = None
        return stub

    def test_default_model_reaches_writing_tools_and_console_and_can_be_undone(self):
        import assistant_drivers
        import console_inference
        import local_models
        stub = self.stub()
        assistant = stub.desktop.assistant
        assistant.config.default_provider = 'local'
        assistant.providers_snapshot.side_effect = local_models.providers
        keys = ['qwen3-4b', 'gemma3-1b']
        with (tempfile.TemporaryDirectory() as home,
              patch.dict(os.environ, HOME=home, LUMEN_PERSONAL='1', XDG_DATA_HOME=home),
              patch.object(settings, 'PERSONAL', True),
              patch.object(local_models, '_installed', side_effect=keys.__contains__),
              patch.object(local_models, '_recommendation', return_value=keys[0]),
              patch.object(settings.local_runtime, 'status', return_value=dict(available=True))):
            for request, expected in ((['assistant.defaultModel', keys[1]], keys[1]),
                                      (['undo', ''], keys[0]), (['redo', ''], keys[1])):
                stub.dispatch(stub.channel, request)
                self.assertEqual(console_inference.managed_id(), expected)
                self.assertEqual(assistant_drivers.connected_provider(assistant)['model'], expected)
            self.assertEqual(assistant.refresh_inference.call_count, 3)

    def test_local_performance_undo_and_preview(self):
        stub = self.stub()
        with (tempfile.TemporaryDirectory() as home,
              patch.dict(os.environ, HOME=home, LUMEN_PERSONAL='1', XDG_DATA_HOME=home),
              patch.object(settings, 'PERSONAL', True)):
            for message, expected in ((['localPerformance', 'gpu-free'], 'gpu-free'),
                                      (['undo', ''], 'automatic'), (['redo', ''], 'gpu-free')):
                stub.dispatch(stub.channel, message)
                self.assertEqual(settings.local_models.snapshot()['performance'], expected)
            with patch.object(settings, 'PERSONAL', False):
                stub.dispatch(stub.channel, ['localPerformance', 'battery'])
                self.assertEqual(settings.local_models.snapshot()['performance'], 'gpu-free')

    def test_preview_does_not_connect_or_download_models(self):
        stub = self.stub()
        with patch.object(settings, 'PERSONAL', False), patch.object(settings.local_models, 'action') as action:
            stub.dispatch(stub.channel, ['assistant.model', ['connect', 'ollama']])
            stub.dispatch(stub.channel, ['assistant.model', ['install', 'qwen3-4b']])
            stub.dispatch(stub.channel, ['assistant.defaultModel', 'qwen3-4b'])
            action.assert_not_called()

    def test_the_software_for_models_opens_in_store_and_is_noticed_once_installed(self):
        stub = self.stub()
        with (tempfile.TemporaryDirectory() as home,
              patch.dict(os.environ, HOME=home, LUMEN_PERSONAL='1', XDG_DATA_HOME=home),
              patch.object(settings, 'PERSONAL', True),
              patch.object(settings, 'DPKG_STATUS', home + '/status'),
              patch.object(settings.local_runtime, 'status', return_value=dict(available=False)) as status):
            stub.dispatch(stub.channel, ['assistant.model', ['runtime', '']])
            stub.desktop.open.assert_called_once_with('Store', args=['-Package', 'lumenstep-inference'])
            missing = dict(allowed=True, available=False)
            stub._watch_packages(missing)
            watch = stub.packages_watch
            stub._watch_packages(missing)
            self.assertIs(stub.packages_watch, watch)

            def packages_change():
                stub.publish.reset_mock()
                with open(home + '/status-new', 'w') as file:
                    file.write('x')
                os.replace(home + '/status-new', home + '/status')
                end = time.monotonic() + 3
                while time.monotonic() < end and not stub.publish.called:
                    settings.GLib.MainContext.default().iteration(False)
                    time.sleep(.01)
                return stub.publish.called

            self.assertFalse(packages_change())   # another package
            status.return_value = dict(available=True)
            self.assertTrue(packages_change())
            stub._watch_packages(dict(allowed=True, available=True))
            self.assertIsNone(stub.packages_watch)
            self.assertTrue(watch.is_cancelled())

    def test_notifications_use_sender_identity_and_preserve_external_changes(self):
        stub = self.stub()
        host = stub.desktop.notifications
        mail = dict(id='example.mail', name='Mail', mode='panel')
        host.preferences.return_value = dict(chime=True, apps=[mail])

        def save(key, value):
            self.assertEqual(key, mail['id'])
            mail['mode'] = value
        host.set_preference.side_effect = save
        stub.dispatch(stub.channel, ['notifications', ['example.mail', 'history']])
        self.assertEqual(mail['mode'], 'history')
        stub.dispatch(stub.channel, ['undo', ''])
        self.assertEqual(mail['mode'], 'panel')
        stub.dispatch(stub.channel, ['redo', ''])
        self.assertEqual(mail['mode'], 'history')
        mail['mode'] = 'off'
        stub.dispatch(stub.channel, ['undo', ''])
        self.assertEqual(mail['mode'], 'off')
        self.assertIn('changed elsewhere', stub.note)
        self.assertEqual(stub.note_page, settings.PAGES['notifications'])
        # It is about the preference, not about Undo, so it belongs with that preference's row.
        self.assertEqual((stub.note_for, stub.note_error), ('notifications', False))
        stub.dispatch(stub.channel, ['accounts.refresh', ''])
        self.assertIn('changed elsewhere', stub.note)
        self.assertEqual(stub.note_for, 'notifications')

    def test_quiet_topics_preserve_app_exceptions_and_undo(self):
        stub = self.stub()
        host = stub.desktop.notifications
        app = dict(id='example.chat', name='Chat', mode='panel', organize=True)
        topics = dict(news=False)
        host.preferences.return_value = dict(chime=True, apps=[app], topics=topics)

        def save(key, value):
            if key == 'topic:news':
                topics['news'] = value
            else:
                self.assertEqual(key, 'organize:example.chat')
                app['organize'] = value
        host.set_preference.side_effect = save
        stub.dispatch(stub.channel, ['notifications', ['topic:news', True]])
        stub.dispatch(stub.channel, ['notifications', ['organize:example.chat', False]])
        self.assertFalse(app['organize'])
        stub.dispatch(stub.channel, ['undo', ''])
        self.assertTrue(app['organize'])
        self.assertTrue(topics['news'])
        stub.dispatch(stub.channel, ['undo', ''])
        self.assertFalse(topics['news'])
        self.assertEqual(app['mode'], 'panel')

    def test_bad_or_unavailable_notification_preferences(self):
        stub = self.stub()
        host = stub.desktop.notifications
        host.preferences.return_value = dict(chime=True, apps=[dict(id='mail', name='Mail', mode='panel')])
        for value in (None, [], ['chime', 1], ['unknown', 'panel'], ['mail', 'invalid']):
            stub.dispatch(stub.channel, ['notifications', value])
            self.assertIn('Could not save', stub.note)
        host.set_preference.assert_not_called()
        host.set_preference.side_effect = OSError()
        stub.dispatch(stub.channel, ['notifications', ['chime', False]])
        host.set_preference.assert_called_once_with('chime', False)
        self.assertIn('Could not save', stub.note)
        self.assertFalse(stub.undo)
        stub.desktop.notifications = None
        self.assertIsNone(stub.notification_preferences())
        stub.dispatch(stub.channel, ['notifications', ['chime', True]])
        self.assertIn('Could not save', stub.note)

    def test_idle_change_and_reversal_are_private_to_the_active_seat(self):
        stub = self.stub()
        stub.request = MagicMock()
        with tempfile.TemporaryDirectory() as folder, patch.multiple(
                settings, IDLE=Path(folder) / 'delay', SEAT=True, PERSONAL=True):
            stub.dispatch(object(), ['idle', 0])
            self.assertFalse(settings.IDLE.exists())
            stub.dispatch(stub.channel, ['idle', 0])
            self.assertEqual(settings.IDLE.read_text(), '60\n')
            stub.request.assert_called_once_with(b'idle')
            stub.dispatch(stub.channel, ['undo', ''])
            self.assertEqual(settings.IDLE.read_text(), '600\n')
            stub.dispatch(stub.channel, ['idle', -1])
            self.assertEqual(settings.IDLE.read_text(), '600\n')
            self.assertIn('Could not apply', stub.note)

    def test_account_messages_reach_the_model(self):
        stub = self.stub()
        stub.dispatch(stub.channel, ['accounts.toggle', ['id', 'mail', True]])
        stub.online.action.assert_called_once_with('toggle', ['id', 'mail', True])
        stub.publish.assert_called_once()
        self.assertEqual(stub.note, '')

    def test_bad_account_message_is_reported_not_raised(self):
        stub = self.stub()
        stub.online.action.side_effect = ValueError()
        stub.dispatch(stub.channel, ['accounts.toggle', 'nonsense'])
        self.assertIn('Could not apply', stub.note)
        self.assertEqual((stub.note_for, stub.note_error), ('accounts.toggle', True))
        # The next request starts clean: an error is never carried over to another row.
        stub.online.action.side_effect = None
        stub.dispatch(stub.channel, ['accounts.toggle', ['id', 'mail', True]])
        self.assertEqual((stub.note, stub.note_for, stub.note_error), ('', 'accounts.toggle', False))

    def test_model_result_distinguishes_memory_from_download_size(self):
        variants = [dict(weightsSize=size, size=size) for size in (10**9, 5*10**9, 20*10**9)]
        with (patch.object(settings.local_models, '_capacity', return_value=(16 << 30, 8)),
              patch.object(settings.local_models, '_speed', return_value=0),
              patch.object(settings.local_runtime, 'memory_speed', return_value=40),
              patch.object(settings.local_runtime, 'graphics_memory', return_value=3 << 30)):
            self.stub()._enrich_hf_results([dict(name='Sample', quants=variants)])
        small, medium, large = variants
        self.assertEqual(small['performance'], 'Fits in graphics memory')
        self.assertIn('May be slow', medium['performance'])
        self.assertIn('Too large for this computer', large['fitDetail'])
        for variant in variants:
            self.assertGreater(variant['memoryGb'], variant['size'] / 1e9)
            self.assertIn(f"Est. memory {variant['memoryGb']:.1f} GB", variant['fitDetail'])
            self.assertEqual('Context up to' in variant['fitDetail'], variant['fits'])

    def test_a_setting_of_actions_and_ai_opens_on_its_tab(self):
        tabs = settings.ACTIONS_TABS
        for key, tab in (('assistant.defaultProvider', 0), ('assistant.open', 0),
                         ('mcp.enabled', tabs['permissions']), ('mcp.tierWrite', tabs['permissions']),
                         ('assistant.fullAccessDefault', tabs['permissions']),
                         ('assistant.defaultFolderMode', tabs['permissions']),
                         ('assistant.models', tabs['models']), ('localPerformance', tabs['models']),
                         ('assistant.services', tabs['connections']),
                         ('ambient.enabled', tabs['recall']), ('ambient.sources', tabs['recall']),
                         ('ambient.pause', tabs['recall']), ('launcher.webSuggestions', tabs['recall']),
                         ('actions.provider.translate', tabs['recall']), ('actions.providers', tabs['recall']),
                         ('mcp.allowExternalCLIs', tabs['connections']),
                         ('assistant.externalMcp', tabs['connections']), ('assistant.mcpAdd', tabs['connections']),
                         ('assistant.usage', tabs['usage']), ('assistant.usage.check', tabs['usage'])):
            self.assertEqual(settings.actions_tab(key), tab, key)
            self.assertEqual(settings.setting_page(key), settings.PAGES['actions'], key)
        # The page's own source lists the same tabs in the same order.
        source = (Path(settings.__file__).parent / 'LumenSettings.m').read_text()
        self.assertIn('words(@"Assistant|Permissions|Local AI|Actions|Connections', source)
        for key, tab in (('mcp.tierWrite', 1), ('assistant.models', 2), ('ambient.enabled', 3),
                         ('mcp.allowExternalCLIs', 4)):
            self.assertRegex(source, r'\{17,@"%s",[^\n]*,%d\},' % (re.escape(key), tab))
        stub = self.stub()
        stub.desktop.assistant = MagicMock()
        with patch.object(settings.subprocess, 'Popen'):
            stub.show('models')
            stub.show('actions')
            stub.show('actions', focus_key='mcp.tierWrite')
        self.assertEqual([(c.args, c.kwargs) for c in stub.publish.call_args_list],
                         [((17,), dict(tab=tabs['models'])), ((17,), dict(tab=None)),
                          ((17,), dict(tab=tabs['permissions'], focus_key='mcp.tierWrite'))])

    def test_the_usage_tab_says_when_it_shows_and_asks_only_for_a_person(self):
        stub = self.stub()
        assistant = stub.desktop.assistant = MagicMock()
        stub.note = 'Kept.'
        stub.dispatch(stub.channel, ['assistant.usage.watch', True])
        self.assertEqual(stub.note, 'Kept.')   # the page says this by itself, so it clears no answer to a person
        for message in (['assistant.usage.check', None], ['assistant.usage.early_reset', 'codex'],
                        ['assistant.usage.early_reset', ['codex']], ['assistant.usage.early_reset', None]):
            stub.dispatch(stub.channel, message)
        self.assertEqual(assistant.method_calls, [call.show_usage(True), call.usage.check(), call.usage.early_reset('codex')])
        assistant.reset_mock()
        for _ in range(2):   # a window that closes with the tab open says so once
            stub.channel = channel = MagicMock()
            for name in ('displays', 'process'):
                setattr(stub, name, MagicMock())
            settings.Settings.closed(stub, channel)
        self.assertEqual(assistant.method_calls, [call.show_usage(False)])

    def test_the_usage_tab_does_not_look_at_every_agent_again(self):
        stub = self.stub()
        assistant = stub.desktop.assistant = MagicMock()

        def looks():
            count = assistant.refresh_providers.call_count
            assistant.reset_mock()
            return count
        with patch.object(settings.subprocess, 'Popen'):
            stub.show('usage')
            stub.dispatch(stub.channel, ['assistant.refresh', None])   # the page says this when it opens
            stub.dispatch(stub.channel, ['assistant.usage.watch', True])
            stub.dispatch(stub.channel, ['assistant.refresh', None])   # and again every few seconds
            stub.dispatch(stub.channel, ['assistant.usage.check', None])
            self.assertEqual(looks(), 0)
            stub.dispatch(stub.channel, ['assistant.usage.watch', False])   # another tab of the page looks as before
            stub.dispatch(stub.channel, ['assistant.refresh', None])
            self.assertEqual(looks(), 1)
            stub.show('actions')
            stub.dispatch(stub.channel, ['assistant.refresh', None])
            self.assertEqual(looks(), 2)

    def test_personalization_shortcuts_and_row_replies_go_to_their_own_pages(self):
        for page, keys in {
            'appearance': ('gallery.pick', 'wallpaper', 'mode', 'accent'),
            'region': ('clock.format', 'timeZone.set', 'formats.set', 'place.set', 'place.clear'),
            'desktop': ('size', 'position', 'dodge', 'widgets.enabled'),
            'lock': ('startup', 'session.terminalWarning', 'idle'),
        }.items():
            for key in keys:
                self.assertEqual(settings.setting_page(key), settings.PAGES[page], key)
        stub = self.stub()
        with patch.object(settings.subprocess, 'Popen'):
            stub.show('wallpaper')
            stub.show('appearance')
            stub.show('clock')
            stub.show('region')
        self.assertEqual(stub.publish.call_args_list, [call(4, tab=None, focus_key='browse'), call(4, tab=None),
                                                       call(21, tab=None), call(21, tab=None)])

    def test_pages_open_by_name_and_refresh_accounts(self):
        self.assertEqual(settings.PAGES['accounts'], 9)
        self.assertEqual(settings.PAGES['users'], 11)
        self.assertEqual(settings.PAGES['about'], 14)
        self.assertEqual(settings.setting_page('about.refresh'), 14)
        self.assertEqual(settings.setting_page('about.serial'), 14)
        stub = self.stub()
        stub.refresh_system_info = MagicMock()
        with patch.object(settings.subprocess, 'Popen'):
            stub.show('Accounts')
            stub.show('About')
            stub.show('unknown')
        self.assertEqual([c.args for c in stub.publish.call_args_list], [(9,), (14,), (0,)])
        stub.online.refresh.assert_called_once_with()
        stub.refresh_system_info.assert_called_once_with()

    def test_about_dispatch_routes_refresh_and_serial(self):
        stub = self.stub()
        stub.refresh_system_info = MagicMock()
        stub.reveal_serial = MagicMock()
        stub.dispatch(stub.channel, ['about.refresh', ''])
        stub.refresh_system_info.assert_called_once_with()
        stub.dispatch(stub.channel, ['about.serial', ''])
        stub.reveal_serial.assert_called_once_with()

    def test_plain_launch_preserves_the_open_page_but_network_is_an_explicit_destination(self):
        stub = self.stub()
        with patch.object(settings.subprocess, 'Popen') as launch:
            stub.show()
            stub.publish.assert_not_called()
            launch.assert_called_once_with(['wlrctl', 'toplevel', 'focus', 'app_id:LumenSettings'])
            stub.show('network')
            stub.publish.assert_called_once_with(0, tab=None)

    def test_show_settings_request_names_a_page(self):
        with tempfile.TemporaryDirectory() as folder:
            request = Path(folder) / 'show-settings'
            for content, page in (('accounts\n', 'accounts'), ('', None)):
                shell = MagicMock()
                view = MagicMock(settings_request=request, desktop=shell)
                request.write_text(content)
                launcher.Launcher.open_settings(view)
                self.assertFalse(request.exists())
                shell.settings.show.assert_called_once_with(page)
            request.write_bytes(b'\xff\xfe')
            shell = MagicMock()
            launcher.Launcher.open_settings(MagicMock(settings_request=request, desktop=shell))
            shell.settings.show.assert_called_once_with(None)


if __name__ == '__main__':
    unittest.main()
