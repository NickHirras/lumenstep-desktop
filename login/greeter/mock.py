# SPDX-License-Identifier: GPL-2.0-or-later
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import time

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


subprocess.Popen(['/opt/lumen/gpbs', '--no-fork'])
with socket.socket(socket.AF_UNIX) as server:
    server.bind(path)
    server.listen()
    server.settimeout(5)
    for invalid in (True, False):
        app = subprocess.Popen([program, '-GSBackend', 'libgnustep-wayland',
                                '-GSTheme', os.environ['ROOT'] + '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES'])
        conn, _ = server.accept()
        conn.settimeout(5)
        with conn, conn.makefile('rb') as stream:
            if not invalid:
                submit('')  # Empty usernames must stay local.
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
print('Verified greeter framing, Escape, rejection, retry, prompts and session handoff')
