# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the "no app opens this file" moment by keyboard and capture every screen.

The documents are a few sample bytes each, the apps that "open" them are
scripts that write down what they were given, and the Store runs in its
preview mode, which changes nothing. Run through open/ui-test.
"""
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import traceback

OUT = sys.argv[1]
ONLY = sys.argv[2:]
RUNTIME = os.environ['XDG_RUNTIME_DIR']
WORK = '/work'
FIX = tempfile.mkdtemp(prefix='open-ui-')
DOCS = f'{FIX}/home/Documents'
WORD = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
SHEET = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'

subprocess.run(['bash', '-c', '. "$0" "$1"', f'{WORK}/open/test/probe-fixture.sh', FIX], check=True)
with open(f'{FIX}/store', 'w') as script:
    script.write(f'#!/bin/sh\nprintf "%s\\n" "$@" >{FIX}/store-asked\n')
os.chmod(f'{FIX}/store', 0o755)

ENV = dict(
    os.environ, HOME=f'{FIX}/home', XDG_DATA_HOME=f'{FIX}/home/.local/share',
    XDG_CONFIG_HOME=f'{FIX}/home/.config', XDG_CACHE_HOME=f'{FIX}/home/.cache',
    XDG_STATE_HOME=f'{FIX}/home/.local/state', XDG_DATA_DIRS=f'{FIX}/data:/usr/share',
    LUMEN_OPEN=f'{WORK}/open/start', LUMEN_OPEN_STORE=f'{FIX}/store', LUMEN_RUN=tempfile.mkdtemp(),
    LUMEN_STORE_TEST='1', LUMEN_STORE_PREVIEW='1', LUMEN_STORE_OFFLINE='1',
    LUMEN_STORE_APT_LISTS=f'{WORK}/store/sample-catalog', LUMEN_STORE_CATALOG_ICONS=f'{FIX}/icons')


def sample_pictures():
    """A made-up picture for every app in the sample catalog, where APT unpacks the real ones."""
    folder = f'{FIX}/icons/debian-trixie-main/64x64'
    os.makedirs(folder)
    text = open(glob.glob(f'{WORK}/store/sample-catalog/*.yml')[0], encoding='utf-8').read()
    for name in sorted(set(re.findall(r'- name: (\S+\.png)', text))):
        colour = '#' + hashlib.sha256(name.encode()).hexdigest()[:6]
        subprocess.run(['convert', '-size', '64x64', 'xc:none', '-fill', colour, '-draw',
                        'roundrectangle 4,4 59,59 14,14', '-fill', 'white', '-draw', 'circle 32,32 32,20',
                        f'{folder}/{name}'], check=True)


def xdo(*args):
    return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()


def key(*names, pause=.25):
    for name in names:
        xdo('key', '--clearmodifiers', name)
        time.sleep(pause)


def appearance(mode):
    with open(f'{RUNTIME}/lumen-appearance', 'w') as file:
        file.write(f'{mode} 4263EB 0\n')
    time.sleep(.4)


def lines(path):
    try:
        with open(path, encoding='utf-8') as file:
            return file.read().splitlines()
    except OSError:
        return []


def until(test, what, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        value = test()
        if value:
            return value
        time.sleep(.1)
    subprocess.run(['import', '-window', 'root', f'{OUT}/failed.png'])
    raise AssertionError(f'Timed out waiting for {what}')


def forget():
    for name in ('opened', 'store-asked'):
        try:
            os.unlink(f'{FIX}/{name}')
        except OSError:
            pass


class App:
    """One program with a window, its log, and the keys and captures aimed at it."""

    def __init__(self, name, command, title, size=None, **extra):
        self.name = name
        self.log_path = f'{OUT}/{name}.log'
        self.log = open(self.log_path, 'w')
        self.process = subprocess.Popen(command, env=dict(ENV, **extra), stdout=self.log, stderr=self.log)
        self.window = until(lambda: self.find(title), f'the {title} window of {name}')
        if size:
            xdo('windowsize', self.window, str(size[0]), str(size[1]))
        xdo('windowmove', self.window, '40', '40')
        self.focus()

    def find(self, title):
        found = subprocess.run(['xdotool', 'search', '--onlyvisible', '--name', title],
                               capture_output=True, text=True).stdout.split()
        return found[0] if found else None

    def focus(self):
        xdo('windowfocus', '--sync', self.window)
        time.sleep(.5)

    def size(self, width, height):
        xdo('windowsize', self.window, str(width), str(height))
        time.sleep(.8)

    def logged(self, text, seconds=30):
        until(lambda: text in open(self.log_path, encoding='utf-8', errors='replace').read(),
              f'"{text}" in {self.name}.log', seconds)

    def shot(self, name, settle=.7):
        time.sleep(settle)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

    def gone(self, seconds=8):
        try:
            self.process.wait(seconds)
        except subprocess.TimeoutExpired:
            self.process.kill()
            raise AssertionError(f'{self.name} did not exit')
        self.check()

    def close(self):
        """Ask it to end, as the session does at sign-out, and expect a clean exit."""
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(8)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
                raise AssertionError(f'{self.name} did not quit')
        self.check()

    def check(self):
        self.log.close()
        text = open(self.log_path, encoding='utf-8', errors='replace').read().lower()
        for word in ('exception', 'unrecognized selector', 'assertion failed'):
            assert word not in text, f'{self.name} logged a problem: see {self.name}.log'


def one_finished_thing(name):
    """The window is the question: as wide as a sheet, one surface to every edge, and nothing under the
    answers but the margin they have beside them."""
    def told(*arguments):
        return subprocess.run(['convert', f'{OUT}/{name}.png', *arguments, 'info:'],
                              capture_output=True, text=True, check=True).stdout
    width, height = map(int, told('-format', '%w %h').split())
    assert width == 440, f'{name}: the window is {width} wide, not the 440 of a sheet'
    # What is drawn in the lower half, away from the menu the test session puts in the window.
    half = height // 2
    box = re.fullmatch(r'(\d+)x(\d+)\+(\d+)\+(\d+)', told('-gravity', 'South', '-crop', f'{width}x{half}+0+0', '+repage',
                                                         '-fuzz', '3%', '-format', '%@').strip())
    assert box, f'{name}: nothing is drawn in the lower half'
    drawn_width, drawn_height, left, top = map(int, box.groups())
    beside, under = width - (left + drawn_width), half - (top + drawn_height)
    assert 12 <= under <= 28 and abs(under - beside) <= 2, \
        f'{name}: {under} under the answers and {beside} beside them'
    edges = [float(told('-crop', crop, '+repage', '-format', '%[fx:mean]'))
             for crop in (f'6x{half}+0+{half}', f'6x{half}+{width - 6}+{half}', f'{width}x6+0+{height - 6}')]
    assert max(edges) - min(edges) < .01, f'{name}: the window shows around the question: {edges}'


def opener(name, file, **extra):
    """The way a browser download or a dock item arrives: xdg-open with a path."""
    return App(name, ['bash', f'{WORK}/login/xdg-open', f'{DOCS}/{file}'], '^Open$', **extra)


def store(name, *arguments, size=(1100, 760), **extra):
    return App(name, ['bash', f'{WORK}/store/start', *arguments], '^Lumen Store$', size=size, **extra)


def kind_arguments(kind, words, file):
    return ['-OpensKind', kind, '-KindName', words, '-ForFile', f'{DOCS}/{file}']


# ---- What happens to each kind of file ---------------------------------------

def probe(file, env=None):
    """Open the file, or get the question an app's window would ask about it."""
    done = subprocess.run(['bash', f'{WORK}/open/start', '--probe', '--', f'{DOCS}/{file}'],
                          env=env or ENV, capture_output=True, text=True, timeout=20)
    return done.returncode, json.loads(done.stdout) if done.stdout.strip() else {}


def decisions():
    """No window: which files open, which ask, and which are only explained."""
    with open(f'{DOCS}/Report', 'wb') as odt:      # OpenDocument without its extension
        odt.write(b'PK\x03\x04' + bytes(26) + b'mimetypeapplication/vnd.oasis.opendocument.text')
    with open(f'{DOCS}/Scan.docx', 'wb') as wrong:  # a picture wearing a document's name
        wrong.write(b'\x89PNG\r\n\x1a\n' + bytes(32))
    os.mkdir(f'{DOCS}/Album')

    opens = {'notes.txt': 'editor', 'table.csv': 'editor', 'empty': 'editor', 'run.sh': 'editor',
             'chart.drawio': 'editor', 'song.mp3': 'music', 'Album': 'files'}
    for file, app in opens.items():
        forget()
        status, answer = probe(file)
        assert status == 0 and answer.get('opened') is True, (file, status, answer)
        until(lambda: lines(f'{FIX}/opened') == [f'org.lumenstep.{app} {DOCS}/{file}'], f'{file} in {app}', 5)

    forget()
    asks = {'Budget.docx': ('a Word document', 'Word documents'), 'Plan.xlsx': ('an Excel spreadsheet', None),
            'Slides.pptx': ('a PowerPoint presentation', None), 'Report': ('an OpenDocument text document', None),
            'plan.dwg': (None, None), 'old.wma': (None, None), 'art.xcf': (None, None)}
    for file, (one, many) in asks.items():
        status, answer = probe(file)
        assert status == 3 and answer.get('opened') is False, (file, status, answer)
        assert answer['title'] == f'No app opens “{file}” yet', answer
        assert answer['find'] == 'Find an App' and 'alternative' not in answer, answer
        for words in filter(None, (one, many)):
            assert words in answer['message'], (file, answer['message'])
    # Text underneath: the Store first, the editor as the plain second action.
    for file in ('logo.svg', 'letter.rtf'):
        status, answer = probe(file)
        assert status == 3 and answer['find'] == 'Find an App' and answer['alternative'] == 'Open in Editor', answer
    # A program, a file of no known kind and a file that has gone: explained, with nothing to find.
    for file, title in (('setup.exe', '“setup.exe” can’t be opened here'),
                        ('mystery', 'LumenStep can’t tell what “mystery” is'),
                        ('gone.docx', '“gone.docx” is no longer there')):
        status, answer = probe(file)
        assert status == 3 and answer['title'] == title and 'find' not in answer, (file, answer)
        assert 'alternative' not in answer, answer
    assert 'Windows' in probe('setup.exe')[1]['message']
    # The name says document and the contents say picture: the name is believed,
    # as everywhere else on the desktop, and the question is about a Word document.
    status, answer = probe('Scan.docx')
    assert status == 3 and 'Word document' in answer['message'], answer
    # Asking never opens anything, never reaches the Store and never touches a file.
    assert not lines(f'{FIX}/opened') and not lines(f'{FIX}/store-asked')
    # Nobody reads these words: none of the system's own terms may appear.
    for file in list(asks) + ['logo.svg', 'setup.exe', 'mystery', 'gone.docx']:
        words = ' '.join(str(value) for value in probe(file)[1].values() if isinstance(value, str))
        text = words.replace(probe(file)[1].get('type') or '\0', '').lower()
        for term in ('mime', 'package', 'apt ', 'handler', 'application/'):
            assert term not in text, (file, term, words)

    # The way in for the second half of the journey: one app, chosen in the Store.
    forget()
    done = subprocess.run(['bash', f'{WORK}/open/start', '--with', 'org.lumenstep.music.desktop', '--',
                           f'{DOCS}/old.wma'], env=ENV, timeout=20)
    assert done.returncode == 0
    until(lambda: lines(f'{FIX}/opened') == [f'org.lumenstep.music {DOCS}/old.wma'], 'old.wma in Listen', 5)
    # Nothing named this kind before, so the chosen app is remembered for it.
    forget()
    status, answer = probe('old.wma')
    assert status == 0 and answer.get('opened') is True, answer
    until(lambda: lines(f'{FIX}/opened') == [f'org.lumenstep.music {DOCS}/old.wma'], 'old.wma in Listen again', 5)


# ---- The small window -------------------------------------------------------

def window():
    """No app's window is there to ask in: the question comes in its own small one."""
    before = open(f'{DOCS}/Budget.docx', 'rb').read()
    for mode in ('light', 'dark'):
        appearance(mode)
        forget()
        app = opener(f'window-{mode}', 'Budget.docx')
        app.shot(f'window-word-{mode}')
        one_finished_thing(f'window-word-{mode}')
        # Escape cancels: nothing opens, the Store is not asked, the file is as it was. So does
        # Cancel, which Tab reaches from Find an App.
        key(*(('Escape',) if mode == 'light' else ('Tab', 'space')))
        app.gone()
        assert not lines(f'{FIX}/opened') and not lines(f'{FIX}/store-asked')
    assert open(f'{DOCS}/Budget.docx', 'rb').read() == before

    # Find an App changes nothing, so it is the default: Return pressed at once goes to the Store,
    # with the kind in everyday words. The keyboard starts there too, so Space does the same.
    appearance('light')
    for pressed in ('Return', 'space'):
        forget()
        app = opener(f'window-find-{pressed}', 'Budget.docx')
        key(pressed)
        app.gone()
        assert lines(f'{FIX}/store-asked') == kind_arguments(WORD, 'Word documents', 'Budget.docx'), \
            (pressed, lines(f'{FIX}/store-asked'))
        assert not lines(f'{FIX}/opened')
    assert open(f'{DOCS}/Budget.docx', 'rb').read() == before

    # A drawing can be shown as text by something installed: the plain second action.
    for mode in ('light', 'dark'):
        appearance(mode)
        forget()
        app = opener(f'window-drawing-{mode}', 'logo.svg')
        app.shot(f'window-drawing-{mode}')
        one_finished_thing(f'window-drawing-{mode}')
        key('Escape')
        app.gone()
    appearance('light')
    forget()
    app = opener('window-alternative', 'logo.svg')
    key('Tab', 'space')
    app.gone()
    assert lines(f'{FIX}/opened') == [f'org.lumenstep.editor {DOCS}/logo.svg'], lines(f'{FIX}/opened')
    assert not lines(f'{FIX}/store-asked')

    # A program for another system and a file of no known kind get an
    # explanation and Done. The Store is never offered for either.
    for file, name in (('setup.exe', 'program'), ('mystery', 'unknown')):
        for mode in ('light', 'dark'):
            appearance(mode)
            forget()
            app = opener(f'window-{name}-{mode}', file)
            app.shot(f'window-{name}-{mode}')
            one_finished_thing(f'window-{name}-{mode}')
            key('Return')
            app.gone()
            assert not lines(f'{FIX}/opened') and not lines(f'{FIX}/store-asked')

    # The Store cannot be started: say so where the question was.
    appearance('light')
    app = opener('window-no-store', 'Budget.docx', LUMEN_OPEN_STORE='/nonexistent/store')
    key('Return')
    app.shot('window-no-store', settle=1.0)
    one_finished_thing('window-no-store')
    assert app.process.poll() is None, 'The window left without saying the Store could not be opened'
    key('Return')
    app.gone()

    # A file an app opens never shows the window at all.
    forget()
    done = subprocess.run(['bash', f'{WORK}/login/xdg-open', f'{DOCS}/notes.txt'], env=ENV, timeout=20)
    assert done.returncode == 0
    until(lambda: lines(f'{FIX}/opened') == [f'org.lumenstep.editor {DOCS}/notes.txt'], 'notes.txt in Editor')


# ---- Programs that ask the system -------------------------------------------

ENTRY = 'org.lumenstep.open.desktop'
PROGRAM = 'application/vnd.microsoft.portable-executable'


def system_answers(env, kind):
    """What a program is told when it asks the system which apps open a kind:
    the one it would start, then every app named for the kind."""
    ask = ('import sys\nfrom gi.repository import Gio\n'
           'app = Gio.AppInfo.get_default_for_type(sys.argv[1], False)\n'
           'print(app.get_id() if app else "-", *[a.get_id() for a in Gio.AppInfo.get_all_for_type(sys.argv[1])])\n')
    done = subprocess.run([sys.executable, '-c', ask, kind], env=env, capture_output=True, text=True, timeout=20,
                          check=True)
    first, *named = done.stdout.split()
    return first, named


def claims():
    """Firefox and GTK apps never run xdg-open: they ask the system which app
    opens a file and start it. For a kind nothing here opens, the answer is the
    opener's own hidden entry, until a real app arrives."""
    folder = f'{FIX}/claims'
    apps = f'{FIX}/data/applications'
    entry = f'{folder}/applications/{ENTRY}'
    # As the installed session has it: the entry's folder last among the data folders.
    asking = dict(ENV, XDG_DATA_DIRS=f'{ENV["XDG_DATA_DIRS"]}:{folder}', LUMEN_OPEN_CLAIMS=folder)

    def claimed():
        fields = dict(line.split('=', 1) for line in lines(entry) if '=' in line)
        return fields, [kind for kind in fields.get('MimeType', '').split(';') if kind]

    def write():
        done = subprocess.run(['bash', f'{WORK}/open/start', '--claims', folder], env=asking, capture_output=True,
                              text=True, timeout=20)
        assert done.returncode == 0, done.stderr
        fields, kinds = claimed()
        assert int(done.stdout) == len(kinds), (done.stdout, kinds)
        assert lines(f'{folder}/applications/mimeinfo.cache') == ['[MIME Cache]'] + [f'{k}={ENTRY};' for k in kinds]
        return fields, kinds

    def writer(there):
        """A made-up app that opens Word documents arrives, or goes again."""
        index = [line for line in lines(f'{apps}/mimeinfo.cache') if 'org.example.writer' not in line]
        if there:
            with open(f'{apps}/org.example.writer.desktop', 'w') as file:
                file.write(f'[Desktop Entry]\nType=Application\nName=Sample Writer\n'
                           f'Exec={FIX}/data/record org.example.writer %F\nMimeType={WORD};\n')
            index.append(f'{WORD}=org.example.writer.desktop;')
        else:
            os.unlink(f'{apps}/org.example.writer.desktop')
        with open(f'{apps}/mimeinfo.cache.new', 'w') as file:
            file.write('\n'.join(index) + '\n')
        os.replace(f'{apps}/mimeinfo.cache.new', f'{apps}/mimeinfo.cache')

    def asked_through_the_system(name, file):
        """gio open is the call a GTK app makes for a file it does not show itself."""
        return App(name, ['gio', 'open', f'{DOCS}/{file}'], '^Open$', XDG_DATA_DIRS=asking['XDG_DATA_DIRS'])

    def left(app):
        until(lambda: not app.find('^Open$'), f'the window of {app.name} to close', 8)
        app.gone()

    # What it names: the well-known kinds nothing here opens, and programs made
    # for another system. Never a kind one of the apps here names itself.
    fields, kinds = write()
    assert fields['NoDisplay'] == 'true' and fields['Name'] == 'Find an App', fields
    assert fields['Exec'] == f'"{WORK}/open/start" -- %f', fields
    for kind in (WORD, SHEET, 'application/msword', 'image/svg+xml', PROGRAM):
        assert kind in kinds, kind
    for kind in ('text/plain', 'text/markdown', 'audio/mpeg', 'application/zip', 'inode/directory',
                 'application/x-executable', 'application/octet-stream'):
        assert kind not in kinds, kind
    assert len(kinds) == len(set(kinds))
    # Writing again changes neither file, so the shell's watch on the apps comes to rest.
    before = [os.stat(path).st_mtime_ns for path in (entry, f'{folder}/applications/mimeinfo.cache')]
    time.sleep(.05)
    assert write()[1] == kinds
    assert before == [os.stat(path).st_mtime_ns for path in (entry, f'{folder}/applications/mimeinfo.cache')]

    # A program that asks is sent here for those kinds, and nowhere new for the rest.
    assert system_answers(asking, WORD)[0] == ENTRY
    assert system_answers(asking, PROGRAM)[0] == ENTRY
    assert system_answers(asking, 'application/zip') == ('org.lumenstep.files.desktop', ['org.lumenstep.files.desktop'])
    assert system_answers(asking, 'text/plain')[0] == 'org.lumenstep.editor.desktop'
    assert system_answers(asking, 'audio/mpeg')[0] == 'org.lumenstep.music.desktop'
    for kind in ('application/zip', 'text/plain', 'text/x-python', 'audio/mpeg', 'inode/directory'):
        assert ENTRY not in system_answers(asking, kind)[1], kind
    # The opener never takes its own entry for an app: the answers are as they were.
    for file, find, alternative in (('Budget.docx', 'Find an App', None), ('logo.svg', 'Find an App', 'Open in Editor'),
                                    ('setup.exe', None, None)):
        status, answer = probe(file, asking)
        assert status == 3 and answer.get('find') == find and answer.get('alternative') == alternative, answer
    forget()
    for file, app in (('notes.txt', 'editor'), ('song.mp3', 'music')):
        assert probe(file, asking)[0] == 0
    until(lambda: sorted(lines(f'{FIX}/opened')) == [f'org.lumenstep.editor {DOCS}/notes.txt',
                                                     f'org.lumenstep.music {DOCS}/song.mp3'], 'the files with apps', 5)

    # The same small window, reached the way Firefox and a GTK app reach it.
    appearance('light')
    forget()
    app = asked_through_the_system('claims-word', 'Budget.docx')
    app.shot('claims-word')
    key('Return')
    left(app)
    assert lines(f'{FIX}/store-asked') == kind_arguments(WORD, 'Word documents', 'Budget.docx'), \
        lines(f'{FIX}/store-asked')
    assert not lines(f'{FIX}/opened')
    forget()
    app = asked_through_the_system('claims-program', 'setup.exe')
    app.shot('claims-program')
    key('Return')
    left(app)
    assert not lines(f'{FIX}/opened') and not lines(f'{FIX}/store-asked')

    # Files asks in its own sheet as before, and never lists the entry as an app.
    app = files_app('claims-files', 'Budget.docx', XDG_DATA_DIRS=asking['XDG_DATA_DIRS'])
    key('Return')
    app.logged('FilesOpen: result=1')
    key('Escape')
    time.sleep(.6)
    key('shift+F10')
    app.logged('FilesOpenWith: apps=')
    app.shot('claims-files-open-with', settle=1.0)
    key('Escape')
    time.sleep(.4)
    listed = [line for line in lines(app.log_path) if 'FilesOpenWith: apps=' in line]
    assert listed and not any(ENTRY in line for line in listed), listed
    app.close()
    assert not lines(f'{FIX}/opened') and not lines(f'{FIX}/store-asked')

    # The shell keeps the entry in step by itself. Its watcher runs alone here.
    watcher = subprocess.Popen([sys.executable, '-B', '/source/desktop/open_claims.py'], env=asking)
    try:
        time.sleep(1.5)
        # An app for Word documents arrives. It is the answer at once, before
        # anything is rewritten, because the entry's folder comes last.
        writer(True)
        assert system_answers(asking, WORD)[0] == 'org.example.writer.desktop'
        until(lambda: WORD not in claimed()[1], 'Word documents to leave the entry', 10)
        assert system_answers(asking, WORD) == ('org.example.writer.desktop',
                                                ['org.example.writer.desktop', 'org.lumenstep.files.desktop'])
        assert SHEET in claimed()[1] and system_answers(asking, SHEET)[0] == ENTRY
        # From a program that asks, from the dock's opener and from Files: the app, and no question.
        forget()
        subprocess.run(['gio', 'open', f'{DOCS}/Budget.docx'], env=asking, check=True, timeout=20)
        until(lambda: lines(f'{FIX}/opened') == [f'org.example.writer {DOCS}/Budget.docx'], 'the app from gio', 8)
        forget()
        subprocess.run([f'{WORK}/open/start', '--', f'{DOCS}/Budget.docx'], env=asking, check=True, timeout=20)
        until(lambda: lines(f'{FIX}/opened') == [f'org.example.writer {DOCS}/Budget.docx'], 'the app from the dock', 8)
        forget()
        app = files_app('claims-files-app', 'Budget.docx', XDG_DATA_DIRS=asking['XDG_DATA_DIRS'])
        key('Return')
        app.logged('FilesOpen: result=0')
        until(lambda: lines(f'{FIX}/opened') == [f'org.example.writer {DOCS}/Budget.docx'], 'the app from Files', 8)
        key('shift+F10')
        app.logged('FilesOpenWith: apps=org.example.writer.desktop,')
        app.shot('claims-files-open-with-app', settle=1.0)
        key('Escape')
        time.sleep(.4)
        assert not any(ENTRY in line for line in lines(app.log_path))
        app.close()
        assert not lines(f'{FIX}/store-asked')

        # The app is removed again: the kind comes back to the entry.
        writer(False)
        until(lambda: WORD in claimed()[1], 'Word documents to return to the entry', 10)
        assert system_answers(asking, WORD)[0] == ENTRY
        assert sorted(claimed()[1]) == sorted(kinds)
    finally:
        watcher.terminate()
        watcher.wait(5)
    forget()
    app = asked_through_the_system('claims-word-again', 'Budget.docx')
    key('Escape')
    left(app)
    assert not lines(f'{FIX}/opened') and not lines(f'{FIX}/store-asked')


# ---- Files ------------------------------------------------------------------

def files_app(name, file, size=(1000, 680), **extra):
    app = App(name, ['bash', f'{WORK}/files/start', '--select', f'{DOCS}/{file}'], '^Files', size=size,
              LUMEN_FILES_TEST='1', LUMEN_DESKTOP='1', LUMEN_INSTALLED='1', LUMEN_PERSONAL='1', **extra)
    time.sleep(1.5)
    return app


def files():
    """Return on a document in Files: the sheet belongs to the Files window."""
    for mode, size in (('light', (1000, 680)), ('dark', (1000, 680)), ('light', (380, 620))):
        compact = size[0] < 500
        appearance(mode)
        forget()
        app = files_app(f'files-{mode}{"-compact" if compact else ""}', 'Budget.docx', size=size)
        key('Return')
        app.logged('FilesOpen: result=1')
        app.shot(f'files-sheet-{mode}{"-compact" if compact else ""}', settle=1.0)
        # Cancel leaves Files as it was.
        key('Escape')
        time.sleep(.6)
        assert not lines(f'{FIX}/opened') and not lines(f'{FIX}/store-asked')
        # Asked again, Return goes to the Store for Word documents.
        key('Return')
        time.sleep(.8)
        key('Return')
        until(lambda: lines(f'{FIX}/store-asked') == kind_arguments(WORD, 'Word documents', 'Budget.docx'),
              'the Store to be asked for Word documents')
        app.close()

    # A file with an app opens with no question.
    appearance('light')
    forget()
    app = files_app('files-opens', 'notes.txt')
    key('Return')
    app.logged('FilesOpen: result=0')
    until(lambda: lines(f'{FIX}/opened') == [f'org.lumenstep.editor {DOCS}/notes.txt'], 'notes.txt in Editor')
    app.close()


# ---- The Store --------------------------------------------------------------

def store_cold():
    """The Store was not running: it starts on the apps for the kind."""
    for mode in ('light', 'dark'):
        appearance(mode)
        app = store(f'store-cold-{mode}', *kind_arguments(WORD, 'Word documents', 'Budget.docx'))
        app.logged(f'Store: opens type={WORD} full-list=1 apps=libreoffice-writer,calligrawords,focuswriter')
        app.logged('Store: catalog-loaded')
        app.shot(f'store-word-{mode}', settle=1.2)
        app.size(380, 640)
        app.shot(f'store-word-{mode}-compact')
        if mode == 'light':
            # Tab reaches the first app's Install, which leads to the Store's own review.
            app.size(1100, 760)
            key('Tab', 'space')
            app.logged('Store: detail=libreoffice-writer')
            app.logged('Store: preview-ready action=install-pkg target=libreoffice-writer')
            app.shot('store-review', settle=1.2)
            key('Escape')
            time.sleep(.6)
            app.shot('store-app-page')
        app.close()

    # Nothing in the Store opens this kind: say so and offer nothing.
    for mode in ('light', 'dark'):
        appearance(mode)
        app = store(f'store-nothing-{mode}',
                    *kind_arguments('application/vnd.jgraph.mxfile', '“drawio” files', 'chart.drawio'))
        app.logged('Store: opens type=application/vnd.jgraph.mxfile full-list=1 apps=\n')
        app.shot(f'store-nothing-{mode}', settle=1.2)
        app.close()

    # A computer that has never been online has no list. The well-known apps
    # for the kind are still named, and a kind outside them says why.
    appearance('light')
    app = store('store-never-online', *kind_arguments(WORD, 'Word documents', 'Budget.docx'),
                LUMEN_STORE_APT_LISTS=f'{FIX}/no-lists')
    app.logged(f'Store: opens type={WORD} full-list=0 apps=libreoffice-writer\n')
    app.shot('store-never-online', settle=1.2)
    app.close()
    app = store('store-never-online-other', *kind_arguments('application/x-sqlite3', 'databases', 'mystery'),
                LUMEN_STORE_APT_LISTS=f'{FIX}/no-lists')
    app.logged('Store: opens type=application/x-sqlite3 full-list=0 apps=\n')
    app.shot('store-never-online-other', settle=1.2)
    app.close()


def mail():
    """Mail: a saved attachment opens from where it was saved, and one that no
    app opens asks in a sheet on Mail's own window. The messages come from the
    stand-in for the account service that Mail's other tests use. Attachments
    have no keyboard path in Mail, so the pointer chooses them."""
    appearance('light')
    forget()
    run = ENV['LUMEN_RUN']
    downloads = f'{FIX}/home/Downloads'
    library = subprocess.Popen([sys.executable, '-IB', f'{WORK}/mail/fake-library.py', f'{run}/library.sock',
                                f'{OUT}/mail-writes.log'])
    try:
        until(lambda: os.path.exists(f'{run}/library.sock'), 'the sample account service')
        app = App('mail', ['bash', f'{WORK}/mail/start'], '^(Mail|.* - .*)$', size=(1200, 800), LUMEN_INSTALLED='1',
                  LUMEN_PERSONAL='1', LUMEN_NO_FORWARD='1', LUMEN_MAIL_TRACE='1',
                  LUMEN_MAIL_DATA_DIR=f'{FIX}/maildata')
        app.logged('Mail view: Inbox rows=50')
        key('Down')
        app.logged('Mail body: loaded attachments=2')
        time.sleep(1)

        def click(x, y):
            xdo('mousemove', '--window', app.window, str(x), str(y), 'sleep', '.15', 'mousedown', '1',
                'sleep', '.1', 'mouseup', '1')
            time.sleep(.4)

        note, picture, banner_open = (690, 226), (895, 226), (1060, 782)

        # Choosing an attachment saves it. The banner that says so offers Open
        # for a few seconds. Chosen again, that copy opens and no second copy
        # is saved.
        click(*note)
        app.logged('Mail attachment: saved hanging-plan.txt')
        app.shot('mail-saved', settle=.5)
        click(*banner_open)
        try:
            until(lambda: lines(f'{FIX}/opened') == [f'org.lumenstep.editor {downloads}/hanging-plan.txt'], 'Open in the banner', 4)
            banner = True
        except AssertionError:
            banner = False  # Said at the end, so the rest is still exercised.
        forget()
        click(*note)
        until(lambda: lines(f'{FIX}/opened') == [f'org.lumenstep.editor {downloads}/hanging-plan.txt'], 'the saved note in Editor')
        assert sorted(os.listdir(downloads)) == ['hanging-plan.txt'], os.listdir(downloads)

        # A picture, on a computer where no app opens pictures.
        forget()
        click(*picture)
        app.logged('Mail attachment: saved lake-study.png')
        click(*picture)
        app.logged('Mail attachment: open lake-study.png result=1')
        app.shot('mail-sheet-light', settle=1.0)
        appearance('dark')
        app.shot('mail-sheet-dark', settle=1.0)
        appearance('light')
        key('Escape')
        time.sleep(.6)
        assert not lines(f'{FIX}/opened') and not lines(f'{FIX}/store-asked')
        click(*picture)
        time.sleep(.6)
        key('Return')
        until(lambda: lines(f'{FIX}/store-asked'), 'the Store asked from Mail')
        asked = lines(f'{FIX}/store-asked')
        assert asked[:2] == ['-OpensKind', 'image/png'] and asked[-1] == f'{downloads}/lake-study.png', asked
        assert sorted(os.listdir(downloads)) == ['hanging-plan.txt', 'lake-study.png'], os.listdir(downloads)

        assert not lines(f'{OUT}/mail-writes.log'), 'Mail changed a message'
        app.close()
        assert banner, 'Open in the banner did not open the saved note'
    finally:
        library.terminate()


def install():
    """The whole errand, for real: a made-up app from a made-up archive is
    installed inside this disposable container, and the file opens in it."""
    assert os.path.exists('/run/.containerenv') and os.geteuid() == 0, 'Only ever in the disposable container'
    viewer = 'lumen-sample-viewer'
    opened = '/tmp/sample-viewer-opened'
    tree = f'{FIX}/package'
    for folder in ('DEBIAN', 'usr/bin', 'usr/share/applications'):
        os.makedirs(f'{tree}/{folder}')
    with open(f'{tree}/DEBIAN/control', 'w') as control:
        control.write(f'Package: {viewer}\nVersion: 1.0\nSection: utils\nPriority: optional\nArchitecture: all\n'
                      'Maintainer: Sample <sample@example.invalid>\nDescription: Look through trip logs\n'
                      ' A made-up app for the opener test. It writes down what it was given.\n')
    with open(f'{tree}/usr/bin/{viewer}', 'w') as program:
        program.write(f'#!/bin/sh\necho "$@" >>{opened}\n')
    os.chmod(f'{tree}/usr/bin/{viewer}', 0o755)
    with open(f'{tree}/usr/share/applications/{viewer}.desktop', 'w') as entry:
        entry.write(f'[Desktop Entry]\nType=Application\nName=Sample Viewer\nExec={viewer} %F\n'
                    'MimeType=application/x-lumen-sample;\n')
    repo = '/srv/sample-repo'
    os.makedirs(repo)
    deb = f'{viewer}_1.0_all.deb'
    subprocess.run(['dpkg-deb', '--build', '--root-owner-group', tree, f'{repo}/{deb}'], check=True,
                   capture_output=True)
    data = open(f'{repo}/{deb}', 'rb').read()
    with open(f'{repo}/Packages', 'w') as index:
        index.write(open(f'{tree}/DEBIAN/control').read() + f'Filename: ./{deb}\nSize: {len(data)}\n'
                    f'SHA256: {hashlib.sha256(data).hexdigest()}\n\n')
    with open('/etc/apt/sources.list.d/lumen-sample.list', 'w') as source:
        source.write(f'deb [trusted=yes] file:{repo} ./\n')
    subprocess.run(['apt-get', 'update', '-o', 'Dir::Etc::sourcelist=/etc/apt/sources.list.d/lumen-sample.list',
                    '-o', 'Dir::Etc::sourceparts=-', '-o', 'APT::Get::List-Cleanup=0'], check=True,
                   capture_output=True)

    # The kind of file, its everyday name, and the catalog entry that says the app opens it.
    mime = f'{FIX}/home/.local/share/mime'
    os.makedirs(f'{mime}/packages')
    with open(f'{mime}/packages/sample.xml', 'w') as kinds:
        kinds.write('<?xml version="1.0"?>\n<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">'
                    '<mime-type type="application/x-lumen-sample"><comment>Trip log</comment>'
                    '<glob pattern="*.triplog"/></mime-type></mime-info>\n')
    subprocess.run(['update-mime-database', mime], check=True, capture_output=True)
    os.makedirs(f'{FIX}/lists')
    with open(f'{FIX}/lists/sample_dists_sample_main_dep11_Components-amd64.yml', 'w') as catalog:
        catalog.write("---\nFile: DEP-11\nVersion: '1.0'\nOrigin: sample\n---\nType: desktop-application\n"
                      f'ID: org.example.SampleViewer\nPackage: {viewer}\nName:\n  C: Sample Viewer\n'
                      'Summary:\n  C: Look through trip logs\nCategories:\n- Utility\n'
                      f'Launchable:\n  desktop-id:\n  - {viewer}.desktop\n'
                      'Provides:\n  mediatypes:\n  - application/x-lumen-sample\n')
    with open(f'{DOCS}/Harbour.triplog', 'w') as log:
        log.write('Day one: sample\n')
    before = open(f'{DOCS}/Harbour.triplog', 'rb').read()

    appearance('light')
    forget()
    real = {name: value for name, value in ENV.items() if name != 'LUMEN_STORE_PREVIEW'}
    real.update(LUMEN_OPEN_STORE=f'{WORK}/store/start', LUMEN_STORE_APT_LISTS=f'{FIX}/lists')
    log = open(f'{OUT}/install.log', 'w')
    first = subprocess.Popen(['bash', f'{WORK}/login/xdg-open', f'{DOCS}/Harbour.triplog'], env=real,
                             stdout=log, stderr=log)

    def text():
        return open(f'{OUT}/install.log', encoding='utf-8', errors='replace').read()

    def window_of(title):
        found = subprocess.run(['xdotool', 'search', '--onlyvisible', '--name', title],
                               capture_output=True, text=True).stdout.split()
        return found[0] if found else None

    question = until(lambda: window_of('^Open$'), 'the question about the trip log')
    xdo('windowfocus', '--sync', question)
    time.sleep(.6)
    subprocess.run(['import', '-window', question, f'{OUT}/install-question.png'], check=True)
    try:
        key('Return')
        first.wait(10)
        shop = until(lambda: window_of('^Lumen Store$'), 'the Store')
        until(lambda: 'Store: opens type=application/x-lumen-sample full-list=1 apps=lumen-sample-viewer' in text(),
              'the list of apps for trip logs')
        until(lambda: 'Store: catalog-loaded' in text(), 'the Store catalog')
        xdo('windowfocus', '--sync', shop)
        time.sleep(1.0)
        subprocess.run(['import', '-window', shop, f'{OUT}/install-list.png'], check=True)
        # Install…, then the Store's own review: Tab to the verb and Space.
        key('Tab', 'space')
        until(lambda: 'Store: preview-ready action=install-pkg target=lumen-sample-viewer' in text(), 'the review')
        time.sleep(.8)
        subprocess.run(['import', '-window', shop, f'{OUT}/install-review.png'], check=True)
        key('Tab', 'space')
        until(lambda: 'Store: transaction-done action=install-pkg status=0' in text(), 'the install', 90)
        # The person is still in the Store, so their file opens in the new app.
        until(lambda: 'Store: opens file=Harbour.triplog app=lumen-sample-viewer opened=1' in text(),
              'the Store to open the file', 30)
        until(lambda: lines(opened) == [f'{DOCS}/Harbour.triplog'], 'the trip log in Sample Viewer')
        time.sleep(1.0)
        subprocess.run(['import', '-window', shop, f'{OUT}/install-opened.png'], check=True)
        assert open(f'{DOCS}/Harbour.triplog', 'rb').read() == before
        # From now on the file simply opens.
        status, answer = probe('Harbour.triplog')
        assert status == 0 and answer.get('opened') is True, answer
        until(lambda: lines(opened) == [f'{DOCS}/Harbour.triplog'] * 2, 'the trip log opening on its own')
    finally:
        subprocess.run(['pkill', '-TERM', '-x', 'LumenStore'])
        log.close()
    for word in ('exception', 'unrecognized selector', 'assertion failed'):
        assert word not in text().lower(), 'The Store logged a problem: see install.log'


def real_catalog():
    """Captures against Debian's own catalog and pictures, when open/ui-test was given them."""
    if not os.path.isdir('/catalog'):
        return
    with open(f'{DOCS}/Novel.epub', 'wb') as book:
        book.write(b'PK\x03\x04sample')
    for mode in ('light', 'dark'):
        appearance(mode)
        for kind, words, file, name in (
                (WORD, 'Word documents', 'Budget.docx', 'word'),
                ('image/svg+xml', 'SVG drawings', 'logo.svg', 'drawing'),
                ('application/epub+zip', 'e-books', 'Novel.epub', 'ebook'),
                ('image/vnd.dwg', 'CAD drawings', 'plan.dwg', 'cad')):
            app = store(f'real-{name}-{mode}', *kind_arguments(kind, words, file),
                        LUMEN_STORE_APT_LISTS='/catalog', LUMEN_STORE_CATALOG_ICONS=f'{FIX}/no-icons')
            app.logged(f'Store: opens type={kind} full-list=1')
            app.logged('Store: catalog-loaded')
            app.shot(f'real-{name}-{mode}', settle=1.5)
            if name == 'word':
                app.size(380, 640)
                app.shot(f'real-{name}-{mode}-compact')
            app.close()


SCENARIOS = dict(decisions=decisions, window=window, claims=claims, files=files, mail=mail, store_cold=store_cold,
                 install=install, real_catalog=real_catalog)

sample_pictures()
failed = []
for scenario in ONLY or SCENARIOS:
    print(f'== {scenario}', flush=True)
    try:
        SCENARIOS[scenario]()
    except Exception:
        # Keep going: one run should say everything that is wrong.
        traceback.print_exc()
        subprocess.run(['import', '-window', 'root', f'{OUT}/failed-{scenario}.png'])
        failed.append(scenario)
    for program in ('LumenOpen', 'LumenFiles', 'LumenMail', 'LumenStore'):
        subprocess.run(['pkill', '-KILL', '-x', program])
    time.sleep(.5)
if failed:
    sys.exit('Failed: ' + ', '.join(failed))
print('The moment, Files and the Store behaved in every scenario.')
