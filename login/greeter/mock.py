# SPDX-License-Identifier: GPL-2.0-or-later
import io
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import time

from PIL import Image, ImageChops, ImageOps, ImageStat

home = Path.home()
path = str(home / 'peer')
os.environ['GREETD_SOCK'] = path
program = Path(os.environ['ROOT']) / 'opt/LumenGreeter.app/LumenGreeter'


def submit(value):
    time.sleep(.4)
    subprocess.run(['wtype', '-s', '150', '-d', '50', value, '-s', '150', '-k', 'Return'], check=True)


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
    for case in ("invalid", "normal", "preview", "single"):
        invalid = case == "invalid"
        # With several accounts nothing is chosen. The only account is offered.
        accounts(*(['fixture'] if case == "single" else ['fixture', 'other']))
        app = subprocess.Popen([program, '-GSBackend', 'libgnustep-wayland',
                                '-GSTheme', os.environ['ROOT'] + '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES'])
        conn, _ = server.accept()
        conn.settimeout(5)
        with conn, conn.makefile('rb') as stream:
            if case == "single":
                # Return alone continues with the one account, then its password.
                submit('')
                assert request('create_session') == {'username': 'fixture'}
                reply('auth_message', auth_message_type='secret', auth_message='Password')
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
                subprocess.run(['wtype','-s','150','-d','40','fixture','-s','150'], check=True)
                # Two headless 1280×720 outputs. Pick the primary session
                # field with the pointer, then press Down twice to verify the
                # retired third option is absent and Preview stays selected.
                subprocess.run(['wlrctl', 'pointer', 'move', '-4000', '-4000'], check=True)
                subprocess.run(['wlrctl','pointer','move','660','368'],check=True)
                subprocess.run(['wlrctl','pointer','click'],check=True)
                time.sleep(.4)
                subprocess.run(['wtype','-s','150','-k','Down','-k','Down','-k','Return','-s','200','-k','Return'],check=True)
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
print('Verified greeter framing, Escape, rejection, retry, prompts, the single account, normal and preview session handoff')
