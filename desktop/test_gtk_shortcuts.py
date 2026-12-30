# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive GTK's own action routing, shortcut hints and live profile changes."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('requires desktop/gtk-shortcuts-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, Gtk

APP = 'org.example.Drawing'
LOG = Path('/tmp/dispatched')


def probe(app):
    window = Gtk.ApplicationWindow(application=app, title='Drawing')
    model, menu = Gio.Menu(), Gio.Menu()
    for owner, command, title in ((app, 'app.export', 'Export'), (window, 'win.crop', 'Crop')):
        action = Gio.SimpleAction.new(command.split('.')[1], None)
        action.connect('activate', lambda a, _: LOG.write_text(LOG.read_text() + a.get_name()))
        owner.add_action(action)
        menu.append(title, command)
    app.set_accels_for_action('app.export', ['<Control>e'])
    app.set_accels_for_action('app.other', ['<Control>o'])
    app.set_accels_for_action('app.open::private', ['<Control>p'])
    model.append_submenu('File', menu)
    app.set_menubar(model)
    window.add(Gtk.Button(label='Canvas'))
    window.show_all()


def wait(ready, seconds=4):
    until = time.monotonic() + seconds
    while time.monotonic() < until:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if ready():
            return
        time.sleep(.01)
    raise AssertionError(ready)


def exercise():
    import actions_broker
    import input_devices
    from native_panel import Menu
    runtime = Path(os.environ['LUMEN_RUN'])
    profile = input_devices.Profile(runtime, Path.home())
    LOG.touch()
    keyboard = subprocess.Popen(['/opt/lumen/lumen-vkbd'], stdin=subprocess.PIPE, text=True)
    def ctrl(letter):
        print(json.dumps(dict(cmd='key', key=letter, mods=4)), file=keyboard.stdin, flush=True)
    client = subprocess.Popen([sys.executable, '-B', __file__, 'probe'],
                              env=dict(os.environ, GTK3_MODULES='/tmp/gtk-shortcuts.so'))
    try:
        snapshot = runtime / 'lumen-active'
        wait(lambda: snapshot.exists() and b'GMenu' in snapshot.read_bytes())
        surface, _, kind, *entry, _ = snapshot.read_bytes().decode().split('\0')
        active = (surface, 'Drawing', kind, *entry)
        gm = SimpleNamespace(bus=Gio.bus_get_sync(Gio.BusType.SESSION), current=active,
                             generation=1, active=lambda: active)
        desktop = SimpleNamespace(settings=SimpleNamespace(inputs=profile), global_menu=gm)
        session = actions_broker.AppMenuSession(desktop, active, 1, None)
        panel = Menu(SimpleNamespace(global_menu=gm, changed=lambda *_: setattr(panel, 'cache', None)), '')
        panel.gtk(*entry)
        def rows():
            return {r['label']: r for r in session.commands()}
        wait(lambda: 'Crop' in rows() and rows()['Crop']['enabled'])
        crop, export = rows()['Crop'], rows()['Export']
        assert crop['can_change_shortcut'] and export['shortcut'] == 'Ctrl+E'
        gm.generation += 1
        assert not session.edit_shortcut(crop['id'], crop['menu_path'])
        gm.generation -= 1
        assert not session.edit_shortcut(crop['id'], 'File → Another Command')
        assert not profile.app_catalog
        key = session.edit_shortcut(crop['id'], crop['menu_path'])
        assert 'Ctrl+O' in profile.app_reserved[APP]
        assert 'Ctrl+P' in profile.app_reserved[APP]
        assert 'private' not in str(session.groups['app'].get_action_state('lumen-shortcuts'))
        other = session.edit_shortcut(export['id'], export['menu_path'])
        profile.change('appShortcuts', {key: ['Ctrl+E'], other: ['Ctrl+K']})
        wait(lambda: rows()['Crop']['shortcut'] == 'Ctrl+E')
        wait(lambda: panel.rows() and any(r.get('shortcut') == 'Ctrl+E' and r['title'] == 'Crop'
                                         for r in panel.rows()[0]['children']))
        ctrl('e')
        wait(lambda: LOG.read_text() == 'crop')
        ctrl('k')
        wait(lambda: LOG.read_text() == 'cropexport')
        profile.change('appShortcuts', {})
        wait(lambda: rows()['Export']['shortcut'] == 'Ctrl+E' and not rows()['Crop']['shortcut'])
        ctrl('e')
        wait(lambda: LOG.read_text() == 'cropexportexport')
        session.stop()
        Path('/tmp/passed').touch()
        print('GTK app and window commands, reassignment, panel hints and restore passed.')
    finally:
        keyboard.stdin.close()
        keyboard.wait(timeout=3)
        client.terminate()
        client.wait(timeout=3)


if 'probe' in sys.argv:
    app = Gtk.Application(application_id=APP)
    app.connect('activate', probe)
    app.run([])
else:
    try:
        exercise()
    finally:
        subprocess.run(['/opt/lumen/labwc-native', '--exit'])
