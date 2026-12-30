# SPDX-License-Identifier: GPL-2.0-or-later
"""Route test packets only inside forward-test's offline container."""

from pathlib import Path
import socket
import struct
import subprocess
import tempfile

from engine import TABLE, Network, Nft
from service import CONFIRM_SECONDS, Service


CLIENT4 = "192.0.2.2"
ROUTER4 = "192.0.2.1"
GUEST4 = "198.51.100.2"
OTHER4 = "198.51.100.3"
CLIENT6 = "2001:db8:1::2"
ROUTER6 = "2001:db8:1::1"
GUEST6 = "2001:db8:2::2"
KNOWN = "749db55e-434f-4313-ab3f-0739a67d861b"
UNKNOWN = "749db55e-434f-4313-ab3f-0739a67d861c"


def ip(*arguments):
    subprocess.run(["ip", *arguments], check=True)


def mac(interface):
    return (Path("/sys/class/net") / interface / "address").read_text().strip()


def packed_mac(interface):
    return bytes.fromhex(mac(interface).replace(":", ""))


def setup(nft):
    if not Path("/run/.containerenv").is_file() or socket.if_nameindex() != [(1, "lo")]:
        raise SystemExit("Run this test only through firewall/forward-test.")
    ip("link", "add", "cable", "type", "veth", "peer", "name", "client")
    ip("link", "add", "inside", "type", "veth", "peer", "name", "guest")
    for interface in ("cable", "client", "inside", "guest"):
        ip("link", "set", interface, "up")
    ip("addr", "add", ROUTER4 + "/24", "dev", "cable")
    ip("addr", "add", "198.51.100.1/24", "dev", "inside")
    ip("-6", "addr", "add", ROUTER6 + "/64", "dev", "cable", "nodad")
    ip("-6", "addr", "add", "2001:db8:2::1/64", "dev", "inside", "nodad")
    for address in (GUEST4, OTHER4, GUEST6):
        ip("neigh", "add", address, "lladdr", mac("guest"), "nud", "permanent", "dev", "inside")
    nft.apply(f"""create table inet guest_manager {{
        chain publish {{
            type nat hook prerouting priority dstnat; policy accept;
            ip daddr {ROUTER4} udp dport 3000 dnat ip to {GUEST4}:8080
            ip daddr {ROUTER4} udp dport 3001 dnat ip to {OTHER4}:8080
            ip daddr {ROUTER4} udp dport 3002 dnat ip to {GUEST4}:8081
            ip daddr {ROUTER4} udp dport 3003 dnat ip to {GUEST4}:8082
            ip6 daddr {ROUTER6} udp dport 3000 dnat ip6 to [{GUEST6}]:8080
        }}
        chain host {{
            type filter hook input priority filter + 20; policy accept;
        }}
        chain guests {{
            type filter hook forward priority filter + 20; policy drop;
            udp dport {{ 8080, 8082 }} accept
        }}
    }}""")


def checksum(data):
    data += b"\0" * (len(data) % 2)
    total = sum(value for value, in struct.iter_unpack("!H", data))
    while total > 65535:
        total = (total & 65535) + (total >> 16)
    return struct.pack("!H", (65535 - total) or 65535)


def packet(ipv6, destination_port, source_port, payload):
    udp = struct.pack("!4H", source_port, destination_port, 8 + len(payload), 0) + payload
    if ipv6:
        addresses = socket.inet_pton(socket.AF_INET6, CLIENT6) + socket.inet_pton(socket.AF_INET6, ROUTER6)
        digest = checksum(addresses + struct.pack("!II", len(udp), 17) + udp)
        header = struct.pack("!IHBB", 6 << 28, len(udp), 17, 64) + addresses
        return b"\x86\xdd" + header + udp[:6] + digest + payload
    addresses = socket.inet_aton(CLIENT4) + socket.inet_aton(ROUTER4)
    header = struct.pack("!BBHHHBBH", 0x45, 0, 20 + len(udp), 0, 0, 64, 17, 0) + addresses
    return b"\x08\x00" + header[:10] + checksum(header) + header[12:] + udp


def exercise(nft, root, client, guest):
    client.bind(("client", 0))
    guest.bind(("guest", 0))
    guest.settimeout(0.4)
    ethernet = packed_mac("cable") + packed_mac("client")
    sequence = 0

    def delivered(port=3000, target=GUEST4, target_port=8080):
        nonlocal sequence
        sequence += 1
        payload = f"offline forwarded packet {sequence}".encode()
        ipv6 = ":" in target
        client.send(ethernet + packet(ipv6, port, 5000 + sequence, payload))
        try:
            while not (frame := guest.recv(4096)).endswith(payload):
                pass
        except TimeoutError:
            return False
        family, destination, transport = (socket.AF_INET6, 38, 54) if ipv6 else (socket.AF_INET, 30, 34)
        assert socket.inet_pton(family, target) == frame[destination:transport], frame
        assert struct.unpack_from("!H", frame, transport + 2)[0] == target_port, frame
        return True

    clock = 10
    identifier = KNOWN

    def network(excluded):
        assert not excluded
        link = Network(identifier, "Test network", "cable", socket.if_nametoindex("cable"))
        return link, [link]

    service = Service(root / "run", root / "var", root / "default", nft=nft, network=network,
                      boot_clock=lambda: clock)

    def change(op, **fields):
        state = service.change(request=dict(op=op, **fields))
        assert not state["error"], state
        return state

    def add(action, port=8080, **fields):
        return change("add", direction="forward", proto="udp", action=action, port=port, **fields)

    assert delivered() and delivered(3001, OTHER4) and delivered(target=GUEST6), "fixture before protection"
    state = change("enable")
    change("confirm", id=state["pendingId"])
    assert "hook forward" not in nft.run("list", "table", "inet", TABLE)
    assert delivered() and delivered(target=GUEST6), "host policy changed forwarding"

    state = add("block", scope="network", uuid=KNOWN)
    assert state["pending"] and not delivered() and not delivered(target=GUEST6), state
    assert delivered(3003, target_port=8082), "unmatched forwarding changed"
    assert "Recently blocked forwarded ports: UDP 8080." in service.change()["events"]
    clock += CONFIRM_SECONDS + 1
    assert not service.change()["pending"]
    assert delivered() and delivered(target=GUEST6), "rollback did not restore forwarding"
    print("IPv4 and IPv6 forwarding, translated destination ports and automatic rollback passed", flush=True)

    block = add("block", scope="network", uuid=KNOWN)
    change("confirm", id=block["pendingId"])
    state = add("allow", peer=GUEST4)
    exception = next(rule for rule in state["rules"] if rule["action"] == "allow")
    assert delivered() and not delivered(3001, OTHER4) and not delivered(target=GUEST6)
    removal = change("remove", id=exception["id"])
    assert removal["pending"] and not delivered()
    change("undo", id=removal["pendingId"])
    assert delivered()

    identifier = UNKNOWN
    assert not service.change()["rules"][0]["active"]
    assert delivered(3001, OTHER4) and delivered(target=GUEST6), "scope carried across networks"
    identifier = KNOWN
    assert service.change()["rules"][0]["active"]
    assert not delivered(3001, OTHER4) and not delivered(target=GUEST6)
    print("Forwarded allow precedence, rule removal, undo and incoming network scope passed", flush=True)

    add("allow", port=8081, peer=GUEST4)
    assert not delivered(3002), "LumenStep allow bypassed guest manager"
    change("disable")
    assert delivered(3001, OTHER4) and delivered(target=GUEST6)
    assert not delivered(3002), "turning off LumenStep removed guest manager policy"
    assert "hook forward" in nft.run("list", "table", "inet", "guest_manager")
    print("The guest manager kept published ports and its own forwarding policy", flush=True)


if __name__ == "__main__":
    nft = Nft()
    setup(nft)
    with (tempfile.TemporaryDirectory() as root,
          socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)) as client,
          socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)) as guest):
        exercise(nft, Path(root), client, guest)
