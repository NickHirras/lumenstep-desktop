# SPDX-License-Identifier: GPL-2.0-or-later
"""Keep desktop/test_*.py away from the runtime sockets of a real login.

Every test module calls `testenv.isolate()` before it imports desktop code,
because several modules read LUMEN_RUN or XDG_RUNTIME_DIR once, at import.
A test run from an installed session inherits both, along with the session bus,
so without this a test broker unlinks and rebinds the live panel's sockets.
"""
from __future__ import annotations

import atexit
import os
import shutil
import tempfile

# Set by the *-test scripts that run tests inside their own nested compositor,
# where the tests must reach the shell and services the script started.
HARNESS = ('LUMEN_PODMAN_INTEGRATION', 'LUMEN_ACTIONS_TEST', 'LUMEN_CLIPBOARD_TEST',
           'LUMEN_QUICK_INSERT_TEST', 'LUMEN_CAPTURE_TEST')

# Exported by the session. Tests that need one of these set it themselves.
SESSION = ('LUMEN_RUN', 'LUMEN_CONFIG_ROOT', 'LUMEN_SEAT_RUNTIME', 'LUMEN_SESSION', 'LUMEN_LOGIN',
           'LUMEN_INSTALLED', 'LUMEN_PERSONAL', 'LUMEN_LOGS', 'LABWC_PID',
           'LUMEN_SENTRY_SHELL_DSN', 'LUMEN_SENTRY_NATIVE_DSN', 'LUMEN_CRASH_REPORTS_CONFIG',
           'LUMEN_CRASH_REPORTS_ALLOW', 'LUMEN_PROBLEM_REPORT_ALLOW', 'LUMEN_SENTRY_TRACES_SAMPLE_RATE', 'SENTRY_DSN',
           'LUMEN_USAGE_PULSE_CONFIG', 'LUMEN_USAGE_PULSE_STATE_DIR', 'LUMEN_USAGE_PULSE_URL',
           'LUMEN_USAGE_PULSE_ALLOW')

_done = False


def _login_path(value):
    """logind puts every real login's runtime directory under /run/user."""
    return '/run/user/' in (value or '')


def isolate(integration=False):
    """Give this process a private runtime directory, once.

    Pass integration=True when a script is about to drive the session it was
    started in. That keeps the environment, and refuses a real login.
    """
    global _done
    if integration or any(os.environ.get(name) for name in HARNESS):
        live = [name for name in ('XDG_RUNTIME_DIR', 'LUMEN_RUN') if _login_path(os.environ.get(name))]
        if live:
            raise SystemExit(f'Refusing to run against a real login ({", ".join(live)} is under /run/user). '
                             'Use the desktop/*-test script for this scenario.')
        _done = True
    if _done:
        return
    _done = True
    inherited = [os.environ[name] for name in ('XDG_RUNTIME_DIR', 'LUMEN_RUN') if os.environ.get(name)]
    root = tempfile.mkdtemp(prefix='lumen-test-')
    owner = os.getpid()
    atexit.register(lambda: os.getpid() == owner and shutil.rmtree(root, ignore_errors=True))

    # A compositor socket is only ever connected to, so keep the display usable.
    display = os.environ.get('WAYLAND_DISPLAY')
    if display and not os.path.isabs(display) and os.environ.get('XDG_RUNTIME_DIR'):
        os.environ['WAYLAND_DISPLAY'] = os.path.join(os.environ['XDG_RUNTIME_DIR'], display)
    # Test services must not take names on the login's bus. dbus-run-session's
    # private address is elsewhere and is kept.
    if _login_path(os.environ.get('DBUS_SESSION_BUS_ADDRESS')):
        os.environ['DBUS_SESSION_BUS_ADDRESS'] = f'unix:path={root}/no-session-bus'
    if any(os.environ.get('LUMEN_OUT', '').startswith(path + os.sep) for path in inherited):
        del os.environ['LUMEN_OUT']
    for name in SESSION:
        os.environ.pop(name, None)
    # No test may change this computer as root. One that needs a stand-in names it.
    os.environ['LUMEN_AS_ROOT'] = '/nonexistent'
    # About counts the deleted files that this account's programs hold. A test reads none of the host's.
    os.environ.setdefault('LUMEN_TEST_HELD_SPACE', '')
    # Tests never inherit the host account's crash-reporting or weekly-usage preference or send events online.
    os.environ.setdefault('LUMEN_CRASH_REPORTS_DISABLED', '1')
    os.environ.setdefault('LUMEN_PROBLEM_REPORT_DISABLED', '1')
    os.environ['LUMEN_CRASH_REPORTS_CONFIG'] = os.path.join(root, 'crash-reports.json')
    os.environ['LUMEN_CRASH_REPORTS_STATE_DIR'] = os.path.join(root, 'crash-reports')
    os.environ.setdefault('LUMEN_USAGE_PULSE_DISABLED', '1')
    os.environ['LUMEN_USAGE_PULSE_CONFIG'] = os.path.join(root, 'usage-pulse.json')
    os.environ['LUMEN_USAGE_PULSE_STATE_DIR'] = os.path.join(root, 'usage-pulse')
    os.environ.pop('LUMEN_USAGE_PULSE_URL', None)
    # Device batteries are remembered for the account, and no test writes the host's.
    os.environ['LUMEN_DEVICE_BATTERY_STATE'] = os.path.join(root, 'device-batteries.json')
    # LUMEN_RUN stays unset, so a test that sets only XDG_RUNTIME_DIR is obeyed.
    os.environ['XDG_RUNTIME_DIR'] = root
