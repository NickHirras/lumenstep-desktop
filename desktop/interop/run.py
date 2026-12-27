# SPDX-License-Identifier: GPL-2.0-or-later
"""Observe the same running clients through two complete mode changes."""
from datetime import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import time

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, GLib, Gtk
from appearance import AppearancePane, compute_palette
from toolkit import BUTTON_LAYOUT

# What the HIG fills a button with. The GTK themes take it as it is, whatever the accent.
BUTTON = {mode: colors['button'].lower()
          for mode, colors in json.loads(Path('/hig/tokens.json').read_text())['palette'].items()}


def verify(mode):
    dark = mode == 'dark'
    theme = 'LumenStep-' + mode
    palette = compute_palette(mode)
    colors = '#%02x%02x%02x' % palette['card_bg'] + ' ' + BUTTON[mode]
    ink = '#e8edf6' if dark else '#202b43'
    wanted = (colors, f'GTK3 {theme}', f'GTK4 {theme}', BUTTON_LAYOUT, ink,
              f'Adw {dark} lumen-icons', 'Qt Dark #151923' if dark else 'Qt Light #f3f5f9',
              'BROWSER-' + mode.upper())
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    end = time.monotonic() + 18
    while True:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        scheme, = bus.call_sync('org.freedesktop.portal.Desktop', '/org/freedesktop/portal/desktop',
            'org.freedesktop.portal.Settings', 'Read',
            GLib.Variant('(ss)', ('org.freedesktop.appearance', 'color-scheme')),
            None, Gio.DBusCallFlags.NONE, 5000, None).unpack()
        layout, = bus.call_sync('org.freedesktop.portal.Desktop', '/org/freedesktop/portal/desktop',
            'org.freedesktop.portal.Settings', 'Read',
            GLib.Variant('(ss)', ('org.gnome.desktop.wm.preferences', 'button-layout')),
            None, Gio.DBusCallFlags.NONE, 5000, None).unpack()
        windows = subprocess.check_output(['wlrctl', 'toplevel', 'list'], text=True)
        lines = windows.splitlines()
        gtk3_ok = any(
            f'GTK3 {theme}' in line and BUTTON_LAYOUT in line and f'{ink} split' in line
            for line in lines
        )
        gtk4_ok = any(
            f'GTK4 {theme}' in line and BUTTON_LAYOUT in line and 'split' in line
            for line in lines
        )
        if (scheme == (1 if dark else 2) and layout == BUTTON_LAYOUT
                and gtk3_ok and gtk4_ok
                and all(token in windows for token in wanted)
                and (dark or 'LumenStep-dark' not in windows)):
            print(f'{mode}: portal {scheme} layout {layout}, ' + ', '.join(wanted))
            return
        if time.monotonic() > end:
            raise RuntimeError(f'Expected {mode}, got portal {scheme} layout {layout} and windows {windows}')
        time.sleep(.15)


window = Gtk.Window()
box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
window.add(box)
now = datetime(2026, 1, 1, 12)
pane = AppearancePane(box, window, False, now_fn=lambda: now)
window.show_all()
clients = []
try:
    for name in ('gtk', 'gtk4', 'qt', 'adw'):
        clients.append(subprocess.Popen([sys.executable, '-B', '/desktop/interop/probe.py', name]))
    with Path('/tmp/browser.log').open('w') as log:
        browser = os.getenv('BROWSER', 'google-chrome')
        print('Testing', browser)
        clients.append(subprocess.Popen([browser, '--ozone-platform=wayland', '--no-first-run',
            '--no-default-browser-check', '--user-data-dir=/tmp/test-browser', '--disable-gpu',
            '--disable-background-networking', 'file:///tmp/page.html'], stdout=log, stderr=log))
    for mode in ('light', 'dark', 'light'):
        pane.mode_buttons[mode].set_active(True)
        verify(mode)
        assert all(client.poll() is None for client in clients)
    pane.mode_buttons['auto'].set_active(True)
    for hour, mode in [(19, 'dark'), (7, 'light')]:
        now = datetime(2026, 1, 2 if hour == 7 else 1, hour)
        pane.check_schedule()
        verify(mode)
        assert all(client.poll() is None for client in clients)
except Exception:
    if Path('/tmp/browser.log').exists():
        print(Path('/tmp/browser.log').read_text(errors='replace')[-1500:])
    raise
finally:
    for client in clients:
        client.terminate()
    for client in clients:
        client.wait(timeout=10)
