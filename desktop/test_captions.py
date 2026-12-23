# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for System-Wide On-Device Live Captions (desktop/captions.py)."""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import struct
import sys
import tempfile
import types
import unittest
from unittest.mock import MagicMock, Mock, patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import captions
import media
import privacy

try:
    import appearance
except ImportError:  # pragma: no cover - pure stdlib python without PyGObject
    appearance = None

try:
    from native_controls import NativeControls, captions_state
    import native_layers
except ImportError:  # pragma: no cover - pure stdlib python without PyGObject/cairo
    NativeControls = captions_state = native_layers = None


class _DummyStream:
    """Deterministic fake audio stream tracking device binding and PCM buffer wiping."""

    def __init__(self, *, on_rms=None):
        self.on_rms = on_rms
        self.device_name = ''
        self.source_mode = captions.SOURCE_SYSTEM
        self.running = False
        self.starts: list[tuple[str, str]] = []
        self.stops = 0
        self._buf = bytearray()

    def start(self, *, source_mode: str, device_name: str) -> None:
        self.running = True
        self.source_mode = source_mode
        self.device_name = device_name
        self.starts.append((source_mode, device_name))

    def seed_pcm(self, n_bytes: int = 6400) -> None:
        self._buf = bytearray(b'\x12\x34' * (n_bytes // 2))

    def snapshot_pcm(self) -> tuple[bytes, float, float]:
        return bytes(self._buf), 0.0, 1.0

    def consume_pcm(self, n_bytes: int, snapshot_mono: float = 0.0) -> None:
        del self._buf[:max(0, n_bytes)]

    def clear_buffer(self) -> None:
        for i in range(len(self._buf)):
            self._buf[i] = 0
        self._buf.clear()

    def buffer_size(self) -> int:
        return len(self._buf)

    def is_running(self) -> bool:
        return self.running

    def stop(self, *, wipe_buffer: bool = True) -> None:
        self.running = False
        self.stops += 1
        if wipe_buffer:
            self.clear_buffer()


class _FakeAppearance:
    def __init__(self, scheme: str = 'light', font_family: str = 'Inter'):
        self.scheme = scheme
        self.state = {'font_family': font_family}

    def effective_palette(self) -> dict:
        if appearance is not None:
            return appearance.compute_palette(self.scheme)
        if self.scheme == 'dark':
            return {
                'scheme': 'dark',
                'card_bg': (28, 33, 44),
                'card_border': (55, 63, 82),
                'fg_primary': (236, 240, 248),
                'fg_secondary': (184, 197, 219),
                'accent': (66, 99, 235),
                'accent_outline': (165, 186, 255),
            }
        return {
            'scheme': 'light',
            'card_bg': (255, 255, 255),
            'card_border': (203, 210, 224),
            'fg_primary': (24, 34, 54),
            'fg_secondary': (69, 82, 106),
            'accent': (66, 99, 235),
            'accent_outline': (66, 99, 235),
        }


class CaptionsUnitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.run_dir = self.root / 'run'
        self.xdg_rt = self.root / 'xdg-rt'
        self.out_dir = self.root / 'out'
        self.cfg_dir = self.root / 'config'
        self.state_dir = self.root / 'state'
        self.whisper_dir = self.root / 'whisper'
        for d in (self.run_dir, self.xdg_rt, self.out_dir, self.cfg_dir, self.state_dir, self.whisper_dir):
            d.mkdir(parents=True, exist_ok=True)
            os.chmod(d, 0o700)
        self.pref_path = self.cfg_dir / captions.PREF_FILENAME
        self.drafts_dir = self.state_dir / 'lumenstep' / 'drafts'

    def tearDown(self):
        self.tmp.cleanup()

    def _make_desktop(self, *, scheme: str = 'light', with_privacy: bool = False, with_layers: bool = False):
        app = _FakeAppearance(scheme=scheme)
        settings = types.SimpleNamespace(
            appearance=app,
            data={},
            publish=MagicMock(),
            publish_media=MagicMock(),
            stop_microphone=MagicMock(),
            stop_output=MagicMock(),
            refresh=MagicMock(),
        )
        desktop = types.SimpleNamespace(
            settings=settings,
            layers=None,
            views={},
            switcher=types.SimpleNamespace(live_windows=[]),
            dictation=types.SimpleNamespace(state='idle', is_open=lambda: False),
            privacy=None,
            open=MagicMock(),
        )
        if with_privacy:
            backend = MagicMock()
            backend.probe.return_value = {
                'accesses': [],
                'mic_muted': False,
                'mic_available': True,
                'suppress_lumen_capture': False,
            }
            priv = privacy.PrivacyController(desktop, backend=backend)
            self.addCleanup(priv.shutdown)
            desktop.privacy = priv
        if with_layers:
            layers = MagicMock()
            layers.desktop = desktop
            layers.sizes = {'HEADLESS-1': (1440, 900)}
            layers.panel = MagicMock()
            desktop.layers = layers
        return desktop

    def _make_controller(
        self,
        desktop=None,
        *,
        personal: bool = True,
        sink_prober=None,
        mic_prober=None,
        enable_watchers: bool = False,
        clipboard_fn=None,
        editor_opener=None,
    ) -> tuple[captions.CaptionsController, _DummyStream]:
        if desktop is None:
            desktop = self._make_desktop()
        holder: list[_DummyStream] = []

        def make_stream(*, on_rms=None):
            s = _DummyStream(on_rms=on_rms)
            holder.append(s)
            return s

        ctrl = captions.CaptionsController(
            desktop,
            out_dir=self.out_dir,
            runtime_dir=self.run_dir,
            xdg_runtime_dir=self.xdg_rt,
            pref_path=self.pref_path,
            whisper_dir=self.whisper_dir,
            drafts_dir=self.drafts_dir,
            personal=personal,
            sink_prober=sink_prober or (lambda: ('alsa_output.speakers', 'alsa_output.speakers.monitor', True)),
            mic_prober=mic_prober or (lambda: ('alsa_input.internal_mic', False, True)),
            stream_factory=make_stream,
            enable_watchers=enable_watchers,
            clipboard_fn=clipboard_fn,
            editor_opener=editor_opener,
        )
        self.addCleanup(ctrl.shutdown)
        return ctrl, holder[0]

    # 1. Config persistence vs Preview isolation
    def test_config_persistence_and_preview_isolation(self):
        # Preview (personal=False): memory-only, never reads or writes ~/.config/lumenstep-captions.json
        self.pref_path.write_text(
            json.dumps({'enabled': True, 'source': 'microphone', 'fontScale': 'large', 'model': 'large-v3-turbo'}),
            encoding='utf-8',
        )
        os.chmod(self.pref_path, 0o600)
        preview_cfg = captions.CaptionsConfig.load(self.pref_path, personal=False)
        self.assertFalse(preview_cfg.enabled)
        self.assertEqual(preview_cfg.source, 'system')
        self.assertEqual(preview_cfg.font_scale, 'normal')
        self.assertEqual(preview_cfg.model, 'small.en')

        preview_path = self.cfg_dir / 'preview-captions.json'
        preview_cfg.source = 'microphone'
        preview_cfg.save(preview_path, personal=False)
        self.assertFalse(preview_path.exists())

        # Personal (personal=True): loads source, fontScale, model, while enabled remains session-transient False!
        loaded = captions.CaptionsConfig.load(self.pref_path, personal=True)
        self.assertFalse(loaded.enabled)
        self.assertEqual(loaded.source, 'microphone')
        self.assertEqual(loaded.font_scale, 'large')
        self.assertEqual(loaded.model, 'large-v3-turbo')

        # Saving writes strict 0600 JSON without persisting transient `enabled`
        personal_out = self.cfg_dir / 'saved-captions.json'
        loaded.enabled = True
        loaded.font_scale = 'normal'
        loaded.save(personal_out, personal=True)
        self.assertTrue(personal_out.is_file())
        self.assertEqual(personal_out.stat().st_mode & 0o777, 0o600)
        raw_saved = json.loads(personal_out.read_text(encoding='utf-8'))
        self.assertEqual(
            raw_saved,
            {'source': 'microphone', 'fontScale': 'normal', 'model': 'large-v3-turbo'},
        )
        self.assertNotIn('enabled', raw_saved)

    # 2. Whisper backend discovery & ephemeral 0700/0600 chunks
    def test_whisper_backend_discovery_and_ephemeral_chunk_lifecycle(self):
        # Vulkan whisper-cli + stream binary discovery
        ggml = self.whisper_dir / 'ggml-small.en-q8_0.bin'
        ggml.write_bytes(b'GGML' * 32)
        vk_info = captions.resolve_whisper_backend(
            'small.en',
            whisper_dir=self.whisper_dir,
            which_fn=lambda name: f'/opt/lumen/{name}' if name in ('whisper-cli', 'lumen-whisper-stream') else None,
            find_spec_fn=lambda _: None,
            env={'LUMEN_CAPTIONS_TEST': '0'},
        )
        self.assertEqual(vk_info['backend'], 'whisper_vulkan')
        self.assertTrue(vk_info['ready'])
        self.assertEqual(vk_info['stream_binary'], '/opt/lumen/lumen-whisper-stream')

        # faster-whisper CPU fallback strictly uses int8, 8 threads, VAD, nice 15
        fw_info = captions.resolve_whisper_backend(
            'small.en',
            whisper_dir=self.root / 'empty-whisper',
            which_fn=lambda _: None,
            find_spec_fn=lambda name: object() if name == 'faster_whisper' else None,
            env={'LUMEN_CAPTIONS_TEST': '0'},
        )
        self.assertEqual(fw_info['backend'], 'faster_whisper')
        self.assertEqual(fw_info['config']['compute_type'], 'int8')
        self.assertEqual(fw_info['config']['cpu_threads'], 8)
        self.assertTrue(fw_info['config']['vad_filter'])
        self.assertEqual(fw_info['config']['nice'], 15)

        # Deterministic LUMEN_CAPTIONS_TEST=1 fixture mode
        fixture_path = self.xdg_rt / captions.TEST_HOOK_FILENAME
        fixture_path.write_text(json.dumps({'raw_text': 'Welcome to LumenStep Live Captions.'}), encoding='utf-8')
        test_info = captions.resolve_whisper_backend(
            'small.en',
            runtime_dir=self.xdg_rt,
            env={'LUMEN_CAPTIONS_TEST': '1', 'XDG_RUNTIME_DIR': str(self.xdg_rt)},
        )
        self.assertEqual(test_info['backend'], 'test')
        self.assertTrue(test_info['ready'])

        # Ephemeral chunk dir (0700) + chunk WAV (0600) + immediate unlink on transcribe
        chunk_path = captions.write_ephemeral_chunk(b'\x10\x00' * 1600, xdg_runtime_dir=self.xdg_rt)
        chunk_dir = self.xdg_rt / captions.CHUNK_DIR_NAME
        self.assertEqual(chunk_dir.stat().st_mode & 0o777, 0o700)
        self.assertEqual(chunk_path.stat().st_mode & 0o777, 0o600)
        text = captions.transcribe_ephemeral_chunk(
            chunk_path,
            test_info,
            runtime_dir=self.xdg_rt,
            env={'LUMEN_CAPTIONS_TEST': '1', 'XDG_RUNTIME_DIR': str(self.xdg_rt)},
        )
        self.assertEqual(text, 'Welcome to LumenStep Live Captions.')
        self.assertFalse(chunk_path.exists(), 'Chunk WAV must be unlinked immediately after transcription')

        # Unlinked even when transcription raises an error
        err_chunk = captions.write_ephemeral_chunk(b'\x10\x00' * 1600, xdg_runtime_dir=self.xdg_rt)
        with self.assertRaises(RuntimeError):
            captions.transcribe_ephemeral_chunk(
                err_chunk,
                test_info,
                runtime_dir=self.xdg_rt,
                env={'LUMEN_CAPTIONS_TEST': '1'},
                fixture={'simulateError': 'simulated decode error'},
            )
        self.assertFalse(err_chunk.exists(), 'Chunk WAV must be unlinked on error')

    # 3. Lock-screen immediate stop & ephemeral buffer wipe
    def test_lock_screen_immediate_stop_and_buffer_wipe(self):
        with patch.dict(os.environ, {'LUMEN_CAPTIONS_TEST': '1', 'XDG_RUNTIME_DIR': str(self.xdg_rt)}):
            ctrl, stream = self._make_controller()
            self.assertTrue(ctrl.start())
            self.assertTrue(ctrl.enabled)
            self.assertEqual(ctrl.state, 'listening')

            # Seed an ephemeral WAV chunk on disk and live PCM bytes in memory
            leftover = captions.write_ephemeral_chunk(b'\x22\x01' * 800, xdg_runtime_dir=self.xdg_rt)
            stream.seed_pcm(4800)
            self.assertTrue(leftover.exists())
            self.assertGreater(stream.buffer_size(), 0)

            # $LUMEN_RUN/locked appears -> immediate stop & buffer wipe!
            lock_file = self.run_dir / 'locked'
            lock_file.touch()
            ctrl.check_health()

            self.assertFalse(ctrl.enabled)
            self.assertEqual(ctrl.state, 'idle')
            self.assertFalse(leftover.exists())
            self.assertEqual(list((self.xdg_rt / captions.CHUNK_DIR_NAME).glob('*')), [])
            self.assertEqual(stream.buffer_size(), 0)

            # Refuses to start or toggle while locked
            self.assertFalse(ctrl.start())
            (self.run_dir / captions.TRIGGER_FILENAME).touch()
            ctrl.check_health()
            self.assertFalse(ctrl.enabled)
            self.assertFalse((self.run_dir / captions.TRIGGER_FILENAME).exists())

            # Unlocking allows starting again
            lock_file.unlink()
            (self.run_dir / captions.TRIGGER_FILENAME).touch()
            ctrl.check_health()
            self.assertTrue(ctrl.enabled)

    # 4. Microphone Hardware Privacy Pill lease vs system-audio mode + sink monitor auto-rebinding
    def test_privacy_pill_lease_and_system_sink_auto_rebinding(self):
        current_sink = ['alsa_output.speakers']
        current_mic = ['alsa_input.usb_mic', False]

        def sink_prober():
            s = current_sink[0]
            return (s, f'{s}.monitor', True)

        def mic_prober():
            return (current_mic[0], current_mic[1], True)

        with patch.dict(os.environ, {'LUMEN_CAPTIONS_TEST': '1', 'XDG_RUNTIME_DIR': str(self.xdg_rt)}):
            desktop = self._make_desktop(with_privacy=True)
            ctrl, _stream = self._make_controller(
                desktop,
                sink_prober=sink_prober,
                mic_prober=mic_prober,
            )

            # Start in default 'system' audio mode -> NO microphone Hardware Privacy Pill lease!
            self.assertTrue(ctrl.start())
            self.assertEqual(ctrl.config.source, 'system')
            self.assertEqual(ctrl._bound_device, 'alsa_output.speakers.monitor')
            snap_sys = desktop.privacy.snapshot()
            self.assertEqual(snap_sys['mode'], 'hidden')
            self.assertFalse(snap_sys['visible'])

            # Mid-session default audio output switches from speakers -> headphones -> automatic rebind!
            current_sink[0] = 'alsa_output.headphones'
            ctrl.ingest_caption('Preserved across audio output switch.')
            self.assertTrue(ctrl.check_audio_route())
            self.assertEqual(ctrl._bound_device, 'alsa_output.headphones.monitor')
            self.assertEqual(ctrl.rebind_count, 1)
            self.assertEqual(ctrl.transcript_lines, ['Preserved across audio output switch.'])
            self.assertEqual(desktop.privacy.snapshot()['mode'], 'hidden')

            # Switch source to 'microphone' -> Hardware Privacy Pill lights immediately ('Live Captions' · 'Microphone')!
            ctrl.set_source('microphone')
            snap_mic = desktop.privacy.snapshot()
            self.assertEqual(snap_mic['mode'], 'active')
            self.assertTrue(snap_mic['visible'])
            self.assertEqual(snap_mic['active_caps'], ['mic'])
            self.assertEqual(snap_mic['active_apps'][0]['app_name'], 'Live Captions')
            self.assertIn('Live Captions using Microphone', snap_mic['accessible_label'])

            # Stop Live Captions -> lease releases and transitions into standard 5-second recent linger!
            ctrl.stop()
            snap_recent = desktop.privacy.snapshot()
            self.assertEqual(snap_recent['mode'], 'recent')
            self.assertTrue(snap_recent['visible'])
            self.assertEqual(snap_recent['recent_caps'], ['mic'])
            self.assertIn('Microphone used recently by Live Captions', snap_recent['accessible_label'])
            self.assertGreater(snap_recent['next_expiry_delay'], 4.0)

            # After 5.1s, recent linger expires cleanly
            future_ts = snap_recent['updated_at'] + 5.1
            expired = desktop.privacy.tracker.update([], now=future_ts)
            self.assertEqual(expired['mode'], 'hidden')
            self.assertFalse(expired['visible'])

    # 5. Rolling 200-line transcript cap, Copy Transcript (no disk write) & Open in Editor draft
    def test_rolling_transcript_cap_copy_and_open_in_editor(self):
        copied_box: list[str] = []
        opened_drafts: list[Path] = []

        with patch.dict(os.environ, {'LUMEN_CAPTIONS_TEST': '1', 'XDG_RUNTIME_DIR': str(self.xdg_rt)}):
            ctrl, _ = self._make_controller(
                clipboard_fn=lambda txt: (copied_box.append(txt), True)[1],
                editor_opener=lambda path: opened_drafts.append(path),
            )
            ctrl.start()

            # Empty transcript refuses Copy and Open in Editor cleanly without writing files
            self.assertFalse(ctrl.copy_transcript())
            self.assertIsNone(ctrl.open_in_editor())
            self.assertFalse(self.drafts_dir.exists())

            # Ingest 245 lines -> capped strictly to the newest 200 lines in memory, zero disk files written
            for idx in range(1, 246):
                ctrl.ingest_caption(f'Caption utterance number {idx:03d}.')
            self.assertEqual(len(ctrl.transcript_lines), captions.MAX_TRANSCRIPT_LINES)
            self.assertEqual(ctrl.transcript_lines[0], 'Caption utterance number 046.')
            self.assertEqual(ctrl.transcript_lines[-1], 'Caption utterance number 245.')
            self.assertFalse(self.drafts_dir.exists())

            # Copy Transcript copies via clipboard helper without touching disk
            self.assertTrue(ctrl.copy_transcript())
            self.assertEqual(len(copied_box), 1)
            self.assertTrue(copied_box[0].startswith('Caption utterance number 046.'))
            self.assertTrue(copied_box[0].endswith('Caption utterance number 245.'))
            self.assertFalse(self.drafts_dir.exists())

            # Direct test of wl-copy stdin runner without touching disk
            wl_calls = []
            ok_wl = captions.copy_transcript_to_clipboard(
                'Sample line',
                which_fn=lambda name: '/usr/bin/wl-copy' if name == 'wl-copy' else None,
                run_fn=lambda argv, **kw: (wl_calls.append((argv, kw.get('input'))), types.SimpleNamespace(returncode=0))[1],
                env={'LUMEN_CAPTIONS_TEST': '0'},
            )
            self.assertTrue(ok_wl)
            self.assertEqual(wl_calls[0][0], ['/usr/bin/wl-copy', '--type', 'text/plain;charset=utf-8'])
            self.assertEqual(wl_calls[0][1], b'Sample line')

            # Open in Editor writes a private 0600 scratch draft in $XDG_STATE_HOME/lumenstep/drafts/captions-<stamp>.md
            draft = ctrl.open_in_editor()
            self.assertIsNotNone(draft)
            assert draft is not None
            self.assertTrue(draft.is_file())
            self.assertEqual(draft.parent, self.drafts_dir)
            self.assertTrue(draft.name.startswith('captions-') and draft.name.endswith('.md'))
            self.assertEqual(self.drafts_dir.stat().st_mode & 0o777, 0o700)
            self.assertEqual(draft.stat().st_mode & 0o777, 0o600)
            self.assertEqual(opened_drafts, [draft])
            draft_text = draft.read_text(encoding='utf-8')
            self.assertIn('# Live Captions', draft_text)
            self.assertIn('Caption utterance number 046.', draft_text)
            self.assertIn('Caption utterance number 245.', draft_text)
            self.assertNotIn('Caption utterance number 045.', draft_text)

    # 6. Strip payload, WCAG 4.5:1 Light/Dark contrast, Reduce Motion, Dictation non-collision & AppKit/Media wiring
    def test_strip_payload_wcag_contrast_reduce_motion_and_appkit_controls(self):
        with patch.dict(os.environ, {'LUMEN_CAPTIONS_TEST': '1', 'XDG_RUNTIME_DIR': str(self.xdg_rt)}):
            for scheme in ('light', 'dark'):
                self.pref_path.unlink(missing_ok=True)
                desktop = self._make_desktop(scheme=scheme, with_layers=True)
                ctrl, _ = self._make_controller(desktop)
                ctrl.start()
                ctrl.ingest_caption(
                    'A longer live caption sentence that wraps crisply across the two-line floating overlay strip above the dock.'
                )
                payload = ctrl.strip_payload()
                self.assertEqual(payload['radius'], 12)
                self.assertLessEqual(len(payload['lines']), 2)
                self.assertEqual(len(payload['lines']), 2)
                self.assertEqual(payload['bottomMargin'], captions.STRIP_BOTTOM_MARGIN)

                # Verify WCAG >= 4.5:1 contrast for primary, secondary, and accentText against surface in Light & Dark
                bg_rgb = tuple(int(c) for c in payload['surface'][:3])
                for key in ('ink', 'muted', 'accentText'):
                    fg_rgb = tuple(int(c) for c in payload[key][:3])
                    ratio = captions.contrast_ratio(fg_rgb, bg_rgb)
                    self.assertGreaterEqual(ratio, 4.5, f'{scheme} {key} contrast {ratio:.2f} < 4.5:1')

                # Verify AppKit captionsBar dispatch sent on start and handles native button events
                sent_kind = desktop.layers.send.call_args.args[0]
                sent_kw = desktop.layers.send.call_args.kwargs
                self.assertEqual(sent_kind, 'captionsBar')
                self.assertTrue(sent_kw['present'])
                serial = sent_kw['serial']

                ctrl.dispatch_native({'kind': 'captionsBar', 'serial': serial, 'action': 'fontScale'})
                self.assertEqual(ctrl.config.font_scale, 'large')
                self.assertEqual(ctrl.strip_payload()['height'], captions.STRIP_LARGE_CANVAS_H)

                # Dynamic non-collision with dictationPill when Voice Dictation is open
                desktop.dictation = types.SimpleNamespace(state='listening', is_open=lambda: True)
                self.assertEqual(ctrl.strip_payload()['bottomMargin'], captions.STRIP_ABOVE_DICTATION_MARGIN)

                # Reduce motion honors 0 ms transitions & stationary bars
                with patch.dict(os.environ, {'LUMEN_REDUCED_MOTION': '1'}):
                    rm_payload = ctrl.strip_payload()
                    self.assertTrue(rm_payload['reducedMotion'])
                    self.assertEqual(rm_payload['transitionMs'], 0)
                    bars_a = captions.update_mini_bars([0.16] * 5, 0.72, reduced_motion=True, phase=0.1)
                    bars_b = captions.update_mini_bars([0.95] * 5, 0.72, reduced_motion=True, phase=2.4)
                    self.assertEqual(bars_a, bars_b)

                # Native close action hides captionsBar cleanly
                ctrl.dispatch_native({'kind': 'captionsBar', 'serial': ctrl.native_serial, 'action': 'close'})
                self.assertFalse(ctrl.enabled)
                self.assertFalse(desktop.layers.send.call_args.kwargs['present'])

                # Verify GTK Cairo/Pango strip rendering & button hit-testing on an offscreen surface
                if captions.cairo is not None and captions.PangoCairo is not None:
                    ctrl.start()
                    ctrl.ingest_caption('Live Cairo and Pango render check in both Light and Dark themes.')
                    cw, ch, _, _ = captions.strip_dimensions(ctrl.config.font_scale)
                    fake_area = types.SimpleNamespace(
                        get_allocated_width=lambda w=cw: w,
                        get_allocated_height=lambda h=ch: h,
                    )
                    ctrl.area = fake_area
                    img = captions.cairo.ImageSurface(captions.cairo.FORMAT_ARGB32, cw, ch)
                    ctx = captions.cairo.Context(img)
                    self.assertTrue(ctrl._draw_gtk_strip(fake_area, ctx))
                    self.assertTrue(any(img.get_data()), f'Expected rendered strip pixels in {scheme}')
                    rects = ctrl._current_gtk_rects()
                    for btn_name in ('source', 'fontScale', 'copy', 'editor', 'close'):
                        bx, by, bw, bh = rects[btn_name]
                        self.assertEqual(ctrl._hit_gtk_button(bx + bw * 0.5, by + bh * 0.5), btn_name)
                    ctrl.area = None
                    ctrl.stop()

    def test_native_controls_media_popover_and_rc_xml_keybinding(self):
        # 1. Verify rc.xml binds W-S-c with zero duplicate keybind conflicts
        rc_path = Path(__file__).resolve().parent / 'config' / 'rc.xml'
        tree = ET.parse(rc_path)
        keybinds = tree.findall('.//keyboard/keybind')
        seen_keys: list[str] = [kb.get('key') or '' for kb in keybinds]
        self.assertEqual(seen_keys.count('W-S-c'), 1, 'Expected unique W-S-c keybinding in rc.xml')
        wsc = tree.find('.//keyboard/keybind[@key="W-S-c"]/action')
        self.assertIsNotNone(wsc)
        self.assertIn('captions', wsc.get('command') or '')

        # 2. Verify AppKit NativeControls mediaControls includes captions state & dispatches toggleCaptions
        if NativeControls is not None and native_layers is not None and captions_state is not None:
            with patch.dict(os.environ, {'LUMEN_CAPTIONS_TEST': '1', 'XDG_RUNTIME_DIR': str(self.xdg_rt)}):
                desktop = self._make_desktop(with_layers=True)
                ctrl, _ = self._make_controller(desktop)
                desktop.captions = ctrl
                desktop.settings.toggle_captions = lambda: (ctrl.toggle(), desktop.settings.publish_media())

                nc = NativeControls(desktop.layers)
                desktop.layers.controls = nc
                nc.dispatch({'kind': 'panelIndicator', 'key': 'sound', 'button': 1, 'x': 900, 'output': 'HEADLESS-1'})
                first_sent = desktop.layers.send.call_args.kwargs
                self.assertFalse(first_sent['captions']['enabled'])

                nc.dispatch({'kind': 'mediaControls', 'serial': nc.serial, 'action': 'toggleCaptions'})
                self.assertTrue(ctrl.enabled)
                self.assertTrue(captions_state(desktop)['enabled'])

                # 3. Verify NativeLayers routes captionsBar messages to desktop.captions
                nl_stub = types.SimpleNamespace(
                    desktop=desktop,
                    note_reply=lambda: None,
                    send=MagicMock(),
                )
                desktop.layers = nl_stub
                ctrl.native_serial = 77
                native_layers.NativeLayers.dispatch(
                    nl_stub,
                    {'kind': 'captionsBar', 'serial': 77, 'action': 'source'},
                )
                self.assertEqual(ctrl.config.source, 'microphone')

        # 4. Verify GTK MediaPopover Live Captions toggle row when display is available
        if media.Gtk is not None and (os.environ.get('DISPLAY') or os.environ.get('WAYLAND_DISPLAY')):
            toggled = []
            win = media.Gtk.Window()
            anchor = media.Gtk.Button(label='Sound')
            win.add(anchor)
            pop = media.MediaPopover(
                anchor,
                on_volume=lambda *_: None,
                on_mute=lambda *_: None,
                on_device=lambda *_: None,
                on_settings=lambda *_: None,
                on_captions=lambda: toggled.append(True),
            )
            pop.update({'captions': {'enabled': True, 'subtitle': 'On · System Audio'}})
            self.assertTrue(pop.captions_button.get_active())
            self.assertEqual(pop.captions_status_label.get_text(), 'On · System Audio')
            pop.captions_button.clicked()
            self.assertEqual(len(toggled), 1)
            win.destroy()

    # 7. UNIX socket 0600 permissions, SO_PEERCRED auth & deterministic test injection
    def test_unix_socket_auth_and_commands(self):
        with patch.dict(os.environ, {'LUMEN_CAPTIONS_TEST': '1', 'XDG_RUNTIME_DIR': str(self.xdg_rt)}):
            ctrl, _ = self._make_controller(enable_watchers=False)
            ctrl._start_socket()
            self.assertTrue(ctrl.socket_path.exists())
            self.assertEqual(ctrl.socket_path.stat().st_mode & 0o777, 0o600)

            def send_sock(payload: dict | str, *, expected_uid: int | None = None) -> dict | None:
                client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                client.settimeout(1.0)
                client.connect(str(ctrl.socket_path))
                assert ctrl._server_sock is not None
                server_conn, _ = ctrl._server_sock.accept()
                try:
                    wire = (json.dumps(payload) if isinstance(payload, dict) else payload) + '\n'
                    client.sendall(wire.encode('utf-8'))
                    ctrl._handle_socket_conn(server_conn, expected_uid=expected_uid)
                    data = client.recv(4096).decode('utf-8').strip()
                    return json.loads(data) if data else None
                except ConnectionResetError:
                    return None
                finally:
                    client.close()

            # Foreign UID is rejected by SO_PEERCRED check before command execution
            rejected = send_sock({'cmd': 'toggle'}, expected_uid=os.getuid() + 1000)
            self.assertIsNone(rejected)
            self.assertFalse(ctrl.enabled)

            # Same UID succeeds for toggle, inject, source switch, copy, open-in-editor, status
            r_toggle = send_sock({'cmd': 'toggle'})
            self.assertIsNotNone(r_toggle)
            assert r_toggle is not None
            self.assertTrue(r_toggle['ok'])
            self.assertTrue(r_toggle['enabled'])

            r_inject = send_sock({'cmd': 'inject', 'lines': ['First live caption line.', 'Second live caption line.']})
            assert r_inject is not None
            self.assertTrue(r_inject['ok'])
            self.assertEqual(r_inject['lineCount'], 2)
            self.assertEqual(r_inject['displayLines'], ['First live caption line.', 'Second live caption line.'])

            r_src = send_sock({'cmd': 'source', 'source': 'microphone'})
            assert r_src is not None
            self.assertEqual(r_src['source'], 'microphone')

            r_copy = send_sock({'cmd': 'copy'})
            assert r_copy is not None
            self.assertTrue(r_copy['ok'])
            self.assertTrue(r_copy['copied'])

            r_ed = send_sock({'cmd': 'editor'})
            assert r_ed is not None
            self.assertTrue(r_ed['ok'])
            self.assertTrue(Path(r_ed['draftPath']).is_file())

            # Without LUMEN_CAPTIONS_TEST=1, `inject` is strictly rejected
            with patch.dict(os.environ, {'LUMEN_CAPTIONS_TEST': '0'}):
                r_denied = send_sock({'cmd': 'inject', 'text': 'blocked'})
                assert r_denied is not None
                self.assertFalse(r_denied['ok'])


if __name__ == '__main__':
    unittest.main()
