# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive Listen's transcripts in a real window. Run through music/transcript-test."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import socket
import subprocess
import sys
import threading
import time

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi, Gio, GLib

sys.path.insert(0, '/work/desktop')
import listen_mcp
import lumen_mcp

runtime = Path(os.environ['XDG_RUNTIME_DIR'])
out = Path(os.environ['LUMEN_OUT'])
music = Path('/tmp/lumen-music-library')
data = Path('/tmp/ListenData')
State = Atspi.StateType
BUS = 'org.lumenstep.music'
SECRET = 's3cr3t'
PHRASES = ('Welcome back to the show.', 'Today we follow the river from its source to the sea.',
           'Start with a map, then walk the first mile.', 'Listen for the water before you see it.',
           'The harbor lights come on at dusk.')
PHRASE_SECONDS = 2.5


def wait(check, timeout=10):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        while GLib.MainContext.default().iteration(False):
            pass
        try:
            if value := check():
                return value
        except GLib.Error:  # an object vanished while its window was changing
            pass
        time.sleep(.05)
    shot(f'failed-{sys.argv[1]}')
    raise AssertionError(f'Timed out at line {check.__code__.co_firstlineno}: {context()}')


def tree(node):
    node.clear_cache_single()
    yield node
    for i in range(node.get_child_count()):
        if child := node.get_child_at_index(i):
            yield from tree(child)


def find(name):
    root = Atspi.get_desktop(0)
    for i in range(root.get_child_count()):
        app = root.get_child_at_index(i)
        if app and 'Listen' in (app.get_name() or ''):
            for node in tree(app):
                if (node.get_name() or '').startswith(name):
                    return node
    return None


def enabled(name):
    node = find(name)
    return bool(node and node.get_state_set().contains(State.ENABLED))


def press(name):
    node = wait(lambda: find(name))
    if node.get_role() == Atspi.Role.LIST_ITEM:  # Rows act only while they are scrolled into view.
        assert Atspi.Component.grab_focus(node), name
        time.sleep(.3)
    assert Atspi.Action.do_action(node, 0), name


def keys(*args):
    subprocess.run(['wtype', '-s', '150', *args, '-s', '250'], check=True)


def ctrl(key):
    keys('-M', 'ctrl', '-k', key, '-m', 'ctrl')


def shot(name):
    time.sleep(.6)
    subprocess.run(['grim', str(out / f'{name}.png')], check=True)


def appearance(value):
    (runtime / 'lumen-appearance').write_text(value + ' 3467cc 0\n')


def perform(operation, **args):
    return mcp._dbus_app_mcp_perform(BUS, operation, args)


def context():
    return mcp._dbus_app_mcp_get_context(BUS) or {}


def near(seconds, slack=2.5):
    """The player is at a position, or has played on from it for a moment."""
    return seconds - .1 <= context().get('position_seconds', -1) <= seconds + slack


def start(*args):
    return subprocess.Popen(['bash', '/work/music/start', *map(str, args)],
                            stdout=(out / f'listen-{sys.argv[1]}.log').open('a'), stderr=subprocess.STDOUT)


def launch(*args):
    process = start(*args)
    wait(lambda: context().get('ok'), 20)
    time.sleep(.8)
    return process


def close(process, key='q'):
    ctrl(key)
    process.wait(15)
    assert process.returncode == 0, process.returncode
    wait(lambda: not context())


def fixture(**extra):
    rows = [dict(start_ms=int(i * PHRASE_SECONDS * 1000), end_ms=int((i + 1) * PHRASE_SECONDS * 1000 - 200), text=text)
            for i, text in enumerate(PHRASES)]
    (runtime / 'lumen-listen-test.json').write_text(json.dumps(dict(segments=rows, **extra)))


def windows():
    return subprocess.check_output(['wlrctl', 'toplevel', 'list'], text=True)


def workers():
    return subprocess.run(['pgrep', '-f', 'listen_mcp.py --transcribe'], capture_output=True).returncode == 0


def tone(path, seconds, *flags):
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', f'sine=frequency=260:duration={seconds}', *flags,
                    '-threads', '2', '-y', str(path)], check=True)


class Assistant(threading.Thread):
    """Stands in for Assistant's broker and records what it is given."""
    def __init__(self):
        super().__init__(daemon=True)
        self.drafts = []
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(str(runtime / 'lumen-assistant.sock'))
        self.server.listen()

    def run(self):
        while True:
            peer, _ = self.server.accept()
            with peer, peer.makefile('r', encoding='utf-8') as lines:
                self.drafts.append(json.loads(lines.readline()))


mcp = lumen_mcp.MCPController(None, runtime_dir=runtime, personal=False)
subprocess.Popen(['/opt/lumen/gpbs', '--no-fork'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1280x860'], check=True)
Atspi.init()
appearance('light')
fixture()
data.mkdir(mode=0o700)
seeks = []
session = Gio.bus_get_sync(Gio.BusType.SESSION)
session.signal_subscribe(
    None, 'org.mpris.MediaPlayer2.Player', 'Seeked', '/org/mpris/MediaPlayer2', None, Gio.DBusSignalFlags.NONE,
    lambda *event: seeks.append(event[5].unpack()[0] / 1e6))
song = music / 'Analog Transit/01 - Night Express.ogg'
other = music / 'Northern Lights/03 - Cedar Ferry.ogg'


def compact():
    """One audio file: start position, drawer, search, quote and Assistant."""
    assistant = Assistant()
    assistant.start()
    listen = launch('-SeekSeconds', '6.5', song)
    wait(lambda: near(6.5, 6))
    status = context()
    assert status['local_path'] == str(song) and status['can_seek'] and status['title'] == 'Night Express', status
    assert status['section'] == 'Audio File' and status['playing'], status
    ctrl('p')
    wait(lambda: context()['paused'])
    wait(lambda: enabled('Transcribe track on this computer'))
    shot('compact-player')

    # A running player moves without opening a second one.
    assert start('-SeekSeconds', '3', song).wait(10) == 0
    wait(lambda: near(3, .1))
    assert start('-SeekSeconds', '4').wait(10) == 0
    wait(lambda: near(4, .1) and context()['paused'])
    assert listen.poll() is None
    assert perform('seek_seconds', seconds=900)['ok'] is False
    assert perform('seek_seconds', seconds='soon')['ok'] is False
    assert perform('seek_seconds', seconds=1, path='/tmp/none.ogg')['ok'] is False
    assert perform('erase')['ok'] is False
    assert near(4, .1)

    # Keyboard: transcribe, move through phrases, play one.
    ctrl('t')
    wait(lambda: context().get('transcript_segment_count') == len(PHRASES))
    assert context()['transcript_open']
    row = wait(lambda: find('00:02, Today we follow'))
    assert row.get_parent().get_name() == 'Transcript'
    wait(lambda: 'Playing' in find('00:02, Today').get_name())
    shot('compact-transcript')
    seeks.clear()
    keys('-k', 'Home', '-k', 'Down', '-k', 'Down', '-k', 'Return')
    wait(lambda: near(5, .1))
    assert context()['paused'], 'Choosing a phrase keeps a paused track paused'
    wait(lambda: seeks and abs(seeks[-1] - 5) < .1)
    wait(lambda: 'Playing' in find('00:05, Start').get_name())
    press('00:07, Listen for')
    wait(lambda: near(7.5, .1))

    # Search filters as you type. Escape clears it, then closes the drawer.
    ctrl('f')
    keys('HARBOR')
    wait(lambda: find('00:10, The harbor') and not find('00:07, Listen'))
    shot('compact-search')
    keys('-k', 'Return', '-k', 'Home', '-k', 'Return')
    wait(lambda: near(10, .1))
    assert perform('seek_seconds', query='river')['seconds'] == 2.5
    wait(lambda: near(2.5, .1))
    assert perform('seek_seconds', query='desert')['ok'] is False

    # The quote is private Markdown, opened in Editor.
    keys('-k', 'Escape')
    wait(lambda: find('00:07, Listen'))
    press('00:07, Listen for')
    wait(lambda: near(7.5, .1))
    wait(lambda: enabled('Save Quote to Editor'))
    press('Save Quote to Editor')
    folder = runtime / 'lumen-listen-quotes'
    quote = wait(lambda: next(folder.glob('*.md'), None))
    assert quote.read_text() == ('# Night Express\n\nKaito Sato · Analog Transit\n\n'
                                 '> [00:07] Listen for the water before you see it.\n'), quote.read_text()
    assert quote.stat().st_mode & 0o777 == 0o600 and folder.stat().st_mode & 0o777 == 0o700
    wait(lambda: 'LumenEditor' in windows(), 15)
    shot('quote')
    subprocess.run(['pkill', '-f', 'LumenEditor.app'], check=True)
    wait(lambda: 'LumenEditor' not in windows())

    # The draft is staged and never sent.
    wait(lambda: enabled('Summarize in Assistant'))
    press('Summarize in Assistant')
    draft = wait(lambda: assistant.drafts and assistant.drafts[0])
    assert draft['auto_send'] is False and draft['op'] == 'stage_attachment', draft
    assert 'Night Express' in draft['prompt'], draft
    staged = Path(draft['attachment']['file_path'])
    assert staged.stat().st_mode & 0o777 == 0o600 and '[00:10] The harbor lights' in staged.read_text()
    wait(lambda: find('Draft ready in Assistant'))

    # A lock hides everything. The drawer closes from the keyboard.
    (runtime / 'locked').touch()
    assert context() == dict(ok=False, error='Session is locked.')
    assert perform('seek_seconds', seconds=1)['ok'] is False
    (runtime / 'locked').unlink()
    press('00:00, Welcome')
    keys('-k', 'Escape')
    wait(lambda: not context()['transcript_open'])
    ctrl('t')
    wait(lambda: context()['transcript_open'])
    appearance('dark')
    shot('compact-dark')
    close(listen, 'w')
    listen = launch('-LumenTextScale', '1.25', song)
    ctrl('t')
    wait(lambda: context().get('transcript_segment_count') == len(PHRASES))
    shot('compact-scaled')
    ctrl('p')
    close(listen, 'w')


def shelf():
    """A library with a downloaded episode, an undownloaded one, a station and a server song."""
    def item(kind, title, **extra):
        return dict(id=hashlib.sha256(title.encode()).hexdigest(), title=title, artist='Signal House',
                    album='Night School', kind=kind, url=f'https://media.example/{kind}?token={SECRET}',
                    duration=20, **extra)
    rows = dict(episode=item('episode', 'In the observatory', show='night-school'),
                missing=item('episode', 'Not downloaded', show='night-school'),
                station=item('station', f'Jazz https://radio.example/live?token={SECRET}'),
                server=item('song', 'Harbor Lights', server='key', connection='home', remote='1'))
    names = {key: row['id'] for key, row in rows.items()}
    with (data / 'player.plist').open('wb') as stream:
        plistlib.dump(dict(queue=[str(song), str(other)], index=0, time=2.0, volume=.5,
                           listen=dict(catalog=list(rows.values()), recent=list(names.values()))), stream)
    return names


def library():
    """The library window: books, episodes, live radio and server audio."""
    names = shelf()
    listen = launch('-SeekSeconds', '9')
    wait(lambda: near(9, .1))
    status = context()
    assert not status['playing'] and status['local_path'] == str(song), status
    shot('library')
    ctrl('t')
    wait(lambda: context().get('transcript_segment_count') == len(PHRASES))
    wait(lambda: find('00:05, Start with a map'))
    shot('library-transcript')
    subprocess.run(['wlrctl', 'pointer', 'move', '-4000', '-4000'], check=True)
    subprocess.run(['wlrctl', 'pointer', 'move', '1060', '445'], check=True)
    subprocess.run(['wlrctl', 'pointer', 'click'], check=True)
    wait(lambda: near(10, .1))
    # A phrase returns to its track after another one was loaded.
    ctrl('bracketright')
    wait(lambda: context()['title'] == 'Cedar Ferry')
    press('00:05, Start with')
    wait(lambda: context()['title'] == 'Night Express' and near(5) and context()['playing'])
    ctrl('p')
    appearance('dark')
    shot('library-dark')
    appearance('light')
    press('Hide transcript')
    wait(lambda: not context()['transcript_open'])
    close(listen)

    # A book opened at a position transcribes its chapter on the book's clock.
    folder = Path('/tmp/River Atlas')
    for number in (1, 2):
        tone(folder / f'{number}.mp3', 15, '-metadata', 'artist=Nina Hart', '-metadata', f'title=River {number}',
             '-metadata', 'album=River Atlas')
    listen = launch('-SeekSeconds', '18', folder)
    wait(lambda: context().get('title') == 'River Atlas' and near(18, 8), 20)
    ctrl('p')
    assert context()['local_path'] == str(folder / '2.mp3') and context()['chapter'] == 'River 2', context()
    ctrl('t')
    wait(lambda: context().get('transcript_segment_count') == len(PHRASES))
    press('00:20, Start with a map')
    wait(lambda: near(20, .2))
    wait(lambda: 'Playing' in find('00:20, Start').get_name())
    shot('book-transcript')
    close(listen)

    # Live radio, server audio and an episode that was not downloaded cannot be transcribed.
    cached = data / 'Downloads' / names['episode']
    cached.parent.mkdir(exist_ok=True)
    shutil.copyfile(song, cached)
    state = plistlib.loads((data / 'player.plist').read_bytes())
    for name in names:
        state.update(queue=[names[name]], index=0, time=0)
        (data / 'player.plist').write_bytes(plistlib.dumps(state))
        listen = launch()
        ctrl('4')
        status = context()
        assert SECRET not in json.dumps(status) and 'example' not in json.dumps(status), status
        assert ('local_path' in status) is (name == 'episode'), status
        assert enabled('Transcribe episode on this computer') is (name == 'episode'), name
        result = perform('transcribe')
        assert result['ok'] is (name == 'episode'), result
        if name == 'episode':
            assert status['local_path'] == str(cached), status
            wait(lambda: context()['transcript_segment_count'] == len(PHRASES))
        else:
            assert enabled('Download the episode first') is False
        shot(f'library-{name}')
        close(listen)

    # A narrow library shows the transcript in place of the list, and Escape returns to it.
    state.update(queue=[str(song)], index=0, time=6, geometry=dict(width=390, height=670))
    (data / 'player.plist').write_bytes(plistlib.dumps(state))
    listen = launch()
    ctrl('1')
    ctrl('t')
    wait(lambda: context()['transcript_segment_count'] == len(PHRASES))
    shot('library-narrow')
    keys('-k', 'Home', '-k', 'Return')
    wait(lambda: near(0, .1))
    keys('-k', 'Escape')
    wait(lambda: not context()['transcript_open'])
    shot('library-narrow-closed')
    close(listen)


def jobs():
    """Cancel, close the window during a job, quit during a job, and a failed job."""
    fixture(delay=30)
    listen = launch(song)
    ctrl('p')
    ctrl('t')
    wait(workers)
    assert context()['transcribing']
    shot('transcribing')
    press('Cancel transcription')
    wait(lambda: not workers() and not context()['transcribing'])
    assert not context()['transcript_open'] and context()['transcript_segment_count'] == 0
    # Closing keeps the job and the process until the transcript is saved.
    fixture(delay=6)
    ctrl('t')
    wait(workers)
    ctrl('w')
    wait(lambda: 'LumenListen' not in windows())
    assert workers() and listen.poll() is None
    # Opening the file again returns to the job.
    assert start(song).wait(10) == 0
    wait(lambda: 'LumenListen' in windows())
    ctrl('p')
    wait(lambda: context()['transcribing'] and context()['transcript_open'])
    ctrl('w')
    listen.wait(20)
    assert listen.returncode == 0 and not workers()
    # The finished transcript opens at once, without the speech model.
    fixture(unavailable=True)
    listen = launch(song)
    ctrl('p')
    ctrl('t')
    wait(lambda: context()['transcript_segment_count'] == len(PHRASES))
    close(listen)
    listen = launch(other)
    ctrl('p')
    ctrl('t')
    wait(lambda: not context()['transcribing'] and find(listen_mcp.MODEL_MISSING[:20]))
    shot('no-model')
    # In the compact player the command follows the open file, not the last transcript.
    assert start(song).wait(10) == 0
    wait(lambda: context()['title'] == 'Night Express')
    ctrl('p')
    ctrl('t')
    wait(lambda: context()['transcript_segment_count'] == len(PHRASES))
    assert start(other).wait(10) == 0
    wait(lambda: context()['title'] == 'Cedar Ferry')
    ctrl('p')
    ctrl('t')
    wait(lambda: context()['transcript_segment_count'] == 0 and find(listen_mcp.MODEL_MISSING[:20]))
    assert not enabled('Save Quote to Editor')
    # Quitting stops the job.
    fixture(delay=30)
    ctrl('t')
    wait(workers)
    close(listen)
    wait(lambda: not workers())


part = sys.argv[1]
dict(compact=compact, library=library, jobs=jobs)[part]()
mcp.shutdown()
log = (out / f'listen-{part}.log').read_text(errors='replace')
assert not any(word in log.lower() for word in ('exception', 'unrecognized selector', SECRET)), log[-4000:]
(out / f'passed-{part}').touch()
print(f'Listen transcript test passed: {part}')
