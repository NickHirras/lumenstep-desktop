# SPDX-License-Identifier: GPL-2.0-or-later
"""Run only inside packet-test. Exercise delivery to a real UDP socket."""
import json
from pathlib import Path
import signal
import socket
import struct
import subprocess
import time

assert Path('/run/.containerenv').exists() and set(name for _, name in socket.if_nameindex()) == {'lo', 'cable', 'phone'}
service = '/usr/lib/lumenstep/firewall/service.py'


def change(op, **fields):
    result = subprocess.run([service, json.dumps(dict(op=op, **fields))], stdout=subprocess.PIPE, text=True)
    state = json.loads(result.stdout)
    assert result.returncode == 0 and not state.get('error'), state
    return state


def mac(name):
    return bytes.fromhex(Path('/sys/class/net', name, 'address').read_text().strip().replace(':', ''))


def checksum(data):
    if len(data) % 2:
        data += b'\x00'
    total = sum(value for value, in struct.iter_unpack('!H', data))
    while total > 65535:
        total = (total & 65535) + (total >> 16)
    return struct.pack('!H', (65535 - total) or 65535)


def ipv6_delivery():
    # IPv6 requires the UDP checksum over both addresses and the transport header.
    addresses = socket.inet_pton(socket.AF_INET6, '2001:db8::2') + socket.inet_pton(socket.AF_INET6, '2001:db8::1')
    payload = b'local test'
    body = struct.pack('!4H', 5050, 3001, 8 + len(payload), 0) + payload
    digest = checksum(addresses + struct.pack('!II', len(body), 17) + body)
    packet = struct.pack('!IHBB', 6 << 28, len(body), 17, 64) + addresses + body[:6] + digest + payload
    with socket.socket(socket.AF_INET6, socket.SOCK_DGRAM) as receiver:
        receiver.bind(('2001:db8::1', 3001))
        receiver.settimeout(.3)
        phone.send(mac('cable') + mac('phone') + b'\x86\xdd' + packet)
        try:
            return receiver.recv(64) == payload
        except TimeoutError:
            return False


def delivered(peer='192.0.2.2', source=5050, ttl=64):
    payload = b'website preview'
    body = struct.pack('!4H', source, 3000, 8 + len(payload), 0) + payload
    header = struct.pack('!BBHHHBBH4s4s', 0x45, 0, 20 + len(body), 0, 0, ttl, 17, 0,
                         socket.inet_aton(peer), socket.inet_aton('192.0.2.1'))
    header = header[:10] + checksum(header) + header[12:]
    phone.send(mac('cable') + mac('phone') + b'\x08\x00' + header + body)
    try:
        return listener.recv(128) == payload
    except TimeoutError:
        return False


with socket.socket(socket.AF_PACKET, socket.SOCK_RAW) as phone, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as listener:
    phone.bind(('phone', 0))
    listener.bind(('192.0.2.1', 3000))
    listener.settimeout(.3)
    assert delivered() and ipv6_delivery(), 'fixture failed before protection'
    import sys
    sys.path.insert(0, '/source/firewall')
    import leases
    leases.exercise(delivered)
    daemon = subprocess.Popen([service, '--daemon'])
    for _ in range(100):
        if Path('/run/lumenstep-firewall/status.json').exists():
            break
        assert daemon.poll() is None
        time.sleep(.05)
    assert not change('status')['enabled']
    state = change('enable')
    assert state['enabled'] and state['pending'] and not delivered()
    change('confirm', id=state['pendingId'])
    assert not ipv6_delivery()
    state = change('add', action='allow', direction='in', proto='udp', port=3001,
                   scope='all', peer='2001:db8::2', minutes=1)
    assert ipv6_delivery()
    change('remove', id=state['rules'][0]['id'])
    assert not ipv6_delivery()
    print('IPv6 default, allow and revoke passed', flush=True)
    assert not delivered(source=5353, ttl=255)
    listener.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton('192.0.2.1'))
    listener.sendto(b'local discovery fixture', ('224.0.0.251', 5353))
    assert delivered(source=5353, ttl=255)
    assert not delivered(source=5353, ttl=254)
    time.sleep(5)
    assert not delivered(source=5353, ttl=255)
    print('link-local discovery window passed', flush=True)
    state = change('add', action='allow', direction='in', proto='udp', port=3000,
                   scope='all', peer='192.0.2.2', minutes=1, label='Test')
    assert delivered() and not delivered('192.0.2.3')
    state = change('remove', id=state['rules'][0]['id'])
    assert not delivered()
    assert not state['pending']
    change('add', action='allow', direction='in', proto='udp', port=3000,
           scope='all', peer='192.0.2.2', minutes=1, label='Test')
    assert delivered()
    outgoing = dict(direction='out', port=8080, proto='udp', scope='all', minutes=0)
    state = change('add', action='block', peer='any', **outgoing)
    change('undo', id=state['pendingId'])
    state = change('add', action='block', peer='any', **outgoing)
    change('confirm', id=state['pendingId'])

    def send(peer):
        try:
            listener.sendto(b'local test', (peer, 8080))
            return True
        except PermissionError:
            return False
    assert not send('192.0.2.2')
    change('add', action='allow', peer='192.0.2.2', **outgoing)
    assert send('192.0.2.2') and not send('192.0.2.3')
    assert delivered()
    print('outbound block and exception passed', flush=True)
    daemon.send_signal(signal.SIGSTOP)
    # The exception must time out even if the userspace service is suspended.
    until = time.monotonic() + 67
    while delivered():
        assert time.monotonic() < until, 'temporary rule did not expire'
        time.sleep(1)
    print('kernel expiry passed', flush=True)
    daemon.send_signal(signal.SIGCONT)
    change('disable')
    daemon.terminate()
    daemon.wait(timeout=5)
    assert delivered('192.0.2.3')
    print('UDP delivery, peer restriction, removal, undo and disable passed')
