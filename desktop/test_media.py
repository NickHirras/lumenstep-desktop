# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and GTK widget tests for desktop/media.py."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import media


class MediaLogicTests(unittest.TestCase):
    def test_pulse_cache_requires_live_subscription_and_expires(self):
        pulse = media.PulseQueries()
        query = ('pactl', 'get-default-source')
        with patch.object(media, 'command', side_effect=list('abcdef')), \
                patch.object(media.time, 'monotonic', return_value=1) as clock:
            self.assertEqual(pulse.read(*query), 'a')
            self.assertEqual(pulse.read(*query), 'b')
            pulse.subscription(True)
            self.assertEqual(pulse.read(*query), 'c')
            self.assertEqual(pulse.read(*query), 'c')
            clock.return_value += 16
            self.assertEqual(pulse.read(*query), 'd')
            pulse.invalidate()
            self.assertEqual(pulse.read(*query), 'e')
            pulse.subscription(False)
            self.assertEqual(pulse.read(*query), 'f')
            with self.assertRaises(ValueError):
                pulse.read('pactl', 'set-source-mute', 'mic', '1')

    def test_pulse_does_not_cache_errors_recordings_or_superseded_results(self):
        pulse = media.PulseQueries()
        pulse.subscription(True)
        query = ('pactl', '--format=json', 'list', 'source-outputs')

        def interrupted(*args, **kwargs):
            pulse.invalidate()
            return '[]'

        with patch.object(media, 'command', side_effect=interrupted):
            self.assertEqual(pulse.read(*query), '[]')
        with patch.object(media, 'command', side_effect=['bad', '[{}]', '[]']) as command:
            with self.assertRaises(ValueError):
                pulse.read(*query)
            self.assertEqual(pulse.read(*query), '[{}]')
            self.assertEqual(pulse.read(*query), '[]')
            self.assertEqual(pulse.read(*query), '[]')
            self.assertEqual(command.call_count, 3)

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
                'volume': {'mono': {'value': 88474}},  # 135% boost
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
        self.assertEqual(source_info['selected']['volume'], 135)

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

    def test_display_ports_are_distinct_and_never_retarget_commands(self):
        items = []
        for i in range(4):
            port = f'hdmi-output-{i}'
            items.append(dict(
                name=f'alsa_output.pci.0000.hdmi-stereo-extra{i}',
                description='Radeon High Definition Audio Controller Digital Stereo',
                active_port=port, ports=[dict(name=port, description='HDMI / DisplayPort',
                    availability='no' if i == 1 else 'unknown',
                    properties={'device.product.name': 'Studio Display'} if i == 3 else {})]))
        group = media.audio_devices('sink', runner=lambda *args:
                                    items[3]['name'] if len(args) == 2 else json.dumps(items))
        labels = media.audio_labels(items[::-1])
        self.assertEqual([labels[d['id']] for d in group['devices']],
                         ['HDMI / DP 1', 'HDMI / DP 3', 'HDMI / DP 4 · Studio Display', 'HDMI / DP 2'])
        self.assertFalse(group['devices'][-1]['available'])
        self.assertEqual(
            [d['label'] for d in media.sort_devices_for_display([
                {'id': 'spk', 'label': 'Built-in Audio Speaker', 'available': True},
                {'id': 'h4', 'label': 'HDMI / DP 4', 'available': False},
                {'id': 'h3', 'label': 'HDMI / DP 3', 'available': False},
                {'id': 'h2', 'label': 'HDMI / DP 2', 'available': False},
                {'id': 'h1', 'label': 'HDMI / DP 1', 'available': True},
            ], 'h1')],
            ['Built-in Audio Speaker', 'HDMI / DP 1', 'HDMI / DP 2', 'HDMI / DP 3', 'HDMI / DP 4'],
        )
        self.assertEqual(group['selected']['label'], labels[items[3]['name']])
        self.assertEqual(media.audio_request({'sink': group}, 'sink.volume', 39)[2], items[3]['name'])
        with self.assertRaises(ValueError):
            media.audio_request({'sink': group}, 'sink.device', items[1]['name'])
        for item in items:
            del item['active_port']
        self.assertEqual(media.audio_labels(items)[items[2]['name']], 'HDMI / DP 3')

    def test_long_duplicate_names_and_missing_metadata(self):
        items = [dict(name=f'alsa_input.usb-device-{i}', description='Very long USB conferencing device Analog Stereo')
                 for i in range(4)]
        labels = media.audio_labels(items)
        self.assertEqual(labels, media.audio_labels(items[::-1]))
        self.assertEqual(len({label[:8] for label in labels.values()}), 4)
        self.assertNotIn('alsa_input', ' '.join(labels.values()))
        self.assertEqual(media.audio_labels([dict(name='fallback')]), {'fallback': 'fallback'})
        self.assertIn('Input: 0%', media.format_tooltip(dict(source=dict(
            selected=dict(label='USB', volume=0, mute=False)))))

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
        self.assertEqual(media.audio_request(data, 'source.volume', 145), ('pactl', 'set-source-volume', 'mic1', '145%'))
        self.assertEqual(media.audio_request(data, 'source.mute', 1), ('pactl', 'set-source-mute', 'mic1', '1'))

        with self.assertRaises(ValueError):
            media.audio_request(data, 'sink.device', 'missing')
        with self.assertRaises(ValueError):
            media.audio_request(data, 'sink.volume', 120)
        with self.assertRaises(ValueError):
            media.audio_request(data, 'source.volume', 151)
        with self.assertRaises(ValueError):
            media.audio_request(data, 'sink.volume', True)
        with self.assertRaises(ValueError):
            media.audio_request(data, 'webcam.volume', 50)

    def test_mic_auto_leveler_speech_gate_cubic_boost_clip_backoff_and_timeout_revert(self):
        # 1. Silent room + single 1-frame keyboard click never boosts gain.
        silent = media.MicAutoLeveler(100)
        self.assertIsNone(silent.seed_volume(0.0))
        t = 0.0
        for idx in range(120):
            t += 0.033
            raw = 140 if idx == 40 else 3  # isolated 1-frame click amidst -38 dBFS room hiss
            self.assertIsNone(silent.observe(raw, t))
        self.assertFalse(silent.done)
        self.assertEqual(silent.finish_on_timeout(), (None, 'No speech detected · Speak to auto-level'))

        # 2. Starting at 0% seeds 80% to listen, but reverts to 0% if no speech occurs.
        zero_start = media.MicAutoLeveler(0)
        self.assertEqual(zero_start.seed_volume(0.0), 80)
        for idx in range(60):
            self.assertIsNone(zero_start.observe(2, 0.3 + idx * 0.033))
        self.assertEqual(zero_start.finish_on_timeout(), (0, 'No speech detected · Speak to auto-level'))

        # 3. Quiet voice (raw hardware peak 0.22 at 100% unity) boosts into 125..150% range.
        quiet = media.MicAutoLeveler(90)
        gain_pct = 90
        t = 0.0
        hw_voice_peak = 0.22
        for _ in range(90):
            t += 0.033
            # Simulate PulseAudio cubic gain scaling: post_peak = hw_peak * (gain / 100)^3
            post_peak = min(1.0, hw_voice_peak * ((gain_pct / 100.0) ** 3))
            adj = quiet.observe(int(round(post_peak * 255)), t)
            if adj is not None:
                gain_pct = adj
            if quiet.done:
                break
        self.assertTrue(quiet.done)
        self.assertGreater(gain_pct, 125)
        self.assertLessEqual(gain_pct, 150)
        final_peak = hw_voice_peak * ((gain_pct / 100.0) ** 3)
        self.assertGreaterEqual(final_peak, 0.50)
        self.assertLessEqual(final_peak, 0.82)

        # 4. Hot clipping mic (raw hardware peak 1.35 at 100%, boosted at 130%) backs off cleanly.
        hot = media.MicAutoLeveler(130)
        gain_pct = 130
        t = 0.0
        hw_hot_peak = 1.35
        for _ in range(120):
            t += 0.033
            post_peak = min(1.0, hw_hot_peak * ((gain_pct / 100.0) ** 3))
            adj = hot.observe(int(round(post_peak * 255)), t)
            if adj is not None:
                gain_pct = adj
            if hot.done:
                break
        self.assertTrue(hot.done)
        self.assertLess(gain_pct, 90)
        settled_peak = hw_hot_peak * ((gain_pct / 100.0) ** 3)
        self.assertGreaterEqual(settled_peak, 0.50)
        self.assertLessEqual(settled_peak, 0.85)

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

    def test_clean_webcam_name_ir_filter_and_monitor_labels(self):
        self.assertEqual(media.clean_webcam_name('Integrated Camera: Integrated C'), 'Integrated Camera')
        self.assertEqual(media.clean_webcam_name('OBS Virtual Camera'), 'OBS Virtual Camera')
        self.assertEqual(media.clean_webcam_name('USB Hub: Front Camera'), 'USB Hub: Front Camera')
        self.assertTrue(media.is_ir_camera('Integrated IR Camera: Integrate'))
        self.assertTrue(media.is_ir_camera('Windows Hello Infrared'))
        self.assertFalse(media.is_ir_camera('Integrated Camera: Integrated C'))

        with tempfile.TemporaryDirectory() as tmp:
            sysfs = Path(tmp) / 'sysfs'
            dev = Path(tmp) / 'dev'
            sysfs.mkdir()
            dev.mkdir()
            for name, label, iface in (
                ('video0', 'Integrated IR Camera: Integrate', 'Integrated IR Camera'),
                ('video2', 'Integrated Camera: Integrated C', 'Integrated Camera'),
                ('video4', 'Lenovo Performance Camera: Leno', 'Lenovo Performance RGB Camera'),
                ('video6', 'Lenovo Performance Camera: Leno', 'Lenovo Performance IR Camera'),
                ('video10', 'OBS Virtual Camera', None),
            ):
                d = sysfs / name
                d.mkdir()
                (d / 'name').write_text(label + '\n', encoding='utf-8')
                (d / 'index').write_text('0\n', encoding='utf-8')
                if iface:
                    (d / 'device').mkdir()
                    (d / 'device' / 'interface').write_text(iface + '\n', encoding='utf-8')
                (dev / name).write_text('', encoding='utf-8')
            self.assertTrue(media.is_ir_webcam_device('/dev/video0', sysfs))
            self.assertTrue(media.is_ir_webcam_device('/dev/video6', sysfs))
            self.assertFalse(media.is_ir_webcam_device('/dev/video4', sysfs))
            found = media.discover_webcams(sysfs, dev_root=dev, env={})
            self.assertEqual(
                [c['name'] for c in found],
                ['Integrated Camera', 'Lenovo Performance Camera', 'OBS Virtual Camera'],
            )

        mon = {
            'name': 'alsa_output.pci.analog-stereo.monitor',
            'description': 'Monitor of Built-in Audio Analog Stereo',
            'monitor_of_sink': 'alsa_output.pci.analog-stereo',
            'index': 4,
            'mute': False,
        }
        entries = media.audio_entries([mon])
        self.assertEqual(entries[0]['label'], 'Built-in Audio')
        self.assertEqual(entries[0]['index'], 4)
        self.assertFalse(entries[0]['mute'])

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

    def test_output_feedback_and_multichannel_speaker_tour_isolation(self):
        import array
        import io
        import math
        import wave

        self.assertEqual(media.parse_channel_map(None), ['front-left', 'front-right'])
        self.assertEqual(
            media.parse_channel_map('front-left,front-right,rear-left,rear-right'),
            ['front-left', 'front-right', 'rear-left', 'rear-right'],
        )

        for kind in ('volume', 'device'):
            data = media.build_output_feedback_wav(kind)
            with wave.open(io.BytesIO(data), 'rb') as wf:
                self.assertEqual(wf.getnchannels(), 2)
                self.assertEqual(wf.getsampwidth(), 2)
                self.assertGreater(wf.getnframes(), 1000)

        mono_plan = media.build_speaker_test_plan(['mono'])
        self.assertEqual([s['label'] for s in mono_plan], ['All speakers'])

        stereo_wav, stereo_plan = media.build_speaker_test_wav(['front-left', 'front-right'])
        self.assertEqual([s['label'] for s in stereo_plan], ['Left', 'Right', 'All speakers'])
        with wave.open(io.BytesIO(stereo_wav), 'rb') as wf:
            self.assertEqual(wf.getnchannels(), 2)
            sr = wf.getframerate()
            n_frames = wf.getnframes()
            pcm = array.array('h')
            pcm.frombytes(wf.readframes(n_frames))
        for step in stereo_plan:
            f0 = int(round(step['start'] * sr))
            f1 = min(n_frames, int(round((step['start'] + step['duration']) * sr)))
            for ch in range(2):
                acc = sum((pcm[i * 2 + ch] / 32768.0) ** 2 for i in range(f0, f1))
                rms = math.sqrt(acc / max(1, f1 - f0))
                if ch in step['channels']:
                    self.assertGreater(rms, 0.04)
                else:
                    self.assertEqual(rms, 0.0)

        s51_map = ['front-left', 'front-right', 'front-center', 'lfe', 'rear-left', 'rear-right']
        s51_plan = media.build_speaker_test_plan(s51_map)
        self.assertEqual(
            [s['label'] for s in s51_plan],
            ['Front left', 'Front center', 'Front right', 'Rear right', 'Rear left', 'Subwoofer', 'All speakers'],
        )

        with tempfile.TemporaryDirectory() as tmp:
            wav_path, cached_plan = media.ensure_speaker_test_wav(tmp, ['front-left', 'front-right'])
            self.assertTrue(wav_path.is_file())
            self.assertEqual([s['label'] for s in cached_plan], ['Left', 'Right', 'All speakers'])
            fb_path = media.ensure_output_feedback_wav(tmp, 'device')
            self.assertTrue(fb_path.is_file())

        cmd_pa = media.output_playback_command(
            'alsa_output.hdmi', '/tmp/t.wav',
            channel_map=['front-left', 'front-right'],
            which=lambda b: '/usr/bin/paplay' if b == 'paplay' else None,
        )
        self.assertIn('--device=alsa_output.hdmi', cmd_pa)
        self.assertIn('--channel-map=front-left,front-right', cmd_pa)

        cmd_pw = media.output_playback_command(
            'alsa_output.hdmi', '/tmp/t.wav',
            channel_map=['front-left', 'front-right'],
            which=lambda b: '/usr/bin/pw-play' if b == 'pw-play' else None,
        )
        self.assertIn('--target=alsa_output.hdmi', cmd_pw)
        self.assertIsNone(
            media.output_playback_command('alsa_output.hdmi', '/tmp/t.wav', which=lambda _: None)
        )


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
            on_test=lambda: events.append(('test_mic',)),
            on_auto_level=lambda: events.append(('auto_level',)),
            on_cancel_auto_level=lambda: events.append(('cancel_auto_level',)),
            on_test_output=lambda: events.append(('test_output',)),
            on_playing=lambda: events.append(('playing',)),
        )

        playing, settings = pop.settings_button.get_parent().get_children()
        playing.clicked()
        self.assertEqual(events.pop(), ('playing',))
        self.assertIs(settings, pop.settings_button)
        for control in (*pop.scales.values(), *pop.mute_buttons.values()):
            self.assertFalse(control.get_sensitive())
            self.assertLess(control.get_opacity(), 1.0)

        sample = {
            'volume': 60,
            'mute': False,
            'sink': {
                'devices': [
                    {'id': 'spk', 'label': 'Speakers', 'volume': 60, 'mute': False},
                    {'id': 'hdmi2', 'label': 'HDMI / DP 2', 'volume': 0, 'mute': False, 'available': False},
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
        self.assertEqual(pop.mute_buttons['sink'].get_accessible().get_name(), 'Mute output')
        self.assertEqual(pop.mute_buttons['source'].get_accessible().get_name(), 'Mute input')

        # Toggle output mute -> Unmute, then back -> Mute
        sample['sink']['can_test'] = True
        pop.update(sample)
        self.assertTrue(pop.output_test_row.get_visible())
        self.assertEqual(pop.output_test_button.get_label(), 'Test speakers')
        pop.output_test_button.clicked()
        self.assertEqual(events[-1], ('test_output',))
        sample['sink']['testing'] = True
        sample['sink']['test_stage'] = 'Left'
        pop.update(sample)
        self.assertEqual(pop.output_test_button.get_label(), 'Stop test · Left')
        sample['sink']['testing'] = False
        sample['sink'].pop('test_stage', None)
        pop.update(sample)

        pop.output_mute_btn.clicked()
        self.assertEqual(pop.mute_buttons['sink'].get_accessible().get_name(), 'Unmute output')
        self.assertEqual(events[-1], ('mute', 'sink', True))
        pop.output_mute_btn.clicked()
        self.assertEqual(pop.mute_buttons['sink'].get_accessible().get_name(), 'Mute output')
        self.assertEqual(events[-1], ('mute', 'sink', False))

        # Toggle input mute
        pop.input_mute_btn.clicked()
        self.assertEqual(pop.mute_buttons['source'].get_accessible().get_name(), 'Unmute input')
        self.assertEqual(events[-1], ('mute', 'source', True))

        # Accordion device pickers + active-first sorting + Unplugged pill badge
        pop.output_picker.button.clicked()
        self.assertTrue(pop.output_picker.expanded)
        out_rows = pop.output_picker.list_box.get_children()
        self.assertEqual([r.device_id for r in out_rows], ['spk', 'hp', 'hdmi2'])
        self.assertFalse(out_rows[2].get_sensitive())
        self.assertTrue(out_rows[2].get_style_context().has_class('unplugged'))
        self.assertTrue(out_rows[2].get_style_context().has_class('unplugged-first'))
        self.assertEqual(out_rows[2].get_accessible().get_name(), 'HDMI / DP 2, Unplugged')
        out_labels = [w.get_text() for w in out_rows[2].get_child().get_children() if isinstance(w, media.Gtk.Label)]
        self.assertEqual(out_labels, ['HDMI / DP 2', 'Unplugged'])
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

        # A poll replacing the source during a drag cannot inherit that edit.
        pop._press(pop.input_scale, None, 'source')
        pop.input_scale.set_value(2)
        sample['source']['selected'] = sample['source']['devices'][1]
        pop.update(sample)
        pop._release(pop.input_scale, None, 'source')
        self.assertFalse(any(event[0] == 'vol' for event in events))
        self.assertEqual(pop.input_scale.get_value(), 90)
        pop.input_scale.set_value(135)
        self.assertEqual(events[-1], ('vol', 'source', 135))

        # Test microphone + Auto-level buttons and Escape-cancel during calibration
        sample['source']['selected']['mute'] = False
        sample['source']['can_test'] = True
        pop.update(sample)
        self.assertTrue(pop.test_row.get_visible())
        self.assertTrue(pop.auto_level_button.get_visible())
        pop.auto_level_button.clicked()
        self.assertEqual(events[-1], ('auto_level',))
        sample['source']['testing'] = True
        sample['source']['auto_leveling'] = True
        pop.update(sample)
        self.assertEqual(pop.test_button.get_label(), 'Stop · Speak…')
        self.assertFalse(pop.auto_level_button.get_visible())
        esc_cal = media.Gdk.Event.new(media.Gdk.EventType.KEY_PRESS)
        esc_cal.keyval = media.Gdk.KEY_Escape
        self.assertTrue(pop.popover.emit('key-press-event', esc_cal))
        self.assertEqual(events[-1], ('cancel_auto_level',))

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
