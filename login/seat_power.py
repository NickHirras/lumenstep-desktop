# SPDX-License-Identifier: GPL-2.0-or-later
"""Narrow power requests from the desktop, executed as the logged-in user."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

BACKLIGHT = Path('/sys/class/backlight')
LEDS = Path('/sys/class/leds')
LOGIN = 'org.freedesktop.login1'
MANAGER = '/org/freedesktop/login1'


IDLE_DELAYS = (60, 300, 600, 900, 1800, 0)
SLEEP_ACTIONS = ('suspend', 'hybrid-sleep')
CHARGE_LIMITS = (80, 100)
HIBERNATE_DELAYS = (0, 1800, 3600, 7200, 14400)
# Written by lumen-power-helper. Without it, suspend stays plain suspend.
HIBERNATE_CONFIG = Path('/etc/systemd/sleep.conf.d/60-lumenstep-hibernate.conf')
REQUESTS = frozenset((b'suspend', b'hybrid-sleep', b'dpms off', b'dpms on',
                      b'dim-apply', b'dim-restore'))


def execute(*args):
    subprocess.run(args, check=True, timeout=10, stdin=subprocess.DEVNULL)


def accepts(request):
    """Whether the public seat-control socket forwards this request to handle."""
    return request in REQUESTS or request.startswith((b'brightness ', b'kbd-brightness '))


def load_power_policy(runtime_dir, delay_file):
    """Read the shell's idle policy, or the saved lock delay without one.

    Each invalid field falls back on its own, so a bad value never disables
    the other settings.
    """
    try:
        delay = int(delay_file.read_text()) if delay_file else 600
    except (OSError, ValueError):
        delay = 600
    policy = dict(lock_delay=delay if delay in IDLE_DELAYS else 600,
                  display_off=0, dim_delay=0, dim_percent=30, restore_percent=75,
                  sleep_delay=0, sleep_action='suspend',
                  keep_awake=False, keep_unlocked=False, lid_inhibit_sleep=False)
    if runtime_dir is None:
        return policy
    try:
        data = json.loads((Path(runtime_dir) / 'power-policy.json').read_text())
    except (OSError, ValueError, RecursionError):
        return policy
    if not isinstance(data, dict):
        return policy
    for key, default in policy.items():
        value = data.get(key)
        if type(value) is not type(default):
            continue
        if key.endswith('_percent'):
            valid = 1 <= value <= 100
        elif key == 'sleep_action':
            valid = value in SLEEP_ACTIONS
        else:
            valid = isinstance(value, bool) or 0 <= value <= 86400
        if valid:
            policy[key] = value
    return policy


def suspend():
    """Suspend, and hibernate later where the person chose a delay for that."""
    if HIBERNATE_CONFIG.exists():
        try:
            execute('busctl', '--system', 'call', LOGIN, MANAGER,
                    LOGIN + '.Manager', 'SuspendThenHibernate', 'b', 'false')
            return
        except subprocess.CalledProcessError:
            # This computer cannot hibernate, for example without enough swap.
            # A timeout is different. The computer may already have slept.
            pass
    execute('busctl', '--system', 'call', LOGIN, MANAGER,
            LOGIN + '.Manager', 'Suspend', 'b', 'false')


def hybrid_sleep():
    try:
        supported = logind('CanHybridSleep')[0] == 'yes'
    except Exception as error:  # GLib.Error, or no GObject bindings
        print(f'Cannot query hybrid sleep: {error}', file=sys.stderr)
        supported = False
    if supported:
        try:
            execute('busctl', '--system', 'call', LOGIN, MANAGER,
                    LOGIN + '.Manager', 'HybridSleep', 'b', 'false')
            return
        except subprocess.CalledProcessError:
            # A timeout is different. The computer may already have slept.
            pass
    suspend()


def backlight():
    device = next(iter(sorted(BACKLIGHT.iterdir())))
    maximum = int((device / 'max_brightness').read_text())
    if maximum < 1:
        raise ValueError('Invalid brightness range')
    return device, maximum


def backlight_level(maximum, percent):
    return max(1, round(maximum * percent / 100))


def set_backlight(device, level):
    execute('busctl', '--system', 'call', LOGIN, MANAGER + '/session/self',
            LOGIN + '.Session', 'SetBrightness', 'ssu',
            'backlight', device.name, str(level))


# The device, its level before the idle dim and the dimmed level.
_dimmed = None


def dim(percent):
    global _dimmed
    try:
        device, maximum = backlight()
        current = int((device / 'brightness').read_text())
    except (OSError, ValueError, StopIteration):
        return  # No panel to dim. Idle dimming is not a user request.
    level = backlight_level(maximum, percent)
    if current > level:
        set_backlight(device, level)
        _dimmed = device, current, level


def undim():
    """Restore the level from before the idle dim, unless it changed since."""
    global _dimmed
    if _dimmed is None:
        return
    (device, previous, level), _dimmed = _dimmed, None
    try:
        current = int((device / 'brightness').read_text())
    except (OSError, ValueError):
        return
    if current == level:
        set_backlight(device, previous)


def handle(request, lock, runtime):
    # Never accept a path, device name, arbitrary D-Bus method or command from
    # the application namespace. logind checks the caller's seat and access.
    marker = runtime / 'power-failed'
    marker.unlink(missing_ok=True)
    try:
        if request == b'suspend':
            # swaylock -f only returns successfully once the lock is active.
            execute(lock)
            suspend()
        elif request == b'hybrid-sleep':
            execute(lock)
            hybrid_sleep()
        elif request in (b'dpms off', b'dpms on'):
            wlopm = shutil.which('wlopm')
            if wlopm:
                execute(wlopm, '--off' if request == b'dpms off' else '--on', '*')
        elif request == b'dim-apply':
            (runtime / 'display-idle-dim').touch()
            dim(load_power_policy(runtime, None)['dim_percent'])
        elif request == b'dim-restore':
            try:
                undim()
            finally:
                (runtime / 'display-idle-dim').unlink(missing_ok=True)
        elif re.fullmatch(rb'brightness ([1-9][0-9]?|100)', request):
            percent = int(request.split()[1])
            device, maximum = backlight()
            set_backlight(device, backlight_level(maximum, percent))
        elif re.fullmatch(rb'kbd-brightness (0|[1-9][0-9]?|100)', request):
            percent = int(request.split()[1])
            device = next(
                p for p in sorted(LEDS.iterdir(), key=lambda p: p.name)
                if 'kbd_backlight' in p.name and p.is_dir()
            )
            maximum = int((device / 'max_brightness').read_text())
            if maximum < 1:
                raise ValueError('Invalid keyboard brightness range')
            level = 0 if percent == 0 else max(1, min(maximum, round(maximum * percent / 100)))
            execute('busctl', '--system', 'call', LOGIN, MANAGER + '/session/self',
                    LOGIN + '.Session', 'SetBrightness', 'ssu',
                    'leds', device.name, str(level))
        else:
            raise ValueError('Invalid power request')
    except (OSError, ValueError, StopIteration, subprocess.SubprocessError):
        marker.touch()


# Machine-wide requests travel on a private socket inherited by the installed
# shell only. The public seat-control datagram never accepts these verbs.
METHODS = {'restart': 'Reboot', 'shutdown': 'PowerOff', 'suspend': 'Suspend'}


def logind(method, interactive=False):
    from gi.repository import GLib, Gio
    bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    flags = Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION if interactive else Gio.DBusCallFlags.NONE
    args = GLib.Variant('(b)', (True,)) if interactive else None
    return bus.call_sync(LOGIN, MANAGER, LOGIN + '.Manager', method, args, None,
                         flags, 120000 if interactive else 3000, None).unpack()


def inhibit(what, why):
    """Take a logind block inhibitor. It lasts until the returned fd closes."""
    from gi.repository import GLib, Gio
    bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    reply, fds = bus.call_with_unix_fd_list_sync(
        LOGIN, MANAGER, LOGIN + '.Manager', 'Inhibit',
        GLib.Variant('(ssss)', (what, 'LumenStep', why, 'block')),
        GLib.VariantType('(h)'), Gio.DBusCallFlags.NONE, 3000, None, None)
    # get duplicates the descriptor and the list closes its own copy.
    return fds.get(reply.unpack()[0])


class InhibitorManager:
    """Hold the logind inhibitors that the current policy asks for."""

    def __init__(self):
        self.held = {}

    def update(self, policy):
        sleep = lid = None
        if policy['keep_unlocked']:
            sleep = 'sleep:idle', 'Keep Unlocked active'
        elif policy['keep_awake']:
            sleep = 'sleep', 'Keep Awake active'
        if policy['lid_inhibit_sleep']:
            lid = 'handle-lid-switch', 'Docked or custom lid policy'
        self._set('power_key', ('handle-power-key', 'Power button handled by LumenStep'))
        self._set('sleep', sleep)
        self._set('lid', lid)

    def _set(self, slot, wanted):
        current, fd = self.held.get(slot, (None, None))
        if current == wanted:
            return
        replacement = None
        if wanted:
            try:
                replacement = inhibit(*wanted)
            except Exception as error:  # GLib.Error, or no GObject bindings
                print(f'Cannot inhibit {wanted[0]}: {error}', file=sys.stderr)
        # Close the old inhibitor last, so a change leaves no gap.
        self.held.pop(slot, None)
        if fd is not None:
            os.close(fd)
        if replacement is not None:
            self.held[slot] = wanted, replacement

    def release_sleep(self):
        self._set('sleep', None)

    def close(self):
        for slot in list(self.held):
            self._set(slot, None)


def run_power_helper(verb, value):
    """Change a machine setting as root. Where a password is needed, the user may take a while to type it."""
    try:
        result = subprocess.run(
            ['/usr/lib/lumenstep/as-root', '/usr/libexec/lumen-power-helper', verb, str(value)],
            timeout=120, stdin=subprocess.DEVNULL, stderr=subprocess.PIPE)
    except (OSError, subprocess.SubprocessError) as error:
        print(f'Power helper failed: {error}', file=sys.stderr)
        return False
    if result.stderr:
        print(result.stderr.decode(errors='replace').rstrip(), file=sys.stderr)
    return result.returncode == 0


OWN_SLEEP_REASONS = frozenset(('Keep Awake active', 'Keep Unlocked active'))


def _is_own_sleep_inhibitor(item):
    return (len(item) >= 4 and item[1] == 'LumenStep' and item[2] in OWN_SLEEP_REASONS)


def check_power(action):
    import hashlib
    method = METHODS[action]
    status, = logind('Can' + method)
    if status not in ('yes', 'challenge'):
        return dict(error='Unavailable by system policy' if status == 'no' else 'Unavailable on this computer')
    inhibitors, = logind('ListInhibitors')
    what = 'sleep' if action == 'suspend' else 'shutdown'
    if any(what in item[0].split(':') and item[3] in ('block', 'block-weak')
           and not (action == 'suspend' and _is_own_sleep_inhibitor(item))
           for item in inhibitors):
        return dict(error='Blocked by an active operation')
    if action == 'suspend':
        return dict(shared=False, revision='suspend')
    sessions, = logind('ListSessions')
    # Do not send other users’ identities, titles or work to the shell.
    others = sorted(row[0] for row in sessions if row[0] != os.getenv('XDG_SESSION_ID'))
    return dict(shared=bool(others), revision=hashlib.sha256(repr(others).encode()).hexdigest())


def machine_request(request, lock, inhibitors=None):
    action = request['action']
    if action == 'charge-limit':
        limit = request.get('limit')
        if type(limit) is not int or limit not in CHARGE_LIMITS:
            return dict(error='Invalid charge limit.')
        if not run_power_helper('charge-limit', limit):
            return dict(error='Charge limit authentication canceled or unsupported on this hardware.')
        return dict(accepted=True, limit=limit)
    if action == 'hibernate-after':
        delay = request.get('delay')
        if type(delay) is not int or delay not in HIBERNATE_DELAYS:
            return dict(error='Invalid delay.')
        if not run_power_helper('hibernate-after', delay // 60):
            return dict(error='Could not change when this computer hibernates. Try again.')
        return dict(accepted=True, delay=delay)
    status = check_power(action)
    if 'confirm' not in request or 'error' in status:
        return status
    if request['confirm'] != status['revision']:
        return dict(error='Active sessions changed. Please review again.')
    if action == 'suspend':
        execute(lock)
        if inhibitors is not None:
            inhibitors.release_sleep()
        suspend()
    else:
        logind(METHODS[action], interactive=True)
    return dict(accepted=True)


def serve(channel, lock, inhibitors=None):
    from gi.repository import GLib
    with channel:
        while True:
            try:
                packet = channel.recv(1024)
                if not packet:
                    return
                request = json.loads(packet)
                try:
                    result = machine_request(request, lock, inhibitors)
                except (GLib.Error, OSError, subprocess.SubprocessError, KeyError, ValueError, TypeError):
                    result = dict(error='Request unavailable, canceled or denied. Your session is still open.')
                channel.send(json.dumps(dict(result, serial=request.get('serial'))).encode())
            except (OSError, ValueError, AttributeError):
                return
