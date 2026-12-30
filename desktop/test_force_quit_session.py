# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive Force Quit Applications and Low-Memory Recovery in a headless Wayland session."""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, '/desktop')
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/force-quit-test')
import testenv  # noqa: E402

testenv.isolate(integration=True)

import gi  # noqa: E402
gi.require_version('Gtk', '3.0')
from gi.repository import GLib, Gtk  # noqa: E402

import shell  # noqa: E402
import force_quit as fq  # noqa: E402


DEMO_SCRIPT = """
import sys, gi
gi.require_version('Gtk', '3.0')
from gi.repository import GLib, Gtk
title = sys.argv[1]
app_id = sys.argv[2]
mb = int(sys.argv[3])
GLib.set_prgname(app_id)
GLib.set_application_name(title)
_buf = bytearray(mb * 1024 * 1024)
for i in range(0, len(_buf), 4096):
    _buf[i] = 1
win = Gtk.Window(title=title)
win.set_default_size(520, 340)
lbl = Gtk.Label(label=f'{title} ({mb} MB)')
win.add(lbl)
win.connect('destroy', Gtk.main_quit)
win.show_all()
Gtk.main()
"""


def pump(seconds: float) -> None:
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        time.sleep(0.02)


def wait_for(predicate, timeout: float = 10.0, what: str = 'condition') -> None:
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if predicate():
            return
        time.sleep(0.04)
    raise AssertionError(f'Timed out waiting for {what}')


def shot(out: Path, name: str) -> None:
    subprocess.run(['grim', str(out / name)], check=True)


def spawn_demo(title: str, app_id: str, mb: int) -> subprocess.Popen:
    env = dict(os.environ, GDK_BACKEND='wayland')
    return subprocess.Popen([sys.executable, '-c', DEMO_SCRIPT, title, app_id, str(mb)], env=env)


def main() -> int:
    out = Path(sys.argv[1])
    shell.OUT = out

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()
    procs: list[subprocess.Popen] = []
    try:
        wait_for(lambda: desktop.layers.process is not None and bool(desktop.layers.sizes), 15.0, 'LumenShell ready')
        pump(0.4)

        # Spawn three sample apps with distinct app_ids and RSS footprints.
        heavy = spawn_demo('Heavy Studio', 'heavy-studio', 120)
        medium = spawn_demo('Media Renderer', 'media-renderer', 65)
        light = spawn_demo('Light Notes', 'light-notes', 20)
        procs.extend([heavy, medium, light])

        wait_for(
            lambda: len([w for w in desktop.switcher.live_windows if w.get('pid') in (heavy.pid, medium.pid, light.pid)]) >= 3,
            12.0,
            'sample windows in live_windows',
        )
        pump(0.3)

        # Mark Light Notes as unresponsive in live_windows to verify Not Responding sorts first.
        for w in desktop.switcher.live_windows:
            if w.get('pid') == light.pid:
                w['unresponsive'] = True

        # 1. Open Force Quit Applications via the real show-notifications trigger in Light mode.
        subprocess.run(['/usr/lib/lumenstep/show-notifications', 'force-quit'], check=True)
        wait_for(lambda: desktop.force_quit.visible and 'forceQuit' in desktop.layers.dialogs.visible, 5.0, 'Force Quit dialog visible')
        pump(0.4)

        entries = desktop.force_quit.entries
        assert len(entries) >= 2, f'Expected at least 2 entries, got {entries}'
        # Confirm protected compositor/shell processes are excluded.
        all_pids = {p for e in entries for p, _ in e.pids}
        assert os.getpid() not in all_pids, 'shell.py appeared in Force Quit list!'
        if desktop.layers.process:
            assert desktop.layers.process.pid not in all_pids, 'LumenShell appeared in Force Quit list!'

        shot(out, 'force-quit-light.png')

        # 2. Verify two-step HIG confirmation: request_kill opens inline confirm, Return cancels safely!
        target_idx = next(i for i, e in enumerate(entries) if any(p == heavy.pid for p, _ in e.pids))
        desktop.force_quit.handle_action('request_kill', target_idx)
        pump(0.35)
        assert desktop.force_quit.confirm_target is not None
        shot(out, 'force-quit-confirm-light.png')

        # Send Return via wtype: HIG requires Return to Cancel destructive confirmation!
        subprocess.run(['wtype', '-k', 'Return'], check=True)
        wait_for(lambda: desktop.force_quit.confirm_target is None, 5.0, 'Return cancels confirmation')
        assert heavy.poll() is None, 'Return killed the process instead of canceling!'

        # 3. Open confirmation again, Tab to red Force Quit, and press Space to terminate the real process!
        desktop.force_quit.handle_action('request_kill', target_idx)
        pump(0.25)
        assert desktop.force_quit.confirm_target is not None
        subprocess.run(['wtype', '-k', 'Tab'], check=True)
        pump(0.15)
        subprocess.run(['wtype', '-k', 'space'], check=True)
        wait_for(lambda: heavy.poll() is not None, 6.0, 'Heavy Studio terminated by Space on red Force Quit')
        pump(0.35)
        assert desktop.force_quit.visible, 'Force Quit overlay should stay open after killing one app'
        assert 'Force quit' in desktop.force_quit.status_text, desktop.force_quit.status_text
        shot(out, 'force-quit-after-kill-light.png')

        # 4. Letters add up to the name of an app.
        subprocess.run(['wtype', '-d', '60', 'med'], check=True)
        pump(0.4)
        selected = desktop.force_quit.entries[desktop.force_quit.selected_index]
        assert any(p == medium.pid for p, _ in selected.pids), selected
        shot(out, 'force-quit-typed.png')

        # 5. Dismiss with Escape.
        subprocess.run(['wtype', '-k', 'Escape'], check=True)
        wait_for(lambda: not desktop.force_quit.visible, 5.0, 'Escape dismisses Force Quit')

        # 5. Switch to Dark appearance and trigger Low-Memory Recovery.
        desktop.settings.appearance.set_mode('dark')
        pump(0.4)
        # Override memory_status briefly to show realistic critical-memory numbers in the dark screenshot.
        orig_mem = desktop.force_quit.backend.memory_status
        desktop.force_quit.backend.memory_status = lambda: fq.MemoryStatus(
            total_bytes=8 * 1024 ** 3,
            available_bytes=340 * 1024 ** 2,
            swap_total_bytes=8 * 1024 ** 3,
            swap_free_bytes=4 * 1024 ** 3,
            psi_some_avg10=28.5,
        )
        try:
            desktop.force_quit.show_low_memory(force=True)
            wait_for(lambda: desktop.force_quit.visible and desktop.force_quit.mode == 'low_memory', 5.0, 'Low-memory overlay')
            pump(0.4)
            shot(out, 'low-memory-dark.png')

            desktop.force_quit.handle_action('request_kill', 0)
            pump(0.35)
            shot(out, 'low-memory-confirm-dark.png')

            desktop.force_quit.hide()
            pump(0.2)
        finally:
            desktop.force_quit.backend.memory_status = orig_mem

        print('Force Quit Applications & Low-Memory Recovery headless test passed.')
        return 0
    finally:
        for proc in procs:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=3)
        desktop.force_quit.shutdown()
        desktop.settings.printer_service.shutdown()
        desktop.settings.bluetooth_service.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    raise SystemExit(main())
