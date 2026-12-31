# SPDX-License-Identifier: GPL-2.0-or-later
"""Keyboard-only global menus. Run with bash desktop/panel-keys-test."""
import os
from pathlib import Path
import subprocess
import time
import unittest

if __name__ != '__main__':
    raise unittest.SkipTest('requires desktop/panel-keys-test')
import testenv
testenv.isolate(integration=True)
import gi
gi.require_version('Atspi', '2.0')
gi.require_version('Dbusmenu', '0.4')
from gi.repository import Atspi, Dbusmenu, Gio, GLib

from test_tray import ITEM
import tray

Atspi.init()
desktop = Atspi.get_desktop(0)
out = Path('/out')
active = Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-active')


def wait(check):
    end = time.monotonic() + 5
    while time.monotonic() < end:
        while GLib.MainContext.default().iteration(False):
            pass
        try:
            result = check()
            if result:
                return result
        except GLib.Error:
            pass  # A transient window may have closed during enumeration.
        time.sleep(.04)
    raise AssertionError(f'Timed out at line {check.__code__.co_firstlineno}')


def children(node):
    for i in range(node.get_child_count()):
        child = node.get_child_at_index(i)
        if child:
            yield child


def menu_items():
    shell.clear_cache()
    for window in children(shell):
        for view in children(window):
            if view.get_role() == Atspi.Role.MENU:
                yield from children(view)


def focused():
    return next((item.get_name() for item in menu_items()
                 if item.get_state_set().contains(Atspi.StateType.FOCUSED)), '')


def expect(name):
    print('Focus:', name)
    wait(lambda: focused().startswith(name))


def keys(*args):
    subprocess.run(['wtype', *args], check=True)


def menu():
    keys('-M', 'logo', '-k', 'm', '-m', 'logo')


def shot(name, rect):
    subprocess.run(['grim', '-g', rect, str(out / (name + '.png'))], check=True)


def returned():
    wait(lambda: active.read_bytes().startswith(owner + b'\0'))


def reveal(query, name, *, via='keyboard', second=False, capture=None):
    def reveal_button():
        app = next((a for a in children(desktop) if a.get_name() == 'LumenActions'), None)
        if not app:
            return
        app.clear_cache()
        stack = [app]
        while stack:
            node = stack.pop()
            if node.get_name() == 'Reveal in Menu' and node.get_state_set().contains(Atspi.StateType.SHOWING):
                return node
            stack.extend(children(node))

    keys('-M', 'logo', '-k', 'slash', '-m', 'logo')
    wait(lambda: b'LumenActions\0' in active.read_bytes())
    keys('-s', '200', query)
    control = wait(reveal_button)
    if second:
        keys('-k', 'Down', '-s', '100')
    if capture:
        shot(capture, '590,220 420x560' if not capture.endswith('-dark') else '0,0 430x450')
    if via == 'accessibility':
        assert control.get_action_iface().do_action(0)
    elif via == 'pointer':
        # Center of the footer button on the 1600 × 1000 test output.
        os.write(3, b'800 688\n')
        time.sleep(.12)
        os.write(3, b'down\nup\n')
    else:
        keys('-M', 'ctrl', '-k', 'Return', '-m', 'ctrl')
    expect(name)


shell = wait(lambda: next((app for app in children(desktop) if app.get_name() == 'LumenShell'), None))
menu()
expect('LumenStep system menu')
keys('-k', 'Escape')
(out / 'launch').write_text('Editor')
wait(lambda: b'LumenEditor\0DBusMenu' in active.read_bytes())
owner = active.read_bytes().split(b'\0')[0]
time.sleep(.6)
keys('Selected text', '-M', 'ctrl', '-k', 'a', '-m', 'ctrl')
(out / 'focus-app-menu').write_text('wl-999999-1')
wait(lambda: not (out / 'focus-app-menu').exists())
returned()
menu()
expect('Editor')
shot('focus', '0,0 720x320')
keys('-k', 'Home', '-k', 'Left')
expect('Help')
keys('fi')
expect('File')
keys('-k', 'Down', 'open w')
expect('Open with Encoding')
keys('-k', 'Right')
expect('UTF-8')
shot('submenu', '0,0 720x480')
keys('-k', 'Escape')
expect('Open with Encoding')
keys('-k', 'Escape')
expect('File')
keys('-k', 'Tab')
expect('Notifications')
keys('-k', 'Right')
expect('Quick Settings')
shot('status', '1110,0 490x170')
keys('-M', 'shift', '-k', 'Tab', '-m', 'shift')
expect('File')
keys('-k', 'Tab')
expect('Quick Settings')
keys('-k', 'Return')
time.sleep(.5)
shot('settings', '1110,0 490x640')
keys('-k', 'Escape')
returned()
keys('-M', 'ctrl', '-k', 'c', '-m', 'ctrl', '-s', '300')
assert subprocess.check_output(['wl-paste', '-n'], timeout=3) == b'Selected text'
keys('-k', 'F10')
expect('Editor')
keys('-k', 'Right', '-k', 'Return', 'ss')
expect('Save As')
keys('-k', 'Home', 'save a')
expect('Save As')
menu()
returned()
keys('-M', 'logo', '-k', 'F10', '-m', 'logo', '-s', '450', '-k', 'l')
expect('End Nested Session')
keys('-k', 'Escape')
returned()

# A real pointer move takes over the highlight. The first keyboard move
# resumes there, even when the pointer stays on the old heading.
subprocess.run(['wl-copy', 'Before Copy'], check=True, stdout=subprocess.DEVNULL)
menu()
expect('Editor')
os.write(3, b'134 18\n135 18\n')  # desktop/test's virtual pointer over File
expect('File')
keys('-k', 'Down')
expect('New Tab')
keys('-k', 'Right')
wait(lambda: focused() and not focused().startswith('New Tab'))
keys('copy')
expect('Copy, Ctrl+C')
keys('-k', 'Return')
returned()
wait(lambda: subprocess.check_output(['wl-paste', '-n'], timeout=3) == b'Selected text')

# Exercise the other end of the panel, then close a real popover.
menu()
expect('Editor')
keys('-M', 'shift', '-k', 'Tab', '-m', 'shift')
expect('Date and time')
keys('-k', 'Return', '-s', '500')
shot('calendar', '1110,0 490x560')
keys('-k', 'Escape')
returned()

menu()
expect('Editor')
keys('-k', 'Tab')
expect('Notifications')
keys('-k', 'Return', '-s', '550')
shot('notifications', '1110,0 490x560')
keys('-k', 'Escape')
returned()

# Register a tray app with both a primary action and a menu. Keyboard
# navigation should open its exported menu, never launch the primary action.
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
root = Dbusmenu.Menuitem.new_with_id(0)
disabled = Dbusmenu.Menuitem.new_with_id(2)
disabled.property_set('label', 'Unavailable')
disabled.property_set_bool('enabled', False)
root.child_append(disabled)
child = Dbusmenu.Menuitem.new_with_id(1)
child.property_set('label', 'Test command')
invoked = []
child.connect('item-activated', lambda *_: invoked.append(True))
root.child_append(child)
server = Dbusmenu.Server.new('/Menu')
server.set_root(root)
props = dict(Menu=GLib.Variant('o', '/Menu'), Title=GLib.Variant('s', 'Sample tray'),
             Status=GLib.Variant('s', 'Active'))
bus.register_object('/Sample', ITEM, None, lambda *args: props[args[-1]], None)
bus.call_sync(tray.WATCHER, tray.PATH, tray.WATCHER, 'RegisterStatusNotifierItem',
              GLib.Variant('(s)', ('/Sample',)), None, 0, 2000, None)
menu()
expect('Editor')
keys('-k', 'Tab')
wait(lambda: any(item.get_name() == 'Sample tray' for item in menu_items()))
keys('-k', 'Home')
expect('Sample tray')
keys('-k', 'Return')
wait(lambda: any(item.get_name() == 'Test command' for item in menu_items()))
assert any(item.get_name() == 'Unavailable' and not item.get_state_set().contains(Atspi.StateType.ENABLED)
           for item in menu_items())
keys('-k', 'Down')
expect('Test command')
shot('tray', '1110,0 490x200')
keys('-k', 'Return')
wait(lambda: invoked)
returned()
assert invoked == [True]

# Ctrl+Enter on a desktop result must never fall through to invocation.
keys('-M', 'logo', '-k', 'slash', '-m', 'logo')
wait(lambda: b'LumenActions\0' in active.read_bytes())
keys('-s', '250', 'New Workspace', '-s', '250', '-M', 'ctrl', '-k', 'Return', '-m', 'ctrl', '-s', '300')
assert b'LumenActions\0' in active.read_bytes()
keys('-k', 'Escape')
returned()

# Opening a command's location must leave the selection and clipboard alone.
subprocess.run(['wl-copy', 'Unchanged'], check=True, stdout=subprocess.DEVNULL)
reveal('UTF-16 LE', 'UTF-16 LE', capture='reveal-action')
shot('revealed', '0,0 720x480')
keys('-k', 'Escape')
expect('Open with Encoding')
keys('-k', 'Escape')
expect('File')
keys('-k', 'Escape')
returned()
# The identical title in View changes the document encoding. Revealing it
# must keep the check mark on UTF-8.
reveal('UTF-16 LE', 'UTF-16 LE', second=True, capture='reveal-second')
assert any(item.get_name() == 'UTF-8' and item.get_state_set().contains(Atspi.StateType.CHECKED)
           for item in menu_items())
shot('revealed-second', '0,0 720x650')
keys('-k', 'Escape')
expect('Encoding')
keys('-k', 'Escape')
expect('View')
keys('-k', 'Escape')
returned()
reveal('copy', 'Copy, Ctrl+C', via='pointer')
assert subprocess.check_output(['wl-paste', '-n'], timeout=3) == b'Unchanged'
menu()
returned()
reveal('copy', 'Copy, Ctrl+C', via='accessibility')
assert subprocess.check_output(['wl-paste', '-n'], timeout=3) == b'Unchanged'
keys('-k', 'Return')
returned()
wait(lambda: subprocess.check_output(['wl-paste', '-n'], timeout=3) == b'Selected text')

for program, kind in [('featherpad', b'DBusMenu'), ('mousepad', b'GMenu')]:
    env = dict(os.environ, QT_QPA_PLATFORM='wayland', QT_QPA_PLATFORMTHEME='gtk3', GDK_BACKEND='wayland')
    subprocess.Popen([program, '/tmp/Fieldwork.txt'], env=env)
    wait(lambda: program.encode()+b'\0'+kind in active.read_bytes())
    owner = active.read_bytes().split(b'\0')[0]
    time.sleep(.65)
    reveal('New', 'New')
    menu()
    returned()
    assert b'Fieldwork.txt' in subprocess.check_output(['wlrctl', 'toplevel', 'list', 'state:active'])
    menu()
    expect('File')
    keys('-k', 'Down')
    expect('New')
    if program == 'featherpad':
        # Cancel switching away. The client keeps focus and its old menu
        # cannot intercept the next command.
        keys('-M', 'alt', '-k', 'Tab', '-s', '300', '-k', 'Escape', '-m', 'alt')
        returned()
        wait(lambda: not list(menu_items()))
        menu()
        expect('File')
        keys('-k', 'Down')
        expect('New')
    shot(program, '0,0 720x470')
    keys('-k', 'Return')
    returned()
    wait(lambda: b'Untitled' in subprocess.check_output(['wlrctl', 'toplevel', 'list', 'state:active']))

# Switch appearance on the disposable desktop, then force headings into More.
menu()
expect('File')
keys('-k', 'Home', '-k', 'Down', 'switch to')
expect('Switch to Dark Mode')
keys('-k', 'Return')
returned()
subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '860x900', '--scale', '2'], check=True)
time.sleep(.9)
reveal('About', 'About', capture='reveal-action-dark')
shot('reveal-more', '0,0 430x420')
keys('-k', 'Escape')
expect('Help')
keys('-k', 'Escape')
expect('More')
keys('-k', 'Escape')
returned()
# Reopen immediately while the compositor and shell exchange focus events.
for _ in range(5):
    menu()
    expect('File')
    keys('-k', 'Escape')
    returned()
menu()
expect('File')
keys('-k', 'End')
expect('More')
keys('-k', 'Down', '-k', 'End', '-k', 'Right')
expect('Contents')
shot('more', '0,0 430x420')
keys('-k', 'Escape')
expect('Help')
menu()
returned()

subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1600x1000', '--scale', '1'], check=True)
keys('-M', 'ctrl', '-M', 'logo', '-k', 'n', '-m', 'logo', '-m', 'ctrl', '-s', '1200')
menu()
time.sleep(.5)
keys('-k', 'Tab', 'work')
expect('Workspaces')
keys('-k', 'Return', '-s', '500')
shot('workspaces', '850,0 750x420')
keys('-k', 'Escape')

(out / 'passed').write_text('Verified panel focus, AT-SPI, menu navigation, selection and GTK/Qt dispatch.\n')
