# SPDX-License-Identifier: GPL-2.0-or-later
import fcntl
import io
import json
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import termios
import time

from PIL import Image, ImageChops, ImageOps, ImageStat

# Only a greeter that hangs waits this long. A busy build machine is slow too.
PATIENCE = 20
# The session behind the profile's reader (login/greeter/session).
SESSION = ['/usr/lib/lumenstep/greeter/session', '/usr/bin/lumenstep-session']
home = Path.home()
path = str(home / 'peer')
os.environ['GREETD_SOCK'] = path
os.environ['LUMEN_GREETER_DIR'] = str(home)
program = Path(os.environ['ROOT']) / 'opt/LumenGreeter.app/LumenGreeter'


def submit(value):
    subprocess.run(['wtype', '-s', '150', '-d', '50', value, '-s', '150', '-k', 'Return'], check=True)


def keys(*names):
    """Press keys in turn. `<Tab` steps backward."""
    for name in names:
        held = ['-M', 'shift', '-k', 'Tab', '-m', 'shift'] if name == '<Tab' else ['-k', name]
        subprocess.run(['wtype', '-s', '150', *held, '-s', '150'], check=True)


def answered():
    """The greeter has taken the power helper's result, as it checks and acts at once."""
    return not Path(f'/proc/{app.pid}/task/{app.pid}/children').read_text()


def screen():
    return subprocess.check_output(['grim', '-s', '.5', '-t', 'ppm', '-'])


def request(kind):
    length, = struct.unpack('=I', stream.read(4))
    msg = json.loads(stream.read(length))
    assert msg.pop('type') == kind
    return msg


def reply(kind, **args):
    data = json.dumps(dict(type=kind, **args)).encode()
    header = struct.pack('=I', len(data))
    conn.sendall(header[:2])
    time.sleep(.15)
    conn.sendall(header[2:] + data)
    # The greeter reads and acts on a reply in one step, and only then looks at
    # the keyboard. Once it has read this one, its next field takes the keys.
    wait_for(lambda: not struct.unpack('i', fcntl.ioctl(conn, termios.TIOCOUTQ, bytes(4)))[0])


def accounts(*names):
    """Give the disposable container exactly these local accounts."""
    assert os.path.exists('/run/.containerenv')
    kept = [line for line in Path('/etc/passwd').read_text().splitlines()
            if not 1000 <= int(line.split(':')[2]) < 65534]
    kept += [f'{name}:x:{1000 + index}:{1000 + index}::/home/{name}:/bin/bash' for index, name in enumerate(names)]
    Path('/etc/passwd').write_text('\n'.join(kept) + '\n')


def quiet():
    """Nothing more is asked of the system until someone presses a key."""
    time.sleep(1)
    assert not select.select([conn], [], [], 0)[0], 'asked again without a key press'


def shown():
    """The words on the sign-in card, enlarged and in grey so the small coloured ones read."""
    words = ''
    for output in ('HEADLESS-1', 'HEADLESS-2'):
        data = subprocess.check_output(['grim', '-o', output, '-s', '1', '-t', 'ppm', '-'])
        screen = Image.open(io.BytesIO(data))
        x, y = screen.width // 2, screen.height // 2
        card = screen.crop((x - 230, y - 160, x + 230, y + 160))
        card = card.resize((card.width * 2, card.height * 2), Image.LANCZOS)
        ImageOps.autocontrast(ImageOps.grayscale(card)).save(home / 'shown.png')
        words += subprocess.run(['tesseract', str(home / 'shown.png'), '-', '--psm', '11'],
                                capture_output=True, text=True, check=True).stdout
    return ' '.join(words.split())


def wait_for(done):
    end = time.monotonic() + PATIENCE
    while not done():
        assert time.monotonic() < end
        time.sleep(.05)


# Stand in for logind: note each request and allow it.
power = home / 'power'
helper = Path('/usr/lib/lumenstep/greeter/power.py')
assert os.path.exists('/run/.containerenv')
helper.parent.mkdir(parents=True, exist_ok=True)
helper.write_text(f'import sys\nopen({str(power)!r}, "a").write(" ".join(sys.argv[1:]) + "\\n")\n')
# The sentence the system sends in place of a question while an account waits.
notice = Path('/src/protection/notice').read_text()
waits = Path('/usr/lib/lumenstep/protection/notice')
waits.parent.mkdir(parents=True, exist_ok=True)
waits.write_text(notice)

# Before any client paints, the compositor must cover both outputs with
# the same centered, cropped landscape, including after a scale change.
assert 'LUMEN_GREETER_BACKGROUND' not in os.environ
dusk = Image.open(program.parent / 'Resources/Dusk.png').convert('RGB')
for scale in ('2', '1'):
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-2', '--scale', scale], check=True)
    for output in ('HEADLESS-1', 'HEADLESS-2'):
        data = subprocess.check_output(['grim', '-o', output, '-s', '1', '-t', 'ppm', '-'])
        actual = Image.open(io.BytesIO(data))
        expected = ImageOps.fit(dusk, actual.size)
        diff = ImageStat.Stat(ImageChops.difference(actual, expected))
        assert max(diff.mean) < 3, (output, scale, diff.mean)

subprocess.Popen(['/opt/lumen/gpbs', '--no-fork'])
with socket.socket(socket.AF_UNIX) as server:
    server.bind(path)
    server.listen()
    bare = screen()
    server.settimeout(PATIENCE)
    for case in ("invalid", "normal", "preview", "single", "blank", "finger", "wait", "pick"):
        invalid = case == "invalid"
        # With several accounts nothing is chosen. The only account needs no choice.
        accounts(*(['fixture'] if case in ("single", "blank", "finger", "wait") else ['fixture', 'other']))
        wait_for(lambda: screen() == bare)
        app = subprocess.Popen([program, '-GSBackend', 'libgnustep-wayland',
                                '-GSTheme', os.environ['ROOT'] + '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES'])
        conn, _ = server.accept()
        conn.settimeout(PATIENCE)
        # It connects before its window is on screen. Keys pressed until then
        # go nowhere, so a slow start would lose the first letters.
        wait_for(lambda: screen() != bare)
        with conn, conn.makefile('rb') as stream:
            if case == "single":
                # The one account opens on its password without a key press.
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                submit('')  # An empty password stays local.
                # Restart is available here too, with its usual second click.
                keys('Tab', 'Tab', 'Tab', 'space')
                wait_for(lambda: power.exists() and power.read_text() == 'Reboot check\n')
                wait_for(answered)
                keys('space')
                wait_for(lambda: power.read_text() == 'Reboot check\nReboot alone\n')
                wait_for(answered)
                # A failure asks for the password again, not the username.
                keys('<Tab', '<Tab', '<Tab')
                submit('wrong')
                assert request('post_auth_message_response')['response'] == 'wrong'
                reply('error', error_type='auth_error', description='failed')
                request('cancel_session')
                reply('success')
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                # Back from a later step returns to the password. Back from the
                # password opens the username, ready to be replaced.
                submit('sample')
                assert request('post_auth_message_response')['response'] == 'sample'
                reply('auth_message', auth_message_type='visible', auth_message='Code')
                keys('Escape')
                request('cancel_session')
                reply('success')
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                keys('Escape')
                request('cancel_session')
                reply('success')
                submit('remote')
                assert request('create_session') == {'username': 'remote'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                submit('sample')
                assert request('post_auth_message_response')['response'] == 'sample'
                reply('success')
                assert request('start_session')['cmd'] == SESSION
                reply('success')
                assert app.wait(PATIENCE) == 0
                continue
            if case in ("blank", "finger"):
                # Without a question to answer, nobody is signed in and no reader
                # starts until someone continues from the username.
                first = (('success', {}) if case == "blank" else
                         ('auth_message', dict(auth_message_type='info', auth_message='Place your finger on the reader')))
                assert request('create_session') == {'username': 'fixture'}
                reply(first[0], **first[1])
                request('cancel_session')
                reply('success')
                time.sleep(1)
                assert not select.select([conn], [], [], 0)[0], 'signed in without a key press'
                submit('')
                assert request('create_session') == {'username': 'fixture'}
                reply(first[0], **first[1])
                if case == "finger":
                    assert request('post_auth_message_response').get('response') is None
                    reply('success')
                assert request('start_session')['cmd'] == SESSION
                reply('success')
                assert app.wait(PATIENCE) == 0
                continue
            if case == "wait":
                # After too many wrong passwords the system answers with its
                # sentence about waiting where the question would be. It stays
                # up, nothing asks again by itself, and a password typed out of
                # habit reaches no field.
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                submit('wrong')
                assert request('post_auth_message_response')['response'] == 'wrong'
                reply('error', error_type='auth_error', description='failed')
                request('cancel_session')
                reply('success')
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='info', auth_message=notice)
                request('cancel_session')
                reply('success')
                quiet()
                assert notice.strip() in shown() and 'Sign-in failed' not in shown(), shown()
                subprocess.run(['wtype', '-s', '150', '-d', '50', 'habit', '-s', '150'], check=True)
                assert 'habit' not in shown(), shown()
                # Continue asks again. Still waiting, the sentence is the reason given.
                keys('Return')
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='info', auth_message=notice)
                assert request('post_auth_message_response').get('response') is None
                reply('error', error_type='auth_error', description='failed')
                request('cancel_session')
                reply('success')
                quiet()
                assert notice.strip() in shown() and 'Sign-in failed' not in shown(), shown()
                # The wait over, Continue brings the password back.
                keys('Return')
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                time.sleep(.4)
                assert notice.strip() not in shown(), shown()
                submit('sample')
                assert request('post_auth_message_response')['response'] == 'sample'
                reply('success')
                assert request('start_session')['cmd'] == SESSION
                reply('success')
                assert app.wait(PATIENCE) == 0
                continue
            if case == "pick":
                # Down lists the local accounts under the username. Return picks
                # one, and a second Return continues with it.
                keys('Down', 'Down', 'Return', 'Return')
                assert request('create_session') == {'username': 'other'}
                reply('auth_message', auth_message_type='secret', auth_message='Password')
                # The keyboard menu stays available at the password, one stop
                # back, and returns to the field with its text selected.
                subprocess.run(['wtype', '-d', '50', 'typo'], check=True)
                keys('<Tab', 'space', 'Down', 'Down', 'Down', 'Return')
                assert 'XKB_DEFAULT_LAYOUT=de\n' in (home / 'environment').read_text()
                submit('sample')
                assert request('post_auth_message_response')['response'] == 'sample'
                reply('success')
                assert request('start_session')['cmd'] == SESSION
                reply('success')
                assert app.wait(PATIENCE) == 0
                continue
            if not invalid:
                submit('')  # Empty usernames must stay local.
            if case == "preview":
                subprocess.run(['wtype', '-s', '150', '-d', '40', 'fixture', '-s', '150'], check=True)
                # Keyboard and Session are the two stops before the username.
                # Tab passes over a menu without opening it. A second Down
                # stays on Preview, the last of the two sessions.
                keys('<Tab', '<Tab', 'space', 'Down', 'Down', 'Return', 'Return')
                assert request('create_session') == {'username': 'fixture'}
                reply('success')
                cmd = request('start_session')['cmd']
                assert cmd == [*SESSION, '--preview'], cmd
                reply('success')
                assert app.wait(PATIENCE) == 0
                continue
            submit('fixture')
            assert request('create_session') == {'username': 'fixture'}
            if invalid:
                conn.sendall(struct.pack('=I', 65537))
                assert app.wait(PATIENCE) == 1
                continue
            reply('auth_message', auth_message_type='secret', auth_message='Password')
            subprocess.run(['wtype', '-s', '150', '-d', '50', 'discard', '-s', '150', '-k', 'Escape'], check=True)
            request('cancel_session')
            reply('success')
            submit('')
            assert request('create_session') == {'username': 'fixture'}
            reply('auth_message', auth_message_type='secret', auth_message='Password: ')
            submit('wrong')
            assert request('post_auth_message_response')['response'] == 'wrong'
            reply('error', error_type='auth_error', description='failed')
            request('cancel_session')
            reply('success')
            submit('')
            assert request('create_session') == {'username': 'fixture'}
            reply('auth_message', auth_message_type='info', auth_message='Use your verification code next.')
            assert request('post_auth_message_response').get('response') is None
            for kind, value in [('secret', 'sample'), ('visible', '123456')]:
                reply('auth_message', auth_message_type=kind,
                      auth_message='Password' if kind == 'secret' else
                      'Enter the verification code from your authenticator to finish signing in.')
                submit(value)
                assert request('post_auth_message_response')['response'] == value
            reply('success')
            assert request('start_session')['cmd'] == SESSION
            reply('success')
            assert app.wait(PATIENCE) == 0
(home / 'passed').touch()
print('Verified greeter framing, Escape, rejection, retry, prompts, the single account, an account with nothing to ask, the wait after too many wrong passwords, the account list, the keyboard menu, normal and preview session handoff')
