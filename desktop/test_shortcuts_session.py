# SPDX-License-Identifier: GPL-2.0-or-later
"""A private account, real Settings and a real compositor. See shortcuts-test."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import traceback
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/shortcuts-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk
import input_devices
import shell


def pump(seconds=.4):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        time.sleep(.01)


def run(*args):
    child = subprocess.Popen(args, stdout=subprocess.PIPE, text=True)
    while child.poll() is None:
        pump(.03)
    assert not child.returncode, args
    return child.stdout.read()


def look(*press):
    return json.loads(run(sys.executable, '-B', '/desktop/test_usage_session.py', 'look', 'Settings', *press))


def press(name):
    look(name)
    pump()


def key(*args):
    run('wtype', *args)
    pump()


def shot(name):
    run('grim', '-o', 'HEADLESS-1', '/out/' + name + '.png')


def exercise():
    settings.inputs = input_devices.Profile(Path(os.environ['LUMEN_RUN']), Path.home())
    settings.show('keyboard', focus_key='input.shortcuts')
    pump(2)
    assert 'Keyboard Shortcuts…' in look()
    press('Keyboard Shortcuts…')
    shot('shortcuts')
    assert 'Focus Menu Bar, primary, Super+M' in look()
    # Search by typing, move to the matching command and start recording.
    key('focus menu')
    key('-k', 'Return', '-k', 'Return')
    shot('record')
    with patch.object(desktop.notifications, 'toggle') as notifications:
        key('-M', 'logo', '-k', 'n', '-m', 'logo')
        shot('conflict')
        assert 'Reassign' in look(), look()
        notifications.assert_not_called()
    key('-k', 'Return')
    assert settings.inputs.snapshot()['shortcuts']['menu'] == ['Super+N'], settings.inputs.values
    assert not settings.inputs.snapshot()['shortcuts']['notifications']
    actions = desktop.clipboard.actions._desktop_commands(False)
    assert not next(a['shortcut'] for a in actions if a['id'] == 'desktop:notifications')
    with patch.object(desktop.notifications, 'focus_panel') as focus:
        key('-M', 'logo', '-k', 'n', '-m', 'logo')
        pump()
        focus.assert_called_once_with(menu=True)
    key('-M', 'ctrl', '-k', 'z', '-m', 'ctrl')
    assert settings.inputs.snapshot()['shortcuts'] == input_devices.DEFAULT_KEYS
    print('Recorded a conflicting shortcut without executing it, reassigned live and undid both changes.')

    press('Find by Shortcut…')
    key('-M', 'alt', '-k', 'd', '-m', 'alt')
    assert 'Dictation, alternate, Alt+D' in look(), look()
    shot('lookup')
    press('Dictation, alternate, Alt+D')
    key('-k', 'Tab', '-k', 'Return')
    press('Save')
    assert settings.inputs.snapshot()['shortcuts']['dictation'] == ['Super+D']
    press('Find by Shortcut…')
    key('-M', 'logo', '-k', 'l', '-m', 'logo')
    assert 'Super+L is reserved for Lock Screen.' in look(), look()
    press('Find by Shortcut…')
    key('-M', 'logo', '-k', 'F10', '-m', 'logo')
    press('Open System Menu, alternate, Add Alternate…')
    key('-k', 'F10')
    assert any('Received F10.' in name for name in look()), look()
    press('Try Again')
    key('-M', 'logo', '-M', 'shift', '-k', 'm', '-m', 'shift', '-m', 'logo')
    press('Save')
    assert settings.inputs.snapshot()['shortcuts']['panel'] == ['Super+F10', 'Super+Shift+M']
    with patch.object(desktop.notifications, 'focus_panel') as focus:
        key('-M', 'logo', '-M', 'shift', '-k', 'm', '-m', 'shift', '-m', 'logo')
        pump()
        focus.assert_called_once_with(menu=False)
    shot('alternate')
    press('Open System Menu, primary, Super+F10')
    key('-k', 'Escape')
    assert 'Open System Menu, primary, Super+F10' in look(), look()
    press('Restore Desktop & Navigation')
    press('Save')
    assert settings.inputs.snapshot()['shortcuts']['panel'] == ['Super+F10']
    assert settings.inputs.snapshot()['shortcuts']['dictation'] == ['Super+D']
    press('Restore All Desktop Shortcuts…')
    press('Save')
    assert settings.inputs.snapshot()['shortcuts'] == input_devices.DEFAULT_KEYS
    press('Find by Shortcut…')
    key('-M', 'logo', '-k', 'slash', '-m', 'logo')
    press('Actions, primary, Super+/')
    key('-M', 'logo', '-k', 'b', '-m', 'logo')
    press('Save')
    assert any(label == 'Actions…     Super+B' for label, _ in desktop.build_system_menu())
    press('Find by Shortcut…')
    key('-M', 'logo', '-k', 'b', '-m', 'logo')
    press('Actions, primary, Super+B')
    press('Restore Default')
    press('Save')
    assert settings.inputs.snapshot()['shortcuts'] == input_devices.DEFAULT_KEYS
    assert any(label == 'Actions…     Super+/' for label, _ in desktop.build_system_menu())
    print('Found and removed Alt+D, protected Lock, distinguished F10, added an alternate and restored defaults.')

    settings.show('shortcuts', focus_key='keys.set.arrange')
    pump()
    key('-M', 'ctrl', '-M', 'logo', '-k', 'b', '-m', 'logo', '-m', 'ctrl')
    assert 'Save' in look(), look()
    press('Save')
    assert settings.inputs.snapshot()['shortcuts']['arrange'] == ['Ctrl+Super+B']
    key('-M', 'ctrl', '-k', 'z', '-m', 'ctrl')
    assert settings.inputs.snapshot()['shortcuts'] == input_devices.DEFAULT_KEYS
    press('Find by Shortcut…')
    key('-M', 'logo', '-k', 'Right', '-m', 'logo')
    assert 'Tile Window to Right Half, primary, Super+Right' in look()
    shot('tile')
    app = 'org.example.Drawing'
    crop = input_devices.app_command(app, 'crop:', 'Drawing', 'Crop', [])
    export = input_devices.app_command(app, 'export:', 'Drawing', 'Export…', ['Ctrl+E'])
    settings.inputs.offer_commands(app, dict((crop, export)), {})
    settings.show('shortcuts', focus_key='keys.set.' + crop[0])
    pump()
    assert not settings.note
    shot('app-record')
    key('-M', 'ctrl', '-k', 'e', '-m', 'ctrl')
    shot('app-conflict')
    assert 'Reassign' in look(), look()
    press('Reassign')
    assert settings.inputs.snapshot()['appShortcuts'] == {crop[0]: ['Ctrl+E'], export[0]: []}
    press('Customized only')
    shot('app-edits')
    key('-M', 'ctrl', '-k', 'z', '-m', 'ctrl')
    assert settings.inputs.snapshot()['appShortcuts'] == {}
    print('Desktop deep link, expanded modifiers, tile lookup, app conflict, reassignment and Undo passed.')


subprocess.Popen(['wtype', '-s', '3600000', '-k', 'Shift_L'])
with patch.object(shell, 'choose_startup_app', return_value=None):
    desktop = shell.Desktop()
    settings = desktop.settings
    failed = False
    try:
        pump(2)
        exercise()
    except BaseException:
        traceback.print_exc()
        failed = True
        shot('failure')
    finally:
        if settings.process and settings.process.poll() is None:
            settings.process.terminate()
        settings.time_zone_follower.stop()
        settings.printer_service.shutdown()
        settings.bluetooth_service.shutdown()
        if desktop.layers:
            desktop.layers.stop()
sys.stdout.flush()
os._exit(failed)
