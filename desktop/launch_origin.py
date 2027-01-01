# SPDX-License-Identifier: GPL-2.0-or-later
"""Open an app on the display where it was asked for.

An app can take seconds to show its window, and by then the pointer may be on
another display. So the compositor hears of a launch before it starts:
desktop/launch-origin.h keeps the display and finds the window that belongs to
it. A request by keyboard names its display with `at`. Without a name, the
compositor takes the display under the pointer at the time of the launch.
"""
from contextlib import contextmanager
import secrets

try:
    from gi.repository import Gio
except ImportError:    # capture.py and others are also read without a desktop
    Gio = None

LINE = 250      # what the compositor reads at once, less the end of the line
_output = ''


@contextmanager
def at(output):
    """Whatever opens inside was asked for on this display."""
    global _output
    before, _output = _output, output if isinstance(output, str) else ''
    try:
        yield
    finally:
        _output = before


def bind(action):
    """Keep the display for an action that runs later."""
    output = _output

    def run(*args):
        with at(output):
            return action(*args)
    return run


def begin(desktop, *apps, token=''):
    """Tell the compositor of a launch, and return the activation token for the app.

    The app IDs find the window of an app that already runs, and so never gets the token.
    """
    token = token or 'lumen-' + secrets.token_hex(12)
    send = getattr(getattr(desktop, 'switcher', None), 'send_command', None)
    if send is None or not token.isprintable() or ' ' in token or len(token) > 127:
        return token
    output = _output if _output and len(_output) < 64 and not any(c.isspace() for c in _output) else '-'
    line = f'launch_origin {token} {output} '
    separator = ''
    for app in dict.fromkeys(apps):
        if app and app.isprintable() and len((line + separator + app).encode()) < LINE:
            line += separator + app
            separator = '\t'
    send(line)
    return token


def app_ids(app):
    """The app IDs that the windows of a desktop entry may have."""
    ids = [(app.get_id() or '').removesuffix('.desktop')]
    if isinstance(app, Gio.DesktopAppInfo):
        ids.append(app.get_startup_wm_class())
    return [name for name in ids if name]


class Context(Gio.AppLaunchContext if Gio else object):
    """Hands the token to an app that GIO starts, or asks on the session bus to open."""

    def __init__(self, token):
        super().__init__()
        self.token = token
        # GIO gives these only to entries that ask for StartupNotify.
        self.setenv('XDG_ACTIVATION_TOKEN', token)
        self.setenv('DESKTOP_STARTUP_ID', token)

    def do_get_startup_notify_id(self, _info, _files):
        return self.token
