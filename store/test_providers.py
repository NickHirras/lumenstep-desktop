# SPDX-License-Identifier: GPL-2.0-or-later
"""Store dispatch tests with private state and no host services."""
from contextlib import redirect_stderr, redirect_stdout
import fcntl
from io import StringIO
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

from . import providers


class StoreDispatch(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.service = Mock()
        self.service.handle.return_value = {'items': []}
        for context in (patch.dict(os.environ, XDG_STATE_HOME=temp.name),
                        patch.dict(sys.modules, snap_provider=self.service),
                        patch.object(providers, 'OFFLINE', False),
                        patch.object(providers, 'PREVIEW', False)):
            context.start()
            self.addCleanup(context.stop)
        self.marker = providers.state_file('snap')

    def call(self, op, **kwargs):
        return providers.dispatch(dict(provider='snap', op=op, **kwargs), lambda *args: None)

    def test_provider_failure_logs_only_the_exception_type(self):
        request = StringIO(json.dumps({'provider': 'sample provider', 'op': 'sample operation'}))
        stderr = StringIO()
        with patch.object(sys, 'stdin', request), patch.object(providers.signal, 'alarm'), \
                redirect_stderr(stderr), redirect_stdout(StringIO()):
            providers.main()
        self.assertEqual(stderr.getvalue(), 'Store provider failed: ValueError\n')

    def test_preview_never_reaches_a_service(self):
        with patch.object(providers, 'PREVIEW', True):
            self.assertEqual(self.call('search', query='gimp')['items'][0]['title'], 'GIMP')
            self.assertIn('plan', self.call('review'))
            self.assertIn('error', self.call('apply'))
            self.service.handle.assert_not_called()
            self.assertFalse(self.marker.exists())

    def test_apps_are_told_from_parts_and_named(self):
        with tempfile.TemporaryDirectory() as folder:
            for name, text in {
                    'browser': '[Desktop Entry]\nType=Application\nName=Web\u202e Browser\n[Desktop Action new]\nName=New Window\n',
                    'hidden': '[Desktop Entry]\nType=Application\nName=Helper\nNoDisplay=true\n',
                    'one': '[Desktop Entry]\nType=Application\nName=Writer\n',
                    'two': '[Desktop Entry]\nType=Application\nName=Calc\n'}.items():
                Path(folder, name + '.desktop').write_text(text, encoding='utf-8')
            found = providers.launchers(folder, f'browser-stable:amd64: {folder}/browser.desktop\n'
                                                f'libhelper: {folder}/hidden.desktop\noffice: {folder}/one.desktop\n'
                                                f'office: {folder}/two.desktop\ngone: {folder}/gone.desktop\n'
                                                f'elsewhere: /etc/passwd\n')
        names = providers.app_names([dict(package='paint', name='Paint')], found)
        self.assertEqual(names, {'paint': 'Paint', 'browser-stable': 'Web Browser', 'office': ''})

    def test_offline_reads_inventory_only(self):
        with patch.object(providers, 'OFFLINE', True):
            self.assertEqual(self.call('catalog'), {'items': []})
            for op in ('search', 'updates', 'detail', 'review', 'apply'):
                self.assertIn('error', self.call(op))
            self.service.handle.assert_called_once()

    def test_interrupted_change_reports_once_and_never_replays(self):
        self.service.handle.side_effect = RuntimeError()
        with self.assertRaises(RuntimeError):
            self.call('apply', plan={'path': '/private/file'})
        self.assertEqual(self.marker.read_bytes(), b'')
        self.service.handle.side_effect = [{'items': []}, {'items': []}]
        self.assertTrue(self.call('catalog')['interrupted'])
        self.assertNotIn('interrupted', self.call('catalog'))
        self.assertEqual([c.args[0]['op'] for c in self.service.handle.call_args_list],
                         ['apply', 'catalog', 'catalog'])

    def test_live_change_is_neither_repeated_nor_marked_interrupted(self):
        self.marker.parent.mkdir(parents=True)
        self.marker.touch()
        with self.marker.with_suffix('.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn('error', self.call('apply'))
            self.assertNotIn('interrupted', self.call('catalog'))
            self.assertTrue(self.marker.exists())
            self.service.handle.assert_called_once()
        self.call('apply')
        self.assertFalse(self.marker.exists())

    def test_media_rejects_untrusted_locations_and_private_destinations(self):
        with patch.object(providers.socket, 'getaddrinfo', return_value=[
                (None, None, None, None, ('127.0.0.1', 443)),
                (None, None, None, None, ('fd00::1', 443))]), \
                patch.object(providers.subprocess, 'run') as fetch:
            for url in ('file:///etc/passwd', str(Path(__file__).resolve()),
                        'http://example.org/', 'https://user@example.org/',
                        'https://example.org:9000/', 'https://example.org/image'):
                self.assertIsNone(providers.image_bytes(url))
            fetch.assert_not_called()

    def test_public_media_request_pins_dns_disables_redirects_and_bounds_io(self):
        with patch.object(providers.socket, 'getaddrinfo', return_value=[
                (None, None, None, None, ('93.184.216.34', 443))]), \
                patch.object(providers.subprocess, 'run') as fetch:
            providers.image_bytes('https://example.org/artwork')
            args = fetch.call_args.args[0]
            self.assertIn('example.org:443:93.184.216.34', args)
            self.assertNotIn('--location', args)
            self.assertIn('--max-filesize', args)
            self.assertIn('--max-time', args)
            self.assertIn('timeout', fetch.call_args.kwargs)


if __name__ == '__main__':
    unittest.main()
