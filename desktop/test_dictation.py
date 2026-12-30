# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, Settings UI, and dual-shell Wayland tests for On-Device Voice Dictation (W4.3)."""
from __future__ import annotations

import hashlib
import io
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import MagicMock, patch
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import dictation


class DictationUnitTests(unittest.TestCase):
    def test_z16_backend_priority_and_faster_whisper_limits(self):
        with tempfile.TemporaryDirectory() as tmp:
            wdir = Path(tmp) / 'whisper'
            wdir.mkdir()
            small_bin = wdir / 'ggml-small.en-q8_0.bin'
            small_bin.write_bytes(b'quantized-ggml-fixture')
            med_bin = wdir / 'ggml-medium.en-q8_0.bin'
            med_bin.write_bytes(b'quantized-ggml-medium')

            # 1. whisper-cli Vulkan wins when binary + quantized model exist
            info = dictation.discover_backend(
                'small.en',
                whisper_dir=wdir,
                which_fn=lambda name: '/usr/local/bin/whisper-cli' if name == 'whisper-cli' else None,
                find_spec_fn=lambda _name: object(),
                env={},
            )
            self.assertEqual(info['backend'], 'whisper_vulkan')
            self.assertEqual(info['label'], 'whisper.cpp (Vulkan)')
            self.assertTrue(info['ready'])
            self.assertEqual(info['model_path'], str(small_bin))

            cmd = dictation.build_whisper_cli_command(info['binary'], info['model_path'], '/tmp/a.wav')
            self.assertEqual(cmd[0], '/usr/local/bin/whisper-cli')
            self.assertIn('-t', cmd)
            self.assertEqual(cmd[cmd.index('-t') + 1], '8')

            # Selecting distil-medium.en prefers medium quantized model
            med_info = dictation.discover_backend(
                'distil-medium.en',
                whisper_dir=wdir,
                which_fn=lambda name: '/usr/local/bin/whisper-cli' if name == 'whisper-cli' else None,
                find_spec_fn=lambda _name: None,
                env={},
            )
            self.assertEqual(med_info['model_path'], str(med_bin))

            # 2. faster-whisper fallback strictly enforces z16 rules
            fw = dictation.discover_backend(
                'small.en',
                whisper_dir=wdir,
                which_fn=lambda _name: None,
                find_spec_fn=lambda _name: object(),
                env={},
            )
            self.assertEqual(fw['backend'], 'faster_whisper')
            self.assertEqual(fw['label'], 'faster-whisper (int8 · 8 threads)')
            cfg = fw['config']
            self.assertEqual(cfg['cpu_threads'], 8)
            self.assertEqual(cfg['compute_type'], 'int8')
            self.assertTrue(cfg['vad_filter'])
            self.assertEqual(cfg['nice'], 15)
            fw_cmd = dictation.build_faster_whisper_command('/tmp/a.wav', 'small.en')
            self.assertEqual(fw_cmd[:3], ['nice', '-n', '15'])
            parsed_cfg = json.loads(fw_cmd[6])
            self.assertEqual(parsed_cfg['cpu_threads'], 8)
            self.assertEqual(parsed_cfg['compute_type'], 'int8')
            self.assertTrue(parsed_cfg['vad_filter'])

            # 3. Neither available -> Model required
            none_info = dictation.discover_backend(
                'small.en',
                whisper_dir=Path(tmp) / 'empty',
                which_fn=lambda _name: None,
                find_spec_fn=lambda _name: None,
                env={},
            )
            self.assertEqual(none_info['backend'], 'unavailable')
            self.assertEqual(none_info['label'], 'Model required')
            self.assertFalse(none_info['ready'])

    def test_rambler_prose_refiner_cases(self):
        cases = (
            (
                'um uh so the the release',
                'So the release.',
            ),
            (
                'ship on Thursday, no wait, Friday afternoon',
                'Ship on Friday afternoon.',
            ),
            (
                'meet on Tuesday, no wait, Wednesday',
                'Meet on Wednesday.',
            ),
            (
                'at 3 PM, actually 4 PM',
                'At 4 PM.',
            ),
            (
                'Send the draft to Bob, scratch that, send it to Alice',
                'Send it to Alice.',
            ),
            (
                'First note. Delete this part, scratch that',
                'First note.',
            ),
            (
                'agenda colon bullet point design review bullet point ship packages',
                'Agenda:\n- Design review\n- Ship packages',
            ),
            (
                'action item review logs action item ship update',
                '- [ ] Review logs\n- [ ] Ship update',
            ),
            (
                'hello comma world exclamation point',
                'Hello, world!',
            ),
            (
                'um, like, you know, I I think we should ship sort of early',
                'I think we should ship early.',
            ),
            (
                'are you ready for the review',
                'Are you ready for the review?',
            ),
            (
                'book a flight to Boston, no wait, Chicago',
                'Book a flight to Chicago.',
            ),
            (
                'we need 5 copies, actually 10 copies',
                'We need 10 copies.',
            ),
            (
                'I like tea and it looks like rain',
                'I like tea and it looks like rain.',
            ),
            (
                'first paragraph new paragraph second paragraph',
                'First paragraph.\n\nSecond paragraph.',
            ),
            (
                'Meet on Tuesday no wait Wednesday at 4 p.m.',
                'Meet on Wednesday at 4 p.m.',
            ),
            (
                'version 3.14 ships at 10:30 a.m. tomorrow',
                'Version 3.14 ships at 10:30 a.m. tomorrow.',
            ),
            (
                'I need to pick up some bacon, eggs, and dog food, I mean cat food, from the grocery store',
                'I need to pick up some bacon, eggs, and cat food, from the grocery store.',
            ),
            (
                'I need to pick up some bacon, eggs and dog food. I mean cat food from the grocery store',
                'I need to pick up some bacon, eggs and cat food from the grocery store.',
            ),
            (
                'I need to pick up some bacon, eggs, and cookies, I mean crackers, from the grocery store',
                'I need to pick up some bacon, eggs, and crackers, from the grocery store.',
            ),
            (
                'Let\'s meet at the downtown cafe, no wait the uptown cafe',
                'Let\'s meet at the uptown cafe.',
            ),
            (
                'Enter.',
                '\n',
            ),
            (
                'New line.',
                '\n',
            ),
            (
                'New paragraph.',
                '\n\n',
            ),
            (
                'milk, enter, eggs, enter, bread',
                'Milk\nEggs\nBread',
            ),
            (
                'First line. Enter. Second line.',
                'First line.\nSecond line.',
            ),
            (
                'Shopping list, new line',
                'Shopping list.\n',
            ),
            (
                'Please enter your email address',
                'Please enter your email address.',
            ),
            (
                'Do not enter',
                'Do not enter.',
            ),
            (
                'heading colon sprint notes new line number one, check logs, number 2, ship packages',
                '# Sprint notes\n1. Check logs\n2. Ship packages',
            ),
            (
                'check box write tests next bullet update docs',
                '- [ ] Write tests\n- Update docs',
            ),
            (
                'on hyphen device dictation open paren offline close paren',
                'On-device dictation (offline).',
            ),
            (
                'buy milk blue delete last word almond',
                'Buy milk almond.',
            ),
            (
                'first line new line wrong second line delete last line right second line',
                'First line.\nRight second line.',
            ),
        )
        for raw, expected in cases:
            with self.subTest(raw=raw):
                self.assertEqual(dictation.refine_prose(raw, clean_speech=True), expected)

        raw_uncleaned = 'um uh so the the release'
        self.assertEqual(dictation.refine_prose(raw_uncleaned, clean_speech=False), raw_uncleaned)

    def test_realtime_streaming_diff_patching_and_retroactive_self_correction(self):
        # Simulate live progressive streaming of:
        # "I need to pick up some bacon, eggs, and dog food... I mean cat food, from the grocery store."
        editor_buf = ''
        applied_patches: list[tuple[int, str]] = []

        def apply_to_editor(prev_streamed: str, next_target: str) -> str:
            bs, ins = dictation.compute_stream_patch(prev_streamed, next_target)
            if bs > 0 or ins:
                applied_patches.append((bs, ins))
                nonlocal editor_buf
                if bs > 0:
                    editor_buf = editor_buf[:-bs]
                editor_buf += ins
            return next_target

        streamed = ''
        prev_refined = ''
        frames = [
            ('I need to be', True, False),
            ('I need to pick up some bacon', True, False),
            ('I need to pick up some bacon, eggs, and dog food.', False, False),
            ('I need to pick up some bacon, eggs, and dog food, I mean', True, False),
            ('I need to pick up some bacon, eggs, and dog food, I mean cat food, from', True, False),
            ('I need to pick up some bacon, eggs, and dog food. I mean cat food from the grill', True, False),
            ('I need to pick up some bacon, eggs, and dog food, I mean cat food, from the grocery store.', False, True),
        ]
        snapshots = []
        for raw_frame, speaking_now, is_final in frames:
            refined = dictation.refine_prose(raw_frame, clean_speech=True, streaming=not is_final)
            stable = (
                refined if is_final
                else dictation.stabilize_streaming_prose(prev_refined, refined, speaking_now=speaking_now)
            )
            prev_refined = refined
            streamed = apply_to_editor(streamed, stable)
            snapshots.append(editor_buf)

        # 1. Ragged mid-syllable words ("be", "grill") and dangling "I mean" never flickered into the editor!
        for snap in snapshots:
            self.assertNotIn('to be', snap)
            self.assertNotIn('I mean', snap)
            self.assertNotIn('grill', snap)

        # 2. "dog food" WAS typed live at frame 3, then retroactively backspaced & replaced by "cat food" at frame 5!
        self.assertEqual(snapshots[2], 'I need to pick up some bacon, eggs, and dog food')
        self.assertEqual(snapshots[3], 'I need to pick up some bacon, eggs, and dog food')  # zero flicker on dangling "I mean"
        self.assertTrue(snapshots[4].startswith('I need to pick up some bacon, eggs, and cat food'))
        self.assertTrue(any(bs == len('dog food') and ins.startswith('cat food') for bs, ins in applied_patches), applied_patches)

        # 3. Final buffer matches complete clean prose seamlessly!
        self.assertEqual(editor_buf, 'I need to pick up some bacon, eggs, and cat food, from the grocery store.')

        # 4. A patch is one run of the keyboard helper, and what was said is on its stdin, never in argv.
        runs = []

        def fake_run(cmd, **kwargs):
            runs.append((cmd, [json.loads(line) for line in kwargs['input'].splitlines()]))
            return MagicMock(returncode=0)

        def patch(*args, **kwargs):
            runs.clear()
            return dictation.apply_stream_patch(*args, find_fn=lambda: '/opt/lumen/lumen-vkbd', run_fn=fake_run, env={}, **kwargs)

        self.assertEqual(patch(8, 'cat food'), 'typed')
        self.assertEqual(runs, [(['/opt/lumen/lumen-vkbd', '--type'], [
            {'cmd': 'replace', 'bs': 8}, {'cmd': 'text', 'text': 'cat food'}])])

        # 4b. More than the helper takes at once goes in pieces, and none of it is left out.
        long_repl = 'He and I were thinking about moving the launch date to Friday. ' * 40
        self.assertEqual(patch(600, long_repl), 'typed')
        self.assertEqual(len(runs), 1)
        self.assertEqual([c['bs'] for c in runs[0][1] if c['cmd'] == 'replace'], [256, 256, 88])
        self.assertEqual(''.join(c['text'] for c in runs[0][1] if c['cmd'] == 'text'), long_repl)
        self.assertLess(max(len(json.dumps(c)) for c in runs[0][1]), 16000)

        # 5. A new line is plain Return where that is one, and Shift+Return in a chat's field.
        patch(0, 'Line 1\nLine 2', prefer_plain_return=True)
        self.assertEqual(runs[0][1][1], {'cmd': 'key', 'key': 'Return', 'mods': 0})
        patch(0, 'Line 1\n\u201cLine\u201d 2', prefer_plain_return=False)
        self.assertEqual(runs[0][1], [
            {'cmd': 'text', 'text': 'Line 1'},
            {'cmd': 'key', 'key': 'Return', 'mods': 1},
            {'cmd': 'text', 'text': '\u201cLine\u201d 2'}])

        # 6. No helper, or one that fails, is said, so that the words go another way.
        self.assertEqual(dictation.apply_stream_patch(0, 'x', find_fn=lambda: None, run_fn=fake_run, env={}), 'unavailable')
        self.assertEqual(dictation.apply_stream_patch(
            0, 'x', find_fn=lambda: '/opt/lumen/lumen-vkbd', run_fn=lambda *_a, **_k: MagicMock(returncode=1), env={}), 'unavailable')

    def test_private_wav_rms_and_cleanup(self):
        with tempfile.TemporaryDirectory() as tmp:
            rt = Path(tmp)
            wav_path, fd = dictation.create_private_wav(rt)
            try:
                self.assertEqual((wav_path.parent.stat().st_mode & 0o777), 0o700)
                self.assertEqual((wav_path.stat().st_mode & 0o777), 0o600)
                samples = struct.pack('<' + 'h' * 160, *([0, 12000, -12000, 6000] * 40))
                os.write(fd, samples)
                dictation.finalize_wav_header(fd, len(samples))
            finally:
                os.close(fd)

            rms = dictation.pcm16_rms(samples)
            self.assertGreater(rms, 0.3)
            self.assertLessEqual(rms, 1.0)
            self.assertEqual(dictation.pcm16_rms(b'\x00' * 160), 0.0)

            with wave.open(str(wav_path), 'rb') as wf:
                self.assertEqual(wf.getnchannels(), 1)
                self.assertEqual(wf.getframerate(), 16000)
                self.assertEqual(wf.getsampwidth(), 2)
                self.assertEqual(wf.getnframes(), 160)

            # Verify test backend accepts 0600 WAV and rejects world-readable WAV
            os.chmod(wav_path, 0o644)
            with self.assertRaises(PermissionError):
                dictation.transcribe_wav(
                    wav_path,
                    {'backend': 'test'},
                    fixture={'raw_text': 'secret speech'},
                )
            os.chmod(wav_path, 0o600)
            self.assertEqual(
                dictation.transcribe_wav(
                    wav_path,
                    {'backend': 'test'},
                    fixture={'raw_text': 'um hello'},
                ),
                'um hello',
            )
            dictation.cleanup_wav(wav_path)
            self.assertFalse(wav_path.exists())

    def test_waveform_bars_reduced_motion_and_normal(self):
        quiet = dictation.update_waveform_bars([0.9] * 7, 0.0, reduced_motion=True)
        loud = dictation.update_waveform_bars([0.12] * 7, 0.85, reduced_motion=True)
        self.assertEqual(len(quiet), 7)
        self.assertEqual(quiet, [0.12] * 7)  # 0 ms instant snap!
        self.assertGreater(loud[3], 0.8)     # center peak snaps immediately!
        # Same input produces identical stationary bars regardless of phase
        self.assertEqual(
            loud,
            dictation.update_waveform_bars([0.12] * 7, 0.85, reduced_motion=True, phase=1.7),
        )
        # Normal motion eases smoothly rather than snapping all the way to 0.12 in one step
        smooth = dictation.update_waveform_bars([0.9] * 7, 0.0, reduced_motion=False)
        self.assertGreater(smooth[3], 0.5)

    def test_model_installer_offline_block_sha256_and_activities(self):
        with tempfile.TemporaryDirectory() as tmp:
            wdir = Path(tmp) / 'whisper'
            fake_bytes = b'fake-whisper-model-bytes' * 12
            good_sha = hashlib.sha256(fake_bytes).hexdigest()

            class FakeResp(io.BytesIO):
                def __init__(self, data):
                    super().__init__(data)
                    self.headers = {'Content-Length': str(len(data))}

                def __enter__(self):
                    return self

                def __exit__(self, *args):
                    self.close()

            # Preview/demo session blocked
            preview = dictation.ModelInstaller(whisper_dir=wdir, personal=False)
            self.assertFalse(preview.can_prepare())
            with self.assertRaises(RuntimeError):
                preview.install_sync('small.en', expected_sha256=good_sha)

            # Personal session offline blocked
            offline_inst = dictation.ModelInstaller(whisper_dir=wdir, personal=True)
            self.assertFalse(offline_inst.can_prepare(offline=True))
            with self.assertRaises(RuntimeError):
                offline_inst.install_sync('small.en', offline=True, expected_sha256=good_sha)

            # Bad SHA-256 deletes temp file and leaves no destination file
            acts = MagicMock()
            bad_inst = dictation.ModelInstaller(
                whisper_dir=wdir,
                personal=True,
                activities=acts,
                opener=lambda _url, timeout=30: FakeResp(fake_bytes),
            )
            with self.assertRaises(ValueError):
                bad_inst.install_sync('small.en', expected_sha256='0' * 64, url='https://example.invalid/m.bin')
            self.assertEqual(list(wdir.glob('*')), [])
            acts.upsert.assert_called()
            acts.finish.assert_called_once()

            # Good SHA-256 atomically installs model file
            good_inst = dictation.ModelInstaller(
                whisper_dir=wdir,
                personal=True,
                activities=acts,
                opener=lambda _url, timeout=30: FakeResp(fake_bytes),
            )
            dest = good_inst.install_sync('small.en', expected_sha256=good_sha, url='https://example.invalid/m.bin')
            self.assertEqual(dest.read_bytes(), fake_bytes)
            self.assertIn('ready offline', good_inst.status)

    def test_download_is_bounded_and_says_what_went_wrong(self):
        import shutil
        import urllib.error
        size = 1000
        meta = dict(dictation.MODEL_CATALOG['small.en'], size_bytes=size)

        class Endless(io.BytesIO):
            headers = {}
            taken = 0

            def read(self, n=-1):
                Endless.taken += n
                return b'x' * n

        def install(opener, free=10**12):
            inst = dictation.ModelInstaller(whisper_dir=wdir, personal=True, opener=opener)
            before = len(os.listdir('/proc/self/fd'))
            with patch.dict(dictation.MODEL_CATALOG, {'small.en': meta}), \
                    patch.object(shutil, 'disk_usage', return_value=MagicMock(free=free)), self.assertRaises(Exception):
                inst.install_sync('small.en')
            self.assertEqual(len(os.listdir('/proc/self/fd')), before)
            self.assertEqual([path.name for path in wdir.iterdir()], [])
            return inst.error

        with tempfile.TemporaryDirectory() as td:
            wdir = Path(td)
            stale = wdir / '.whisper-dl-old'
            stale.write_bytes(b'half')
            os.utime(stale, (1, 1))
            self.assertIn('damaged', install(lambda _url, timeout: Endless()))
            self.assertLess(Endless.taken, 200_000)
            self.assertIn('Check the internet', install(MagicMock(side_effect=urllib.error.URLError('refused'))))
            self.assertIn('not enough space', install(lambda _url, timeout: Endless(), free=5))

    def _helper(self, folder, body):
        """A made-up speech helper, which says it is ready and then does as `body` says."""
        script = Path(folder) / 'helper'
        script.write_text('#!/usr/bin/env python3\nimport sys, time\n' + body)
        script.chmod(0o755)
        return {'backend': 'whisper_vulkan', 'stream_binary': str(script), 'model_path': 'm', 'config': {}}

    def test_a_speech_helper_that_hangs_holds_up_nobody(self):
        import threading
        import time
        speech = b''.join(int(9000 * (-1) ** n).to_bytes(2, 'little', signed=True) for n in range(16000))
        ready = 'print(\'{"ready": true}\', flush=True)\n'
        with tempfile.TemporaryDirectory() as td:
            worker = dictation.WhisperStreamWorker()
            worker.LOAD_SECONDS = worker.DECODE_SECONDS = .4
            for body in ('time.sleep(60)', ready + 'time.sleep(60)', ready + 'sys.exit(1)', 'print("[1]", flush=True); time.sleep(60)'):
                with self.subTest(body=body):
                    started = time.monotonic()
                    self.assertIsNone(worker.decode_pcm(speech, self._helper(td, body)))
                    self.assertLess(time.monotonic() - started, 5)
                    self.assertIsNone(worker._proc)
            # Signing out while a model loads or a sentence is worked out.
            for body in ('time.sleep(60)', ready + 'time.sleep(60)'):
                worker = dictation.WhisperStreamWorker()
                busy = threading.Thread(target=worker.decode_pcm, args=(speech, self._helper(td, body)), daemon=True)
                busy.start()
                time.sleep(.5)
                started = time.monotonic()
                worker.stop()
                self.assertLess(time.monotonic() - started, 2)
                busy.join(3)
                self.assertFalse(busy.is_alive())
            # One that works still does.
            worker = dictation.WhisperStreamWorker()
            echo = ready + 'for line in sys.stdin.buffer:\n    if line == b"QUIT\\n": break\n' \
                '    sys.stdin.buffer.read(int(line.split()[1]))\n    print(\'{"ok": true, "text": "Hello there."}\', flush=True)\n'
            self.assertEqual(worker.decode_pcm(speech, self._helper(td, echo)), 'Hello there.')
            worker.stop()

    def test_somebody_who_never_pauses_keeps_every_word(self):
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, {'LUMEN_DICTATION_TEST': ''}):
            ctrl = dictation.DictationController.__new__(dictation.DictationController)
            recorder = dictation.AudioRecorder(Path(td))
            second = dictation.SAMPLE_RATE * dictation.SAMPLE_WIDTH
            asked = []
            ctrl.stream_worker = MagicMock(decode_pcm=lambda pcm, backend, final: asked.append((len(pcm) // second, final)) or '')
            ctrl.recorder = recorder
            ctrl.runtime_dir = Path(td)
            ctrl._stream_busy = False
            ctrl._stream_supported = True
            ctrl._last_stream_at = 0
            ctrl._last_decoded_bytes = 0
            ctrl._session_seq = 1
            ctrl._field_known = True
            ctrl._active_utterance_text = 'Once upon a time'
            ctrl._unsealed_context_raw = ''
            ctrl.state = 'listening'
            ctrl._stopped = False
            ctrl._pool = MagicMock()
            ctrl._pool.submit.side_effect = lambda job: (job(), MagicMock())[1]
            ctrl._backend_info = lambda: {'backend': 'whisper_vulkan', 'stream_binary': 'x'}
            for seconds, sealed in ((20, False), (29, True)):
                recorder._utterance_pcm = bytearray(seconds * second)
                recorder._last_speech_at = dictation.time.monotonic()
                ctrl._stream_busy = False
                ctrl._last_stream_at = 0
                with patch.object(dictation, 'test_mode_enabled', return_value=False), \
                        patch.object(dictation, 'load_test_fixture', return_value={}):
                    ctrl._maybe_schedule_stream_decode()
                self.assertEqual(asked[-1], (seconds, sealed))

    def test_the_sound_system_is_asked_off_the_main_thread(self):
        import threading
        import time
        go = threading.Event()
        watch = dictation.LatestProbe(lambda: (go.wait(5), 'mic')[1])
        started = time.monotonic()
        self.assertIsNone(watch.take())
        self.assertIsNone(watch.take())
        self.assertLess(time.monotonic() - started, .2)
        go.set()
        deadline = time.monotonic() + 3
        while (answer := watch.take()) is None and time.monotonic() < deadline:
            time.sleep(.01)
        self.assertEqual(answer, 'mic')

    def test_a_microphone_that_goes_away_is_noticed(self):
        with tempfile.TemporaryDirectory() as td:
            recorder = dictation.AudioRecorder(Path(td))
            real = dictation.subprocess.Popen
            with patch.object(dictation.shutil, 'which', return_value='/bin/true'), \
                    patch.object(dictation.subprocess, 'Popen', side_effect=lambda _cmd, **kw: real(['true'], **kw)):
                recorder.start()
            recorder._proc.wait(3)
            self.assertTrue(recorder.ended())
            recorder.stop_and_close(unlink_now=True)
            self.assertFalse(recorder.ended())

    def test_deliver_text_uses_stdin_never_argv(self):
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append((cmd, kwargs))
            return MagicMock(returncode=0)

        secret = 'Meet on Wednesday.'
        res = dictation.deliver_text(secret, find_fn=lambda: '/opt/lumen/lumen-vkbd', run_fn=fake_run, env={})
        self.assertEqual(res, 'typed')
        self.assertEqual(calls[0][0], ['/opt/lumen/lumen-vkbd', '--type'])
        self.assertEqual(json.loads(calls[0][1]['input']), {'cmd': 'text', 'text': secret})

        # The clipboard, also over stdin, when no key can be pressed.
        calls.clear()
        res = dictation.deliver_text(
            secret,
            find_fn=lambda: None,
            which_fn=lambda name: '/usr/bin/wl-copy' if name == 'wl-copy' else None,
            run_fn=fake_run,
            env={},
        )
        self.assertEqual(res, 'clipboard')
        self.assertEqual(calls[0][0], ['/usr/bin/wl-copy', '--type', 'text/plain;charset=utf-8'])
        self.assertEqual(calls[0][1]['input'], secret.encode('utf-8'))

    def test_native_appkit_dictation_socket_and_private_field_guard(self):
        my_pid = os.getpid()
        received: list[dict] = []

        # 1. Password / private field guard blocks dictation before opening mic.
        srv_priv = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        srv_priv.bind(f'\0lumen-dictation-{my_pid}'.encode('ascii'))
        srv_priv.listen(2)

        def priv_worker():
            conn, _ = srv_priv.accept()
            with conn:
                conn.send(json.dumps({'ok': False, 'private': True}).encode('utf-8'))

        import threading
        t_priv = threading.Thread(target=priv_worker, daemon=True)
        t_priv.start()
        try:
            target, blocked = dictation._NativeDictationTarget.connect(my_pid)
            self.assertIsNone(target)
            self.assertTrue(blocked)
        finally:
            srv_priv.close()
            t_priv.join(timeout=2.0)

        # 2. Live document session streams full text updates and finalizes cleanly with zero wtype calls.
        srv_doc = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        srv_doc.bind(f'\0lumen-dictation-{my_pid}'.encode('ascii'))
        srv_doc.listen(2)

        def doc_worker():
            conn, _ = srv_doc.accept()
            with conn:
                conn.send(json.dumps({'ok': True, 'mode': 'document'}).encode('utf-8'))
                while True:
                    raw = conn.recv(65536)
                    if not raw:
                        break
                    msg = json.loads(raw.decode('utf-8'))
                    received.append(msg)
                    conn.send(json.dumps({'ok': True}).encode('utf-8'))
                    if msg.get('final'):
                        break

        t_doc = threading.Thread(target=doc_worker, daemon=True)
        t_doc.start()
        try:
            target, blocked = dictation._NativeDictationTarget.connect(my_pid)
            self.assertFalse(blocked)
            self.assertIsNotNone(target)
            assert target is not None
            self.assertEqual(target.mode, 'document')
            self.assertTrue(target.apply('# Notes\n- Dog food', op='set', final=False))
            self.assertTrue(target.apply('# Notes\n- Cat food', op='set', final=True))
            t_doc.join(timeout=2.0)
            self.assertEqual(received, [
                {'op': 'set', 'text': '# Notes\n- Dog food', 'final': False},
                {'op': 'set', 'text': '# Notes\n- Cat food', 'final': True},
            ])
        finally:
            srv_doc.close()

    def test_an_app_that_does_not_answer_is_not_typed_into(self):
        # It is one of ours, so it would have said whether the field is private.
        pid = os.getpid()
        with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as listener:
            listener.bind(f'\0lumen-dictation-{pid}'.encode('ascii'))
            listener.listen(1)
            self.assertEqual(dictation._NativeDictationTarget.connect(pid), (None, 'silent'))
            self.assertEqual(dictation._NativeDictationTarget.connect_focused(pid), (None, 'silent'))

    def test_a_terminal_that_reads_a_password(self):
        """sudo, ssh and their like turn echo off. Shells and editors do too, and are not password prompts."""
        import pty
        import termios
        from focused_field import terminal_reads_password

        def modes(slave, *, echo, lines, newline=True, swapped=False):
            now = termios.tcgetattr(slave)
            for index, flag, on in ((3, termios.ECHO, echo), (3, termios.ICANON, lines),
                                    (0, termios.ICRNL, newline), (0, termios.INLCR, swapped)):
                now[index] = now[index] | flag if on else now[index] & ~flag
            termios.tcsetattr(slave, termios.TCSANOW, now)

        me = os.getpid()
        self.assertFalse(terminal_reads_password(me))
        tabs = [pty.openpty(), pty.openpty()]
        try:
            for name, hides, how in (
                    ('cat', False, dict(echo=True, lines=True)),
                    ('sudo and ssh', True, dict(echo=False, lines=True)),
                    ('sudo with asterisks', True, dict(echo=False, lines=False)),
                    ('bash and vim', False, dict(echo=False, lines=False, newline=False)),
                    ('zsh', False, dict(echo=False, lines=False, swapped=True))):
                modes(tabs[1][1], **how)
                self.assertIs(terminal_reads_password(me), hides, name)
                with patch.object(dictation.focused_field, 'hides_text', return_value=None):
                    self.assertIs(bool(dictation.field_hides_text(me)), hides, name)
            # An editor's terminals belong to a helper that it started.
            modes(tabs[1][1], echo=True, lines=True)
            helper = subprocess.Popen(
                [sys.executable, '-c', 'import pty, termios, sys\n'
                 'master, slave = pty.openpty()\nmodes = termios.tcgetattr(slave)\nmodes[3] &= ~termios.ECHO\n'
                 'termios.tcsetattr(slave, termios.TCSANOW, modes)\nprint(flush=True)\nsys.stdin.read()'],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            helper.stdout.readline()
            self.assertTrue(terminal_reads_password(me))
            helper.communicate()
            self.assertFalse(terminal_reads_password(me))
        finally:
            for pair in tabs:
                for fd in pair:
                    os.close(fd)

    def controller(self, tmp, **fixture):
        desktop = MagicMock(privacy=None, activities=None)
        desktop.switcher.live_windows = [{'id': 1, 'pid': os.getpid(), 'app_id': 'browser', 'focused': True}]
        desktop.osk.hides_text.return_value = False
        ctrl = dictation.DictationController(
            desktop, out_dir=Path(tmp), runtime_dir=Path(tmp), pref_path=Path(tmp) / 'prefs.json',
            whisper_dir=Path(tmp) / 'whisper', personal=False)
        ctrl.config.enabled = True
        ctrl.recorder.start = MagicMock(return_value=None)
        ctrl._show_pill = ctrl._refresh_pill = MagicMock()
        return desktop, ctrl

    READY = {'backend': 'whisper_cpu', 'label': 'Small', 'ready': True, 'selected_ready': True,
             'model': 'small.en', 'config': {}}

    def test_every_refusal_is_said_on_the_screen(self):
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(dictation, 'test_mode_enabled', return_value=False), \
                patch.object(dictation, 'discover_backend', return_value=self.READY) as backend, \
                patch.object(dictation, 'probe_default_source', return_value=('mic', False, True)) as source:
            desktop, ctrl = self.controller(tmp)

            def refused(said, key='note'):
                self.assertEqual(ctrl.state, 'idle')
                state, milliseconds = desktop.layers.show_osd.call_args.args
                self.assertEqual((state.title, state.subtitle), ('Voice Dictation', said))
                self.assertGreaterEqual(milliseconds, 3000)
                self.assertTrue(ctrl.snapshot()[key])
                desktop.layers.show_osd.reset_mock()

            ctrl.config.enabled = False
            self.assertFalse(ctrl.start())
            refused('Turn it on in System Settings')
            ctrl.config.enabled = True

            backend.return_value = dict(self.READY, backend='unavailable', ready=False)
            self.assertFalse(ctrl.start())
            refused('Prepare a speech model first')
            desktop.settings.show.assert_called_with('dictation')
            backend.return_value = self.READY

            source.return_value = ('', False, False)
            self.assertFalse(ctrl.start())
            refused('Connect a microphone first')
            ctrl.recorder.start.assert_not_called()
            source.return_value = ('mic', False, True)

            ctrl.recorder.start.side_effect = OSError
            self.assertFalse(ctrl.start())
            refused('Check your microphone in Settings', 'error')
            ctrl.recorder.start.side_effect = None

            self.assertTrue(ctrl.start())
            ctrl.abort(reason='error')
            refused('Recording stopped. Try again', 'error')

            # What the person did on purpose is not explained to them.
            self.assertTrue(ctrl.start())
            ctrl.cancel()
            (Path(tmp) / 'locked').touch()
            self.assertFalse(ctrl.start())
            desktop.layers.show_osd.assert_not_called()

    def test_the_sound_of_the_computer_is_not_a_microphone(self):
        with patch.object(dictation.shutil, 'which', return_value='/usr/bin/pactl'):
            for name, answer in (('alsa_output.hdmi.monitor', ('', False, False)), ('usb_mic', ('usb_mic', False, True))):
                self.assertEqual(dictation.probe_default_source(run_fn=lambda *_a, **_k: name + '\n'), answer)

    def test_words_wait_for_an_app_that_hangs(self):
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(dictation, 'test_mode_enabled', return_value=False), \
                patch.object(dictation, 'discover_backend', return_value=self.READY), \
                patch.object(dictation, 'probe_default_source', return_value=('mic', False, True)), \
                patch.object(dictation, 'FIELD_SECONDS', 0), \
                patch.object(dictation, 'field_hides_text', return_value=False) as says:
            desktop, ctrl = self.controller(tmp)

            def look(until):
                for _ in range(200):
                    ctrl._look_at_field()
                    if until():
                        return
                    time.sleep(.01)
                self.fail('Timed out')

            self.assertTrue(ctrl.start())
            look(lambda: ctrl._field_known)
            says.return_value = 'silent'
            look(lambda: not ctrl._field_known)
            self.assertEqual(ctrl.state, 'listening')
            says.return_value = False
            look(lambda: ctrl._field_known)
            says.return_value = 'silent'
            with patch.object(dictation, 'SILENT_SECONDS', .1):
                look(lambda: ctrl.state == 'idle')
            self.assertEqual(desktop.layers.show_osd.call_args.args[0].subtitle, 'This app is not answering')

    def test_password_fields_of_other_apps(self):
        with tempfile.TemporaryDirectory() as tmp:
            windows = [{'id': 1, 'pid': os.getpid(), 'app_id': 'browser', 'focused': True}]
            desktop = MagicMock(privacy=None, activities=None)
            desktop.switcher.live_windows = windows
            desktop.osk.hides_text.return_value = True
            ready = {'backend': 'whisper_cpu', 'label': 'Small', 'ready': True, 'selected_ready': True,
                     'model': 'small.en', 'config': {}}
            with patch.object(dictation, 'discover_backend', return_value=ready), \
                    patch.object(dictation, 'test_mode_enabled', return_value=False), \
                    patch.object(dictation, 'probe_default_source', return_value=('mic', False, True)), \
                    patch.object(dictation.focused_field, 'hides_text', return_value=False) as bus:
                ctrl = dictation.DictationController(
                    desktop, out_dir=Path(tmp), runtime_dir=Path(tmp), pref_path=Path(tmp) / 'prefs.json',
                    whisper_dir=Path(tmp) / 'whisper', personal=False)
                ctrl.config.enabled = True
                ctrl.recorder.start = MagicMock(return_value=None)
                ctrl._show_pill = ctrl._refresh_pill = MagicMock()  # drawn for real in the shell test

                # The input method says so: the microphone is never opened.
                self.assertFalse(ctrl.start())
                ctrl.recorder.start.assert_not_called()
                self.assertEqual(desktop.layers.show_osd.call_args.args[0].subtitle, 'Not available in password fields')
                self.assertIn('password', ctrl.snapshot()['note'])

                # Only the accessibility bus knows: nothing is typed before its answer, and then it stops.
                desktop.osk.hides_text.return_value = False
                bus.return_value = True
                self.assertTrue(ctrl.start())
                self.assertFalse(ctrl._field_known)
                for _ in range(100):
                    if ctrl.state == 'idle':
                        break
                    time.sleep(.01)
                    ctrl._on_active_tick()
                self.assertEqual(ctrl.state, 'idle')
                self.assertIn('password', ctrl.snapshot()['note'])

                # The keyboard moves to a password field of the same window.
                bus.return_value = None
                self.assertTrue(ctrl.start())
                ctrl.on_private_field()
                self.assertEqual(ctrl.state, 'idle')
                self.assertIn('password', ctrl.snapshot()['note'])

    def test_opt_in_default_and_command_privacy(self):
        with tempfile.TemporaryDirectory() as tmp:
            rt = Path(tmp) / 'rt'
            out = Path(tmp) / 'out'
            rt.mkdir()
            out.mkdir()
            settings_mock = MagicMock()
            desktop = MagicMock(layers=None, switcher=None, privacy=None, settings=settings_mock, activities=None)
            with patch.object(dictation, 'GLib', None):
                ctrl = dictation.DictationController(
                    desktop,
                    out_dir=out,
                    runtime_dir=rt,
                    pref_path=rt / 'prefs.json',
                    whisper_dir=rt / 'whisper',
                    personal=False,
                )
                self.assertFalse(ctrl.config.enabled)
                self.assertTrue(ctrl.config.clean_speech)
                self.assertFalse(ctrl.start())
                self.assertEqual(ctrl.state, 'idle')
                status = ctrl.handle_command('status')
                self.assertTrue(status['ok'])
                self.assertNotIn('preview', status)
                self.assertNotIn('wav', json.dumps(status).lower())

                # When enabled without an installed model, Super+D opens Dictation Settings directly.
                ctrl.set_enabled(True)
                with patch.object(dictation, 'discover_backend', return_value={
                    'backend': 'unavailable', 'label': 'Model required', 'ready': False,
                    'selected_ready': False, 'model': 'small.en', 'config': {},
                }):
                    self.assertFalse(ctrl.start())
                    settings_mock.show.assert_called_once_with('dictation')
                    self.assertIn('Prepare an offline speech model', ctrl.snapshot()['note'])

    def test_canonical_model_catalog_blank_audio_and_bundled_binary(self):
        # Verify canonical HuggingFace SHA-256 hashes and 3-model catalog
        self.assertEqual(
            dictation.MODEL_CATALOG['small.en']['sha256'],
            '67a179f608ea6114bd3fdb9060e762b588a3fb3bd00c4387971be4d177958067',
        )
        self.assertEqual(
            dictation.MODEL_CATALOG['large-v3-turbo']['sha256'],
            '394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2',
        )
        self.assertEqual(
            dictation.MODEL_CATALOG['distil-medium.en']['sha256'],
            '43fa2cd084de5a04399a896a9a7a786064e221365c01700cea4666005218f11c',
        )
        # Non-speech acoustic tokens must never produce "[BLANK_AUDIO]."
        for silence in ('[BLANK_AUDIO]', '(blank audio)', ' [silence] [Music] ', '*sigh*'):
            self.assertEqual(dictation.clean_whisper_raw_output(silence), '')
            self.assertEqual(dictation.refine_prose(silence, clean_speech=True), '')
            self.assertEqual(dictation.refine_prose(silence, clean_speech=False), '')
        self.assertEqual(
            dictation.refine_prose('[BLANK_AUDIO] um ship the patch today [silence]', clean_speech=True),
            'Ship the patch today.',
        )
        # Bundled binary discovery finds packaged /usr/lib/lumenstep/opt/lumen/whisper-cli
        with tempfile.TemporaryDirectory() as tmp:
            bundled = Path(tmp) / 'whisper-cli'
            bundled.write_bytes(b'#!/bin/sh\nexit 0\n')
            bundled.chmod(0o755)
            with patch.object(dictation.shutil, 'which', return_value=None):
                found = dictation._find_whisper_cli(dictation.shutil.which, bundled_paths=(bundled,))
                self.assertEqual(found, str(bundled))
            # Headless / no-/dev/dri environments pass -ng (--no-gpu) to avoid llvmpipe
            cmd_cpu = dictation.build_whisper_cli_command(bundled, '/tmp/m.bin', '/tmp/a.wav', use_gpu=False)
            self.assertIn('-ng', cmd_cpu)
            cmd_gpu = dictation.build_whisper_cli_command(bundled, '/tmp/m.bin', '/tmp/a.wav', use_gpu=True)
            self.assertNotIn('-ng', cmd_gpu)

    def test_native_dictation_target_focus_isolation(self):
        target_cls = dictation._NativeDictationTarget
        # App-ID matching covers both processName ('LumenEditor') and desktop ID ('org.lumenstep.editor')
        fake_cmd = lambda pid: (
            b'/usr/lib/lumenstep/opt/LumenEditor.app/LumenEditor\0-GSTheme\0Lumen\0'
            if pid == 4242 else b'/usr/bin/foot\0'
        )
        self.assertTrue(target_cls.pid_matches_app_id(4242, 'LumenEditor', cmdline_reader=fake_cmd))
        self.assertTrue(target_cls.pid_matches_app_id(4242, 'org.lumenstep.editor', cmdline_reader=fake_cmd))
        self.assertFalse(target_cls.pid_matches_app_id(4242, 'foot', cmdline_reader=fake_cmd))

        class DummyTarget:
            def __init__(self, pid, mode='document', seat_focused=False):
                self.pid = pid
                self.mode = mode
                self.seat_focused = seat_focused
                self.closed = False

            def close(self):
                self.closed = True

        # 1. When preferred_pid belongs to a non-GNUstep app (e.g. foot=9001), NEVER hijack background LumenEditor (4242)!
        created = []

        def fake_connect(pid, **_kwargs):
            if pid == 4242:
                t = DummyTarget(4242, seat_focused=False)
                created.append(t)
                return t, False
            return None, False

        with patch.object(target_cls, 'connect', side_effect=fake_connect):
            t, blocked = target_cls.connect_focused(
                9001,
                focused_app_id='foot',
                has_window_list=True,
                discover_fn=lambda: [4242],
                cmdline_reader=fake_cmd,
            )
            self.assertIsNone(t)
            self.assertFalse(blocked)
            self.assertEqual(created, [])

            # 2. Even before async PID cache fills (preferred_pid=0), focused_app_id='foot' will NOT hijack LumenEditor
            t2, blocked2 = target_cls.connect_focused(
                0,
                focused_app_id='foot',
                has_window_list=True,
                discover_fn=lambda: [4242],
                cmdline_reader=fake_cmd,
            )
            self.assertIsNone(t2)
            self.assertFalse(blocked2)
            self.assertTrue(all(c.closed for c in created))

            # 3. When focused_app_id='LumenEditor' (headless seat_focused=False, preferred_pid=0), connects cleanly!
            t3, blocked3 = target_cls.connect_focused(
                0,
                focused_app_id='LumenEditor',
                has_window_list=True,
                discover_fn=lambda: [4242],
                cmdline_reader=fake_cmd,
            )
            self.assertIsNotNone(t3)
            self.assertEqual(t3.pid, 4242)
            self.assertFalse(t3.closed)
            self.assertFalse(blocked3)

            # 4. Authoritative preferred_pid=4242 connects directly even in headless mode (seat_focused=False)
            t4, blocked4 = target_cls.connect_focused(
                4242,
                focused_app_id='LumenEditor',
                has_window_list=True,
            )
            self.assertIsNotNone(t4)
            self.assertEqual(t4.pid, 4242)
            self.assertFalse(blocked4)


def _sample_inputs_state() -> dict:
    return {
        'layout': 1,
        'layoutNames': ['System default', 'English (US)', 'English (UK)'],
        'second': 0,
        'secondNames': ['None', 'English (US)', 'English (UK)'],
        'compose': 0,
        'composeNames': ['System default', 'Menu', 'Right Control'],
        'repeatRate': 25,
        'repeatDelay': 600,
        'mouse.speed': 50,
        'mouse.accelProfile': 1,
        'mouse.leftHanded': 0,
        'mouse.naturalScroll': 1,
        'pad.speed': 50,
        'pad.leftHanded': 0,
        'pad.naturalScroll': 1,
        'pad.scrollMethod': 0,
        'pad.clickMethod': 0,
        'pad.tap': 1,
        'pad.disableWhileTyping': 1,
        'pad.sendEventsMode': 0,
        'stick.speed': 50,
        'stick.accelProfile': 1,
    }


def _sample_dictation_state(**overrides) -> dict:
    base = {
        'enabled': False,
        'cleanSpeech': True,
        'model': 'small.en',
        'modelIndex': 0,
        'modelNames': ['Small English (Fast)', 'Distil-Medium English'],
        'shortcut': 'Alt+D / Super+D',
        'engineLabel': 'whisper.cpp (Vulkan)',
        'engineKind': 'whisper_vulkan',
        'modelReady': True,
        'canPrepare': True,
        'downloading': False,
        'downloadProgress': 0.0,
        'modelStatus': 'Small English (Fast) verified and ready offline.',
        'state': 'idle',
        'error': '',
        'note': '',
    }
    base.update(overrides)
    return base


def _run_settings_ui(app: str, theme: str, out: str) -> None:
    class Driver:
        def __init__(self):
            self.mine, theirs = socket.socketpair()
            env = dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=out)
            self.process = subprocess.Popen(
                [app + '/LumenSettings', '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'],
                stdin=theirs, env=env,
            )
            theirs.close()
            self.mine.settimeout(0.2)
            self.buffer = b''
            self.window = None

        def send(self, payload):
            self.mine.sendall(json.dumps(payload).encode() + b'\n')

        def messages(self, wait=0.7):
            found = []
            end = time.time() + wait
            while time.time() < end:
                try:
                    chunk = self.mine.recv(65536)
                except socket.timeout:
                    continue
                if not chunk:
                    raise AssertionError('Settings closed its channel unexpectedly')
                self.buffer += chunk
                while b'\n' in self.buffer:
                    line, self.buffer = self.buffer.split(b'\n', 1)
                    found.append(json.loads(line))
            return found

        def xdo(self, *args):
            return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

        def find(self):
            self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', '^System Settings$').split()[0]
            self.xdo('windowfocus', self.window, 'sleep', '.4')

        def key(self, name):
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(0.25)

        def type(self, text):
            self.xdo('type', '--delay', '35', '--clearmodifiers', text)
            time.sleep(0.25)

        def shot(self, name):
            time.sleep(0.45)
            subprocess.run(['import', '-window', self.window, f'{out}/{name}.png'], check=True)

        def appearance(self, mode):
            with open(os.environ['XDG_RUNTIME_DIR'] + '/lumen-appearance', 'w') as f:
                f.write(f'{mode} 4263EB 0\n')
            time.sleep(0.9)

    def expect(msgs, key):
        for m in msgs:
            if m[0] == key:
                return m
        raise AssertionError(f'{key!r} not found in {msgs!r}')

    d = Driver()
    try:
        d.find()
        d.xdo('windowmove', d.window, '20', '20', 'windowsize', d.window, '900', '740', 'sleep', '.4')
        payload = lambda st, **kw: dict(
            accounts=0, personal=1, seat=1, manager=0,
            inputs=_sample_inputs_state(), dictation=st, note='', **kw,
        )

        # 1. Start on Network, search "dictation" via Ctrl+F -> opens Input Devices -> Dictation tab!
        d.appearance('light')
        d.send(payload(_sample_dictation_state(), page=0))
        d.messages(0.4)
        d.key('ctrl+f')
        d.type('dictation')
        d.key('Return')
        time.sleep(0.4)
        assert Path(out, 'settings-page').read_text().strip() == 'Input Devices'
        d.shot('settings-dictation-light')

        # 2. Turn Voice Dictation on with Space
        d.key('space')
        msg = expect(d.messages(), 'dictation.enabled')
        assert msg[1] == 1, msg

        # 3. Search "Clean up speech" -> toggle off with Space
        d.send(payload(_sample_dictation_state(enabled=True)))
        d.messages(0.2)
        d.key('ctrl+f')
        d.type('clean up speech')
        d.key('Return')
        d.key('space')
        msg = expect(d.messages(), 'dictation.cleanSpeech')
        assert msg[1] == 0, msg

        # 4. Search "Speech engine" -> verifies routing to Dictation tab
        d.send(payload(_sample_dictation_state(enabled=True, cleanSpeech=True)))
        d.messages(0.2)
        d.key('ctrl+f')
        d.type('speech engine')
        d.key('Return')
        time.sleep(0.3)
        assert Path(out, 'settings-page').read_text().strip() == 'Input Devices'

        # 5. Dark mode capture
        d.appearance('dark')
        d.send(payload(_sample_dictation_state(enabled=True, cleanSpeech=True)))
        d.messages(0.3)
        d.shot('settings-dictation-dark')

        # 6. Compact 320px capture
        d.appearance('light')
        d.send(payload(_sample_dictation_state(enabled=True, cleanSpeech=True)))
        d.xdo('windowsize', d.window, '320', '720', 'sleep', '.5')
        d.shot('settings-dictation-compact-320')

        print('Verified System Settings -> Input Devices -> Dictation (Light, Dark, Ctrl+F search, toggles, compact 320px)')
    finally:
        d.process.terminate()


def _run_shell_integration(shell_ui: str) -> None:
    import gi
    gi.require_version('Gdk', '3.0')
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk

    import shell

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    out_dir = Path(os.environ['LUMEN_OUT'])
    shots_dir = Path('/shots')
    capture_file = out_dir / 'committed-text.txt'
    fixture_path = runtime / dictation.TEST_HOOK_FILENAME

    os.environ['LUMEN_RUN'] = str(runtime)
    os.environ['LUMEN_DICTATION_TEST'] = '1'
    os.environ['LUMEN_DICTATION_CAPTURE_FILE'] = str(capture_file)

    sample_raw = 'um uh meet on Tuesday, no wait, Wednesday at 3 PM, actually 4 PM'
    sample_partial = 'um uh meet on Tuesday, no wait, Wednesday…'
    fixture_path.write_text(json.dumps({
        'engineLabel': 'whisper.cpp (Vulkan)',
        'partial_text': sample_partial,
        'raw_text': sample_raw,
        'delayMs': 120,
    }), encoding='utf-8')

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.02)
        if cond is not None:
            raise AssertionError(
                f'[{shell_ui}] Timed out; dict={desktop.dictation.state}, '
                f'privacy={desktop.privacy.snapshot()}'
            )

    def send_sock(cmd: str) -> dict:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.connect(str(desktop.dictation.socket_path))
        s.setblocking(False)
        try:
            s.sendall((cmd + '\n').encode('utf-8'))
            buf = b''
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                while Gtk.events_pending():
                    Gtk.main_iteration_do(False)
                try:
                    chunk = s.recv(4096)
                except BlockingIOError:
                    time.sleep(0.01)
                    continue
                if not chunk:
                    break
                buf += chunk
                if b'\n' in buf:
                    return json.loads(buf.split(b'\n', 1)[0].decode('utf-8'))
            raise AssertionError(f'Timed out waiting for socket reply to {cmd!r}')
        finally:
            s.close()

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    def list_wavs() -> list[Path]:
        wdir = runtime / dictation.WAV_DIR_NAME
        return list(wdir.glob('*.wav')) if wdir.is_dir() else []

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    try:
        pump(5.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))

        # 1. Opt-in Off default: trigger file does NOT open mic or show pill
        assert desktop.dictation.config.enabled is False
        (out_dir / dictation.TRIGGER_FILENAME).touch()
        pump(0.6)
        assert desktop.dictation.state == 'idle'
        for scheme in ('light', 'dark'):
            desktop.settings.appearance.set_mode(scheme)
            assert not desktop.dictation.start()
            pump(.5)
            capture(f'{shell_ui}-dictation-off-{scheme}.png')
        desktop.settings.appearance.set_mode('light')
        assert not desktop.dictation.is_open()
        assert list_wavs() == []
        print(f'[{shell_ui}] 1. Opt-in Off default verified (no mic stream, no pill)')

        # 2. Enable dictation and trigger via $LUMEN_OUT/toggle-dictation
        desktop.dictation.set_enabled(True)
        (out_dir / dictation.TRIGGER_FILENAME).touch()
        pump(3.0, lambda: desktop.dictation.state == 'listening' and desktop.dictation.is_open())

        # Verify private 0600 WAV buffer exists
        wavs = list_wavs()
        assert len(wavs) == 1, wavs
        assert (wavs[0].stat().st_mode & 0o777) == 0o600, oct(wavs[0].stat().st_mode)

        # Verify green Hardware Privacy Pill lights up in the top panel!
        desktop.privacy.refresh_now()
        pump(4.0, lambda: 'mic' in desktop.privacy.snapshot()['active_caps'])
        priv_snap = desktop.privacy.snapshot()
        assert priv_snap['mode'] == 'active', priv_snap
        assert 'Voice Dictation' in priv_snap['accessible_label'], priv_snap

        # Allow a couple waveform frames so bars look lively for screenshots
        pump(0.55)
        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.45)
        desktop.dictation.sync_appearance()
        desktop.privacy.sync_appearance()
        pump(0.4)
        capture(f'{shell_ui}-dictation-pill-light.png')

        desktop.toggle_scheme()
        pump(0.55)
        desktop.dictation.sync_appearance()
        desktop.privacy.sync_appearance()
        pump(0.4)
        capture(f'{shell_ui}-dictation-pill-dark.png')

        # Return to light mode
        desktop.toggle_scheme()
        pump(0.35)
        print(f'[{shell_ui}] 2. Floating waveform pill + green Privacy Pill verified (Light & Dark screenshots captured)')

        # 3. Commit via control socket -> verify Rambler cleaned prose, mic stop, WAV unlink, Privacy Pill -> recent
        status = send_sock('status')
        assert status['ok'] and status['state'] == 'listening'
        assert 'Wednesday' not in json.dumps(status)  # never leaks spoken text!
        send_sock('commit')
        pump(4.0, lambda: desktop.dictation.state == 'idle' and capture_file.is_file())
        committed = capture_file.read_text(encoding='utf-8')
        assert committed == 'Meet on Wednesday at 4 PM.', repr(committed)
        assert list_wavs() == [], f'WAV buffer leaked: {list_wavs()}'
        assert not desktop.dictation.is_open()
        pump(3.0, lambda: 'mic' not in desktop.privacy.snapshot()['active_caps'])
        assert desktop.privacy.snapshot()['mode'] == 'recent'
        capture_file.unlink(missing_ok=True)
        print(f'[{shell_ui}] 3. Commit pipeline verified: cleaned prose delivered, WAV unlinked, Privacy Pill -> recent')

        # 4. Escape cancel -> stops mic, unlinks WAV, commits nothing
        send_sock('start')
        pump(2.0, lambda: desktop.dictation.state == 'listening')
        assert len(list_wavs()) == 1
        send_sock('cancel')
        pump(2.0, lambda: desktop.dictation.state == 'idle')
        assert list_wavs() == []
        assert not capture_file.exists()
        assert not desktop.dictation.is_open()
        print(f'[{shell_ui}] 4. Cancel path verified (WAV deleted, nothing committed)')

        # 5. Muted-microphone warning state via real pactl set-source-mute
        subprocess.run(['pactl', 'set-source-mute', 'virtual_mic', '1'], check=True)
        try:
            send_sock('start')
            pump(2.0, lambda: desktop.dictation.state == 'muted' and desktop.dictation.is_open())
            assert desktop.dictation.pill_payload()['statusLabel'] == 'Microphone muted'
            assert list_wavs() == []
            send_sock('cancel')
            pump(1.5, lambda: desktop.dictation.state == 'idle')
        finally:
            subprocess.run(['pactl', 'set-source-mute', 'virtual_mic', '0'], check=True)
        print(f'[{shell_ui}] 5. Muted-microphone warning state verified')

        # 6. Screen-lock immediate abort
        lock_file = runtime / 'locked'
        send_sock('start')
        pump(2.0, lambda: desktop.dictation.state == 'listening')
        assert len(list_wavs()) == 1
        lock_file.touch()
        try:
            pump(2.0, lambda: desktop.dictation.state == 'idle')
            assert list_wavs() == []
            assert not capture_file.exists()
            assert not desktop.dictation.is_open()
            assert not desktop.dictation.start()  # refuses while locked
        finally:
            lock_file.unlink(missing_ok=True)
        print(f'[{shell_ui}] 6. Screen-lock immediate abort verified')

        # 7. Focus-loss abort
        send_sock('start')
        pump(2.0, lambda: desktop.dictation.state == 'listening')
        desktop.dictation._focused_window_id = 101
        desktop.dictation.on_focus_changed(202)
        pump(1.5, lambda: desktop.dictation.state == 'idle')
        assert list_wavs() == []
        assert not capture_file.exists()
        print(f'[{shell_ui}] 7. Focus-loss abort verified')

        # The keyboard moves to a password field: as the input method reports one in a web page
        for scheme in ('light', 'dark'):
            desktop.settings.appearance.set_mode(scheme)
            send_sock('start')
            pump(2.0, lambda: desktop.dictation.state == 'listening')
            desktop.osk._handle_helper_event({'type': 'ime', 'active': True, 'purpose': 0, 'hint': 0xc0})
            assert desktop.dictation.state == 'idle' and list_wavs() == []
            assert not desktop.dictation.start()
            pump(.5)
            capture(f'{shell_ui}-dictation-password-{scheme}.png')
            desktop.osk._handle_helper_event({'type': 'ime', 'active': False, 'purpose': 0, 'hint': 0})
        desktop.settings.appearance.set_mode('light')
        assert not capture_file.exists()
        print(f'[{shell_ui}] Password field: refused, and stopped while listening')

        # 8. Reduce Motion (0 ms stationary waveform bars)
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            assert desktop.dictation.is_reduced_motion() is True
            desktop.dictation.bars = [0.12] * dictation.WAVEFORM_BARS
            bars_a = dictation.update_waveform_bars([0.12] * 7, 0.72, reduced_motion=True, phase=0.0)
            bars_b = dictation.update_waveform_bars([0.95] * 7, 0.72, reduced_motion=True, phase=2.3)
            assert bars_a == bars_b
            send_sock('start')
            pump(1.5, lambda: desktop.dictation.state == 'listening')
            assert desktop.dictation.pill_payload()['reducedMotion'] is True
            send_sock('cancel')
            pump(1.5, lambda: desktop.dictation.state == 'idle')
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
        print(f'[{shell_ui}] 8. Reduce Motion (0 ms) verified')

        # 9. Real-time progressive streaming + retroactive self-correction ("dog food... I mean cat food")
        fixture_path.write_text(json.dumps({
            'engineLabel': 'whisper.cpp (Vulkan)',
            'stream_steps': [
                {'text': 'I need to pick up some bacon, eggs, and dog food', 'speaking': False},
                {'text': 'I need to pick up some bacon, eggs, and dog food, I mean', 'speaking': True},
                {'text': 'I need to pick up some bacon, eggs, and dog food, I mean cat food, from', 'speaking': True},
            ],
            'raw_text': 'I need to pick up some bacon, eggs, and dog food, I mean cat food, from the grocery store',
            'delayMs': 40,
        }), encoding='utf-8')
        send_sock('start')
        pump(3.0, lambda: desktop.dictation._test_stream_idx >= 3)
        # Live text must already have replaced "dog food" with "cat food" BEFORE commit!
        assert 'cat food' in desktop.dictation._active_utterance_text, desktop.dictation._active_utterance_text
        assert 'dog food' not in desktop.dictation._active_utterance_text, desktop.dictation._active_utterance_text
        assert any(bs == len('dog food') and ins.startswith('cat food') for bs, ins in desktop.dictation.patch_history), (
            desktop.dictation.patch_history
        )
        send_sock('commit')
        pump(3.0, lambda: desktop.dictation.state == 'idle' and capture_file.is_file())
        final_streamed = capture_file.read_text(encoding='utf-8')
        assert final_streamed == 'I need to pick up some bacon, eggs, and cat food, from the grocery store.', repr(final_streamed)
        capture_file.unlink(missing_ok=True)
        print(f'[{shell_ui}] 9. Real-time live streaming + retroactive self-correction verified')

        # 10. Multi-utterance document/list commands ("Enter", "New line", "Bullet point", cross-pause "I mean")
        fixture_path.write_text(json.dumps({
            'engineLabel': 'whisper.cpp (Vulkan)',
            'stream_steps': [
                {'text': 'heading colon grocery list', 'speaking': False, 'seal': True},
                {'text': 'Enter.', 'speaking': False, 'seal': True},
                {'text': 'bullet point bacon', 'speaking': False, 'seal': True},
                {'text': 'bullet point dog food', 'speaking': False, 'seal': True},
                {'text': 'I mean cat food', 'speaking': False, 'seal': True},
            ],
            'raw_text': 'bullet point fresh eggs',
            'delayMs': 20,
        }), encoding='utf-8')
        send_sock('start')
        pump(3.5, lambda: desktop.dictation._test_stream_idx >= 5)
        send_sock('commit')
        pump(3.0, lambda: desktop.dictation.state == 'idle' and capture_file.is_file())
        doc_out = capture_file.read_text(encoding='utf-8')
        assert doc_out == '# Grocery list\n- Bacon\n- Cat food\n- Fresh eggs', repr(doc_out)
        capture_file.unlink(missing_ok=True)
        print(f'[{shell_ui}] 10. Multi-utterance Enter/New Line/Bullet & cross-pause edit verified')

        assert desktop.layers is not None, 'AppKit layers dropped!'
    finally:
        fixture_path.unlink(missing_ok=True)
        (runtime / 'locked').unlink(missing_ok=True)
        desktop.dictation.shutdown()
        desktop.privacy.shutdown()
        if desktop.layers:
            desktop.layers.stop()


_FIELDS = '''
import sys, gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk
window, box = Gtk.Window(title='Fields'), Gtk.VBox()
fields = dict(text=Gtk.Entry(), hidden=Gtk.Entry(visibility=False), lines=Gtk.TextView(),
              password=Gtk.Entry(visibility=False, input_purpose=Gtk.InputPurpose.PASSWORD))
for field in fields.values():
    box.pack_start(field, True, True, 0)
window.add(box)
fields[sys.argv[1]].grab_focus()
window.show_all()
Gtk.main()
'''


def _run_fields_check():
    """What dictation is told about the fields of an app that is not LumenStep's, over the real buses."""
    import osk
    # The shell's keyboard helper gives the seat a keyboard. Without one nothing has the focus.
    keyboard = subprocess.Popen([osk.find_vkbd_binary()], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
    try:
        for name, hides in dict(text=False, hidden=True, password=True, lines=False).items():
            app = subprocess.Popen([sys.executable, '-c', _FIELDS, name], stderr=subprocess.DEVNULL)
            try:
                end = time.monotonic() + 10
                while (said := dictation.focused_field.hides_text(app.pid)) is None and time.monotonic() < end:
                    time.sleep(.1)
                assert said is hides, (name, said)
            finally:
                app.kill()
                app.wait()
        assert dictation.focused_field.hides_text(os.getpid()) is None  # says nothing, and quickly
    finally:
        keyboard.kill()
        keyboard.wait()
    print('Verified password fields of another toolkit')


_KEYS = r"""
import json
import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gdk, Gtk

def say(*what):
    print(json.dumps(what), flush=True)

window, view = Gtk.Window(), Gtk.TextView()
window.add(view)
view.connect('key-press-event', lambda _view, event: say(
    'key', event.hardware_keycode - 8, bool(event.state & Gdk.ModifierType.SHIFT_MASK)))
text = view.get_buffer()
text.connect('changed', lambda _text: say('text', text.get_text(text.get_start_iter(), text.get_end_iter(), False)))
window.connect('notify::is-active', lambda *_a: window.is_active() and say('ready'))
window.show_all()
Gtk.main()
"""


def _run_keys_check():
    """Which keys dictation presses in an app that is not LumenStep's, as a page in a browser is told them.

    A space on any key but Space is lost in a page that has a use for the key it came on.
    """
    import osk
    import queue
    import threading
    first, second = ' So, what if 123456 costs $5 (caf\u00e9)?', 'th\u00e9)?\nA new line'
    # The shell's keyboard helper gives the seat a keyboard. Without one nothing has the focus.
    keyboard = subprocess.Popen([osk.find_vkbd_binary()], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
    app = subprocess.Popen([sys.executable, '-c', _KEYS], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    said: queue.Queue = queue.Queue()
    threading.Thread(target=lambda: [said.put(json.loads(line)) for line in app.stdout], daemon=True).start()
    keys, text = [], ''

    def wait(done, what):
        nonlocal text
        end = time.monotonic() + 10
        while not done():
            try:
                kind, *rest = said.get(timeout=max(0, end - time.monotonic()))
            except queue.Empty:
                raise AssertionError(f'{what}: {text!r}, {keys}') from None
            if kind == 'key':
                keys.append(tuple(rest))
            elif kind == 'text':
                text = rest[0]
            else:
                return

    try:
        wait(lambda: False, 'the window never had the keyboard')
        assert dictation.type_keys(0, first)
        wait(lambda: text == first, 'typed')
        assert dictation.type_keys(6, second, plain_return=False)
        want = first[:-6] + second
        wait(lambda: text == want, 'retyped')
    finally:
        for proc in (app, keyboard):
            proc.kill()
            proc.wait()
    space, backspace, enter, ro = 57, 14, 28, 89  # <linux/input-event-codes.h>
    assert keys.count((space, False)) == (first + second).count(' '), keys
    assert keys.count((backspace, False)) == 6, keys
    assert keys.count((enter, True)) == 1 and (enter, False) not in keys, keys  # Shift+Return for a new line
    assert [key for key in keys if key[0] in range(2, 8)][:6] == [(code, False) for code in range(2, 8)], keys  # 1 to 6
    assert (5, True) in keys and (10, True) in keys and (11, True) in keys, keys  # $ ( ) on Shift and a digit
    assert keys.count((ro, False)) == 2, keys  # A letter no key of the layout has, on a key a browser knows
    assert not [key for key in keys if key[0] in (1, 15) or key[0] > 100], keys  # Escape, Tab, keys with no name
    print('Verified the keys dictation presses in another toolkit')


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(DictationUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'settings':
        _run_settings_ui(sys.argv[2], sys.argv[3], sys.argv[4])
    elif mode == 'fields':
        _run_fields_check()
    elif mode == 'keys':
        _run_keys_check()
    elif mode == 'shell':
        _run_shell_integration(sys.argv[2])
    else:
        raise SystemExit(f'Unknown mode: {mode}')
