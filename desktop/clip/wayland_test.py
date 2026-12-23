# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the real Clip window. Run through desktop/clip/wayland-test."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi, GLib

sys.path.insert(0, '/desktop')
import lumen_mcp

runtime = Path(os.environ['XDG_RUNTIME_DIR'])
videos = Path.home() / 'Videos'
out = Path(os.environ['LUMEN_OUT'])
Role, State = Atspi.Role, Atspi.StateType


def wait(check, timeout=8):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        while GLib.MainContext.default().iteration(False):
            pass
        try:
            if value := check():
                return value
        except GLib.Error:  # an object vanished while its window was closing
            pass
        time.sleep(.05)
    raise AssertionError(f'Timed out at line {check.__code__.co_firstlineno}: {context()}')


def tree(node):
    node.clear_cache_single()
    yield node
    for i in range(node.get_child_count()):
        if child := node.get_child_at_index(i):
            yield from tree(child)


def app():
    root = Atspi.get_desktop(0)
    return next((a for i in range(root.get_child_count())
                 if (a := root.get_child_at_index(i)) and 'Clip' in (a.get_name() or '')), None)


def find(name, role=None):
    root = app()
    return root and next((n for n in tree(root) if (n.get_name() or '').startswith(name)
                          and (role is None or n.get_role() == role)), None)


def enabled(name):
    node = find(name)
    return bool(node and node.get_state_set().contains(State.ENABLED))


def press(name):
    assert Atspi.Action.do_action(wait(lambda: find(name)), 0), name


def keys(*args):
    subprocess.run(['wtype', '-s', '150', *args, '-s', '250'], check=True)


def ctrl(key):
    keys('-M', 'ctrl', '-k', key, '-m', 'ctrl')


def shot(name):
    time.sleep(.5)
    subprocess.run(['grim', str(out / f'{name}.png')], check=True)


def perform(operation, **args):
    return mcp._dbus_app_mcp_perform('org.lumenstep.clip', operation, args)


def context():
    return mcp._dbus_app_mcp_get_context('org.lumenstep.clip') or {}


def trim(start, end):
    wait(lambda: (context().get('start_seconds'), context().get('end_seconds')) == (start, end))


def launch(video, *flags):
    process = subprocess.Popen(
        ['/opt/LumenClip.app/LumenClip', str(video), *flags, '-GSBackend', 'libgnustep-wayland',
         '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES',
         '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle', '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle'],
        stdout=(out / f'clip-{sys.argv[1]}.log').open('a'), stderr=subprocess.STDOUT)
    wait(lambda: context().get('ready') and context()['path'] == str(video))
    time.sleep(.6)
    return process


def close(process):
    ctrl('w')
    process.wait(10)
    assert process.returncode == 0, process.returncode
    wait(lambda: not context())


def movie(name, sound=True):
    video = videos / name
    subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=1280x720:r=25:d=8',
                    *(['-f', 'lavfi', '-i', 'sine=d=8', '-c:a', 'aac', '-shortest'] if sound else []),
                    '-c:v', 'libx264', '-threads', '2', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', str(video)], check=True)
    return video


mcp = lumen_mcp.MCPController(None, runtime_dir=runtime, personal=False)
mcp.set_enabled(True)
session = mcp.register_session(thread_id='clip', mode_getter=lambda: 'safe', folders_getter=lambda: [str(videos)])
subprocess.Popen(['/opt/lumen/gpbs', '--no-fork'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1200x900'], check=True)
Atspi.init()
speech, silent = movie('Demo.mp4'), movie('Silent.mp4', sound=False)
original = speech.read_bytes()
fixture = runtime / 'lumen-clip-test.json'
fixture.write_text(json.dumps(dict(segments=[
    dict(start_ms=0, end_ms=1500, text='Welcome to the release overview.'),
    dict(start_ms=1500, end_ms=3400, text='First, open the recording and find the part you want to keep.'),
    dict(start_ms=3600, end_ms=5200, text='Then trim straight to the phrase.'),
    dict(start_ms=5400, end_ms=8000, text='Finally, export subtitles for the finished clip.')])))


def transcript():
    """Range flags, phrases, trimming, exports, appearance and size."""
    # Command line range, clamped to the recording.
    clip = launch(speech, '-StartSeconds', '1', '-EndSeconds', '99')
    trim(1, 8)
    assert context()['position_seconds'] == 1 and context()['audio'] is True
    wait(lambda: enabled('Transcribe speech'))
    shot('opened')

    # Phrases, by keyboard.
    ctrl('t')
    wait(lambda: context().get('transcript') == 'ready')
    assert context()['phrases'] == 4
    row = wait(lambda: find('00:01, First, open'))
    assert row.get_parent().get_name() == 'Transcript'
    trimming = context()
    press('00:01, First, open')
    wait(lambda: abs(context()['position_seconds'] - 1.48) < .05)
    assert (context()['start_seconds'], context()['end_seconds']) == (trimming['start_seconds'], trimming['end_seconds'])
    keys('-k', 'Down', '-k', 'Return')
    wait(lambda: context()['position_seconds'] == 3.6)
    keys('[')
    trim(3.6, 8)
    keys(']')
    trim(3.6, 5.2)
    ctrl('z')
    trim(3.6, 8)
    press('00:01, First, open')
    press('Trim to phrase')
    trim(1.48, 3.4)
    shot('transcript')
    ctrl('z')
    trim(3.6, 8)

    # Desktop MCP in the open window.
    assert perform('seek_seconds', seconds=6)['position_seconds'] == 6
    wait(lambda: find('00:05, Finally').get_state_set().contains(State.SELECTED))
    assert perform('seek_seconds', seconds='soon')['ok'] is False
    draft = mcp.execute_tool('clip_open_trim_draft', dict(path=str(speech), start_seconds=1, end_seconds=5), session_token=session)
    assert draft['opened'] == 'updated', draft
    trim(1, 5)
    assert perform('set_trim_seconds', path=str(silent), start_seconds=1)['other_recording']

    # Subtitles through the save panel, then chapters on the clipboard.
    ctrl('e')
    wait(lambda: 'Export Subtitles' in subprocess.check_output(['wlrctl', 'toplevel', 'list'], text=True))
    shot('export')
    keys('-k', 'Return')
    subtitles = videos / 'Demo - Clip.vtt'
    wait(subtitles.exists)
    text = subtitles.read_text()
    assert text.startswith('WEBVTT\n\n00:00:00.000 --> 00:00:00.500\nWelcome'), text
    assert '00:00:02.600 --> 00:00:04.000\nThen trim' in text and 'Finally' not in text
    assert subtitles.stat().st_mode & 0o777 == 0o600
    wait(lambda: enabled('Copy chapters'))
    press('Copy chapters')
    wait(lambda: subprocess.run(['wl-paste', '-n'], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=5).stdout.startswith('00:00 Welcome'))

    # Narrow, then dark.
    keys('-k', 'F10')
    shot('compact')
    (runtime / 'lumen-appearance').write_text('dark 4263eb 0\n')
    shot('compact-dark')
    close(clip)
    clip = launch(speech, '-StartSeconds', '1.5', '-EndSeconds', '3.4')
    trim(1.48, 3.4)
    perform('transcribe')
    wait(lambda: context().get('transcript') == 'ready')
    wait(lambda: find('00:01, First').get_state_set().contains(State.SELECTED))
    shot('dark')
    close(clip)
    (runtime / 'lumen-appearance').write_text('light 4263eb 0\n')


def states():
    """Silent, cancelled, closed and failed transcription."""
    # A silent recording explains itself and stays editable.
    clip = launch(silent)
    assert context()['audio'] is False
    assert not enabled('Recording has no audio track.')
    ctrl('t')
    assert context()['transcript'] == 'no audio'
    assert perform('transcribe')['error'] == 'Recording has no audio track.'
    shot('silent')
    close(clip)

    # Cancel, then close during a job. Neither leaves audio or a process behind.
    fixture.write_text('{"delay": 60}')
    clip = launch(speech)
    ctrl('t')
    wait(lambda: list(runtime.glob('lumen-clip-*/audio.wav')))
    assert perform('set_trim_seconds', start_seconds=2, end_seconds=4)['ok']  # editing continues
    trim(2, 4)
    shot('transcribing')
    ctrl('t')
    wait(lambda: context().get('transcript') == 'none' and not list(runtime.glob('lumen-clip-*/')))
    ctrl('t')
    wait(lambda: list(runtime.glob('lumen-clip-*/audio.wav')))
    close(clip)
    wait(lambda: not list(runtime.glob('lumen-clip-*/')))
    assert subprocess.run(['pgrep', '-f', 'clip.py transcribe'], capture_output=True).returncode == 1

    # A failed job explains what to do and can be retried.
    fixture.write_text('{"unavailable": true}')
    clip = launch(speech)
    ctrl('t')
    wait(lambda: context().get('transcript') == 'none')
    shot('unavailable')
    fixture.unlink()
    assert enabled('Transcribe speech')
    close(clip)


part = sys.argv[1]
dict(transcript=transcript, states=states)[part]()
assert speech.read_bytes() == original
mcp.shutdown()
(out / f'passed-{part}').touch()
print(f'Clip Wayland test passed: {part}')
