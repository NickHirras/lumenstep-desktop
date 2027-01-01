# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Imagine without an account, a model process or a network service."""
import base64
from concurrent.futures import CancelledError
import io
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from PIL import Image

import folio
import folio_imagine as imagine


class ImagineTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.cancel = threading.Event()
        self.messages = []
        self.base = folio.Store(self.folder / 'store').get('salt-air')
        self.request = dict(model='offline', prompt='A forest in soft green with editorial serif headings')
        self.addCleanup(imagine.configure, None)
        env = patch.dict(imagine.os.environ, LUMEN_FOLIO_IMAGE_URL='', LUMEN_FOLIO_IMAGE_MODEL='')
        env.start()
        self.addCleanup(env.stop)

    def run_job(self, **changes):
        return imagine.imagine(self.request | changes, self.folder, self.cancel, self.messages.append)

    def fake_model(self, cloud=True, images=False):
        route = ({'id': 'ollama' if cloud else 'local', 'protocol': 'inference'}, 'testing')
        row = dict(id='test:model', name='Test model', cloud=cloud, images=images)
        self.enterContext(patch.object(imagine, '_choices', return_value=[(row, route)]))
        proposals = list(imagine._offline(self.request['prompt'], None))
        generate = self.enterContext(patch.object(imagine, '_generate', return_value=json.dumps(proposals)))
        self.request.update(model='test:model', consent=cloud)
        return generate

    def test_offline_makes_three_distinct_editable_designs(self):
        with patch.object(imagine, '_generate') as generate:
            packs = self.run_job()
        generate.assert_not_called()
        self.assertEqual(3, len({p['name'] for p in packs}))
        self.assertEqual({'frosted', 'plain', 'tinted'}, {p['dark']['treatment'] for p in packs})
        self.assertEqual(3, len({p['light']['accent'] for p in packs}))
        store = folio.Store(self.folder / 'store')
        for pack in packs:
            self.assertIn(pack['light']['heading'], ('Noto Serif', 'Source Serif 4'))
            saved = store.save(pack)
            self.assertEqual(pack['dark'], saved['dark'])
        self.assertNotEqual(packs[0]['light']['accent'], self.run_job(prompt='Purple coast')[0]['light']['accent'])

    def test_follow_up_with_locks_keeps_private_wallpaper_and_crop(self):
        self.base['light'].update(wallpaper='/home/sample/private.png', x=.65, zoom=1.6)
        self.base['dark'].update(font='Custom Font', warmth=.2)
        for result in self.run_job(pack=self.base, locks=['light', 'wallpaper', 'fonts'], images=True):
            self.assertEqual(result['light'], self.base['light'])
            for key in (*imagine.FONTS, *imagine.CROP):
                self.assertEqual(result['dark'][key], self.base['dark'][key])
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_cloud_consent_and_payload_exclude_private_pack_fields(self):
        generate = self.fake_model()
        self.base.update(name='Private Folio', description='Confidential project', author='Secret Name',
                         fonts=[{'file': '/home/sample/font.ttf'}])
        self.base['light'].update(wallpaper='/home/sample/private.png', font='Custom Secret Font')
        with self.assertRaisesRegex(ValueError, 'Confirm'):
            self.run_job(consent=False, pack=self.base)
        for private in ('/home/person/My Photo.png', './photo.png', 'pics/photo.png',
                        'https://example.invalid', 'api_key=confidential', 'data:image/png;base64,AAAA'):
            with self.assertRaisesRegex(ValueError, 'Remove'):
                self.run_job(prompt=f'Use {private}')
        generate.assert_not_called()
        self.run_job(pack=self.base, locks=['colors'])
        sent = generate.call_args.args[1]
        for private in ('/home/sample', 'Private Folio', 'Confidential project', 'Secret Name',
                        'Custom Secret Font', str(self.folder)):
            self.assertNotIn(private, sent)
        self.assertIn(self.base['light']['accent'], sent)
        self.assertIn(self.request['prompt'], sent)

    def test_managed_model_receives_text_only_inference_request(self):
        import local_models
        with patch.object(local_models, 'generate', return_value='answer') as generate:
            self.assertEqual('answer', imagine._generate((dict(id='local', protocol='inference'), 'model'),
                                                         'design brief', self.cancel))
        self.assertEqual(generate.call_args.args[:3],
                         ('local', 'model', [dict(role='user', content='design brief')]))

    def test_catalog_uses_signed_in_safe_routes_and_marks_external_services(self):
        import local_models

        def provider(pid, protocol, status='signed_in'):
            return dict(id=pid, name=pid, protocol=protocol, authState=status,
                        models=[dict(id='one', label='One')])

        broker = Mock()
        broker.providers_snapshot.return_value = [
            provider('claude', 'claude_stream'), provider('copilot', 'acp'),
            provider('codex', 'codex_app_server', 'signed_out')]
        broker._provider_spec.return_value = dict(id='claude', protocol='claude_stream')
        imagine.configure(broker)
        with patch.object(local_models, 'providers', return_value=[
                provider('local', 'inference'), provider('ollama', 'inference')]):
            rows = {row['id']: row for row in imagine.models()}
        self.assertEqual({'offline', 'local:one', 'ollama:one', 'claude:one'}, rows.keys())
        self.assertFalse(rows['local:one']['cloud'])
        self.assertTrue(rows['ollama:one']['cloud'])
        self.assertTrue(rows['claude:one']['cloud'])

    def test_bad_provider_data_cannot_reference_files_or_return_invalid_colors(self):
        generate = self.fake_model(cloud=False)
        good = list(imagine._offline('violet', None))
        for key, value in [('wallpaper', '/tmp/picture.png'), ('accent', '#000'),
                           ('ink', '#FFFFFF'), ('mono', 'Inter')]:
            proposals = json.loads(json.dumps(good))
            proposals[-1]['light'][key] = value
            generate.return_value = json.dumps(proposals)
            with self.assertRaises(ValueError):
                self.run_job(images=True)
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_procedural_pairs_are_distinct_rgb_pngs_and_respect_variant_lock(self):
        packs = self.run_job(images=True)
        pictures = [Path(pack[mode]['wallpaper']) for pack in packs for mode in folio.SCHEMES]
        self.assertEqual(6, len({p.read_bytes() for p in pictures}))
        for path in pictures:
            self.assertTrue(path.is_relative_to(self.folder))
            with Image.open(path) as image:
                self.assertEqual(('RGB', 'PNG', (1440, 900)), (image.mode, image.format, image.size))
        for pack in self.run_job(images=True, pack=self.base, locks=['dark']):
            self.assertEqual(pack['dark'], self.base['dark'])
            self.assertTrue(Path(pack['light']['wallpaper']).is_file())

    def test_cancel_discards_partial_art_and_leaves_existing_files(self):
        keep = self.folder / 'keep'
        keep.touch()

        def draw(path, *_):
            path.write_bytes(b'partial')
            self.cancel.set()

        with patch.object(imagine, '_procedural', side_effect=draw):
            with self.assertRaises(CancelledError):
                self.run_job(images=True)
        self.assertEqual([keep], list(self.folder.iterdir()))

    def test_cancel_during_provider_failure_takes_precedence(self):
        generate = self.fake_model()

        def stopped(*_):
            self.cancel.set()
            raise RuntimeError('Stopped')

        generate.side_effect = stopped
        with self.assertRaises(CancelledError):
            self.run_job(images=True)
        self.assertEqual([], list(self.folder.iterdir()))

    def test_image_adapter_posts_only_composition_and_colors(self):
        original = io.BytesIO()
        Image.new('RGB', (12, 8), 'red').save(original, 'PNG')
        response = Mock(status=200)
        response.read.return_value = json.dumps(
            {'data': [{'b64_json': base64.b64encode(original.getvalue()).decode()}]}).encode()
        with patch.object(imagine.http.client, 'HTTPConnection') as factory:
            connection = factory.return_value
            connection.getresponse.return_value.__enter__.return_value = response
            result = imagine._service_picture((4780, 'picture-model'), 'coast', self.base['light'],
                                              'light', self.cancel)
        factory.assert_called_once_with('127.0.0.1', 4780, timeout=5)
        method, path, raw, headers = connection.request.call_args.args
        self.assertEqual(('POST', '/v1/images/generations'), (method, path))
        payload = json.loads(raw)
        self.assertEqual('b64_json', payload['response_format'])
        self.assertIn('sunlit daylight', payload['prompt'])
        self.assertIn(self.base['light']['accent'], payload['prompt'])
        self.assertNotIn(self.base['name'], raw)
        self.assertEqual({'Content-Type': 'application/json'}, headers)
        self.assertEqual((12, 8), folio._decode(result).size)

    def test_real_art_pair_falls_back_as_a_pair(self):
        with patch.dict(imagine.os.environ, LUMEN_FOLIO_IMAGE_MODEL='picture-model',
                        LUMEN_FOLIO_IMAGE_URL='http://127.0.0.1:4780/v1/images/generations'):
            self.assertEqual((4780, 'picture-model'), imagine._image_service())
            with patch.object(imagine, '_service_picture', side_effect=[b'first', ValueError()]) as picture:
                packs = self.run_job(model=imagine.ART_SERVICE, images=True, consent=True)
        self.assertEqual(['light', 'dark'], [call.args[-2] for call in picture.call_args_list])
        for pack in packs:
            for mode in folio.SCHEMES:
                self.assertEqual((1440, 900), folio._decode(Path(pack[mode]['wallpaper']).read_bytes()).size)

    def test_real_art_saves_three_pairs_and_requires_consent(self):
        with patch.dict(imagine.os.environ, LUMEN_FOLIO_IMAGE_MODEL='picture-model',
                        LUMEN_FOLIO_IMAGE_URL='http://127.0.0.1:4780/v1/images/generations'):
            with patch.object(imagine, '_service_picture', return_value=b'real PNG') as picture:
                with self.assertRaisesRegex(ValueError, 'Confirm'):
                    self.run_job(model=imagine.ART_SERVICE, images=True, consent=False)
                picture.assert_not_called()
                packs = self.run_job(model=imagine.ART_SERVICE, images=True, consent=True)
        self.assertEqual(['light', 'dark'] * 3, [call.args[-2] for call in picture.call_args_list])
        for pack in packs:
            for mode in folio.SCHEMES:
                self.assertEqual(b'real PNG', Path(pack[mode]['wallpaper']).read_bytes())

    def test_real_art_never_accepts_remote_or_credentialed_url(self):
        for url in ('https://example.invalid:443/v1/images/generations',
                    'http://user:secret@127.0.0.1:4780/v1/images/generations',
                    'http://127.0.0.1:4780/v1/images/generations?key=secret'):
            with patch.dict(imagine.os.environ, LUMEN_FOLIO_IMAGE_MODEL='sample', LUMEN_FOLIO_IMAGE_URL=url):
                self.assertIsNone(imagine._image_service())


if __name__ == '__main__':
    unittest.main()
