# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline Listen transcripts with generated audio, a stand-in recognizer and a private home."""
import contextlib
import json
import math
import os
from pathlib import Path
import shutil
import signal
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock
import wave

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import listen_mcp
from listen_mcp import LISTEN_BUS, MODEL_MISSING, REMOTE_REFUSAL

FFMPEG = shutil.which('ffmpeg') and shutil.which('ffprobe')
SECRET = 'https://music.example.net/rest/stream?u=sam&token=s3cr3t'


def tone(path, seconds=6.0, rate=8000):
    """Write a quiet tone, which is enough for every step except real recognition."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), 'wb') as audio:
        audio.setparams((1, 2, rate, 0, 'NONE', ''))
        audio.writeframes(b''.join(struct.pack('<h', int(2000 * math.sin(i / 6)))
                                   for i in range(int(seconds * rate))))
    return path


class AssistantSocket:
    """Accept one request the way the broker does: a state line, then read to EOF."""

    def __init__(self, path):
        self.requests = []
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(str(path))
        self.server.listen(1)
        self.server.settimeout(10)
        self.thread = threading.Thread(target=self._serve, daemon=True)
        self.thread.start()

    def _serve(self):
        with contextlib.suppress(OSError):
            peer, _ = self.server.accept()
            with peer:
                peer.sendall(b'{"state":"' + b'x' * 500_000 + b'"}\n')
                received = b''.join(iter(lambda: peer.recv(65536), b''))
            self.requests += [json.loads(line) for line in received.splitlines()]

    def close(self):
        self.thread.join(10)
        self.server.close()


class Bridge:
    """Stand in for the broker's app bridge and record what reaches Listen."""

    def __init__(self, context=None, reply=None):
        self.context, self.reply = context, reply
        self.performed, self.launched = [], []

    def perform(self, bus, operation, args):
        self.performed.append((bus, operation, args))
        return self.reply

    def options(self):
        return {'get_context': lambda bus: self.context if bus == LISTEN_BUS else None,
                'perform': self.perform, 'launch': self.launched.append}


class Case(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve() / 'home'
        self.runtime = self.home.parent / 'run'
        self.music = self.home / 'Music'
        self.music.mkdir(parents=True)
        self.runtime.mkdir(mode=0o700)
        environment = {k: v for k, v in os.environ.items()
                       if not k.startswith(('LUMEN_LISTEN_', 'LUMEN_WHISPER', 'LUMEN_ASSISTANT', 'LUMEN_PERSONAL',
                                            'XDG_DATA_HOME', 'XDG_CACHE_HOME'))}
        environment.update(HOME=str(self.home), LUMEN_RUN=str(self.runtime), XDG_RUNTIME_DIR=str(self.runtime),
                           LUMEN_LISTEN_TEST='1')
        patch = mock.patch.dict(os.environ, environment, clear=True)
        patch.start()
        self.addCleanup(patch.stop)

    def transcribe(self, path, **options):
        return listen_mcp.transcribe_audio(path, home_dir=self.home, **options)

    def phrases(self, *phrases, **extra):
        """Have the recognizer report (start_ms, end_ms, text) phrases."""
        fixture = self.runtime / 'phrases.json'
        fixture.write_text(json.dumps({**extra, 'segments': [
            {'start_ms': s, 'end_ms': e, 'text': t} for s, e, t in phrases]}))
        os.environ['LUMEN_LISTEN_TRANSCRIBE_FIXTURE'] = str(fixture)

    def call(self, name, args=None, bridge=None, **options):
        options.setdefault('check_path', Path)
        return listen_mcp.dispatch_listen_mcp_tool(name, args, home_dir=self.home, **(bridge or Bridge()).options(),
                                                   **options)

    def worker(self, *args, **options):
        return subprocess.run([sys.executable, '-B', listen_mcp.__file__, *map(str, args)],
                              capture_output=True, timeout=60, **options)

    def working_copies(self):
        return list(self.runtime.glob('lumen-listen-tx-*'))


@unittest.skipUnless(FFMPEG, 'ffmpeg is not installed')
class TranscriptTests(Case):
    def test_sample_phrases_fill_the_audio(self):
        source = tone(self.music / 'Show.wav', 12)
        result = self.transcribe(source)
        self.assertTrue(result['ok'])
        self.assertFalse(result['cached'])
        self.assertAlmostEqual(result['duration_seconds'], 12, places=1)
        first, last = result['segments'][0], result['segments'][-1]
        self.assertEqual((first['start_ms'], first['timestamp']), (0, '00:00'))
        self.assertEqual(last['timestamp'], '00:10')
        self.assertLessEqual(last['end_ms'], 12000)
        self.assertEqual(set(first), {'start_ms', 'end_ms', 'start_seconds', 'end_seconds', 'timestamp', 'text'})
        self.assertEqual(self.working_copies(), [])

    def test_working_audio_is_private_16k_mono_and_removed(self):
        source = tone(self.music / 'Show.wav', 4, rate=44100)
        seen = {}
        extract = listen_mcp._extract

        def look(fd, wav, start, duration):
            length = extract(fd, wav, start, duration)
            with wave.open(str(wav)) as audio:
                seen['format'] = audio.getnchannels(), audio.getsampwidth(), audio.getframerate()
            seen['modes'] = stat.S_IMODE(wav.stat().st_mode), stat.S_IMODE(wav.parent.stat().st_mode)
            seen['parent'] = wav.parent.parent
            return length

        with mock.patch.object(listen_mcp, '_extract', look):
            self.transcribe(source)
        self.assertEqual(seen, {'format': (1, 2, 16000), 'modes': (0o600, 0o700), 'parent': self.runtime})
        self.assertEqual(self.working_copies(), [])
        with mock.patch.object(listen_mcp, '_sample_phrases', side_effect=RuntimeError('stopped')):
            with self.assertRaises(RuntimeError):
                self.transcribe(tone(self.music / 'Other.wav'))
        self.assertEqual(self.working_copies(), [])

    def test_full_runtime_folder_falls_back_to_the_temporary_folder(self):
        spare = self.home.parent / 'spare'
        spare.mkdir()
        usage = lambda folder: mock.Mock(free=0 if str(folder) == str(self.runtime) else 2**40)
        with mock.patch.object(tempfile, 'gettempdir', return_value=str(spare)), \
                mock.patch.object(shutil, 'disk_usage', usage):
            with listen_mcp.private_folder(1000) as folder:
                self.assertEqual(folder.parent, spare)
        self.assertEqual(list(spare.iterdir()), [])
        with mock.patch.object(shutil, 'disk_usage', return_value=mock.Mock(free=0)):
            with self.assertRaisesRegex(RuntimeError, 'enough free space'):
                self.transcribe(tone(self.music / 'Show.wav', 1))

    def test_chapter_times_are_positions_in_the_file(self):
        self.phrases((500, 1500, ' Chapter two begins. '), (2500, 9000, 'It ends here.'), (5000, 6000, 'Too late.'))
        source = tone(self.music / 'Book.wav', 10)
        result = self.transcribe(source, start_seconds=4, duration_seconds=3)
        self.assertEqual([(s['start_ms'], s['end_ms'], s['text']) for s in result['segments']],
                         [(4500, 5500, 'Chapter two begins.'), (6500, 7000, 'It ends here.')])
        self.assertEqual(result['duration_seconds'], 3)

    def test_noise_and_control_characters_are_dropped(self):
        self.phrases((0, 900, '[BLANK_AUDIO]'), (1000, 1900, '(wind blowing)'), (2000, 2500, '♪ music ♪'),
                     (2500, 2900, ' ... '), (3000, 3900, '[BLANK_AUDIO] Hello\x1b[0m\n there'))
        result = self.transcribe(tone(self.music / 'Show.wav'))
        self.assertEqual([s['text'] for s in result['segments']], ['Hello [0m there'])

    def test_timestamps(self):
        self.assertEqual([listen_mcp.timestamp(s) for s in (0, 65.9, 3599, 3600, 36061)],
                         ['00:00', '01:05', '59:59', '1:00:00', '10:01:01'])

    def test_silence_is_a_finished_result(self):
        self.phrases()
        source = tone(self.music / 'Quiet.wav')
        self.assertEqual(self.transcribe(source)['note'], 'No speech found.')
        self.assertTrue(self.transcribe(source)['cached'])

    def test_start_after_the_end(self):
        with self.assertRaisesRegex(ValueError, 'after the end'):
            self.transcribe(tone(self.music / 'Show.wav', 2), start_seconds=30)

    # Cache

    def test_cache_is_private_and_follows_the_file(self):
        source = tone(self.music / 'Show.wav')
        first = self.transcribe(source)
        folder = self.runtime / 'lumen-listen-transcripts'
        saved, = folder.iterdir()
        self.assertEqual((stat.S_IMODE(folder.stat().st_mode), stat.S_IMODE(saved.stat().st_mode)), (0o700, 0o600))
        with mock.patch.object(listen_mcp, '_extract', side_effect=AssertionError('worked again')):
            again = self.transcribe(source)
            began = time.perf_counter()
            looked = listen_mcp.lookup_cached_transcript(source, home_dir=self.home)
            self.assertLess(time.perf_counter() - began, .05)
        self.assertTrue(again['cached'] and looked['cached'])
        self.assertEqual(again['segments'], first['segments'])
        os.utime(source, ns=(1, 1))
        self.assertIsNone(listen_mcp.lookup_cached_transcript(source, home_dir=self.home))

    def test_personal_cache_folder(self):
        os.environ['LUMEN_PERSONAL'] = '1'
        self.transcribe(tone(self.music / 'Show.wav'))
        self.assertEqual(len(list((self.home / '.cache/lumenstep/listen-transcripts').glob('*.json'))), 1)

    def test_a_whole_file_answers_for_its_chapters(self):
        source = tone(self.music / 'Book.wav', 12)
        self.transcribe(source, duration_seconds=3600)  # A limit past the end is the whole file.
        chapter = listen_mcp.lookup_cached_transcript(source, start_seconds=4, duration_seconds=4, home_dir=self.home)
        self.assertEqual([s['timestamp'] for s in chapter['segments']], ['00:04', '00:06'])
        self.assertIsNone(listen_mcp.lookup_cached_transcript(source, start_seconds=50, home_dir=self.home))

    def test_a_chapter_does_not_answer_for_the_file(self):
        source = tone(self.music / 'Book.wav', 12)
        self.transcribe(source, start_seconds=4, duration_seconds=4)
        self.assertIsNone(listen_mcp.lookup_cached_transcript(source, home_dir=self.home))

    def test_sample_phrases_never_pass_for_speech(self):
        source = tone(self.music / 'Show.wav')
        self.transcribe(source)
        del os.environ['LUMEN_LISTEN_TEST']
        self.assertIsNone(listen_mcp.lookup_cached_transcript(source, home_dir=self.home))

    def test_damaged_or_linked_cache_is_ignored(self):
        source = tone(self.music / 'Show.wav')
        self.transcribe(source)
        saved, = (self.runtime / 'lumen-listen-transcripts').iterdir()
        good = saved.read_bytes()
        saved.write_text('{"segments": 3')
        self.assertFalse(self.transcribe(source)['cached'])
        saved.unlink()
        elsewhere = self.runtime / 'elsewhere.json'
        elsewhere.write_bytes(good)
        saved.symlink_to(elsewhere)
        self.assertIsNone(listen_mcp.lookup_cached_transcript(source, home_dir=self.home))

    def test_audio_replaced_during_work_is_not_kept(self):
        source = tone(self.music / 'Show.wav')

        def replace(*_):
            tone(self.music / 'Other.wav', 2).replace(source)
            return [(0, 1000, 'Old words')]

        with mock.patch.object(listen_mcp, '_sample_phrases', replace):
            with self.assertRaisesRegex(RuntimeError, 'changed'):
                self.transcribe(source)
        self.assertFalse((self.runtime / 'lumen-listen-transcripts').exists())

    # What may be read

    def test_links_folders_other_types_and_credentials_are_refused(self):
        real = tone(self.music / 'Show.wav')
        link = self.music / 'Link.wav'
        link.symlink_to(real)
        (self.music / 'Folder.mp3').mkdir()
        os.mkfifo(self.music / 'Pipe.mp3')
        (self.music / 'Notes.txt').write_text('text')
        for name in ('Link.wav', 'Folder.mp3', 'Pipe.mp3', 'Notes.txt'):
            with self.subTest(name), self.assertRaises((ValueError, OSError)):
                self.transcribe(self.music / name)
        for hidden in (tone(self.home / '.ssh/voice.wav'), tone(self.home / '.gnupg/voice.wav')):
            with self.subTest(hidden), self.assertRaises(PermissionError):
                self.transcribe(hidden)
        with mock.patch.object(Path, 'is_symlink', return_value=False), self.assertRaises(OSError):
            self.transcribe(link)  # The link appeared after the check.
        with mock.patch.object(os, 'getuid', return_value=os.getuid() + 1):
            with self.assertRaisesRegex(PermissionError, 'another user'):
                self.transcribe(real)

    def test_a_link_to_a_credential_folder_is_refused(self):
        tone(self.home / '.ssh/voice.wav')
        (self.music / 'album').symlink_to(self.home / '.ssh')
        with self.assertRaises(PermissionError):
            self.transcribe(self.music / 'album/voice.wav')

    def test_a_playlist_named_like_audio_opens_nothing_else(self):
        other = tone(self.music / 'Private.wav')
        disguised = self.music / 'Show.mp3'
        disguised.write_text(f'ffconcat version 1.0\nfile {other}\n')
        with self.assertRaisesRegex(RuntimeError, 'Cannot read this audio'):
            self.transcribe(disguised)
        self.assertEqual(self.working_copies(), [])

    def test_downloaded_episode_has_no_suffix(self):
        source = tone(self.home / '.local/share/lumen-music/Downloads' / ('ab' * 32))
        self.assertTrue(self.transcribe(source)['segments'])
        with self.assertRaises(ValueError):
            self.transcribe(tone(self.music / ('ab' * 32)))

    def test_remote_audio_is_refused_without_a_request(self):
        for address in (SECRET, 'http://radio.example/live.mp3', 'HTTPS://host/a.mp3', 'https:/host/a.mp3',
                        'file://nas/share/a.mp3', 'rtsp://host/x', Path('https://host/a.mp3')):
            with self.subTest(address), self.assertRaisesRegex(RuntimeError, REMOTE_REFUSAL):
                self.transcribe(address)
        source = tone(self.music / 'A show.wav')
        self.assertTrue(self.transcribe(source.as_uri())['ok'])

    def test_locked_session(self):
        source = tone(self.music / 'Show.wav')
        (self.runtime / 'locked').touch()
        with self.assertRaises(PermissionError):
            self.transcribe(source)
        self.assertEqual(json.loads(self.worker('--lookup-cached', source).stdout)['error'], 'Session is locked.')

    # Recognition

    def recognizer(self, script):
        """Install a stand-in whisper-cli and a model."""
        for name in ('LUMEN_LISTEN_TEST', 'LUMEN_LISTEN_TRANSCRIBE_FIXTURE'):
            os.environ.pop(name, None)
        models = self.home / 'models'
        models.mkdir()
        (models / 'ggml-small.en-q8_0.bin').write_bytes(b'model')
        command = self.home / 'whisper-cli'
        command.write_text(f'#!{sys.executable}\n'
                           f'import json, os, pathlib, sys, time\nroot = pathlib.Path({str(self.home)!r})\n{script}')
        command.chmod(0o700)
        os.environ.update(LUMEN_WHISPER_CLI=str(command), LUMEN_WHISPER_DIR=str(models))

    def test_recognizer_falls_back_to_the_processor(self):
        self.recognizer('''
args = sys.argv[1:]
with open(root / "calls", "a") as log: log.write(json.dumps([args, os.nice(0)]) + "\\n")
if "-ng" not in args: sys.exit(1)
print("whisper_print_progress_callback: progress =  40%", file=sys.stderr)
pathlib.Path(args[args.index("-of") + 1] + ".json").write_text(json.dumps({"transcription": [
    {"offsets": {"from": 250, "to": 1000}, "text": " Real words."}]}))
''')
        progress = []
        with mock.patch.object(listen_mcp, '_gpu_available', return_value=True):
            result = self.transcribe(tone(self.music / 'Show.wav'), start_seconds=2, report=progress.append)
        self.assertEqual([(s['start_ms'], s['text']) for s in result['segments']], [(2250, 'Real words.')])
        self.assertEqual(progress, [0, 40])
        calls = [json.loads(line) for line in (self.home / 'calls').read_text().splitlines()]
        self.assertEqual(['-ng' in args for args, _ in calls], [False, True])
        for args, niceness in calls:
            self.assertEqual((args[args.index('-t') + 1], args[args.index('-l') + 1]), ('6', 'en'))
            self.assertGreaterEqual(niceness, 15)

    def test_failed_recognizer(self):
        self.recognizer('sys.exit(1)')
        with self.assertRaisesRegex(RuntimeError, 'Check the speech model'):
            self.transcribe(tone(self.music / 'Show.wav'))
        self.assertEqual(self.working_copies(), [])

    def test_missing_model_names_the_setting(self):
        source = tone(self.music / 'Show.wav')
        self.phrases(unavailable=True)
        with self.assertRaisesRegex(RuntimeError, MODEL_MISSING):
            self.transcribe(source)
        del os.environ['LUMEN_LISTEN_TRANSCRIBE_FIXTURE'], os.environ['LUMEN_LISTEN_TEST']
        with mock.patch.object(listen_mcp, 'find_whisper', return_value=None), \
                mock.patch.object(listen_mcp.importlib.util, 'find_spec', return_value=None):
            with self.assertRaisesRegex(RuntimeError, MODEL_MISSING):
                self.transcribe(source)

    def test_faster_whisper_options(self):
        package = self.home / 'python/faster_whisper'
        package.mkdir(parents=True)
        (package / '__init__.py').write_text(f'''
import json, os
from types import SimpleNamespace
class WhisperModel:
    def __init__(self, name, **options):
        if name != "distil-medium.en": raise RuntimeError("not downloaded")
        self.options = options
    def transcribe(self, wav, **options):
        json.dump([self.options, options, os.environ["HF_HUB_OFFLINE"]], open({str(self.home / 'options')!r}, "w"))
        return iter([SimpleNamespace(start=.5, end=1.5, text=" Spoken words")]), None
''')
        del os.environ['LUMEN_LISTEN_TEST']
        os.environ['PYTHONPATH'] = str(package.parent)
        with mock.patch.object(listen_mcp, 'find_whisper', return_value=None), \
                mock.patch.object(listen_mcp.importlib.util, 'find_spec', return_value=object()):
            result = self.transcribe(tone(self.music / 'Show.wav'))
        self.assertEqual([(s['start_ms'], s['text']) for s in result['segments']], [(500, 'Spoken words')])
        model, call, offline = json.loads((self.home / 'options').read_text())
        self.assertEqual(model, {'device': 'cpu', 'compute_type': 'int8', 'cpu_threads': 6, 'local_files_only': True})
        self.assertEqual((call, offline), ({'vad_filter': True}, '1'))

    # Child process

    def test_stream_then_cached_lookup(self):
        source = tone(self.music / 'Show.wav')
        missing = self.worker('--lookup-cached', source)
        self.assertEqual((missing.returncode, json.loads(missing.stdout)), (1, {'ok': False, 'cached': False}))
        run = self.worker('--transcribe-stream', source, '--start-seconds', 1, '--duration-seconds', 3)
        events = [json.loads(line) for line in run.stdout.splitlines()]
        self.assertEqual(events[0], {'progress': 0})
        self.assertTrue(events[-1]['ok'] and not events[-1]['cached'])
        self.assertEqual(events[-1]['segments'][0]['start_ms'], 1000)
        again = self.worker('--lookup-cached', source, '--start-seconds', 1, '--duration-seconds', 3)
        self.assertTrue(json.loads(again.stdout)['cached'])
        refused = self.worker('--transcribe-stream', 'https://radio.example/live')
        self.assertEqual((refused.returncode, json.loads(refused.stdout)), (1, {'ok': False, 'error': REMOTE_REFUSAL}))

    def test_cancel_stops_the_recognizer_and_removes_the_audio(self):
        self.recognizer('''
(root / "pid").write_text(str(os.getpid()))
time.sleep(60)
''')
        source = tone(self.music / 'Show.wav')
        worker = subprocess.Popen([sys.executable, '-B', listen_mcp.__file__, '--transcribe-stream', str(source)],
                                  stdout=subprocess.DEVNULL)
        self.addCleanup(worker.kill)
        deadline = time.monotonic() + 20
        while not (self.home / 'pid').exists() or not (self.home / 'pid').read_text():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        folder, = self.working_copies()
        self.assertEqual(stat.S_IMODE((folder / 'audio.wav').stat().st_mode), 0o600)
        worker.send_signal(signal.SIGTERM)
        self.assertEqual(worker.wait(10), 143)
        self.assertEqual(self.working_copies(), [])
        with self.assertRaises(ProcessLookupError):
            os.kill(int((self.home / 'pid').read_text()), 0)

    def test_cancel_before_recognition_removes_the_audio(self):
        self.phrases((0, 1000, 'Never'), delay=30)
        worker = subprocess.Popen([sys.executable, '-B', listen_mcp.__file__, '--transcribe-stream',
                                   str(tone(self.music / 'Show.wav'))], stdout=subprocess.DEVNULL)
        self.addCleanup(worker.kill)
        deadline = time.monotonic() + 20
        while not self.working_copies():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.01)
        worker.terminate()
        self.assertEqual(worker.wait(10), 143)
        self.assertEqual(self.working_copies(), [])

    # Assistant

    def test_summary_is_an_unsent_private_draft(self):
        source = tone(self.music / 'Show.wav')
        assistant = AssistantSocket(self.runtime / 'lumen-assistant.sock')
        rows = json.dumps({'segments': [{'start_ms': 3725000, 'end_ms': 3726000, 'text': 'A key point.'}]})
        run = self.worker('--summarize-assistant', source, '--title', f'Night  School {SECRET}',
                          '--transcript-json', '-', input=rows.encode())
        assistant.close()
        self.assertEqual(json.loads(run.stdout), {'ok': True, 'staged': True, 'segment_count': 1})
        request, = assistant.requests
        self.assertEqual((request['op'], request['new_thread'], request['auto_send']),
                         ('stage_attachment', True, False))
        self.assertEqual(request['prompt'],
                         'Summarize key takeaways and notable timestamps from Night School [redacted-url]:')
        self.assertNotIn('s3cr3t', json.dumps(request))
        staged = Path(request['attachment']['file_path'])
        self.assertTrue(staged.name.startswith('attach-'))
        self.assertEqual((stat.S_IMODE(staged.stat().st_mode), stat.S_IMODE(staged.parent.stat().st_mode)),
                         (0o600, 0o700))
        self.assertEqual(staged.read_text(), '# Night School [redacted-url]\n\n[1:02:05] A key point.\n')
        self.assertEqual(request['attachment']['size_bytes'], staged.stat().st_size)
        self.assertEqual(request['attachment']['source'], 'transcript')

    def test_summary_without_assistant_leaves_nothing(self):
        source = tone(self.music / 'Show.wav')
        run = self.worker('--summarize-assistant', source, '--title', 'Show')
        self.assertFalse(json.loads(run.stdout)['ok'])
        self.assertEqual(list(self.runtime.glob('lumen-assistant-preview/*')), [])

    def test_long_transcripts_fit_the_attachment_limit(self):
        rows = [listen_mcp._segment(i * 1000, i * 1000 + 900, 'Words ' * 20) for i in range(4000)]
        text = listen_mcp.transcript_markdown('Long show', rows)
        self.assertLess(len(text.encode()), 128 * 1024)
        self.assertRegex(text, r'\(Transcript shortened here\. \d+ more phrases are in Listen\.\)\n$')

    # MCP

    def test_transcribe_tool_filters_and_offers_matches(self):
        self.phrases((0, 900, 'The river rises.'), (2000, 2900, "Don't miss the harbor."),
                     (4000, 4900, 'Harbor lights, and the river again.'))
        source = tone(self.music / 'Show.wav')
        result = self.call('listen_transcribe_media', {'path': str(source), 'query': 'HARBOR'})
        self.assertEqual((result['match_count'], result['segment_count']), (2, 3))
        self.assertEqual([s['timestamp'] for s in result['segments']], ['00:02', '00:04'])
        self.assertFalse(result['cached'])
        self.assertTrue(self.call('listen_transcribe_media', {'path': str(source)})['cached'])
        chips = listen_mcp.outcomes_for_listen_mcp_tool('listen_transcribe_media', {}, result)
        self.assertEqual(chips[0], {'label': 'Open at 00:02 in Listen', 'action': 'open_listen_timestamp',
                                    'app': 'Listen', 'seconds': 2.0, 'timestamp': '00:02', 'path': str(source),
                                    'icon': 'audio'})
        self.assertEqual(len(chips), 2)
        separate = self.call('listen_transcribe_media', {'path': str(source), 'query': 'again harbor'})
        self.assertEqual([s['timestamp'] for s in separate['segments']], ['00:04'])
        nothing = self.call('listen_transcribe_media', {'path': str(source), 'query': 'volcano'})
        self.assertEqual((nothing['match_count'], nothing['segments']), (0, []))
        self.assertEqual(listen_mcp.outcomes_for_listen_mcp_tool('listen_transcribe_media', {}, nothing), [])
        everything = self.call('listen_transcribe_media', {'path': str(source)})
        self.assertEqual(len(listen_mcp.outcomes_for_listen_mcp_tool('listen_transcribe_media', {}, everything)), 1)

    def test_transcribe_tool_uses_the_open_local_track(self):
        source = tone(self.music / 'Two  spaces.wav')
        bridge = Bridge({'local_path': str(source), 'title': f'Show {SECRET}'})
        result = self.call('listen_transcribe_media', bridge=bridge)
        self.assertEqual((result['path'], result['title']), (str(source), 'Show [redacted-url]'))
        for context, message in (({'title': 'Live jazz', 'local_path': ''}, REMOTE_REFUSAL),
                                 (None, 'Give the path'), ({'title': ''}, 'Give the path')):
            with self.subTest(context), self.assertRaisesRegex((ValueError, RuntimeError), message):
                self.call('listen_transcribe_media', bridge=Bridge(context))

    def test_transcribe_tool_applies_folder_rules(self):
        source = tone(self.music / 'Show.wav')
        with self.assertRaisesRegex(PermissionError, 'outside'):
            self.call('listen_transcribe_media', {'path': str(source)},
                      check_path=mock.Mock(side_effect=PermissionError('outside')))
        link = self.music / 'Link.wav'
        link.symlink_to(source)
        with self.assertRaisesRegex(ValueError, 'is a link'):
            self.call('listen_transcribe_media', {'path': str(link)}, check_path=lambda p: Path(p).resolve())
        for bad in ({'max_duration_seconds': 0}, {'start_seconds': -1}, {'start_seconds': float('nan')},
                    {'start_seconds': True}):
            with self.subTest(bad), self.assertRaises(ValueError):
                self.call('listen_transcribe_media', {'path': str(source), **bad})

    def test_transcribe_tool_reply_is_bounded(self):
        self.phrases(*((i * 5, i * 5 + 4, f'Phrase {i} ' + 'è' * 80) for i in range(1000)))
        result = self.call('listen_transcribe_media', {'path': str(tone(self.music / 'Show.wav'))})
        self.assertLessEqual(len(json.dumps(result, ensure_ascii=False).encode()), 64 * 1024)
        self.assertTrue(result['truncated'])
        self.assertEqual((result['segment_count'], result['returned_count']), (1000, len(result['segments'])))

    def test_lock_during_transcription_stops_the_worker(self):
        self.phrases((0, 1000, 'Never'), delay=30)
        source = tone(self.music / 'Show.wav')
        began = time.monotonic()
        with self.assertRaisesRegex(PermissionError, 'locked'):
            self.call('listen_transcribe_media', {'path': str(source)},
                      is_locked=lambda: bool(self.working_copies()) or time.monotonic() > began + 15)
        self.assertLess(time.monotonic() - began, 14)
        self.assertEqual(self.working_copies(), [])


class SeekTests(Case):
    def test_live_app_is_moved(self):
        source = tone(self.music / 'Show.wav', 1)
        bridge = Bridge({'title': 'Show'}, {'ok': True, 'title': f'Show {SECRET}'})
        result = self.call('listen_seek_seconds', {'seconds': 62.5, 'path': str(source)}, bridge)
        self.assertEqual(bridge.performed, [(LISTEN_BUS, 'seek_seconds', {'seconds': 62.5, 'path': str(source)})])
        self.assertEqual(bridge.launched, [])
        self.assertEqual((result['timestamp'], result['title']), ('01:02', 'Show [redacted-url]'))
        chip, = listen_mcp.outcomes_for_listen_mcp_tool('listen_seek_seconds', {}, result)
        self.assertEqual((chip['label'], chip['path']), ('Open at 01:02 in Listen', str(source)))
        self.call('listen_seek_seconds', {'seconds': 3}, bridge)
        self.assertEqual(bridge.performed[-1][2], {'seconds': 3.0, 'path': ''})

    def test_closed_app_is_opened(self):
        source = tone(self.music / 'Show.wav', 1)
        bridge = Bridge()
        self.assertTrue(self.call('listen_seek_seconds', {'seconds': 62.5, 'path': str(source)}, bridge)['launched'])
        self.call('listen_seek_seconds', {'seconds': 0}, bridge)
        self.assertEqual(bridge.launched, [['-SeekSeconds', '62.500', str(source)], ['-SeekSeconds', '0.000']])
        self.assertEqual(bridge.performed, [])

    def test_refusals(self):
        failed = self.call('listen_seek_seconds', {'seconds': 5}, Bridge({'title': 'Live'}, {
            'ok': False, 'error': 'Live radio has no position.'}))
        self.assertEqual((failed['ok'], failed['error']), (False, 'Live radio has no position.'))
        self.assertEqual(listen_mcp.outcomes_for_listen_mcp_tool('listen_seek_seconds', {}, failed), [])
        self.assertFalse(self.call('listen_seek_seconds', {'seconds': 5}, Bridge({'title': 'Show'}))['ok'])
        for bad in ({}, {'seconds': -1}, {'seconds': '5'}, {'seconds': float('inf')}):
            with self.subTest(bad), self.assertRaises(ValueError):
                self.call('listen_seek_seconds', bad)
        with self.assertRaisesRegex(RuntimeError, REMOTE_REFUSAL):
            self.call('listen_seek_seconds', {'seconds': 1, 'path': SECRET})
        with self.assertRaises(PermissionError):
            self.call('listen_seek_seconds', {'seconds': 1}, is_locked=lambda: True)
        with self.assertRaises(ValueError):
            self.call('listen_play_everything')

    def test_chip_activation(self):
        source = tone(self.music / 'Show.wav', 1)
        chip = listen_mcp._outcome(62.5, str(source))
        live = Bridge({'title': 'Show'}, {'ok': True})
        self.assertTrue(listen_mcp.activate_listen_outcome(chip, **live.options())['ok'])
        self.assertEqual(live.performed[0][2], {'seconds': 62.5, 'path': str(source)})
        closed = Bridge()
        listen_mcp.activate_listen_outcome(chip, **closed.options())
        self.assertEqual(closed.launched, [['-SeekSeconds', '62.500', str(source)]])
        source.unlink()
        untouched = Bridge()
        gone = listen_mcp.activate_listen_outcome(chip, **untouched.options())
        self.assertEqual(gone['error'], 'Show.wav is no longer at that location.')
        for bad in (None, {'action': 'open_clip'}, {**chip, 'path': SECRET}, {**chip, 'seconds': 'x'}):
            with self.subTest(bad):
                self.assertFalse(listen_mcp.activate_listen_outcome(bad, **untouched.options())['ok'])
        self.assertEqual((untouched.performed, untouched.launched), ([], []))
        with self.assertRaisesRegex(RuntimeError, 'locked'):
            listen_mcp.activate_listen_outcome(chip, is_locked=lambda: True, **untouched.options())

    def test_tool_definitions(self):
        tiers = {tool['name']: tool['tier'] for tool in listen_mcp.LISTEN_MCP_TOOLS}
        self.assertEqual(tiers, {'listen_transcribe_media': 'read', 'listen_seek_seconds': 'draft'})
        for tool in listen_mcp.LISTEN_MCP_TOOLS:
            self.assertFalse(tool['inputSchema']['additionalProperties'])


if __name__ == '__main__':
    unittest.main()
