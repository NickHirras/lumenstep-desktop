# SPDX-License-Identifier: GPL-2.0-or-later
"""Validate firewall policy and compile it into one owned nftables table."""

import hashlib
import ipaddress
import json
import re
import socket
import subprocess
import sys
import time
import uuid
from dataclasses import dataclass
from itertools import groupby


TABLE = "lumenstep_firewall"
MARKER = "LumenStep firewall v1 "
NFT = "/usr/sbin/nft"
NM = "org.freedesktop.NetworkManager"
NM_PATH = "/org/freedesktop/NetworkManager"
PROFILES = ("public", "home", "work")
SCOPES = ("all", "network", "home", "work")
RULE_LIMIT = 128
LEASE_SECONDS = 12
REFRESH_SECONDS = 4
MAX_MINUTES = 1440
INTERFACE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.:-]{0,14}")
ID = re.compile(r"[0-9a-f]{32}")


class FirewallError(Exception):
    """A refusal suitable for the person who requested a change."""


def boot_time():
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def clean_text(value, limit):
    if not isinstance(value, str):
        return ""
    return "".join(char for char in value if char.isprintable())[:limit]


def connection_uuid(value):
    if isinstance(value, str):
        try:
            if str(uuid.UUID(value)) == value:
                return value
        except ValueError:
            pass
    raise FirewallError("Choose a connected network and try again.")


def choice(data, key, choices, default=None):
    value = data.get(key, default)
    if value not in choices:
        raise FirewallError("Check the rule’s " + key + " and try again.")
    return value


def integer(data, key, low, high, default=None):
    value = data.get(key, default)
    if type(value) is not int or not low <= value <= high:
        raise FirewallError("Check the rule’s " + key + " and try again.")
    return value


def rule_fields(data):
    action = choice(data, "action", ("allow", "block"))
    direction = choice(data, "direction", ("in", "out", "forward"))
    proto = choice(data, "proto", ("tcp", "udp"))
    port = integer(data, "port", 1, 65535)
    scope = choice(data, "scope", SCOPES, "all")
    peer = data.get("peer", "any")
    if peer != "any":
        try:
            if not isinstance(peer, str) or len(peer) > 64 or "%" in peer:
                raise ValueError
            if "/" in peer:
                peer = str(ipaddress.ip_network(peer, strict=False))
            else:
                peer = str(ipaddress.ip_address(peer))
        except ValueError:
            raise FirewallError("Enter an IP address, subnet, or any.") from None
    identifier = connection_uuid(data.get("uuid")) if scope == "network" else ""
    label = data.get("label", "")
    if clean_text(label, 80) != label:
        raise FirewallError("Enter a name of up to 80 printable characters.")
    return dict(action=action, direction=direction, proto=proto, port=port,
                peer=peer, scope=scope, uuid=identifier, label=label)


def new_rule(data, now, boot_now):
    rule = rule_fields(data)
    minutes = integer(data, "minutes", 0, MAX_MINUTES, 0)
    seconds = minutes * 60
    return dict(rule, id=uuid.uuid4().hex, expires=now + seconds if seconds else 0,
                deadline=boot_now + seconds if seconds else 0)


def rule_alive(rule, boot_now):
    return not rule["deadline"] or rule["deadline"] > boot_now


def validate_rule(data, temporary=False):
    if not isinstance(data, dict):
        raise FirewallError("A saved firewall rule is unreadable.")
    rule = rule_fields(data)
    identifier = data.get("id")
    if not isinstance(identifier, str) or not ID.fullmatch(identifier):
        raise FirewallError("A saved firewall rule is unreadable.")
    expires = integer(data, "expires", 0, 2**63 - 1, 0)
    deadline = integer(data, "deadline", 0, 2**63 - 1, 0)
    if bool(expires) != temporary or bool(deadline) != temporary:
        raise FirewallError("A saved firewall rule is unreadable.")
    return dict(rule, id=identifier, expires=expires, deadline=deadline)


def validate_config(data, temporary=False):
    if (not isinstance(data, dict) or data.get("version") != 1
            or type(data.get("enabled")) is not bool):
        raise FirewallError("The saved firewall settings are unreadable.")
    source_profiles = data.get("profiles")
    source_rules = data.get("rules")
    if (not isinstance(source_profiles, dict) or len(source_profiles) > 512
            or not isinstance(source_rules, list) or len(source_rules) > RULE_LIMIT):
        raise FirewallError("The saved firewall settings are unreadable.")
    profiles = {}
    for identifier, profile in source_profiles.items():
        if profile not in PROFILES:
            raise FirewallError("A saved network profile is unreadable.")
        profiles[connection_uuid(identifier)] = profile
    rules = []
    for rule in source_rules:
        rules.append(validate_rule(rule, temporary and isinstance(rule, dict)
                                   and bool(rule.get("expires"))))
    if len({rule["id"] for rule in rules}) != len(rules):
        raise FirewallError("The saved firewall rules are unreadable.")
    return dict(version=1, enabled=data["enabled"], profiles=profiles, rules=rules)


@dataclass(frozen=True)
class Network:
    uuid: str
    name: str
    interface: str
    index: int


def connected_networks(objects, excluded=(), interface_index=socket.if_nametoindex):
    """Return an active primary connection and all verified managed links."""
    manager = objects.get(NM_PATH, {}).get(NM, {})
    active = manager.get("ActiveConnections", [])
    primary = manager.get("PrimaryConnection", "/")
    active_iface = NM + ".Connection.Active"
    device_iface = NM + ".Device"
    result = []
    for path in active:
        connection = objects.get(path, {}).get(active_iface, {})
        if connection.get("State") != 2:
            continue
        try:
            identifier = connection_uuid(connection.get("Uuid"))
        except FirewallError:
            continue
        for device_path in connection.get("Devices", []):
            device = objects.get(device_path, {}).get(device_iface, {})
            if (device.get("Managed") is not True or device.get("State") != 100
                    or device.get("ActiveConnection") != path):
                continue
            interface = device.get("IpInterface")
            if not interface or not INTERFACE.fullmatch(interface) or interface in excluded:
                continue
            try:
                index = interface_index(interface)
            except OSError:
                continue
            result.append((path, Network(identifier, clean_text(connection.get("Id"), 120),
                                         interface, index)))
    # A transition can report two profiles for one interface. Such a link is public.
    by_interface = sorted(result, key=lambda entry: entry[1].interface)
    verified = []
    for _, candidates in groupby(by_interface, key=lambda entry: entry[1].interface):
        entries = list(candidates)
        if len(entries) == 1:
            verified.append(entries[0])
    preferred = next((link for path, link in verified if path == primary), None)
    links = [link for _, link in verified]
    if preferred is None and links:
        preferred = links[0]
    return preferred, links


def scope_key(rule):
    scope = rule["scope"]
    if scope == "network":
        return "network_" + rule["uuid"].replace("-", "")
    return scope


def scope_links(rule, config, links):
    if rule["scope"] == "all":
        return links
    if rule["scope"] == "network":
        return [link for link in links if link.uuid == rule["uuid"]]
    return [link for link in links if config["profiles"].get(link.uuid) == rule["scope"]]


def nft_generation(config):
    # The table comment lets the daemon tell its own generations apart safely.
    serialized = json.dumps(config["rules"], sort_keys=True, separators=(",", ":"))
    return MARKER + hashlib.sha256(serialized.encode()).hexdigest()[:20]


def scoped_rules(config):
    return {scope_key(rule): rule for rule in config["rules"] if rule["scope"] != "all"}


def render_scopes(config, links, refresh):
    lines = []
    for key, rule in scoped_rules(config).items():
        if refresh:
            lines.append(f"flush set inet {TABLE} {key}")
        entries = ", ".join(
            f"{link.index} . {json.dumps(link.interface)} timeout {LEASE_SECONDS}s"
            for link in scope_links(rule, config, links)
        )
        if entries:
            lines.append(f"add element inet {TABLE} {key} {{ {entries} }}")
    return "\n".join(lines)


def render_rule(rule):
    direction = rule["direction"]
    interface = "oif" if direction == "out" else "iif"
    address = "saddr" if direction == "in" else "daddr"
    matches = []
    if rule["scope"] != "all":
        matches.append(f"meta {interface} . meta {interface}name @{scope_key(rule)}")
    if rule["peer"] != "any":
        family = "ip6" if ":" in rule["peer"] else "ip"
        matches.append(f"{family} {address} {rule['peer']}")
    port = f"@expires_{rule['id']}" if rule["expires"] else rule["port"]
    matches.append(f"{rule['proto']} dport {port}")
    if rule["action"] == "block":
        matches.append(f"jump denied_{direction}")
    else:
        matches.append("accept")
    return "    " + " ".join(matches)


def render_table(config, links, boot_now, handle=None):
    replace = [] if handle is None else [f"delete table inet handle {handle}"]
    forwarded = [rule for rule in config["rules"] if rule["direction"] == "forward"]
    directions = ("in", "out", "forward") if forwarded else ("in", "out")
    lines = replace + [f"create table inet {TABLE} {{",
                       f'  comment "{nft_generation(config)}"',
                       "  set discoveries { type iface_index . inet_service; flags dynamic,timeout; size 64; timeout 5s; }"]
    for direction in directions:
        lines += [
            f"  counter blocked_{direction} {{}}",
            f"  set recent_{direction} {{ type inet_proto . inet_service; "
            "flags dynamic,timeout; size 32; timeout 60s; }",
            f"  chain denied_{direction} {{",
            f"    meta l4proto {{ tcp, udp }} update @recent_{direction} {{ meta l4proto . th dport }}",
            f"    counter name blocked_{direction} drop",
            "  }",
        ]
    for key in scoped_rules(config):
        lines.append(f"  set {key} {{ type iface_index . ifname; flags timeout; }}")
    for rule in config["rules"]:
        if rule["deadline"]:
            remaining = max(1, rule["deadline"] - boot_now)
            lines.append(f"  set expires_{rule['id']} {{ type inet_service; flags timeout; "
                         f"elements = {{ {rule['port']} timeout {remaining}s }}; }}")
    lines += [
        "  chain host_input {",
        "    type filter hook input priority filter + 10; policy drop;",
        '    iifname "lo" accept',
        "    meta nfproto ipv4 udp sport 67 udp dport 68 accept",
        "    meta nfproto ipv6 udp sport 547 udp dport 546 accept",
        "    ip6 hoplimit 255 icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert } accept",
        "    ip6 saddr fe80::/10 ip6 hoplimit 255 icmpv6 type nd-router-advert accept",
        "    ip6 saddr fe80::/10 ip6 hoplimit 1 icmpv6 type mld-listener-query accept",
        "    ct state invalid counter name blocked_in drop",
    ]
    lines += [render_rule(rule) for rule in config["rules"]
              if rule["direction"] == "in" and rule["action"] == "block"]
    lines += [
        # Require the exception again for both new and ongoing incoming connections.
        # An expired or revoked exception cannot leave a stream open via conntrack.
        # A multicast query can get a unicast response from a different address.
        # Restrict those replies to a recently queried port on the same link.
        "    ip ttl 255 udp sport 5353 meta iif . udp dport @discoveries accept",
        "    ip ttl 255 ip daddr 224.0.0.251 udp sport 5353 udp dport 5353 accept",
        "    ip6 hoplimit 255 ip6 daddr ff02::fb udp sport 5353 udp dport 5353 accept",
        "    ct direction reply ct state established,related accept",
        "    ct state related meta l4proto { icmp, ipv6-icmp } accept",
    ]
    lines += [render_rule(rule) for rule in config["rules"]
              if rule["direction"] == "in" and rule["action"] == "allow"]
    lines += [
        "    jump denied_in",
        "  }",
        "  chain host_output {",
        "    type filter hook output priority filter + 10; policy accept;",
        '    oifname "lo" accept',
        "    meta nfproto ipv4 udp sport 68 udp dport 67 accept",
        "    meta nfproto ipv6 udp sport 546 udp dport 547 accept",
    ]
    # An explicit Allow is an exception to a broader outbound Block.
    lines += [render_rule(rule) for rule in config["rules"]
              if rule["direction"] == "out" and rule["action"] == "allow"]
    lines += [render_rule(rule) for rule in config["rules"]
              if rule["direction"] == "out" and rule["action"] == "block"]
    lines.append("  }")
    if forwarded:
        # The forward hook sees the destination after prerouting DNAT. Other
        # managers still evaluate packets that this chain accepts.
        lines += ["  chain forwarded {",
                  "    type filter hook forward priority filter + 10; policy accept;"]
        for action in ("allow", "block"):
            lines += [render_rule(rule) for rule in forwarded if rule["action"] == action]
        lines.append("  }")
    lines += [
        "  chain discovery_queries {",
        "    type filter hook output priority filter + 11; policy accept;",
        "    ip daddr 224.0.0.251 udp dport 5353 update @discoveries { meta oif . udp sport }",
        "  }",
        "}", render_scopes(config, links, refresh=False),
    ]
    return "\n".join(lines) + "\n"


class Nft:
    def run(self, *args, rules=None):
        try:
            result = subprocess.run([NFT, *args], input=rules, text=True, capture_output=True,
                                    env={"PATH": "/usr/sbin:/usr/bin", "LC_ALL": "C"}, timeout=3)
        except (OSError, subprocess.TimeoutExpired) as error:
            print(f"firewall: {error}", file=sys.stderr)
            raise FirewallError("Couldn’t reach the computer’s firewall. Try again.") from None
        if result.returncode:
            print(f"firewall: {result.stderr.strip()}", file=sys.stderr)
            raise FirewallError("Couldn’t apply the firewall settings. Try again.")
        return result.stdout

    def apply(self, batch):
        if batch.strip():
            self.run("-f", "-", rules=batch)

    def recent_ports(self, direction):
        try:
            document = json.loads(self.run("-j", "-n", "list", "set", "inet", TABLE,
                                           "recent_" + direction))
        except (FirewallError, ValueError):
            return []
        ports = set()
        for item in document.get("nftables", []):
            for element in item.get("set", {}).get("elem", []):
                parts = element.get("elem", {}).get("val", {}).get("concat", [])
                if len(parts) == 2 and parts[0] in (6, 17, "tcp", "udp") and type(parts[1]) is int:
                    protocol = "TCP" if parts[0] in (6, "tcp") else "UDP"
                    ports.add((parts[1], protocol))
        return sorted(ports)[:5]

    def read(self):
        try:
            data = json.loads(self.run("-j", "-t", "list", "ruleset"))["nftables"]
        except (ValueError, KeyError, TypeError):
            raise FirewallError("Couldn’t read the computer’s firewall. Try again.") from None
        return KernelState(data)


class KernelState:
    def __init__(self, data):
        self.table = None
        self.foreign = False
        self.counters = {}
        chains = []
        for item in data:
            table = item.get("table", {})
            if table.get("family") == "inet" and table.get("name") == TABLE:
                self.table = table
            chain = item.get("chain")
            if chain and chain.get("family") in ("ip", "ip6", "inet"):
                chains.append(chain)
            counter = item.get("counter", {})
            if counter.get("family") == "inet" and counter.get("table") == TABLE:
                self.counters[counter["name"]] = counter.get("packets", 0)
        host_hooks = ("input", "output")
        hooks = {(chain["family"], chain["table"]) for chain in chains
                 if chain.get("type") == "filter" and chain.get("hook") in host_hooks
                 and chain.get("table") != TABLE}
        self.foreign = any(
            (chain["family"], chain["table"]) in hooks
            and ((chain.get("policy") == "drop" and chain.get("hook") in host_hooks)
                 or chain["table"] == "firewalld"
                 or chain["name"] in ("ufw-user-input", "ufw-before-input"))
            for chain in chains
        )

    @property
    def owned(self):
        return self.table is not None and self.table.get("comment", "").startswith(MARKER)

    @property
    def handle(self):
        handle = self.table.get("handle") if self.owned else None
        if handle is not None and type(handle) is not int:
            raise FirewallError("Couldn’t identify the computer’s firewall.")
        return handle
