# SPDX-License-Identifier: GPL-2.0-or-later
import io
import json
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import time

from PIL import Image, ImageChops, ImageOps, ImageStat

home = Path.home()
path = str(home / 'peer')
os.environ['GREETD_SOCK'] = path
os.environ['LUMEN_GREETER_DIR'] = str(home)
program = Path(os.environ['ROOT']) / 'opt/LumenGreeter.app/LumenGreeter'


def submit(value):
    time.sleep(.4)
    subprocess.run(['wtype', '-s', '150', '-d', '50', value, '-s', '150', '-k', 'Return'], check=True)


def keys(*names):
    """Press keys in turn. `<Tab` steps backward."""
    for name in names:
        held = ['-M', 'shift', '-k', 'Tab', '-m', 'shift'] if name == '<Tab' else ['-k', name]
        subprocess.run(['wtype', '-s', '150', *held, '-s', '150'], check=True)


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


def accounts(*names):
    """Give the disposable container exactly these local accounts."""
    assert os.path.exists('/run/.containerenv')
    kept = [line for line in Path('/etc/passwd').read_text().splitlines()
            if not 1000 <= int(line.split(':')[2]) < 65534]
    kept += [f'{name}:x:{1000 + index}:{1000 + index}::/home/{name}:/bin/bash' for index, name in enumerate(names)]
    Path('/etc/passwd').write_text('\n'.join(kept) + '\n')


def wait_for(done):
    end = time.monotonic() + 5
    while not done():
        assert time.monotonic() < end
        time.sleep(.05)


# Stand in for logind: note each request and allow it.
power = home / 'power'
helper = Path('/usr/lib/lumenstep/greeter/power.py')
assert os.path.exists('/run/.containerenv')
helper.parent.mkdir(parents=True, exist_ok=True)
helper.write_text(f'import sys\nopen({str(power)!r}, "a").write(" ".join(sys.argv[1:]) + "\\n")\n')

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
    server.settimeout(5)
    for case in ("invalid", "normal", "preview", "single", "blank", "finger", "pick"):
        invalid = case == "invalid"
        # With several accounts nothing is chosen. The only account needs no choice.
        accounts(*(['fixture'] if case in ("single", "blank", "finger") else ['fixture', 'other']))
        app = subprocess.Popen([program, '-GSBackend', 'libgnustep-wayland',
                                '-GSTheme', os.environ['ROOT'] + '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES'])
        conn, _ = server.accept()
        conn.settimeout(5)
        with conn, conn.makefile('rb') as stream:
            if case == "single":
                # The one account opens on its password without a key press.
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                submit('')  # An empty password stays local.
                # Restart is available here too, with its usual second click.
                keys('Tab', 'Tab', 'Tab', 'space')
                wait_for(lambda: power.exists() and power.read_text() == 'Reboot check\n')
                time.sleep(.4)
                keys('space')
                wait_for(lambda: power.read_text() == 'Reboot check\nReboot alone\n')
                time.sleep(.4)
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
                time.sleep(.4)
                keys('Escape')
                request('cancel_session')
                reply('success')
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                time.sleep(.4)
                keys('Escape')
                request('cancel_session')
                reply('success')
                submit('remote')
                assert request('create_session') == {'username': 'remote'}
                reply('auth_message', auth_message_type='secret', auth_message='Password: ')
                submit('sample')
                assert request('post_auth_message_response')['response'] == 'sample'
                reply('success')
                assert request('start_session')['cmd'] == ['/usr/bin/lumenstep-session']
                reply('success')
                assert app.wait(4) == 0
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
                assert request('start_session')['cmd'] == ['/usr/bin/lumenstep-session']
                reply('success')
                assert app.wait(4) == 0
                continue
            if case == "pick":
                # Down lists the local accounts under the username. Return picks
                # one, and a second Return continues with it.
                time.sleep(.4)
                keys('Down', 'Down', 'Return', 'Return')
                assert request('create_session') == {'username': 'other'}
                reply('auth_message', auth_message_type='secret', auth_message='Password')
                time.sleep(.4)
                # The keyboard menu stays available at the password, one stop
                # back, and returns to the field with its text selected.
                subprocess.run(['wtype', '-d', '50', 'typo'], check=True)
                keys('<Tab', 'space', 'Down', 'Down', 'Down', 'Return')
                assert 'XKB_DEFAULT_LAYOUT=de\n' in (home / 'environment').read_text()
                submit('sample')
                assert request('post_auth_message_response')['response'] == 'sample'
                reply('success')
                assert request('start_session')['cmd'] == ['/usr/bin/lumenstep-session']
                reply('success')
                assert app.wait(4) == 0
                continue
            if not invalid:
                submit('')  # Empty usernames must stay local.
            if case == "preview":
                time.sleep(.3)
                subprocess.run(['wtype', '-s', '150', '-d', '40', 'fixture', '-s', '150'], check=True)
                # Keyboard and Session are the two stops before the username.
                # Tab passes over a menu without opening it. A second Down
                # stays on Preview, the last of the two sessions.
                keys('<Tab', '<Tab', 'space', 'Down', 'Down', 'Return', 'Return')
                assert request('create_session') == {'username': 'fixture'}
                reply('success')
                cmd = request('start_session')['cmd']
                assert cmd == ['/usr/bin/lumenstep-session', '--preview'], cmd
                reply('success')
                assert app.wait(4) == 0
                continue
            submit('fixture')
            assert request('create_session') == {'username': 'fixture'}
            if invalid:
                conn.sendall(struct.pack('=I', 65537))
                assert app.wait(4) == 1
                continue
            reply('auth_message', auth_message_type='secret', auth_message='Password')
            time.sleep(.4)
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
            assert request('start_session')['cmd'] == ['/usr/bin/lumenstep-session']
            reply('success')
            assert app.wait(4) == 0
(home / 'passed').touch()
print('Verified greeter framing, Escape, rejection, retry, prompts, the single account, an account with nothing to ask, the account list, the keyboard menu, normal and preview session handoff')
