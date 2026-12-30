#!/usr/bin/python3 -IB
# SPDX-License-Identifier: GPL-2.0-or-later
"""System service, authorized command interface, and read-only status snapshot."""

import fcntl
import json
import os
import signal
import socket
import struct
import sys
import tempfile
import time
import uuid
from contextlib import contextmanager
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine import (INTERFACE, NM, PROFILES, REFRESH_SECONDS, RULE_LIMIT, TABLE,
                    FirewallError, Nft, boot_time, connected_networks, connection_uuid,
                    new_rule, nft_generation, render_scopes, render_table, rule_alive,
                    scope_links, validate_config, validate_rule)

RUNTIME = Path("/run/lumenstep-firewall")
PERSISTENT = Path("/var/lib/lumenstep-firewall")
DEFAULT_ON = Path("/etc/lumenstep/firewall-default-on")
CONFIRM_SECONDS = 45
STATE_LIMIT = 512 * 1024
PRE_EVENTS = ("pre-up", "pre-down", "vpn-pre-up", "vpn-pre-down", "down", "vpn-down")
UP_EVENTS = ("up", "vpn-up")


def default_config(enabled):
    return dict(version=1, enabled=enabled, profiles={}, rules=[])


def empty_status(error=""):
    return dict(enabled=False, network="", uuid="", interface="", profile="public",
                rules=[], events=[], pending=False, pendingId="", pendingUntil=0,
                mode="unavailable", error=error)


def read_json(path):
    with path.open("rb") as stream:
        content = stream.read(STATE_LIMIT + 1)
    if len(content) > STATE_LIMIT:
        raise ValueError("firewall data exceeds limit")
    return json.loads(content)


def write_json(path, data, mode=0o600, durable=False):
    encoded = (json.dumps(data, ensure_ascii=True, separators=(",", ":")) + "\n").encode()
    if len(encoded) > STATE_LIMIT:
        raise ValueError("firewall data exceeds limit")
    descriptor, temporary = tempfile.mkstemp(dir=path.parent, prefix=".firewall-")
    try:
        with os.fdopen(descriptor, "wb") as stream:
            os.fchmod(stream.fileno(), mode)
            stream.write(encoded)
            if durable:
                stream.flush()
                os.fsync(stream.fileno())
        os.replace(temporary, path)
        if durable:
            directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(directory)
            finally:
                os.close(directory)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


@contextmanager
def daemon_lock(runtime):
    runtime.mkdir(mode=0o755, parents=True, exist_ok=True)
    path = runtime / "daemon.lock"
    descriptor = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        os.fchmod(descriptor, 0o600)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(descriptor)


def daemon_running(runtime=RUNTIME):
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(1.2)
            client.connect(str(runtime / "alive"))
            credentials = client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
            return struct.unpack("3i", credentials)[1] == 0 and client.recv(1) == b"1"
    except OSError:
        return False


@contextmanager
def daemon_presence(runtime):
    path = runtime / "alive"
    path.unlink(missing_ok=True)
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM | socket.SOCK_NONBLOCK) as server:
            server.bind(str(path))
            path.chmod(0o666)
            server.listen(64)
            yield server
    finally:
        path.unlink(missing_ok=True)


def report(error):
    print(f"lumenstep-firewall: {error}", file=sys.stderr)


def system_bus():
    from gi.repository import Gio, GLib

    try:
        return Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    except GLib.Error:
        return None


def network_snapshot(excluded=(), bus=None):
    from gi.repository import Gio, GLib

    if bus is None:
        bus = system_bus()
    if bus is None:
        return None, []
    try:
        answer = bus.call_sync(NM, "/org/freedesktop", "org.freedesktop.DBus.ObjectManager",
                               "GetManagedObjects", None, None,
                               Gio.DBusCallFlags.NO_AUTO_START, 800, None)
    except GLib.Error:
        return None, []
    current, links = connected_networks(answer.unpack()[0], excluded,
                                        interface_index=live_interface_index)
    return current, links


def live_interface_index(name):
    index = socket.if_nametoindex(name)
    if (Path("/sys/class/net") / name / "carrier").read_text().strip() != "1":
        raise OSError("interface carrier is down")
    return index


class Service:
    def __init__(self, runtime=RUNTIME, persistent=PERSISTENT, default_on=DEFAULT_ON,
                 nft=None, network=network_snapshot, boot_clock=boot_time, wall_clock=time.time):
        self.runtime = runtime
        self.persistent = persistent
        self.default_on = default_on
        self.nft = Nft() if nft is None else nft
        self.network = network
        self.boot_clock = boot_clock
        self.wall_clock = wall_clock

    @contextmanager
    def lock(self):
        self.runtime.mkdir(mode=0o755, parents=True, exist_ok=True)
        descriptor = os.open(self.runtime / "lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX)
            yield
        finally:
            os.close(descriptor)

    def config(self):
        try:
            return validate_config(read_json(self.persistent / "config.json"))
        except FileNotFoundError:
            return default_config(self.default_on.is_file())

    def runtime_state(self):
        try:
            return read_json(self.runtime / "private.json")
        except FileNotFoundError:
            return {}

    def save_runtime(self, runtime):
        write_json(self.runtime / "private.json", runtime)

    def save_config(self, configuration):
        self.persistent.mkdir(mode=0o700, parents=True, exist_ok=True)
        durable = dict(configuration, rules=[rule for rule in configuration["rules"]
                                             if not rule["expires"]])
        write_json(self.persistent / "config.json", durable, durable=True)

    def load(self, now):
        saved = self.config()
        runtime = self.runtime_state()
        temporary = [validate_rule(rule, temporary=True) for rule in runtime.get("rules", [])]
        alive = [rule for rule in temporary if rule_alive(rule, now)]
        pending = runtime.get("pending")
        expired = pending and pending["deadline"] <= now
        if expired:
            pending = None
            runtime.pop("pending")
            runtime["events"] = ["The firewall restored the previous settings."]
        if len(alive) != len(temporary) or expired:
            runtime["rules"] = alive
            self.save_runtime(runtime)
        # Pending settings never replace the saved policy until confirmed.
        configuration = dict(saved, rules=saved["rules"] + alive)
        if pending:
            configuration = validate_config(pending["configuration"], temporary=True)
            configuration["rules"] = [rule for rule in configuration["rules"] if rule_alive(rule, now)]
        return configuration, runtime, pending

    def sync(self, configuration, links, now, kernel, refresh=True):
        if kernel.table is not None and not kernel.owned:
            return False, "external"
        if not configuration["enabled"]:
            if kernel.owned:
                self.nft.apply(self.delete_table(kernel.handle))
            return False, "external" if kernel.foreign else "off"
        if kernel.foreign and not kernel.owned:
            return False, "external"
        if not kernel.owned or kernel.table["comment"] != nft_generation(configuration):
            self.nft.apply(render_table(configuration, links, now, kernel.handle))
        elif refresh:
            self.nft.apply(render_scopes(configuration, links, refresh=True))
        return True, "conflict" if kernel.foreign else "managed"

    @staticmethod
    def delete_table(handle):
        if handle is None:
            raise FirewallError("Couldn’t identify the computer’s firewall.")
        return f"delete table inet handle {handle}\n"

    def mutate(self, request, configuration, runtime, pending, links, now, wall):
        operation = request.get("op")
        if operation in ("confirm", "undo"):
            if pending is None or request.get("id") != pending["id"]:
                raise FirewallError("That firewall change is no longer waiting for confirmation.")
            if operation == "confirm":
                return configuration, False
            saved = self.config()
            return dict(saved, rules=saved["rules"] + runtime.get("rules", [])), False
        if pending:
            raise FirewallError("Keep or undo the pending firewall change first.")

        if operation in ("enable", "disable"):
            enabled = operation == "enable"
            changed = enabled != configuration["enabled"]
            return dict(configuration, enabled=enabled), enabled and changed
        if operation == "add":
            if len(configuration["rules"]) >= RULE_LIMIT:
                raise FirewallError("Remove a firewall rule before adding another.")
            rule = new_rule(request, wall, now)
            if rule["scope"] == "network" and not any(link.uuid == rule["uuid"] for link in links):
                raise FirewallError("That network is no longer connected. Choose a connected network.")
            key = ("action", "direction", "proto", "port", "peer", "scope", "uuid")
            if any(all(saved[field] == rule[field] for field in key)
                   for saved in configuration["rules"]):
                raise FirewallError("A rule already covers that traffic.")
            return (dict(configuration, rules=configuration["rules"] + [rule]),
                    configuration["enabled"] and rule["action"] == "block")
        if operation == "remove":
            removed = next((rule for rule in configuration["rules"]
                            if rule["id"] == request.get("id")), None)
            if removed is None:
                raise FirewallError("That firewall rule is no longer present.")
            rules = [rule for rule in configuration["rules"] if rule is not removed]
            protect = configuration["enabled"] and removed["action"] == "allow" and not removed["expires"]
            return dict(configuration, rules=rules), protect
        if operation == "profile":
            identifier = connection_uuid(request.get("uuid"))
            if not any(link.uuid == identifier for link in links):
                raise FirewallError("That network is no longer connected. Choose a connected network.")
            profile = request.get("profile")
            if profile not in PROFILES:
                raise FirewallError("Choose a network profile and try again.")
            profiles = dict(configuration["profiles"])
            previous = profiles.pop(identifier, "public")
            if profile != "public":
                profiles[identifier] = profile
            if len(profiles) > 512:
                raise FirewallError("This computer has reached its saved firewall profile limit.")
            return dict(configuration, profiles=profiles), configuration["enabled"] and previous != profile
        raise FirewallError("That firewall command is not available.")

    def status(self, configuration, network, links, runtime, pending, enabled, mode, kernel):
        state = empty_status()
        state.update(enabled=enabled, mode=mode)
        state["network"] = network.name if network else ""
        state["uuid"] = network.uuid if network else ""
        state["interface"] = network.interface if network else ""
        state["profile"] = configuration["profiles"].get(state["uuid"], "public")
        state["rules"] = [
            dict({key: value for key, value in rule.items() if key != "deadline"},
                 active=enabled and (rule["scope"] == "all"
                                     or bool(scope_links(rule, configuration, links))))
            for rule in configuration["rules"]
        ]
        if pending:
            state.update(pending=True, pendingId=pending["id"], pendingUntil=pending["until"])
        state["events"] = list(runtime.get("events", []))[-3:]
        if mode in ("external", "conflict"):
            message = "Another firewall is managing network traffic."
            if mode == "conflict":
                message = "Another firewall is also filtering network traffic."
            state["events"].append(message)
        if enabled:
            for direction, label in (("in", "incoming"), ("out", "outgoing"),
                                     ("forward", "forwarded")):
                count = kernel.counters.get("blocked_" + direction, 0)
                if count:
                    state["events"].append(f"Blocked {count} {label} packets since the rules changed.")
                    ports = self.nft.recent_ports(direction)
                    if ports:
                        summary = ", ".join(f"{protocol} {port}" for port, protocol in ports)
                        state["events"].append(f"Recently blocked {label} ports: {summary}.")
        return state

    def publish_status(self, status):
        path = self.runtime / "status.json"
        try:
            if read_json(path) == status:
                return
        except (OSError, ValueError):
            pass
        write_json(path, status, 0o644)

    def change(self, request=None, startup=False, event=None):
        with self.lock():
            return self.change_locked(request, startup, event)

    def change_locked(self, request, startup, event):
        now = int(self.boot_clock())
        wall = int(self.wall_clock())
        try:
            configuration, runtime, pending = self.load(now)
        except (OSError, ValueError, FirewallError) as error:
            report(error)
            # A damaged configuration should not leave the network unprotected.
            safe = default_config(True)
            kernel = self.nft.read()
            enabled, mode = self.sync(safe, [], now, kernel)
            status = empty_status("Couldn’t read the saved firewall settings.")
            status.update(enabled=enabled, mode=mode)
            self.publish_status(status)
            return status
        excluded = set(runtime.get("excluded", ()))
        if event:
            action, interface = event
            if action in PRE_EVENTS:
                excluded.add(interface)
            elif action in UP_EVENTS:
                excluded.discard(interface)
            runtime["excluded"] = sorted(excluded)
            self.save_runtime(runtime)
        # Only withdraw the changing link. The bounded manager read returns
        # no links if the manager cannot verify any of them during a handoff.
        network, links = (None, []) if startup else self.network(excluded)
        kernel = self.nft.read()
        enabled, mode = self.sync(configuration, links, now, kernel)
        if request is not None:
            try:
                configuration, pending, enabled, mode = self.commit(
                    request, configuration, runtime, pending, links, now, wall, enabled, mode
                )
            except (OSError, ValueError, FirewallError) as error:
                report(error)
                state = self.status(configuration, network, links, runtime, pending, enabled,
                                    mode, self.nft.read())
                self.publish_status(state)
                state["error"] = str(error) if isinstance(error, FirewallError) else (
                    "Couldn’t save the firewall settings. Try again.")
                return state
        state = self.status(configuration, network, links, runtime, pending, enabled, mode,
                            self.nft.read())
        self.publish_status(state)
        return state

    def commit(self, request, configuration, runtime, pending, links, now, wall, enabled, mode):
        if pending and request["op"] == "remove":
            identifier = request.get("id")
            if any(rule["id"] == identifier and rule["expires"] and rule["action"] == "allow"
                   for rule in configuration["rules"]):
                # Stop Sharing is final even if an unrelated change is later undone.
                kept = [rule for rule in configuration["rules"] if rule["id"] != identifier]
                candidate = dict(configuration, rules=kept)
                pending = dict(pending, configuration=candidate)
                temporary = [rule for rule in runtime.get("rules", []) if rule["id"] != identifier]
                next_runtime = dict(runtime, pending=pending, rules=temporary)
                self.save_runtime(next_runtime)
                try:
                    enabled, mode = self.sync(candidate, links, now, self.nft.read())
                except (OSError, ValueError, FirewallError):
                    self.save_runtime(runtime)
                    raise
                runtime.update(next_runtime)
                return candidate, pending, enabled, mode
        candidate, requires_confirmation = self.mutate(request, configuration, runtime, pending,
                                                       links, now, wall)
        if candidate == configuration and request["op"] not in ("confirm", "undo"):
            if candidate["enabled"] and not enabled:
                raise FirewallError("Another firewall is already managing this computer.")
            return configuration, pending, enabled, mode
        next_runtime = dict(runtime, events=[])
        if requires_confirmation:
            pending = dict(id=uuid.uuid4().hex, deadline=now + CONFIRM_SECONDS,
                           until=wall + CONFIRM_SECONDS, configuration=candidate)
            next_runtime["pending"] = pending
        else:
            pending = None
            next_runtime.pop("pending", None)
            next_runtime["rules"] = [rule for rule in candidate["rules"] if rule["expires"]]
        kernel = self.nft.read()
        if candidate["enabled"] and (kernel.table is not None and not kernel.owned
                                     or kernel.foreign and not kernel.owned):
            raise FirewallError("Another firewall is already managing this computer.")
        if requires_confirmation:
            # Keep the candidate only until the monotonic deadline, even after a crash.
            self.save_runtime(next_runtime)
        try:
            enabled, mode = self.sync(candidate, links, now, kernel)
            if not requires_confirmation:
                self.save_runtime(next_runtime)
                durable = [rule for rule in candidate["rules"] if not rule["expires"]]
                if dict(candidate, rules=durable) != self.config():
                    self.save_config(candidate)
        except (OSError, ValueError, FirewallError):
            self.save_runtime(runtime)
            self.sync(configuration, links, now, self.nft.read())
            raise
        runtime.clear()
        runtime.update(next_runtime)
        return candidate, pending, enabled, mode

    def cancel_pending(self):
        # A deliberate stop must not strand an unconfirmed policy in the kernel.
        with self.lock():
            runtime = self.runtime_state()
            if runtime.pop("pending", None):
                self.save_runtime(runtime)
                self.change_locked(None, False, None)

    def remove_owned(self):
        with self.lock():
            kernel = self.nft.read()
            if kernel.owned:
                self.nft.apply(self.delete_table(kernel.handle))


def status_snapshot():
    if not daemon_running():
        return empty_status("The firewall status is unavailable. Try again.")
    try:
        return read_json(RUNTIME / "status.json")
    except (OSError, ValueError):
        return empty_status("The firewall status is unavailable. Try again.")


def notify_systemd(message):
    address = os.environ.get("NOTIFY_SOCKET")
    if address:
        if address.startswith("@"):
            address = "\0" + address[1:]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notifier:
            notifier.sendto(message, address)


def daemon(service, presence):
    from gi.repository import Gio, GLib, GLibUnix

    service.publish_status(empty_status())
    state = service.change(startup=True)
    notify_systemd(b"READY=1")
    bus = system_bus()
    loop = GLib.MainLoop()

    last_refresh = 0

    def refresh(*_):
        nonlocal state, last_refresh
        try:
            state = service.change()
        except (FirewallError, OSError, ValueError) as error:
            report(error)
            state = empty_status("Couldn’t read the firewall. Try again.")
            service.publish_status(state)
        last_refresh = time.monotonic()
        return GLib.SOURCE_CONTINUE

    def tick():
        notify_systemd(b"WATCHDOG=1")
        try:
            latest = read_json(service.runtime / "status.json")
        except (OSError, ValueError):
            latest = state
        interval = REFRESH_SECONDS if latest["enabled"] or latest["pending"] else 15
        if time.monotonic() - last_refresh >= interval - 0.5:
            refresh()
        return GLib.SOURCE_CONTINUE

    def acknowledge_presence(*_):
        for _ in range(64):
            try:
                visitor, _ = presence.accept()
            except BlockingIOError:
                break
            with visitor:
                visitor.setblocking(False)
                try:
                    visitor.send(b"1")
                except OSError:
                    pass
        return GLib.SOURCE_CONTINUE

    GLib.io_add_watch(presence.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN, acknowledge_presence)

    queued = False

    def network_changed(*_):
        nonlocal queued
        if queued:
            return
        queued = True

        def refresh_once():
            nonlocal queued
            queued = False
            refresh()
            return GLib.SOURCE_REMOVE

        GLib.idle_add(refresh_once, priority=GLib.PRIORITY_HIGH)

    def properties_changed(_bus, _sender, _path, _interface, _signal, parameters):
        interface, changed, invalidated = parameters.unpack()
        relevant = {
            NM: {"ActiveConnections", "PrimaryConnection", "NetworkingEnabled"},
            NM + ".Connection.Active": {"State", "Devices", "Uuid"},
            NM + ".Device": {"State", "ActiveConnection", "Managed", "IpInterface"},
        }
        if relevant.get(interface, set()).intersection(set(changed) | set(invalidated)):
            network_changed()

    if bus is not None:
        service.network = lambda excluded: network_snapshot(excluded, bus)
        bus.signal_subscribe(NM, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                             None, None, Gio.DBusSignalFlags.NONE, properties_changed)
        bus.signal_subscribe("org.freedesktop.DBus", "org.freedesktop.DBus", "NameOwnerChanged",
                             "/org/freedesktop/DBus", NM, Gio.DBusSignalFlags.NONE, network_changed)
        bus.signal_subscribe(NM, "org.freedesktop.DBus.ObjectManager", None, "/org/freedesktop",
                             None, Gio.DBusSignalFlags.NONE, network_changed)
        bus.signal_subscribe("org.freedesktop.login1", "org.freedesktop.login1.Manager",
                             "PrepareForSleep", "/org/freedesktop/login1", None,
                             Gio.DBusSignalFlags.NONE, network_changed)

    # Carrier loss can precede the manager's signals, including on a forced disconnect.
    route = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW | socket.SOCK_NONBLOCK,
                          socket.NETLINK_ROUTE)
    with route:
        route.bind((0, 1))  # RTMGRP_LINK

        def link_changed(*_):
            try:
                while route.recv(65536):
                    pass
            except BlockingIOError:
                pass
            network_changed()
            return GLib.SOURCE_CONTINUE

        GLib.io_add_watch(route.fileno(), GLib.PRIORITY_HIGH, GLib.IO_IN, link_changed)
        GLib.timeout_add_seconds(2, tick)
        GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, loop.quit)
        refresh()
        loop.run()


def main(arguments):
    if arguments in ([], ["--status"]):
        print(json.dumps(status_snapshot()))
        return 0
    if len(arguments) == 1 and not arguments[0].startswith("--"):
        try:
            if len(arguments[0]) > 8192:
                raise ValueError
            request = json.loads(arguments[0])
            if not isinstance(request, dict) or not isinstance(request.get("op"), str):
                raise ValueError
        except ValueError:
            print(json.dumps(empty_status("That firewall command is not valid.")))
            return 2
        if request["op"] == "status":
            print(json.dumps(status_snapshot()))
            return 0
        if os.geteuid() != 0:
            print(json.dumps(empty_status("An administrator must change the firewall.")))
            return 2
        if not daemon_running():
            print(json.dumps(empty_status("The firewall service is unavailable. Try again.")))
            return 0
        try:
            state = Service().change(request=request)
        except (OSError, ValueError, FirewallError) as error:
            report(error)
            state = status_snapshot()
            state["error"] = str(error) if isinstance(error, FirewallError) else (
                "Couldn’t read the firewall. Try again.")
        print(json.dumps(state))
        return 0
    if os.geteuid() != 0:
        return 2
    service = Service()
    try:
        if arguments == ["--daemon"]:
            with daemon_lock(service.runtime), daemon_presence(service.runtime) as presence:
                try:
                    daemon(service, presence)
                finally:
                    service.cancel_pending()
                    service.publish_status(empty_status("The firewall status is unavailable. Try again."))
        elif arguments == ["--remove-owned"]:
            service.remove_owned()
        elif (len(arguments) == 3 and arguments[0] == "--network-event"
              and arguments[1] in PRE_EVENTS + UP_EVENTS and INTERFACE.fullmatch(arguments[2])):
            if daemon_running():
                service.change(event=arguments[1:])
        else:
            return 2
    except (OSError, ValueError, FirewallError) as error:
        report(error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
