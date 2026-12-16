# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and GTK widget tests for desktop/media.py."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import media


class MediaLogicTests(unittest.TestCase):
    def test_audio_devices_parses_sinks_and_filters_monitors(self):
        sinks = [
            {
                'name': 'alsa_output.builtin',
                'description': 'Built-in Speakers',
                'mute': False,
                'volume': {'front-left': {'value': 32768}, 'front-right': {'value': 43909}},
            },
            {
                'name': 'alsa_output.hdmi',
                'description': 'HDMI Audio',
                'mute': True,
                'volume': {},
            },
        ]
        sources = [
            {
                'name': 'alsa_output.builtin.monitor',
                'description': 'Monitor of Built-in Speakers',
                'mute': False,
                'volume': {'front-left': {'value': 65536}},
            },
            {
                'name': 'other_monitor',
                'description': 'Tagged monitor',
                'properties': {'device.class': 'monitor'},
                'mute': False,
                'volume': {'front-left': {'value': 65536}},
            },
            {
                'name': 'alsa_input.usb_mic',
                'description': 'USB Studio Mic',
                'mute': False,
                'volume': {'mono': {'value': 52429}},
            },
            {
                'name': 'alsa_input.headset',
                'description': 'Headset Mic',
                'mute': True,
                'volume': {'mono': {'value': 16384}},
            },
        ]

        def fake_runner(*args):
            if args == ('pactl', 'get-default-sink'):
                return 'alsa_output.builtin'
            if args == ('pactl', '--format=json', 'list', 'sinks'):
                return json.dumps(sinks)
            if args == ('pactl', 'get-default-source'):
                return 'alsa_input.usb_mic'
            if args == ('pactl', '--format=json', 'list', 'sources'):
                return json.dumps(sources)
            raise AssertionError(args)

        sink_info = media.audio_devices('sink', runner=fake_runner)
        self.assertEqual(len(sink_info['devices']), 2)
        self.assertEqual(sink_info['selected']['id'], 'alsa_output.builtin')
        self.assertEqual(sink_info['selected']['volume'], 67)
        self.assertFalse(sink_info['selected']['mute'])
        self.assertEqual(sink_info['devices'][1]['volume'], 0)
        self.assertTrue(sink_info['devices'][1]['mute'])

        source_info = media.audio_devices('source', runner=fake_runner)
        self.assertEqual([d['id'] for d in source_info['devices']], ['alsa_input.usb_mic', 'alsa_input.headset'])
        self.assertEqual(source_info['selected']['id'], 'alsa_input.usb_mic')
        self.assertEqual(source_info['selected']['volume'], 80)

    def test_audio_devices_disambiguates_duplicate_descriptions(self):
        sinks = [
            {'name': 'usb1', 'description': 'USB Audio', 'mute': False, 'volume': {'mono': {'value': 65536}}},
            {'name': 'usb2', 'description': 'USB Audio', 'mute': False, 'volume': {'mono': {'value': 65536}}},
        ]

        def runner(*args):
            if args == ('pactl', 'get-default-sink'):
                return 'usb1'
            return json.dumps(sinks)

        info = media.audio_devices('sink', runner=runner)
        self.assertEqual([d['label'] for d in info['devices']], ['USB Audio (usb1)', 'USB Audio (usb2)'])

    def test_audio_request_validation(self):
        data = {
            'sink': {
                'devices': [{'id': 'spk', 'label': 'Speakers', 'volume': 50, 'mute': False}],
                'selected': {'id': 'spk', 'label': 'Speakers', 'volume': 50, 'mute': False},
            },
            'source': {
                'devices': [
                    {'id': 'mic1', 'label': 'Mic 1', 'volume': 80, 'mute': False},
                    {'id': 'mic2', 'label': 'Mic 2', 'volume': 60, 'mute': True},
                ],
                'selected': {'id': 'mic1', 'label': 'Mic 1', 'volume': 80, 'mute': False},
            },
        }
        self.assertEqual(media.audio_request(data, 'sink.volume', 42), ('pactl', 'set-sink-volume', 'spk', '42%'))
        self.assertEqual(media.audio_request(data, 'sink.mute', True), ('pactl', 'set-sink-mute', 'spk', '1'))
        self.assertEqual(media.audio_request(data, 'sink.mute', 0), ('pactl', 'set-sink-mute', 'spk', '0'))
        self.assertEqual(media.audio_request(data, 'source.device', 'mic2'), ('pactl', 'set-default-source', 'mic2'))
        self.assertEqual(media.audio_request(data, 'source.volume', 75), ('pactl', 'set-source-volume', 'mic1', '75%'))
        self.assertEqual(media.audio_request(data, 'source.mute', 1), ('pactl', 'set-source-mute', 'mic1', '1'))

        with self.assertRaises(ValueError):
            media.audio_request(data, 'sink.device', 'missing')
        with self.assertRaises(ValueError):
            media.audio_request(data, 'sink.volume', 120)
        with self.assertRaises(ValueError):
            media.audio_request(data, 'sink.volume', True)
        with self.assertRaises(ValueError):
            media.audio_request(data, 'webcam.volume', 50)

    def test_discover_webcams_filters_metadata_and_disambiguates_names(self):
        with tempfile.TemporaryDirectory() as tmp:
            sysfs = Path(tmp) / 'sysfs'
            dev = Path(tmp) / 'dev'
            sysfs.mkdir()
            dev.mkdir()

            def add_node(name, label, index=0, create_dev=True):
                d = sysfs / name
                d.mkdir()
                (d / 'name').write_text(label + '\n', encoding='utf-8')
                (d / 'index').write_text(f'{index}\n', encoding='utf-8')
                if create_dev:
                    (dev / name).write_text('', encoding='utf-8')

            add_node('video0', 'HD Webcam', index=0)
            add_node('video1', 'HD Webcam', index=1)  # metadata companion -> skip
            add_node('video2', 'HD Webcam', index=0)  # duplicate name -> disambiguate
            add_node('video10', 'Studio USB Cam', index=0)
            add_node('video12', 'Missing Dev Cam', index=0, create_dev=False)

            found = media.discover_webcams(sysfs, dev_root=dev, env={})
            self.assertEqual([c['device'] for c in found], [
                str(dev / 'video0'),
                str(dev / 'video2'),
                str(dev / 'video10'),
            ])
            self.assertEqual([c['label'] for c in found], [
                'HD Webcam (video0)',
                'HD Webcam (video2)',
                'Studio USB Cam',
            ])

    def test_webcam_persistence_and_fallback(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'lumenstep-media.json'
            env = {
                'LUMEN_MEDIA_TEST_WEBCAMS': json.dumps([
                    {'device': '/dev/video0', 'name': 'Integrated Cam'},
                    {'device': '/dev/video2', 'name': 'USB Cam'},
                ])
            }
            # Preview (personal=False) never writes config
            media.save_selected_webcam(False, '/dev/video2', path=cfg)
            self.assertFalse(cfg.exists())

            # Personal saves atomically and restores
            media.save_selected_webcam(True, '/dev/video2', path=cfg)
            self.assertTrue(cfg.is_file())
            self.assertEqual(media.load_selected_webcam(True, path=cfg), '/dev/video2')

            group = media.webcam_devices(personal=True, path=cfg, env=env)
            self.assertEqual(group['selected']['id'], '/dev/video2')

            # Falls back cleanly to first connected camera if saved one is unplugged
            env_single = {
                'LUMEN_MEDIA_TEST_WEBCAMS': json.dumps([
                    {'device': '/dev/video0', 'name': 'Integrated Cam'},
                ])
            }
            group2 = media.webcam_devices(personal=True, path=cfg, env=env_single)
            self.assertEqual(group2['selected']['id'], '/dev/video0')

    def test_pipewire_default_webcam_best_effort(self):
        calls = []
        dump = [
            {'id': 41, 'type': 'PipeWire:Interface:Node', 'info': {'props': {'media.class': 'Audio/Sink'}}},
            {
                'id': 62,
                'type': 'PipeWire:Interface:Node',
                'info': {'props': {'media.class': 'Video/Source', 'api.v4l2.path': '/dev/video2'}},
            },
        ]

        def runner(*args):
            calls.append(args)
            if args == ('pw-dump',):
                return json.dumps(dump)
            return ''

        ok = media.apply_pipewire_default_webcam('/dev/video2', runner=runner, which=lambda b: '/usr/bin/' + b)
        self.assertTrue(ok)
        self.assertIn(('wpctl', 'set-default', '62'), calls)

        ok_missing = media.apply_pipewire_default_webcam('/dev/video9', runner=runner, which=lambda b: '/usr/bin/' + b)
        self.assertFalse(ok_missing)

    def test_volume_icon_and_tooltip(self):
        self.assertEqual(media.volume_icon_name(None, False), 'audio-volume-muted')
        self.assertEqual(media.volume_icon_name(50, True), 'audio-volume-muted')
        self.assertEqual(media.volume_icon_name(0, False), 'audio-volume-muted')
        self.assertEqual(media.volume_icon_name(20, False), 'audio-volume-low')
        self.assertEqual(media.volume_icon_name(50, False), 'audio-volume-medium')
        self.assertEqual(media.volume_icon_name(85, False), 'audio-volume-high')
        self.assertEqual(media.volume_icon_name(50, True, kind='source'), 'microphone-sensitivity-muted')
        self.assertEqual(media.volume_icon_name(80, False, kind='source'), 'microphone-sensitivity-high')

        tip = media.format_tooltip({
            'volume': 65,
            'mute': False,
            'sink': {'selected': {'id': 's1', 'label': 'Speakers'}},
            'source': {'selected': {'id': 'm1', 'label': 'USB Mic', 'volume': 80, 'mute': True}},
            'webcam': {'selected': {'id': '/dev/video0', 'label': 'HD Webcam'}},
        })
        self.assertIn('Output: 65% (Speakers)', tip)
        self.assertIn('Input: Muted (USB Mic)', tip)
        self.assertIn('Webcam: HD Webcam', tip)


@unittest.skipIf(media.Gtk is None or not (os.environ.get('DISPLAY') or os.environ.get('WAYLAND_DISPLAY')), 'No graphical display')
class MediaPopoverWidgetTests(unittest.TestCase):
    def test_popover_interactions(self):
        events = []
        win = media.Gtk.Window()
        anchor = media.Gtk.Button(label='Media')
        win.add(anchor)

        pop = media.MediaPopover(
            anchor,
            on_volume=lambda k, v: events.append(('vol', k, v)),
            on_mute=lambda k, m: events.append(('mute', k, m)),
            on_device=lambda k, d: events.append(('dev', k, d)),
            on_settings=lambda: events.append(('settings',)),
        )

        for control in (*pop.scales.values(), *pop.mute_buttons.values()):
            self.assertFalse(control.get_sensitive())
            self.assertLess(control.get_opacity(), 1.0)

        sample = {
            'volume': 60,
            'mute': False,
            'sink': {
                'devices': [
                    {'id': 'spk', 'label': 'Speakers', 'volume': 60, 'mute': False},
                    {'id': 'hp', 'label': 'Headphones', 'volume': 45, 'mute': False},
                ],
                'selected': {'id': 'spk', 'label': 'Speakers', 'volume': 60, 'mute': False},
            },
            'source': {
                'devices': [
                    {'id': 'mic1', 'label': 'Internal Mic', 'volume': 75, 'mute': False},
                    {'id': 'mic2', 'label': 'USB Mic', 'volume': 90, 'mute': True},
                ],
                'selected': {'id': 'mic1', 'label': 'Internal Mic', 'volume': 75, 'mute': False},
            },
            'webcam': {
                'devices': [
                    {'id': '/dev/video0', 'device': '/dev/video0', 'label': 'Built-in Cam', 'name': 'Built-in Cam'},
                    {'id': '/dev/video2', 'device': '/dev/video2', 'label': 'USB Studio Cam', 'name': 'USB Studio Cam'},
                ],
                'selected': {'id': '/dev/video0', 'device': '/dev/video0', 'label': 'Built-in Cam', 'name': 'Built-in Cam'},
            },
        }
        pop.update(sample)
        self.assertEqual(round(pop.output_scale.get_value()), 60)
        self.assertEqual(round(pop.input_scale.get_value()), 75)
        self.assertEqual(pop.mute_labels['sink'].get_text(), 'Mute')
        self.assertEqual(pop.mute_labels['source'].get_text(), 'Mute')

        # Toggle output mute -> Unmute, then back -> Mute
        pop.output_mute_btn.clicked()
        self.assertEqual(pop.mute_labels['sink'].get_text(), 'Unmute')
        self.assertEqual(events[-1], ('mute', 'sink', True))
        pop.output_mute_btn.clicked()
        self.assertEqual(pop.mute_labels['sink'].get_text(), 'Mute')
        self.assertEqual(events[-1], ('mute', 'sink', False))

        # Toggle input mute
        pop.input_mute_btn.clicked()
        self.assertEqual(pop.mute_labels['source'].get_text(), 'Unmute')
        self.assertEqual(events[-1], ('mute', 'source', True))

        # Accordion device pickers + device selection
        pop.output_picker.button.clicked()
        self.assertTrue(pop.output_picker.expanded)
        pop.input_picker.button.clicked()
        self.assertFalse(pop.output_picker.expanded)
        self.assertTrue(pop.input_picker.expanded)

        # Select second microphone
        mic_rows = pop.input_picker.list_box.get_children()
        self.assertEqual(len(mic_rows), 2)
        mic_rows[1].clicked()
        self.assertFalse(pop.input_picker.expanded)
        self.assertEqual(events[-1], ('dev', 'source', 'mic2'))

        # Select second webcam
        pop.webcam_picker.button.clicked()
        self.assertTrue(pop.webcam_picker.expanded)
        cam_rows = pop.webcam_picker.list_box.get_children()
        cam_rows[1].clicked()
        self.assertEqual(events[-1], ('dev', 'webcam', '/dev/video2'))

        # Empty/unavailable state disables controls gracefully
        pop.update({'volume': None, 'mute': False, 'webcam': {'devices': [], 'selected': None}})
        self.assertFalse(pop.output_scale.get_sensitive())
        self.assertFalse(pop.output_mute_btn.get_sensitive())
        self.assertFalse(pop.input_scale.get_sensitive())
        self.assertFalse(pop.input_mute_btn.get_sensitive())
        from unittest.mock import patch
        escape = media.Gdk.Event.new(media.Gdk.EventType.KEY_PRESS)
        escape.keyval = media.Gdk.KEY_Escape
        with patch.object(pop, 'popdown') as dismiss:
            self.assertTrue(pop.popover.emit('key-press-event', escape))
            dismiss.assert_called_once_with()
        self.assertFalse(pop.webcam_picker.button.get_sensitive())
        win.destroy()


if __name__ == '__main__':
    unittest.main()
