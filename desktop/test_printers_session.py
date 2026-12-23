# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell, its printer service and System Settings together in a headless session.

Run by desktop/printers-ui-test. The service uses sample printers, never CUPS.
The sample queue announces nothing, so the test nudges the service the way
cupsd's announcements would, or lets its slow safety read find the change.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/printers-ui-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

from test_printers import SAMPLE

OUT = Path(sys.argv[1])
fixture = Path(os.environ['XDG_RUNTIME_DIR']) / 'printers.json'
fixture.write_text(json.dumps(dict(SAMPLE, delay=.2)), encoding='utf-8')
os.environ['LUMEN_PRINTERS_FIXTURE'] = str(fixture)

import shell

printers = shell.printers
printers.WATCH_SECONDS = 1
printers.BLOCKED_SECONDS = 2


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
notes, activities, backend = desktop.notifications, desktop.activities, service.backend


def rows():
    return [(a.label, a.status) for a in activities.items()]


def notices():
    return [(e.section, e.summary, e.body) for e in notes.entries.values()]


def announce():
    service.notice()
    pump(3, lambda: not service._settle and not service._queued, 'the announced change to be read')


try:
    # From sign-in, with no window: the person's two documents wait on a printer without paper.
    pump(5, lambda: len(rows()) == 2, 'the queued documents to appear in Activities')
    assert not service._active and settings.channel is None, 'Following jobs must not open the page'
    assert rows() == [('Quarterly report.pdf', 'Waiting for paper · Studio Inkjet'),
                      ('Boarding pass.pdf', 'Waiting · Studio Inkjet')], rows()
    assert notes.counts() == (0, 0), 'Activity alone must not light the bell'
    pill = activities.panel_model()
    assert (pill['visible'], pill['count'], pill['text']) == (True, 2, 'Printers · Quarterly report.pdf'), pill
    pump(8, lambda: notes.counts() == (1, 0), 'the stuck printer to need attention')
    stuck = next(e for e in notes.entries.values() if e.attention)
    assert (stuck.name, stuck.summary, stuck.body, stuck.actions) == (
        'Printers', 'Studio Inkjet · Out of paper', '2 documents are waiting to print.',
        {'default': 'Open Printers'}), stuck
    notes.toggle()
    shot('session-activities')

    # The entry's action opens the page and closes the list over it.
    assert notes.activate(stuck, 'default') and notes.history is None
    pump(10, lambda: settings.channel and len(service.snapshot()['printers']) == 3, 'the page to load')
    assert notes.live(stuck), 'Blocked work stays in Needs attention until it can print'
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
    assert rows()[-1] == ('Test Page', 'Printing · Office Laser'), rows()
    shot('session-test-page')
    # It finishes while the page shows the queue, so the page is the only word on it.
    backend.finish(job['id'])
    announce()
    assert len(rows()) == 2 and len(notices()) == 1, (rows(), notices())

    # Leaving the page ends its polling. Closing the window does too. The slow
    # safety read goes on while a document of the person's is queued.
    settings.show('network')
    pump(2, lambda: not service._active, 'polling to stop on another page')
    assert service._interval == printers.WATCH_SECONDS, service._interval
    settings.show('printers')
    pump(2, lambda: service._active, 'polling to resume')
    settings.process.terminate()
    pump(5, lambda: settings.channel is None and not service._active, 'polling to stop with the window')

    # Cancel from Activities, with no window.
    assert activities.stop('print:42')
    pump(5, lambda: [label for label, _ in rows()] == ['Quarterly report.pdf'], 'the canceled document to leave')
    # Paper is loaded: the entry withdraws itself and the document prints.
    backend.printers[1].update(printers.describe_printer(printers.PRINTER_PROCESSING))
    backend.jobs[0].update(state='printing', status='Printing')
    pump(5, lambda: notes.counts() == (0, 0), 'the entry to be withdrawn')
    assert rows() == [('Quarterly report.pdf', 'Printing · Studio Inkjet')], rows()
    backend.finish(41)
    announce()
    assert not rows() and notices() == [('Quiet', 'Printed “Quarterly report.pdf”', 'Studio Inkjet')], notices()
    assert notes.counts() == (0, 0) and service._timer == 0, 'A finished queue must be silent and unpolled'
    # A document the printer gives up on is worth a notification.
    backend.jobs.append(dict(job, id=77, title='Itinerary.pdf', state='printing', status='Printing'))
    announce()
    assert rows() == [('Itinerary.pdf', 'Printing · Office Laser')], rows()
    backend.finish(77, 'failed')
    announce()
    assert not rows() and notes.counts() == (0, 1), (rows(), notes.counts())
    assert notices()[-1][:2] == ('New', 'Could not print “Itinerary.pdf”'), notices()
    notes.toggle()
    shot('session-results')
    notes.hide()
    print('Verified shell, printer service, Activities, notifications and System Settings together')
finally:
    if settings.process and settings.process.poll() is None:
        settings.process.terminate()
    service.shutdown()
    settings.bluetooth_service.shutdown()
    if desktop.layers:
        desktop.layers.stop()
