# SPDX-License-Identifier: GPL-2.0-or-later
"""The session's part of open/firefox-test: a made-up person, signed in to the packaged session.

Firefox is the real one. It is driven through its own automation port
(Marionette), which clicks what a person would click: the link to an
attachment, the download in the downloads list, and the buttons of its
"What should Firefox do with this file?" dialog. The webmail is a page served
from this computer. The files are a few sample bytes, except the Word document,
which is a real one of one sentence so that Writer has something to show.
"""
import glob
import http.server
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import traceback
import zipfile

ROOT = '/usr/lib/lumenstep'
RUN = os.environ['XDG_RUNTIME_DIR']
HOME = os.environ['HOME']
DOWNLOADS = f'{HOME}/Downloads'
ENTRY = 'org.lumenstep.open.desktop'
WRITER = 'libreoffice-writer.desktop'
OPENER_APP = f'{ROOT}/opt/LumenOpen.app/LumenOpen'
WORD = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
SHEET = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
OLD_WORD = 'application/msword'
STEPS = open(f'{RUN}/steps.log', 'w', buffering=1)
SUMMARY = open(f'{RUN}/summary.log', 'w', buffering=1)


def say(text, summary=False):
    print(f'[{time.strftime("%T")}] {text}', file=STEPS)
    if summary:
        print(text, file=SUMMARY)


def run(*command, env=None, check=True, timeout=30):
    return subprocess.run(command, env=env, check=check, timeout=timeout, capture_output=True, text=True).stdout


def toplevels():
    """Every window the compositor has, as (app, title)."""
    listed = subprocess.run(['wlrctl', 'toplevel', 'list'], capture_output=True, text=True).stdout
    return [tuple(line.split(': ', 1)) if ': ' in line else (line.rstrip(':'), '') for line in listed.splitlines()]


def window(app, title=''):
    return [found for found in toplevels() if found[0].startswith(app) and title in found[1]]


def writer(name=''):
    """Writer's window on a document. Its title ends with the app's name."""
    return [found for found in toplevels() if 'LibreOffice' in found[1] and name in found[1]]


def until(test, what, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        value = test()
        if value:
            return value
        time.sleep(.2)
    raise AssertionError(f'Timed out waiting for {what}. Windows: {toplevels()}')


def shot(name, settle=1.0):
    time.sleep(settle)
    subprocess.run(['grim', f'{RUN}/{name}.png'], check=True)


def pointer(x, y, clicks=1):
    """Move the pointer to a place on the screen and click."""
    subprocess.run(['wlrctl', 'pointer', 'move', '-5000', '-5000'], check=True)
    subprocess.run(['wlrctl', 'pointer', 'move', str(x), str(y)], check=True)
    time.sleep(.4)
    for _click in range(clicks):
        subprocess.run(['wlrctl', 'pointer', 'click', 'left'], check=True)
    time.sleep(.4)


def keys(app, *arguments):
    """Keys for one window, once the compositor says it is the active one."""
    subprocess.run(['wlrctl', 'toplevel', 'focus', f'app_id:{app}'], check=True)
    until(lambda: subprocess.run(['wlrctl', 'toplevel', 'find', f'app_id:{app}', 'state:active']).returncode == 0,
          f'{app} to be the active window', 8)
    time.sleep(.5)
    subprocess.run(['wtype', *arguments], check=True)
    time.sleep(.5)


# ---- Sample files and the stand-in for webmail --------------------------------

def word_document(path, sentence):
    """A real Word document of one sentence."""
    parts = {
        '[Content_Types].xml':
            '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/'
            'content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.'
            'relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName='
            '"/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.'
            'document.main+xml"/></Types>',
        '_rels/.rels':
            '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/'
            '2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/'
            '2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
        'word/document.xml':
            '<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/'
            f'wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>{sentence}</w:t></w:r></w:p></w:body></w:document>',
    }
    with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as archive:
        for name, text in parts.items():
            archive.writestr(name, text)


ATTACHMENTS = {'Budget.docx': WORD, 'Plan.xlsx': SHEET, 'Letter.doc': OLD_WORD, 'Minutes.docx': WORD}
PAGE = '''<!doctype html><meta charset="utf-8"><title>Sample Mail</title>
<style>body{font:16px sans-serif;margin:40px;max-width:640px}a{display:block;margin:12px 0}</style>
<h1>Sample Mail</h1><p><b>Alex Sample</b> — Budget for the spring fair</p>
<p>Here are the budget, the plan and last year's letter.</p>
''' + ''.join(f'<a id="{name.split(".")[0].lower()}" href="/attachment/{name}">{name}</a>' for name in ATTACHMENTS)


class Webmail(http.server.BaseHTTPRequestHandler):
    """One message with attachments, sent the way webmail sends them: as files to keep."""
    folder = f'{RUN}/webmail'

    def do_GET(self):
        name = self.path.rpartition('/')[2]
        if self.path == '/':
            body, kind, keep = PAGE.encode(), 'text/html; charset=utf-8', None
        elif self.path.startswith('/attachment/') and name in ATTACHMENTS:
            with open(f'{self.folder}/{name}', 'rb') as file:
                body, kind, keep = file.read(), ATTACHMENTS[name], name
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        if keep:
            self.send_header('Content-Disposition', f'attachment; filename="{keep}"')
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_arguments):
        pass


def serve_webmail():
    os.mkdir(Webmail.folder)
    word_document(f'{Webmail.folder}/Budget.docx', 'A sample budget for the spring fair.')
    word_document(f'{Webmail.folder}/Minutes.docx', 'Sample minutes.')
    for name in ('Plan.xlsx', 'Letter.doc'):
        with open(f'{Webmail.folder}/{name}', 'wb') as file:
            file.write(b'PK\x03\x04sample' if name.endswith('x') else b'\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1sample')
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Webmail)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return f'http://127.0.0.1:{server.server_address[1]}/'


# ---- Firefox -------------------------------------------------------------------

class Firefox:
    """Firefox with a new profile, and its automation port."""

    PREFERENCES = {
        'browser.shell.checkDefaultBrowser': False, 'browser.aboutwelcome.enabled': False,
        'browser.startup.page': 0, 'browser.startup.homepage': 'about:blank',
        'startup.homepage_welcome_url': 'about:blank', 'startup.homepage_welcome_url.additional': '',
        'datareporting.policy.dataSubmissionEnabled': False, 'app.update.enabled': False,
        'browser.tabs.warnOnClose': False, 'browser.warnOnQuit': False, 'marionette.port': 2828,
        # As a new profile has them: a download is kept without a question, and its list opens.
        'browser.download.always_ask_before_handling_new_types': False, 'browser.download.alwaysOpenPanel': True,
        'browser.download.useDownloadDir': True,
    }

    def __init__(self, environment):
        profile = f'{RUN}/firefox-profile'
        os.mkdir(profile)
        with open(f'{profile}/user.js', 'w') as file:
            for name, value in self.PREFERENCES.items():
                file.write(f'user_pref({json.dumps(name)}, {json.dumps(value)});\n')
        self.version = run('firefox-esr', '--version', env=environment).strip()
        command = ['firefox-esr', '--marionette', '--profile', profile, '--no-remote', 'about:blank']
        if int(self.version.split()[-1].split('.')[0].rstrip('esr')) >= 138:
            # Looking at its own windows, not only at pages, needs to be allowed.
            command.insert(2, '--remote-allow-system-access')
        self.log = open(f'{RUN}/firefox.log', 'w')
        self.process = subprocess.Popen(command, env=environment, stdout=self.log, stderr=self.log)
        end = time.time() + 90
        while True:
            try:
                self.port = socket.create_connection(('127.0.0.1', 2828), timeout=120)
                break
            except OSError:
                if time.time() > end or self.process.poll() is not None:
                    raise AssertionError('Firefox did not open its automation port. See firefox.log')
                time.sleep(.5)
        self.buffer, self.count = b'', 0
        self._read()
        self.call('WebDriver:NewSession', {'capabilities': {}})

    def _read(self):
        while b':' not in self.buffer:
            self.buffer += self._more()
        size, _, rest = self.buffer.partition(b':')
        while len(rest) < int(size):
            rest += self._more()
        self.buffer = rest[int(size):]
        return json.loads(rest[:int(size)])

    def _more(self):
        data = self.port.recv(65536)
        if not data:
            raise AssertionError('Firefox closed its automation port')
        return data

    def call(self, name, parameters=None):
        self.count += 1
        body = json.dumps([0, self.count, name, parameters or {}]).encode()
        self.port.sendall(str(len(body)).encode() + b':' + body)
        _kind, _count, error, result = self._read()
        if error:
            raise AssertionError(f'Firefox answered {name} with {error.get("error")}: {error.get("message")}')
        return result

    def page(self, script, *arguments):
        self.call('Marionette:SetContext', {'value': 'content'})
        return self.call('WebDriver:ExecuteScript', {'script': script, 'args': list(arguments)})['value']

    def itself(self, script, *arguments):
        """Run in Firefox's own window, where its downloads list and its dialogs are. The script may wait."""
        self.call('Marionette:SetContext', {'value': 'chrome'})
        script = ('let done = arguments[arguments.length - 1];\n(async () => {' + script + '})().then(\n'
                  'value => done({value}), problem => done({problem: String(problem) + " " + problem.stack}));')
        answer = self.call('WebDriver:ExecuteAsyncScript', {'script': script, 'args': list(arguments)})['value']
        assert 'problem' not in answer, answer['problem']
        return answer.get('value')

    def click_link(self, identifier):
        self.call('Marionette:SetContext', {'value': 'content'})
        found = self.call('WebDriver:FindElement', {'using': 'css selector', 'value': f'#{identifier}'})['value']
        self.call('WebDriver:ElementClick', {'id': next(iter(found.values()))})

    def downloads(self):
        """The downloads list, opened as the toolbar button opens it: name and whether it is finished."""
        return self.itself('''
            await window.DownloadsPanel.showPanel();
            let list = document.getElementById("downloadsListBox");
            return Array.from(list.children).map(item => {
                let download = item._shell.download;
                return [download.target.path, !!download.succeeded];
            });''')

    def click_download(self, name):
        """A click on one download in the list: the press, release and click Firefox's own handler acts on."""
        until(lambda: [1 for path, done in self.downloads() if path.endswith(f'/{name}') and done],
              f'{name} in the downloads list', 30)
        # Firefox ignores a click in the first moment after the list appears.
        time.sleep(1.5)
        clicked = self.itself('''
            let list = document.getElementById("downloadsListBox");
            for (let item of list.children) {
                if (item._shell.download.target.path.endsWith("/" + arguments[0])) {
                    let area = item.querySelector(".downloadMainArea");
                    for (let type of ["mousedown", "mouseup", "click"]) {
                        area.dispatchEvent(new MouseEvent(type, {bubbles: true, cancelable: true, button: 0, view: window}));
                    }
                    return true;
                }
            }
            return false;''', name)
        assert clicked, f'{name} was not in the downloads list'

    DIALOG = '''
        for (let other of Services.wm.getEnumerator(null)) {
            if (!other.location.href.includes("unknownContentType")) continue;
            let page = other.document, dialog = page.querySelector("dialog");
            let handler = page.getElementById("openHandler"), accept = dialog.getButton("accept");
            if (arguments[0] == "open") {
                page.getElementById("mode").selectedItem = page.getElementById("open");
                dialog.acceptDialog();
                return true;
            }
            if (arguments[0] == "cancel") { dialog.cancelDialog(); return true; }
            let shown = item => !item.hidden && !item.collapsed && item.localName == "menuitem";
            return {
                file: page.getElementById("location").value,
                open: page.getElementById("open").label,
                list: !handler.hidden && !handler.collapsed,
                chosen: handler.selectedItem ? handler.selectedItem.label : "",
                choices: Array.from(handler.querySelectorAll("menuitem")).filter(shown).map(item => item.label),
                ready: !accept.disabled,
            };
        }
        return null;'''

    def dialog(self, answer=None):
        """Firefox's "What should Firefox do with this file?", or None while there is none."""
        return self.itself(self.DIALOG, answer)

    def quit(self):
        try:
            self.call('Marionette:Quit', {'flags': ['eForceQuit']})
        except (AssertionError, OSError):
            pass
        try:
            self.process.wait(15)
        except subprocess.TimeoutExpired:
            self.process.kill()


# ---- The session ---------------------------------------------------------------

def sign_in():
    os.environ.pop('LD_LIBRARY_PATH', None)
    os.environ.update(LUMEN_RUN=RUN, LUMEN_SESSION='1', LUMEN_INSTALLED='1', LUMEN_PERSONAL='1',
                      XDG_SESSION_TYPE='wayland', XDG_CURRENT_DESKTOP='LumenStep')
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1440x900'], check=True)
    os.mkdir(f'{RUN}/out')
    # A bus of the test's own stands in for the system bus.
    subprocess.run(['dbus-daemon', '--session', '--fork', f'--address=unix:path={RUN}/system-bus'], check=True)
    os.environ['DBUS_SYSTEM_BUS_ADDRESS'] = f'unix:path={RUN}/system-bus'
    log = open(f'{RUN}/session.log', 'w')
    session = subprocess.Popen(
        ['bash', '-c', 'source "$0/session-logs"; open_session_logs && export LUMEN_LOGS; exec "$0/installed-session"',
         ROOT], stdout=log, stderr=log, start_new_session=True)
    until(lambda: os.path.exists(f'{RUN}/out/ready'), 'the shell to be ready', 60)
    return session


def shell_environment():
    """What the shell hands every app it starts from the dock or All Apps."""
    listed = run('pgrep', '-f', f'{ROOT}/desktop/shell.py').split()
    for process in listed:
        try:
            with open(f'/proc/{process}/environ', 'rb') as file:
                pairs = [pair.split(b'=', 1) for pair in file.read().split(b'\0') if b'=' in pair]
        except OSError:
            continue
        environment = {name.decode(): value.decode() for name, value in pairs}
        if 'LUMEN_OPEN_CLAIMS' in environment:
            return environment
    raise AssertionError('The shell was not told where the hidden entry is kept')


ASK = '''import sys
from gi.repository import Gio
for kind in sys.argv[2:]:
    if sys.argv[1] == "exactly":
        print("-", *[app.get_id() for app in Gio.AppInfo.get_recommended_for_type(kind)])
        continue
    app = Gio.AppInfo.get_default_for_type(kind, False)
    print(app.get_id() if app else "-", *[other.get_id() for other in Gio.AppInfo.get_all_for_type(kind)])
'''


def system_answers(environment, *kinds):
    """What a program is told when it asks which apps open each kind: the one to start, then all named."""
    answers = run('/usr/bin/python3', '-c', ASK, 'start', *kinds, env=environment).splitlines()
    return [(line.split()[0], line.split()[1:]) for line in answers]


def named_exactly(environment, *kinds):
    """The apps that name each kind themselves, not through what the file is underneath."""
    answers = run('/usr/bin/python3', '-c', ASK, 'exactly', *kinds, env=environment).splitlines()
    return [line.split()[1:] for line in answers]


def claimed(environment):
    try:
        with open(f'{environment["LUMEN_OPEN_CLAIMS"]}/applications/{ENTRY}') as file:
            fields = dict(line.rstrip('\n').split('=', 1) for line in file if '=' in line)
    except OSError:
        return None
    return [kind for kind in fields.get('MimeType', '').split(';') if kind]


def ask_root(what, environment, seconds):
    """Have the app installed or removed, and write down every answer the system gave on the way."""
    say(f'asking for {what}')
    open(f'{RUN}/ask-{what}', 'w').close()
    seen = []
    end = time.time() + seconds
    while time.time() < end:
        (first, named), = system_answers(environment, WORD)
        state = (first, ENTRY in named, WORD in (claimed(environment) or ()))
        if not seen or seen[-1] != state:
            seen.append(state)
            say(f'  Word documents: start {first}, entry named {state[1]}, entry claims {state[2]}')
        if os.path.exists(f'{RUN}/did-{what}'):
            status = open(f'{RUN}/did-{what}').read().strip()
            assert status == '0', f'{what} failed: see {what}.log'
            if (what == 'install') == (first == WRITER) and state[1] == state[2] == (what == 'remove'):
                return seen
        time.sleep(.3)
    raise AssertionError(f'{what} did not settle: {seen}')


def question(file, app='LumenOpen'):
    return until(lambda: window(app), f'the question about {file}', 20)


def trace():
    """What the compositor has sent the question that is on screen: see the opener the test starts."""
    written = sorted(glob.glob(f'{RUN}/opener-*.trace'), key=os.path.getmtime)
    if not written:
        return ''
    with open(written[-1], encoding='utf-8', errors='replace') as file:
        return file.read()


def answer(key, *more):
    """Answer the question by keyboard, once: the first key has to be the answer, as for a person who
    presses Return the moment the window is there. A key that is not taken is written down with what
    reached the program, which tells a key the session never delivered from one the question ignored."""
    before = len(trace())
    keys('LumenOpen', '-k', key, *[part for other in more for part in ('-k', other)])
    try:
        until(lambda: not window('LumenOpen'), 'the question to close', 6)
    except AssertionError:
        since = trace()[before:]
        seen = {event: len(re.findall(rf'wl_keyboard#\d+\.{event}\(', since))
                for event in ('enter', 'leave', 'keymap', 'key')}
        presses = len(re.findall(r'wl_keyboard#\d+\.key\(\d+, \d+, \d+, 1\)', since))
        active = subprocess.run(['wlrctl', 'toplevel', 'find', 'app_id:LumenOpen', 'state:active']).returncode == 0
        subprocess.run(['grim', f'{RUN}/lost-key-{key}.png'])
        raise AssertionError(
            f'The question did not take {key}. It was {"" if active else "not "}the active window, and the session '
            f'sent it {seen["key"]} key events ({presses} of them a key going down), {seen["keymap"]} keymaps, '
            f'{seen["enter"]} keyboard arrivals and {seen["leave"]} departures. Windows: {toplevels()}')


def asked_store():
    try:
        with open(f'{RUN}/store-asked') as file:
            return file.read().splitlines()
    except OSError:
        return []


def office_windows():
    return [found for found in toplevels() if 'LibreOffice' in found[1]]


def office_running():
    return office_windows() or subprocess.run(['pgrep', '-x', 'soffice.bin'], capture_output=True).returncode == 0


def writer_shows(name, how):
    found = until(lambda: writer(name), f'{name} in Writer from {how}', 90)
    assert not window('LumenOpen'), f'A question came up with Writer installed ({how})'
    say(f'{name} opened in Writer from {how}: {found}')
    # Its greeting at the first start is in the way of the document.
    time.sleep(3)
    for _app, title in office_windows():
        if name not in title:
            subprocess.run(['wlrctl', 'toplevel', 'close', f'title:{title}'])
    until(lambda: all(name in title for _app, title in office_windows()), 'only the document to be left', 15)


def close_writer():
    """Close the document's window, as its close button does. With no other document, LibreOffice ends."""
    for _app, title in office_windows():
        subprocess.run(['wlrctl', 'toplevel', 'close', f'title:{title}'])
    try:
        until(lambda: not office_running(), 'Writer to quit', 20)
    except AssertionError:
        say('Writer did not quit when its window was closed. It was ended, with what it remembered')
        subprocess.run(['pkill', '-x', 'soffice.bin'])
        until(lambda: not office_running(), 'Writer to end', 15)
        shutil.rmtree(f'{HOME}/.config/libreoffice', ignore_errors=True)
        for lock in os.listdir(DOWNLOADS):
            if lock.startswith('.~lock.'):
                os.unlink(f'{DOWNLOADS}/{lock}')
    time.sleep(1)


def main():
    session = sign_in()
    shell = shell_environment()
    folder = shell['LUMEN_OPEN_CLAIMS']
    # The session lists the entry's folder last, so every real app is found first.
    assert shell['XDG_DATA_DIRS'].split(':')[-1] == folder and folder.startswith(f'{RUN}/'), shell['XDG_DATA_DIRS']
    kinds = until(lambda: claimed(shell), 'the shell to have the entry written', 30)
    say(f'{len(kinds)} kinds claimed: {" ".join(kinds)}')
    assert WORD in kinds and SHEET in kinds and OLD_WORD in kinds
    # Every kind it names is one where a program is now sent to it, and none
    # is a kind an app on the computer names: those keep the answer they had.
    without = dict(shell, XDG_DATA_DIRS=shell['XDG_DATA_DIRS'].rsplit(':', 1)[0])
    for kind, (first, _named), (before, _others), exactly in zip(
            kinds, system_answers(shell, *kinds), system_answers(without, *kinds), named_exactly(without, *kinds)):
        assert first == ENTRY, f'{kind} is claimed and still starts {first}'
        assert not exactly, f'{kind} is claimed though {exactly} opens it'
        say(f'  {kind}: was {before}')
    common = ['text/plain', 'text/markdown', 'application/pdf', 'image/png', 'image/jpeg', 'audio/mpeg', 'video/mp4',
              'application/zip', 'inode/directory', 'text/html', 'text/calendar', 'text/vcard', 'message/rfc822',
              'x-scheme-handler/https', 'x-scheme-handler/mailto']
    for kind, with_entry, as_before in zip(common, system_answers(shell, *common), system_answers(without, *common)):
        say(f'  {kind}: {as_before[0]}{" (claimed)" if kind in kinds else ""}')
        if kind not in kinds:
            assert with_entry == as_before and ENTRY not in with_entry[1], (kind, with_entry, as_before)
    for kind in ('text/plain', 'application/zip', 'inode/directory'):
        assert kind not in kinds, kind
    say(f'{len(kinds)} kinds are claimed by the hidden entry, none of them a kind an installed app opens', True)

    # It is no app: All Apps and search read the shell's catalog.
    listed = run('/usr/bin/python3', '-B', '-c', f'''import sys
sys.path.insert(0, "{ROOT}/desktop")
from catalog import Catalog
catalog = Catalog()
assert len(catalog.apps) > 5, catalog.apps
found = [key for words in ("find", "find an app", "open", "app", "store", "lumen-open") for key in catalog.search(words)]
assert "{ENTRY}" not in catalog.apps and "{ENTRY}" not in found, (catalog.apps.keys(), found)
print(len(catalog.apps))''', env=shell).split()[-1]
    say(f'All Apps lists {listed} apps and search finds none of them under the entry’s words', True)

    # What Find an App would start. The Store's own part is in open/ui-test and open/running-test.
    with open(f'{RUN}/store', 'w') as script:
        script.write(f'#!/bin/sh\nprintf "%s\\n" "$@" >{RUN}/store-asked\n')
    os.chmod(f'{RUN}/store', 0o755)
    # A container cannot give Firefox the sandboxes it makes for its page processes.
    # The packaged opener, with what the compositor sends it written down for a key that goes missing.
    with open(f'{RUN}/opener', 'w') as script:
        script.write(f'#!/bin/sh\nWAYLAND_DEBUG=1 exec {OPENER_APP} "$@" 2>>{RUN}/opener-$$.trace\n')
    os.chmod(f'{RUN}/opener', 0o755)
    apps = dict(shell, LUMEN_OPEN_APP=f'{RUN}/opener',
                LUMEN_OPEN_STORE=f'{RUN}/store', MOZ_DISABLE_CONTENT_SANDBOX='1', MOZ_DISABLE_GMP_SANDBOX='1',
                MOZ_DISABLE_RDD_SANDBOX='1', MOZ_DISABLE_SOCKET_PROCESS_SANDBOX='1', MOZ_DISABLE_UTILITY_SANDBOX='1')
    mail = serve_webmail()
    # A computer has a keyboard from before anyone signs in. This session has none until a key is typed,
    # and a window that opened before then hears only the key coming up. So one keyboard stays for the
    # whole test, as on a real seat, and types nothing.
    keyboard = subprocess.Popen(['wtype', '-s', '86400000', '-k', 'Escape'])
    firefox = Firefox(apps)
    say(f'{firefox.version} is running', True)
    try:
        firefox.call('WebDriver:Navigate', {'url': mail})
        until(lambda: window('firefox'), 'the Firefox window', 30)

        # The attachment is downloaded and clicked in the downloads list.
        firefox.click_link('budget')
        until(lambda: os.path.exists(f'{DOWNLOADS}/Budget.docx') and not os.path.exists(f'{DOWNLOADS}/Budget.docx.part'),
              'Budget.docx in Downloads', 30)
        firefox.downloads()
        shot('1-firefox-downloads-list')
        firefox.click_download('Budget.docx')
        question('Budget.docx')
        shot('2-firefox-no-app-opens-this-yet')
        # Escape cancels: nothing opens and the Store is not asked.
        answer('Escape')
        assert not asked_store()
        # Return pressed at once is Find an App, which only shows the Store.
        firefox.click_download('Budget.docx')
        question('Budget.docx')
        answer('Return')
        until(asked_store, 'the Store to be asked', 10)
        assert asked_store() == ['-OpensKind', WORD, '-KindName', 'Word documents', '-ForFile',
                                 f'{DOWNLOADS}/Budget.docx'], asked_store()
        os.unlink(f'{RUN}/store-asked')
        say('Firefox: a click on Budget.docx in the downloads list reached the question, and Find an App the Store',
            True)

        # Its dialog for a file it is told to ask about names the same way in.
        firefox.itself('Services.prefs.setBoolPref("browser.download.always_ask_before_handling_new_types", true);')
        firefox.click_link('plan')
        told = until(lambda: (firefox.dialog() or {}).get('ready') and firefox.dialog(), 'Firefox to ask about Plan.xlsx',
                     30)
        say(f'Firefox asks: {told}')
        shot('3-firefox-open-with-dialog')
        assert told['file'] == 'Plan.xlsx' and told['list'] and told['chosen'].startswith('Find an App'), told
        firefox.dialog('open')
        question('Plan.xlsx')
        shot('4-firefox-open-with-question')
        answer('Escape')
        assert not asked_store()
        say(f'Firefox: its dialog offered “{told["open"]} {told["chosen"]}” for Plan.xlsx, and that reached the '
            'question', True)

        # A GTK app: a double click on the document in Thunar. Its window fills
        # the screen first, so that the place of the first file is known.
        thunar = subprocess.Popen(['thunar', DOWNLOADS], env=apps, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        until(lambda: window('thunar'), 'the Thunar window', 30)
        assert sorted(os.listdir(DOWNLOADS))[0] == 'Budget.docx', os.listdir(DOWNLOADS)
        subprocess.run(['wlrctl', 'toplevel', 'fullscreen', 'app_id:thunar'], check=True)
        time.sleep(2)
        pointer(238, 108)
        shot('5-thunar-document-chosen')
        pointer(238, 108, clicks=2)
        question('Budget.docx')
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'app_id:LumenOpen'])
        shot('5-thunar-no-app-opens-this-yet')
        answer('Escape')
        thunar.terminate()
        say('Thunar: a double click on Budget.docx reached the question', True)
        # The call a GTK app makes for a file it does not show itself.
        subprocess.run(['gio', 'open', f'{DOWNLOADS}/Budget.docx'], env=apps, check=True, timeout=20)
        question('Budget.docx')
        answer('Escape')
        assert not asked_store()
        say('gio open reached the question', True)

        # The real Writer is installed. It is the answer from then on, and the entry lets go of its kinds.
        seen = ask_root('install', shell, 420)
        assert seen[0] == (ENTRY, True, True) and seen[-1] == (WRITER, False, False), seen
        assert all(first in (ENTRY, WRITER) for first, _named, _claims in seen), seen
        after = claimed(shell)
        (first, named), (sheet, _others) = system_answers(shell, WORD, SHEET)
        assert first == WRITER and ENTRY not in named and WORD not in after and OLD_WORD not in after
        assert sheet == ENTRY and SHEET in after, 'Spreadsheets still have no app'
        say(f'Writer installed. Word documents: {" → ".join(state[0] for state in seen)}. '
            f'The entry went from {len(kinds)} kinds to {len(after)}', True)

        firefox.click_download('Budget.docx')
        writer_shows('Budget.docx', 'Firefox')
        shot('6-firefox-opens-in-writer')
        close_writer()
        # Firefox's dialog, for a kind it has not met: Writer, and no trace of the entry.
        firefox.click_link('letter')
        told = until(lambda: (firefox.dialog() or {}).get('ready') and firefox.dialog(), 'Firefox to ask about Letter.doc',
                     30)
        say(f'Firefox asks: {told}')
        shot('7-firefox-open-with-dialog-writer')
        assert 'Writer' in told['chosen'] and not any('Find an App' in choice for choice in told['choices']), told
        firefox.dialog('cancel')
        # The dock's recent items and Files.
        subprocess.run([f'{ROOT}/bin/lumen-open', '--', f'{DOWNLOADS}/Budget.docx'], env=apps, check=True, timeout=30)
        writer_shows('Budget.docx', 'the dock’s opener')
        close_writer()
        subprocess.Popen(['lumen-files', '--select', f'{DOWNLOADS}/Budget.docx'], env=apps,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        until(lambda: window('LumenFiles'), 'the Files window', 30)
        time.sleep(2)
        keys('LumenFiles', '-k', 'Return')
        writer_shows('Budget.docx', 'Files')
        shot('8-files-opens-in-writer')
        close_writer()
        subprocess.run(['pkill', '-x', 'LumenFiles'])
        say('With Writer installed, Budget.docx opened in it from Firefox, the dock’s opener and Files, with no '
            f'question, and Firefox’s dialog for Letter.doc offered {told["choices"]}', True)

        # Writer is removed again: the kind returns to the entry, and the question is back.
        seen = ask_root('remove', shell, 300)
        assert seen[0] == (WRITER, False, False) and seen[-1] == (ENTRY, True, True), seen
        assert sorted(claimed(shell)) == sorted(kinds), 'The entry is not as it was before the install'
        say(f'Writer removed. Word documents: {" → ".join(state[0] for state in seen)}', True)
        firefox.click_download('Budget.docx')
        question('Budget.docx')
        shot('9-firefox-question-again')
        answer('Escape')
        say('Firefox: the question is back for Budget.docx', True)
    except Exception:
        # The screen as it was, before anything is closed.
        subprocess.run(['grim', f'{RUN}/failed.png'])
        raise
    finally:
        keyboard.kill()
        firefox.quit()
        subprocess.run(['pkill', '-x', 'soffice.bin'])
        try:
            os.killpg(session.pid, signal.SIGTERM)
        except OSError:
            pass
    open(f'{RUN}/passed', 'w').close()


if __name__ == '__main__':
    try:
        main()
    except Exception:
        traceback.print_exc(file=STEPS)
    finally:
        subprocess.run(['labwc', '-e'])
