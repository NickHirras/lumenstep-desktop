# SPDX-License-Identifier: GPL-2.0-or-later
import json
import os
import shlex
import socket
import subprocess
import sys
import threading
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

import seat
import seat_power


LOGIN_DIR = Path(__file__).resolve().parent
LOCK = '/usr/lib/lumenstep/lock'


def fake_gi():
    """Stand in for GObject bindings, so no test reaches the system bus."""
    repository = types.ModuleType('gi.repository')
    repository.GLib = MagicMock(Error=type('Error', (Exception,), {}))
    repository.Gio = MagicMock()
    package = types.ModuleType('gi')
    package.repository = repository
    return patch.dict(sys.modules, {'gi': package, 'gi.repository': repository})


class SeatPowerTests(unittest.TestCase):
    def setUp(self):
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.runtime = Path(area.name)
        self.marker = self.runtime / 'power-failed'
        self.devices = self.runtime / 'backlight'
        self.devices.mkdir()
        self.leds = self.runtime / 'leds'
        self.leds.mkdir()
        self.enterContext(patch.object(seat_power, 'BACKLIGHT', self.devices))
        self.enterContext(patch.object(seat_power, 'LEDS', self.leds))
        self.run_command = self.enterContext(patch.object(seat_power, 'execute'))
        self.enterContext(patch.object(seat_power, '_dimmed', None))
        self.hibernate = self.runtime / 'hibernate.conf'
        self.enterContext(patch.object(seat_power, 'HIBERNATE_CONFIG', self.hibernate))

    def send(self, data):
        seat_power.handle(data, '/test/lock', self.runtime)

    def test_lock_failure_blocks_suspend(self):
        self.run_command.side_effect = subprocess.CalledProcessError(1, 'lock')
        self.send(b'suspend')
        self.run_command.assert_called_once_with('/test/lock')
        self.assertTrue(self.marker.exists())

    def test_suspend_is_after_lock_and_noninteractive(self):
        self.send(b'suspend')
        lock, sleep = self.run_command.call_args_list
        self.assertEqual(lock.args, ('/test/lock',))
        self.assertEqual(sleep.args[-3:], ('Suspend', 'b', 'false'))

    def test_suspend_hibernates_later_when_chosen(self):
        self.hibernate.touch()
        self.send(b'suspend')
        self.assertEqual(self.run_command.call_args_list[0].args, ('/test/lock',))
        self.assertEqual(self.sleep_methods(), ['SuspendThenHibernate'])

        for error, methods in ((subprocess.CalledProcessError(1, 'busctl'), ['SuspendThenHibernate', 'Suspend']),
                               (subprocess.TimeoutExpired('busctl', 10), ['SuspendThenHibernate'])):
            def command(*args):
                if 'SuspendThenHibernate' in args:
                    raise error
            self.run_command.reset_mock()
            self.run_command.side_effect = command
            self.send(b'suspend')
            self.assertEqual(self.sleep_methods(), methods)

    def test_no_device_and_invalid_requests(self):
        for request in (b'brightness 50', b'brightness 0', b'brightness 101',
                        b'brightness 1 /tmp', b'suspend now'):
            self.send(request)
            self.assertTrue(self.marker.exists())
        self.run_command.assert_not_called()

    def test_hardware_range_and_recovery(self):
        self.send(b'brightness 1')
        for name in ('gpu-z', 'gpu-a'):
            node = self.devices / name
            node.mkdir()
            (node / 'max_brightness').write_text('20')
        for percent, expected in ((1, '1'), (50, '10'), (100, '20')):
            self.send(f'brightness {percent}'.encode())
            self.assertEqual(self.run_command.call_args.args[-5:],
                             ('SetBrightness', 'ssu', 'backlight', 'gpu-a', expected))
            self.assertFalse(self.marker.exists())

    def test_keyboard_backlight_range_and_validation(self):
        # Non-kbd LEDs are ignored.
        capslock = self.leds / 'input0::capslock'
        capslock.mkdir()
        (capslock / 'max_brightness').write_text('1')
        self.send(b'kbd-brightness 50')
        self.assertTrue(self.marker.exists())
        self.run_command.assert_not_called()

        for request in (b'kbd-brightness -1', b'kbd-brightness 101', b'kbd-brightness 50 extra'):
            self.send(request)
            self.assertTrue(self.marker.exists())
        self.run_command.assert_not_called()

        kbd = self.leds / 'tpacpi::kbd_backlight'
        kbd.mkdir()
        (kbd / 'max_brightness').write_text('2')
        for percent, expected in ((0, '0'), (50, '1'), (100, '2')):
            self.send(f'kbd-brightness {percent}'.encode())
            self.assertEqual(self.run_command.call_args.args[-5:],
                             ('SetBrightness', 'ssu', 'leds', 'tpacpi::kbd_backlight', expected))
            self.assertFalse(self.marker.exists())

    def sleep_methods(self):
        return [call.args[-3] for call in self.run_command.call_args_list if 'busctl' in call.args]

    def test_hybrid_sleep_locks_first(self):
        with patch.object(seat_power, 'logind', return_value=('yes',)) as logind:
            self.send(b'hybrid-sleep')
        logind.assert_called_once_with('CanHybridSleep')
        self.assertEqual(self.run_command.call_args_list[0].args, ('/test/lock',))
        self.assertEqual(self.sleep_methods(), ['HybridSleep'])
        self.assertFalse(self.marker.exists())

        self.run_command.reset_mock()
        self.run_command.side_effect = subprocess.CalledProcessError(1, 'lock')
        with patch.object(seat_power, 'logind') as logind:
            self.send(b'hybrid-sleep')
        logind.assert_not_called()
        self.run_command.assert_called_once_with('/test/lock')
        self.assertTrue(self.marker.exists())

    def test_hybrid_sleep_falls_back_to_suspend(self):
        for answer in (dict(return_value=('na',)), dict(return_value=('challenge',)),
                       dict(side_effect=RuntimeError('no bus'))):
            self.run_command.reset_mock()
            with patch.object(seat_power, 'logind', **answer), patch('sys.stderr'):
                self.send(b'hybrid-sleep')
            self.assertEqual(self.sleep_methods(), ['Suspend'])
            self.assertFalse(self.marker.exists())

        def run(error):
            def command(*args):
                if 'HybridSleep' in args:
                    raise error
            self.run_command.reset_mock()
            self.run_command.side_effect = command
            with patch.object(seat_power, 'logind', return_value=('yes',)):
                self.send(b'hybrid-sleep')
        run(subprocess.CalledProcessError(1, 'busctl'))
        self.assertEqual(self.sleep_methods(), ['HybridSleep', 'Suspend'])
        self.assertFalse(self.marker.exists())
        # The computer may have slept already. Never suspend it a second time.
        run(subprocess.TimeoutExpired('busctl', 10))
        self.assertEqual(self.sleep_methods(), ['HybridSleep'])
        self.assertTrue(self.marker.exists())

    def test_dpms(self):
        with patch.object(seat_power.shutil, 'which', return_value='/usr/bin/wlopm'):
            for request, option in ((b'dpms off', '--off'), (b'dpms on', '--on')):
                self.send(request)
                self.run_command.assert_called_with('/usr/bin/wlopm', option, '*')
        self.run_command.reset_mock()
        with patch.object(seat_power.shutil, 'which', return_value=None):
            self.send(b'dpms off')
            self.assertFalse(self.marker.exists())
        for request in (b'dpms', b'dpms off now', b'dpms *', b'dim-apply 5'):
            self.assertFalse(seat_power.accepts(request))
            self.send(request)
            self.assertTrue(self.marker.exists())
        self.run_command.assert_not_called()

    def test_dim_preserves_manual_brightness(self):
        node = self.devices / 'panel'
        node.mkdir()
        level = node / 'brightness'
        (node / 'max_brightness').write_text('200\n')
        (self.runtime / 'power-policy.json').write_text('{"dim_percent": 20, "restore_percent": 90}')

        def set_brightness(*args):
            level.write_text(args[-1] + '\n')
        self.run_command.side_effect = set_brightness

        # Restores the actual previous level, not a percentage from the policy.
        level.write_text('143\n')
        self.send(b'dim-apply')
        self.assertEqual(level.read_text(), '40\n')
        self.assertTrue((self.runtime / 'display-idle-dim').exists())
        self.send(b'dim-apply')
        self.send(b'dim-restore')
        self.assertEqual(level.read_text(), '143\n')
        self.assertFalse((self.runtime / 'display-idle-dim').exists())

        # A brightness key while dimmed wins, and later restores do nothing.
        self.send(b'dim-apply')
        level.write_text('60\n')
        self.send(b'dim-restore')
        self.assertEqual(level.read_text(), '60\n')
        level.write_text('40\n')
        self.send(b'dim-restore')
        self.assertEqual(level.read_text(), '40\n')

        # Never raise a panel that is already at or below the dim level.
        self.run_command.reset_mock()
        for current in ('40', '7'):
            level.write_text(current)
            self.send(b'dim-apply')
            self.send(b'dim-restore')
            self.assertEqual(level.read_text(), current)
        self.run_command.assert_not_called()

    def test_dim_without_a_panel_is_not_a_failure(self):
        self.send(b'dim-apply')
        self.send(b'dim-restore')
        self.assertFalse(self.marker.exists())
        self.run_command.assert_not_called()


class QueuedRequestTests(unittest.TestCase):
    def test_a_slow_light_gets_only_the_last_level(self):
        shell, control = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
        with shell, control:
            control.settimeout(.4)
            for request in (b'brightness 40', b'brightness 45', b'brightness 50', b'kbd-brightness 10',
                            b'kbd-brightness 20', b'lock', b'brightness 60', b'idle', b'idle', b'suspend'):
                shell.send(request)
            self.assertEqual(seat.waiting_requests(control),
                             [b'brightness 50', b'kbd-brightness 20', b'lock', b'brightness 60', b'idle', b'suspend'])
            with self.assertRaises(socket.timeout):
                seat.waiting_requests(control)


class PowerPolicyTests(unittest.TestCase):
    def setUp(self):
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.runtime = Path(area.name)
        self.delay = self.runtime / 'lumenstep-idle'

    def policy(self, **values):
        (self.runtime / 'power-policy.json').write_text(json.dumps(values))
        return seat_power.load_power_policy(self.runtime, self.delay)

    def args(self, policy, **options):
        return seat.build_swayidle_args(
            LOCK, policy, **dict(dict(runtime_dir=self.runtime, wlopm_bin='/usr/bin/wlopm'), **options))

    def timeouts(self, args):
        return [args[i + 1] for i, value in enumerate(args) if value == 'timeout']

    def test_falls_back_to_the_saved_delay(self):
        for saved, expected in (('60', 60), ('0\n', 0), ('61', 600), ('soon', 600), (None, 600)):
            if saved is None:
                self.delay.unlink()
            else:
                self.delay.write_text(saved)
            for contents in (None, '', '{', '[]', '7', '[' * 100000, '\udcff'):
                file = self.runtime / 'power-policy.json'
                file.unlink(missing_ok=True)
                if contents is not None:
                    file.write_text(contents, errors='surrogateescape')
                self.assertEqual(seat_power.load_power_policy(self.runtime, self.delay), dict(
                    lock_delay=expected, display_off=0, dim_delay=0, dim_percent=30, restore_percent=75,
                    sleep_delay=0, sleep_action='suspend', keep_awake=False, keep_unlocked=False,
                    lid_inhibit_sleep=False))
        self.assertEqual(seat_power.load_power_policy(None, None)['lock_delay'], 600)

    def test_policy_fields_are_sanitized(self):
        valid = dict(lock_delay=301, display_off=86400, dim_delay=0, dim_percent=1, restore_percent=100,
                     sleep_delay=900, sleep_action='hybrid-sleep', keep_awake=True, keep_unlocked=True,
                     lid_inhibit_sleep=True)
        self.assertEqual(self.policy(**valid, extra='ignored'), valid)
        self.delay.write_text('300')
        defaults = seat_power.load_power_policy(None, self.delay)
        for bad in (-1, 86401, 10**30, 60.0, True, '60', None, [60]):
            self.assertEqual(self.policy(lock_delay=bad, display_off=bad, dim_delay=bad, sleep_delay=bad), defaults)
        for bad in (0, 101, True, '50', 50.0):
            self.assertEqual(self.policy(dim_percent=bad, restore_percent=bad), defaults)
        for bad in (0, 1, 'true', None):
            self.assertEqual(self.policy(keep_awake=bad, keep_unlocked=bad, lid_inhibit_sleep=bad), defaults)
        for bad in ('Suspend', 'poweroff', "suspend'; reboot", ['suspend'], None):
            self.assertEqual(self.policy(sleep_action=bad), defaults)

    def test_vm_check_compatibility(self):
        self.delay.write_text('60')
        with patch.object(seat, 'start') as start:
            seat.monitor([], LOCK, self.delay, self.runtime)
            start.assert_called_once_with([], 'swayidle', '-w', 'timeout', '60', LOCK,
                                          'before-sleep', LOCK, 'lock', LOCK)
            self.delay.write_text('0')
            start.reset_mock()
            seat.monitor([], LOCK, self.delay)
            start.assert_called_once_with([], 'swayidle', '-w', 'before-sleep', LOCK, 'lock', LOCK)

    def test_full_pipeline(self):
        args = self.args(self.policy(lock_delay=300, display_off=360, dim_delay=240, sleep_delay=900))
        self.assertEqual(self.timeouts(args), ['240', '360', '300', '900'])
        off, resume, on = args[args.index('360') + 1:][:3]
        self.assertEqual(resume, 'resume')
        self.assertTrue(off.startswith("/usr/bin/wlopm --off '*'"))
        self.assertTrue(on.startswith("/usr/bin/wlopm --on '*'"))
        self.assertEqual(args[args.index('300') + 1], LOCK)
        self.assertTrue(args[args.index('900') + 1].endswith(' suspend'))
        self.assertEqual(args[-4:], ['before-sleep', LOCK, 'lock', LOCK])
        hybrid = self.args(self.policy(sleep_delay=900, sleep_action='hybrid-sleep'))
        self.assertTrue(hybrid[hybrid.index('900') + 1].endswith(' hybrid-sleep'))

    def test_keep_awake_and_keep_unlocked(self):
        settings = dict(lock_delay=300, display_off=360, dim_delay=240, sleep_delay=900)
        self.assertEqual(self.timeouts(self.args(self.policy(**settings, keep_awake=True))), ['240', '360', '300'])
        self.assertEqual(self.args(self.policy(**settings, keep_unlocked=True)),
                         ['-w', 'before-sleep', LOCK, 'lock', LOCK])
        self.assertNotIn('timeout', self.args(self.policy(lock_delay=0, sleep_delay=900, keep_awake=True)))

    def test_unusable_stages_are_left_out(self):
        self.assertEqual(self.timeouts(self.args(self.policy(
            lock_delay=300, dim_delay=240, dim_percent=75, restore_percent=75))), ['300'])
        policy = self.policy(lock_delay=300, display_off=360, dim_delay=240, sleep_delay=900)
        with patch.object(seat.shutil, 'which', return_value=None):
            self.assertEqual(self.timeouts(self.args(policy, wlopm_bin=None)), ['240', '300', '900'])
        self.assertEqual(self.timeouts(self.args(policy, runtime_dir=None)), ['360', '300'])

    def test_display_off_marker_follows_successful_blanking_and_wake(self):
        runtime = self.runtime / "room's display"
        runtime.mkdir()
        policy = self.policy(display_off=60)
        args = self.args(policy, runtime_dir=runtime, wlopm_bin='/usr/bin/true')
        off, _, on = args[args.index('60') + 1:][:3]
        marker = runtime / 'display-off'
        subprocess.run(['sh', '-c', off], check=True)
        self.assertTrue(marker.exists())
        subprocess.run(['sh', '-c', on], check=True)
        self.assertFalse(marker.exists())
        subprocess.run(['sh', '-c', off.replace('/usr/bin/true', '/usr/bin/false')], check=False)
        self.assertFalse(marker.exists())

    def test_commands_survive_the_shell(self):
        # swayidle passes each command to sh -c, so run one the same way.
        runtime = self.runtime / "it's $(touch pwned); a dir"
        runtime.mkdir()
        policy = self.policy(lock_delay=0, dim_delay=240, sleep_delay=900)
        args = self.args(policy, runtime_dir=runtime)
        commands = [args[args.index('240') + 1], args[args.index('resume') + 1], args[args.index('900') + 1]]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as control:
            control.bind(str(runtime / 'seat-control'))
            control.settimeout(5)
            for command, verb in zip(commands, (b'dim-apply', b'dim-restore', b'suspend')):
                subprocess.run(['sh', '-c', command], check=True, cwd=self.runtime, timeout=10)
                self.assertEqual(control.recv(64), verb)
                self.assertTrue(seat_power.accepts(verb))
        # The session is closing. This must not put a traceback in the log.
        result = subprocess.run(['sh', '-c', commands[1]], capture_output=True, timeout=10)
        self.assertEqual((result.returncode, result.stderr), (0, b''))
        self.assertFalse((self.runtime / 'pwned').exists())
        quoted = seat.build_swayidle_args('/a b/lock', policy)
        self.assertEqual(shlex.split(quoted[-1]), ['/a b/lock'])


class InhibitorTests(unittest.TestCase):
    def setUp(self):
        self.taken = []
        self.inhibit = self.enterContext(patch.object(seat_power, 'inhibit', side_effect=self.take))
        self.manager = seat_power.InhibitorManager()
        self.addCleanup(self.manager.close)

    def take(self, what, why):
        read, write = os.pipe()
        self.addCleanup(os.close, read)
        os.set_blocking(read, False)
        self.taken.append((what, why, read))
        return write

    def held(self):
        """Names of the inhibitors whose descriptor is still open."""
        names = []
        for what, _why, read in self.taken:
            try:
                os.read(read, 1)
            except BlockingIOError:
                names.append(what)
        return names

    def update(self, **values):
        self.manager.update(dict(seat_power.load_power_policy(None, None), **values))

    def test_transitions(self):
        self.update()
        self.assertEqual(self.held(), ['handle-power-key'])
        self.update(keep_awake=True)
        self.update(keep_awake=True)
        self.assertEqual(self.held(), ['handle-power-key', 'sleep'])
        self.update(keep_awake=True, lid_inhibit_sleep=True)
        self.assertEqual(self.held(), ['handle-power-key', 'sleep', 'handle-lid-switch'])
        self.update(keep_awake=True, keep_unlocked=True, lid_inhibit_sleep=True)
        self.assertEqual(self.held(), ['handle-power-key', 'handle-lid-switch', 'sleep:idle'])
        self.update(lid_inhibit_sleep=True)
        self.assertEqual(self.held(), ['handle-power-key', 'handle-lid-switch'])
        self.update()
        self.assertEqual(self.held(), ['handle-power-key'])
        self.assertEqual([call.args for call in self.inhibit.call_args_list], [
            ('handle-power-key', 'Power button handled by LumenStep'),
            ('sleep', 'Keep Awake active'), ('handle-lid-switch', 'Docked or custom lid policy'),
            ('sleep:idle', 'Keep Unlocked active')])
        self.update(keep_unlocked=True, lid_inhibit_sleep=True)
        self.manager.close()
        self.manager.close()
        self.assertEqual(self.held(), [])

    def test_bus_errors_are_retried(self):
        self.inhibit.side_effect = RuntimeError('no bus')
        with patch('sys.stderr'):
            self.update(keep_awake=True, lid_inhibit_sleep=True)
        self.assertEqual(self.held(), [])
        self.inhibit.side_effect = self.take
        self.update(keep_awake=True, lid_inhibit_sleep=True)
        self.assertEqual(self.held(), ['handle-power-key', 'sleep', 'handle-lid-switch'])

    def test_seat_follows_the_policy_file(self):
        with tempfile.TemporaryDirectory() as area:
            runtime = Path(area)
            policy = runtime / 'power-policy.json'
            policy.write_text('{"keep_awake": true}')

            def send(request):
                with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as channel:
                    channel.sendto(request, str(runtime / 'seat-control'))

            def wait(expected):
                deadline = time.monotonic() + 5
                while self.held() != expected and time.monotonic() < deadline:
                    time.sleep(.02)
                self.assertEqual(self.held(), expected)
            result = []
            with patch.object(seat_power, 'handle') as handle:
                thread = threading.Thread(daemon=True, target=lambda: result.append(seat.run(
                    runtime=runtime, installed=True, lock_cmd='/bin/true',
                    shell_cmd=('/bin/sh', '-c', f'while [ ! -e {shlex.quote(area)}/quit ]; do sleep .05; done'),
                    idle_monitor=lambda: subprocess.Popen(['sleep', '30']))))
                thread.start()
                wait(['handle-power-key', 'sleep'])
                send(b'hybrid-sleep')
                policy.write_text('{"lid_inhibit_sleep": true}')
                send(b'idle')
                wait(['handle-power-key', 'handle-lid-switch'])
                (runtime / 'quit').touch()
                thread.join(5)
            self.assertEqual(result, [0])
            self.assertEqual(self.held(), [])
            self.assertEqual([call.args[0] for call in handle.call_args_list], [b'hybrid-sleep', b'dim-restore'])


class InhibitCallTests(unittest.TestCase):
    def test_logind_arguments(self):
        with fake_gi():
            from gi.repository import GLib, Gio
            call = Gio.bus_get_sync.return_value.call_with_unix_fd_list_sync
            call.return_value = MagicMock(**{'unpack.return_value': (0,)}), MagicMock(**{'get.return_value': 42})
            self.assertEqual(seat_power.inhibit('sleep', 'Keep Awake active'), 42)
            GLib.Variant.assert_called_once_with('(ssss)', ('sleep', 'LumenStep', 'Keep Awake active', 'block'))
            self.assertEqual(call.call_args.args[:4], (
                'org.freedesktop.login1', '/org/freedesktop/login1', 'org.freedesktop.login1.Manager', 'Inhibit'))


# Reject what thinkpad_acpi rejects: a start threshold at or above the end.
STRICT_DRIVER = r"""
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
ssize_t write(int fd, const void *data, size_t size) {
    ssize_t (*next)(int, const void *, size_t);
    *(void **)&next = dlsym(RTLD_NEXT, "write");
    char link[64], path[PATH_MAX];
    snprintf(link, sizeof link, "/proc/self/fd/%d", fd);
    ssize_t length = readlink(link, path, sizeof path - 1);
    path[length < 0 ? 0 : length] = 0;
    char *name = strstr(path, "charge_control_");
    if (name) {
        int end = !strcmp(name, "charge_control_end_threshold"), other = -1;
        strcpy(name, end ? "charge_control_start_threshold" : "charge_control_end_threshold");
        FILE *file = fopen(path, "r");
        if (file) { if (fscanf(file, "%d", &other) != 1) other = -1; fclose(file); }
        int value = atoi(data);
        if (other >= 0 && (end ? other >= value : value >= other)) { errno = EINVAL; return -1; }
    }
    return next(fd, data, size);
}
"""


class ChargeLimitHelperTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        area = tempfile.TemporaryDirectory()
        cls.addClassCleanup(area.cleanup)
        build = Path(area.name)
        cls.helper = build / 'lumen-power-helper'
        subprocess.run(['gcc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
                        '-o', cls.helper, LOGIN_DIR / 'lumen-power-helper.c'], check=True)
        cls.driver = build / 'driver.so'
        subprocess.run(['gcc', '-shared', '-fPIC', '-o', cls.driver, '-x', 'c', '-', '-ldl'],
                       input=STRICT_DRIVER.encode(), check=True)

    def setUp(self):
        if os.geteuid() == 0:
            self.skipTest('The helper ignores its test paths as root')
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.area = Path(area.name)
        self.sysfs = self.area / 'class'
        self.sysfs.mkdir()
        self.udev = self.area / 'rules.d'
        self.udev.mkdir()
        self.rules = self.udev / '90-lumenstep-charge-limit.rules'

    def supply(self, name, **attributes):
        # Sysfs class entries are links to device directories.
        device = self.area / 'devices' / name
        device.mkdir(parents=True)
        for key, value in dict(dict(type='Battery'), **attributes).items():
            (device / key).write_text(f'{value}\n')
        (self.sysfs / name).symlink_to(device)
        return device

    def run_helper(self, *args, env=None):
        base = dict(LUMEN_POWER_HELPER_TEST='1', LUMEN_POWER_SYSFS_ROOT=str(self.sysfs),
                    LUMEN_POWER_UDEV_DIR=str(self.udev), LD_PRELOAD=str(self.driver))
        return subprocess.run([self.helper, *args], env=base if env is None else env,
                              capture_output=True, text=True, timeout=10)

    def limit(self, value, expected=0):
        result = self.run_helper('charge-limit', str(value))
        self.assertEqual(result.returncode, expected, result.stderr)
        return result

    def value(self, device, name):
        return int((device / name).read_text())

    def test_80_then_100_respects_the_driver(self):
        battery = self.supply('BAT0', scope='System', charge_control_start_threshold=95,
                              charge_control_end_threshold=100)
        self.supply('AC', type='Mains')
        self.limit(80)
        self.assertEqual(self.value(battery, 'charge_control_start_threshold'), 75)
        self.assertEqual(self.value(battery, 'charge_control_end_threshold'), 80)
        self.assertEqual(self.rules.stat().st_mode & 0o777, 0o644)
        text = self.rules.read_text()
        for part in ('SUBSYSTEM=="power_supply", KERNEL=="BAT*"', 'ATTR{charge_control_end_threshold}="80"',
                     'ATTR{charge_stop_threshold}="80"'):
            self.assertIn(part, text)
        self.assertEqual(list(self.udev.iterdir()), [self.rules])
        self.limit(80)

        self.limit(100)
        self.assertEqual(self.value(battery, 'charge_control_end_threshold'), 100)
        self.assertEqual(self.value(battery, 'charge_control_start_threshold'), 95)
        self.assertEqual(list(self.udev.iterdir()), [])
        self.limit(100)

    def test_custom_start_threshold_is_kept(self):
        battery = self.supply('BAT0', charge_control_start_threshold=40, charge_control_end_threshold=60)
        for limit in (80, 100):
            self.limit(limit)
            self.assertEqual(self.value(battery, 'charge_control_start_threshold'), 40)
            self.assertEqual(self.value(battery, 'charge_control_end_threshold'), limit)

    def test_stop_threshold_fallback_and_multiple_batteries(self):
        old = self.supply('BAT0', charge_start_threshold=96, charge_stop_threshold=100)
        end_only = self.supply('BAT1', charge_control_end_threshold=100)
        self.supply('BAT2')
        self.limit(80)
        self.assertEqual(self.value(old, 'charge_start_threshold'), 75)
        self.assertEqual(self.value(old, 'charge_stop_threshold'), 80)
        self.assertEqual(self.value(end_only, 'charge_control_end_threshold'), 80)

    def test_unsupported_hardware(self):
        self.assertIn('No system battery', self.limit(80, 3).stderr)
        mouse = self.supply('hidpp_battery_0', scope='Device', charge_control_end_threshold=100)
        mains = self.supply('AC', type='Mains', charge_control_end_threshold=100)
        self.supply('BAT0')
        # A link in place of the attribute is never followed.
        target = self.area / 'target'
        target.write_text('100\n')
        (self.supply('BAT1') / 'charge_control_end_threshold').symlink_to(target)
        self.limit(80, 3)
        self.assertEqual(target.read_text(), '100\n')
        for device in (mouse, mains):
            self.assertEqual(self.value(device, 'charge_control_end_threshold'), 100)
        self.assertFalse(self.rules.exists())

    def test_persistence_failures(self):
        self.supply('BAT0', charge_control_end_threshold=100)
        self.rules.mkdir()
        self.assertIn('Cannot update', self.limit(80, 1).stderr)
        self.assertEqual(list(self.udev.iterdir()), [self.rules])
        self.rules.rmdir()
        self.udev.rmdir()
        self.assertIn('may reset', self.limit(80).stderr)

    def test_hibernate_after(self):
        systemd = self.area / 'systemd'
        systemd.mkdir()
        log, systemctl = self.area / 'log', self.area / 'systemctl'
        systemctl.write_text(f'#!/bin/sh\necho "$@" >> {log}\n')
        systemctl.chmod(0o755)
        env = dict(LUMEN_POWER_HELPER_TEST='1', LUMEN_POWER_SYSTEMD_DIR=str(systemd),
                   LUMEN_POWER_SYSTEMCTL=str(systemctl), LUMEN_POWER_DMI_DIR=str(self.area),
                   LUMEN_POWER_POWER_DIR=str(self.area))
        vendor, modes = self.area / 'sys_vendor', self.area / 'mem_sleep'
        name = '60-lumenstep-hibernate.conf'
        sleep, lid = systemd / 'sleep.conf.d' / name, systemd / 'logind.conf.d' / name
        self.assertEqual(self.run_helper('hibernate-after', '0', env=env).returncode, 0)
        for minutes in ('120', '30'):
            result = self.run_helper('hibernate-after', minutes, env=env)
            self.assertEqual((result.returncode, result.stderr), (0, ''))
            self.assertIn(f'[Sleep]\nHibernateDelaySec={minutes}min\nHibernateOnACPower=no\n', sleep.read_text())
            self.assertIn('[Login]\nHandleLidSwitch=suspend-then-hibernate\n', lid.read_text())
            self.assertEqual({p.stat().st_mode & 0o777 for p in (sleep, lid)}, {0o644})
            self.assertEqual({p.parent.stat().st_mode & 0o777 for p in (sleep, lid)}, {0o755})
        self.assertEqual(self.run_helper('hibernate-after', '0', env=env).returncode, 0)
        self.assertEqual([*sleep.parent.iterdir(), *lid.parent.iterdir()], [])
        self.assertEqual(log.read_text(), 'reload systemd-logind.service\n' * 4)
        # The clock wakes a Chromebook only from S3.
        for name, offered, deep in (('LENOVO', '[s2idle] deep', False), ('Google', '[s2idle]', False),
                                    ('Google', '[s2idle] deep', True), ('Google', 's2idle [deep]', True)):
            vendor.write_text(name + '\n')
            modes.write_text(offered + '\n')
            self.assertEqual(self.run_helper('hibernate-after', '60', env=env).returncode, 0)
            self.assertEqual('MemorySleepMode=deep\n' in sleep.read_text(), deep, (name, offered))
            self.assertEqual(modes.read_text(), offered + '\n')
            self.assertEqual(self.run_helper('hibernate-after', '0', env=env).returncode, 0)
            self.assertEqual(modes.read_text().startswith('s2idle\n'), deep)

        for args in (('hibernate-after',), ('hibernate-after', ''), ('hibernate-after', '2'),
                     ('hibernate-after', '030'), ('hibernate-after', '-1'), ('hibernate-after', '30', '60')):
            self.assertEqual(self.run_helper(*args, env=env).returncode, 2, args)
        self.assertEqual(self.run_helper('hibernate-after', '30', env={}).returncode, 126)
        self.assertFalse(sleep.exists())
        systemctl.unlink()
        result = self.run_helper('hibernate-after', '30', env=env)
        self.assertEqual(result.returncode, 0)
        self.assertIn('after a restart', result.stderr)
        sleep.unlink()
        sleep.mkdir()
        self.assertEqual(self.run_helper('hibernate-after', '60', env=env).returncode, 1)

    def test_invalid_arguments(self):
        battery = self.supply('BAT0', charge_control_end_threshold=100)
        for args in ((), ('charge-limit',), ('charge-limit', '79'), ('charge-limit', '080'),
                     ('charge-limit', '80 '), ('charge-limit', ''), ('charge-limit', '80', '100'), ('limit', '80')):
            self.assertEqual(self.run_helper(*args).returncode, 2, args)
        self.assertEqual(self.value(battery, 'charge_control_end_threshold'), 100)

    def test_unprivileged_use_is_rejected(self):
        battery = self.supply('BAT0', charge_control_end_threshold=100)
        paths = dict(LUMEN_POWER_SYSFS_ROOT=str(self.sysfs), LUMEN_POWER_UDEV_DIR=str(self.udev))
        for env in (paths, dict(paths, LUMEN_POWER_HELPER_TEST='0'), dict(paths, LUMEN_POWER_HELPER_TEST='')):
            result = self.run_helper('charge-limit', '80', env=env)
            self.assertEqual(result.returncode, 126)
            self.assertIn('requires administrator privileges', result.stderr)
        self.assertEqual(self.value(battery, 'charge_control_end_threshold'), 100)


class MachinePowerTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(fake_gi())
        self.calls = []
        self.answers = {'CanPowerOff': ('yes',), 'CanReboot': ('challenge',), 'CanSuspend': ('yes',),
                        'ListSessions': ([],), 'ListInhibitors': ([],)}
        def fake(method, interactive=False):
            self.calls.append((method, interactive))
            return self.answers.get(method, ())
        self.enterContext(patch.object(seat_power, 'logind', fake))
        self.execute = self.enterContext(patch.object(seat_power, 'execute'))

    def test_private_channel_rechecks_policy_before_dispatch(self):
        server, client = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        thread = threading.Thread(target=seat_power.serve, args=(server, 'lock'), daemon=True)
        thread.start()
        with client:
            client.settimeout(2)
            def send(serial, **request):
                client.send(json.dumps(dict(serial=serial, **request)).encode())
                reply = json.loads(client.recv(1024))
                self.assertEqual(reply['serial'], serial)
                return reply
            revision = send(1, action='shutdown')['revision']
            self.answers['CanPowerOff'] = ('no',)
            self.assertIn('error', send(2, action='shutdown', confirm=revision))
            self.assertIn('error', send(3, action='Hibernate'))
            self.assertFalse(any(interactive for _, interactive in self.calls))
            self.assertIn('revision', send(4, action='restart'))
        thread.join(2)
        self.assertFalse(thread.is_alive())
        self.execute.assert_not_called()

    def test_confirm_and_recheck(self):
        for action, method in [('restart', 'Reboot'), ('shutdown', 'PowerOff')]:
            request = dict(action=action)
            state = seat_power.machine_request(request, 'lock')
            self.assertFalse(state['shared'])
            request['confirm'] = state['revision']
            self.assertTrue(seat_power.machine_request(request, 'lock')['accepted'])
            self.assertEqual(self.calls[-1], (method, True))
        self.assertEqual(len([k for k, interactive in self.calls if interactive]), 2)
        self.execute.assert_not_called()

    def test_changed_sessions_inhibitors_and_denial(self):
        request = dict(action='shutdown')
        request['confirm'] = seat_power.machine_request(request,'lock')['revision']
        self.answers['ListSessions'] = ([('other', 1001, 'private')],)
        self.assertIn('error', seat_power.machine_request(request,'lock'))
        state = seat_power.check_power('shutdown')
        self.assertTrue(state['shared'])
        self.assertNotIn('private', repr(state))
        request['confirm'] = state['revision']
        self.answers['ListInhibitors'] = ([('shutdown:sleep', 'secret', 'reason', 'block')],)
        self.assertIn('error', seat_power.machine_request(request,'lock'))
        self.answers['CanPowerOff'] = ('no',)
        self.assertIn('error', seat_power.machine_request(request,'lock'))
        self.assertFalse(any(interactive for _, interactive in self.calls))

    def test_suspend_requires_lock_and_no_arbitrary_methods(self):
        with self.assertRaises(KeyError):
            seat_power.machine_request({'action':'Hibernate'}, 'lock')
        self.execute.side_effect = OSError()
        with self.assertRaises(OSError):
            seat_power.machine_request(dict(action='suspend', confirm='suspend'), 'lock')
        self.execute.assert_called_once_with('lock')

    def test_charge_limit(self):
        with patch.object(seat_power, 'run_power_helper', return_value=True) as helper:
            for limit in (None, True, 0, 79, 100.0, '80', [80]):
                self.assertIn('error', seat_power.machine_request(
                    dict(action='charge-limit', limit=limit), 'lock'))
            self.assertIn('error', seat_power.machine_request(dict(action='charge-limit'), 'lock'))
            helper.assert_not_called()
            for limit in (80, 100):
                self.assertEqual(seat_power.machine_request(dict(action='charge-limit', limit=limit), 'lock'),
                                 dict(accepted=True, limit=limit))
                helper.assert_called_with('charge-limit', limit)
            helper.return_value = False
            self.assertEqual(
                seat_power.machine_request(dict(action='charge-limit', limit=80), 'lock'),
                dict(error='Charge limit authentication canceled or unsupported on this hardware.'))
        self.assertEqual(self.calls, [])
        self.assertFalse(seat_power.accepts(b'charge-limit 80'))

    def test_hibernate_after(self):
        with patch.object(seat_power, 'run_power_helper', return_value=True) as helper:
            for delay in (None, True, 120, 60.0, '3600', -1):
                self.assertIn('error', seat_power.machine_request(dict(action='hibernate-after', delay=delay), 'lock'))
            helper.assert_not_called()
            self.assertEqual(seat_power.machine_request(dict(action='hibernate-after', delay=7200), 'lock'),
                             dict(accepted=True, delay=7200))
            helper.assert_called_once_with('hibernate-after', 120)
            helper.return_value = False
            self.assertIn('error', seat_power.machine_request(dict(action='hibernate-after', delay=0), 'lock'))
        self.assertFalse(seat_power.accepts(b'hibernate-after 0'))

    def test_charge_limit_helper_command(self):
        with patch.object(seat_power.subprocess, 'run') as run, patch('sys.stderr'):
            for code, stderr in ((0, b''), (3, b'No battery'), (126, b'\xff')):
                run.return_value = subprocess.CompletedProcess([], code, stderr=stderr)
                self.assertEqual(seat_power.run_power_helper('charge-limit', 80), code == 0)
            self.assertEqual(run.call_args.args, (
                ['/usr/lib/lumenstep/as-root', '/usr/libexec/lumen-power-helper', 'charge-limit', '80'],))
            self.assertEqual(run.call_args.kwargs['timeout'], 120)
            self.assertEqual(run.call_args.kwargs['stdin'], subprocess.DEVNULL)
            for error in (OSError(), subprocess.TimeoutExpired('as-root', 120)):
                run.side_effect = error
                self.assertFalse(seat_power.run_power_helper('charge-limit', 80))


if __name__ == '__main__':
    unittest.main()
