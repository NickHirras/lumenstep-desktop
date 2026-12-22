# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell, its printer service and System Settings together in a headless session.

Run by desktop/printers-ui-test. The service uses sample printers, never CUPS.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import time
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

from test_printers import SAMPLE

OUT = Path(sys.argv[1])
fixture = Path(os.environ['XDG_RUNTIME_DIR']) / 'printers.json'
fixture.write_text(json.dumps(dict(SAMPLE, delay=.2)), encoding='utf-8')
os.environ['LUMEN_PRINTERS_FIXTURE'] = str(fixture)

import shell


def pump(seconds, done=None, what=''):
    deadline = time.monotonic() + seconds
    while True:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if done is not None and done():
            return
        if time.monotonic() >= deadline:
            break
        time.sleep(0.02)
    assert done is None, f'Timed out waiting for {what}: {service.snapshot()}'


def keys(*args):
    subprocess.run(['wtype', *args], check=True)
    pump(0.4)


def shot(name):
    pump(0.6)
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png')], check=True)


with patch.object(shell, 'choose_startup_app', return_value=None):
    desktop = shell.Desktop()
settings = desktop.settings
service = settings.printer_service
try:
    pump(0.5)
    assert not service._active and service._thread is None, 'The service must stay idle until its page opens'

    settings.show('printers')
    pump(10, lambda: settings.channel and len(service.snapshot()['printers']) == 3, 'the page to load')
    state = service.snapshot()
    assert service._active and state['default'] == 'Office_Laser' and not state['loading'], state
    assert [n['name'] for n in state['nearby']] == ['Kitchen Inkjet', 'Old Plotter'], state
    shot('session-printers')

    # The search field finds the page and its first printer; Space prints a test page.
    keys('-M', 'ctrl', '-k', 'f', '-m', 'ctrl')
    keys('-d', '25', 'manage printers')
    keys('-k', 'Return')
    keys('-k', 'space')
    pump(5, lambda: any(j['title'] == 'Test Page' for j in service.snapshot()['jobs']), 'the test page job')
    job = next(j for j in service.snapshot()['jobs'] if j['title'] == 'Test Page')
    assert job['printer'] == 'Office_Laser', job
    pump(2, lambda: not service.snapshot()['busy'], 'the change to settle')
    shot('session-test-page')

    # Leaving the page stops the service's polling. Closing the window does too.
    settings.show('network')
    pump(2, lambda: not service._active, 'polling to stop on another page')
    settings.show('printers')
    pump(2, lambda: service._active, 'polling to resume')
    settings.process.terminate()
    pump(5, lambda: settings.channel is None and not service._active, 'polling to stop with the window')
    print('Verified shell, printer service and System Settings together')
finally:
    if settings.process and settings.process.poll() is None:
        settings.process.terminate()
    service.shutdown()
    settings.bluetooth_service.shutdown()
    if desktop.layers:
        desktop.layers.stop()
