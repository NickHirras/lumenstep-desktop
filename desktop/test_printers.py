# SPDX-License-Identifier: GPL-2.0-or-later
"""Printers service tests. They need PyGObject, but neither pycups nor a print service.

`python3 test_printers.py sample > FILE` writes the sample state for LUMEN_PRINTERS_FIXTURE.
"""
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest.mock import MagicMock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from gi.repository import Gio, GLib
import activities
import notifications
import printers as P

os.environ.pop('LUMEN_PRINTERS_FIXTURE', None)


def _printer(name, model, link, state, status, *, location='', detail='', severity='', levels=()):
    colors = {'Black': '#000000', 'Cyan': '#00AEEF', 'Magenta': '#EC008C', 'Yellow': '#FFD400'}
    return dict(id=name.replace(' ', '_'), name=name, model=model, location=location, connection=link,
                state=state, status=status, detail=detail, severity=severity,
                supplies=[dict(name=n, level=v, color=colors[n], low=v <= 15) for n, v in levels])


def _job(number, title, state, status):
    return dict(id=number, printer='Studio_Inkjet', printerName='Studio Inkjet', title=title, owner='sam',
                mine=True, state=state, status=status, canCancel=True)


SAMPLE = dict(
    available=True, canAdvanced=True, default='Office_Laser', delay=.4,
    printers=[
        _printer('Office Laser', 'Brother HL-L2350DW', 'Network', 'idle', 'Ready', location='Hallway',
                 levels=[('Black', 62)]),
        _printer('Studio Inkjet', 'EPSON ET-2800 Series', 'Network', 'attention', 'Needs attention',
                 detail='Out of paper', severity='warning',
                 levels=[('Black', 80), ('Cyan', 45), ('Magenta', 12), ('Yellow', 70)]),
        _printer('Label Printer', '', 'USB', 'paused', 'Paused')],
    jobs=[_job(41, 'Quarterly report.pdf', 'stopped', 'Waiting for paper'),
          _job(42, 'Boarding pass.pdf', 'pending', 'Waiting')],
    nearby=[dict(id='n1', name='Kitchen Inkjet', detail='Network', driverless=True),
            dict(id='n2', name='Old Plotter', detail='USB · Needs a driver', driverless=False)])

PRINTER_KEYS = {'id', 'name', 'model', 'location', 'connection', 'state', 'status', 'detail', 'severity',
                'default', 'jobs', 'supplies', 'operation'}


def spin(until, seconds=5):
    deadline = time.monotonic() + seconds
    while not until():
        if time.monotonic() > deadline:
            raise AssertionError('timed out')
        if not GLib.MainContext.default().iteration(False):
            time.sleep(.002)


class MappingTests(unittest.TestCase):
    def check(self, args, state, status, detail='', severity=''):
        self.assertEqual(P.describe_printer(*args),
                         dict(state=state, status=status, detail=detail, severity=severity))

    def test_printer_states(self):
        self.check((3, ['none']), 'idle', 'Ready')
        self.check((3, 'none'), 'idle', 'Ready')
        self.check((4, ['cups-waiting-for-job-completed']), 'printing', 'Printing')
        self.check((4, ['connecting-to-device']), 'printing', 'Connecting')
        self.check((5, ['paused']), 'paused', 'Paused')
        self.check((3, ['none'], False), 'paused', 'Not accepting documents')
        self.check((3, ['offline-report']), 'offline', 'Offline', severity='warning')
        self.check((5, ['paused', 'media-empty-error']), 'paused', 'Paused', 'Out of paper', 'error')

    def test_reasons(self):
        for reason, detail, severity in (
                ('media-empty-warning', 'Out of paper', 'warning'), ('media-empty', 'Out of paper', 'error'),
                ('media-jam-error', 'Paper jam', 'error'), ('cover-open-error', 'Cover open', 'error'),
                ('marker-supply-empty-error', 'Out of ink', 'error')):
            self.check((3, [reason]), 'attention', 'Needs attention', detail, severity)
        self.check((3, ['marker-supply-low-report']), 'idle', 'Ready', 'Low ink')
        self.check((3, ['marker-supply-low-warning']), 'idle', 'Ready', 'Low ink', 'warning')
        self.check((3, ['marker-supply-low-warning'], True, True), 'idle', 'Ready', 'Low toner', 'warning')
        self.check((3, ['toner-low']), 'idle', 'Ready', 'Low toner', 'warning')
        self.check((3, ['toner-low-warning', 'media-jam-error']), 'attention', 'Needs attention',
                   'Paper jam', 'error')

    def test_unknown_reasons_never_leak_keywords(self):
        self.check((3, ['com.example-flux-error']), 'attention', 'Needs attention', 'Check the printer', 'error')
        self.check((3, ['com.example-flux-warning']), 'idle', 'Ready', 'Check the printer', 'warning')
        self.check((3, ['com.example-flux-report']), 'idle', 'Ready')
        self.check((3, ['cups-missing-filter-warning']), 'idle', 'Ready')

    def test_wording_style(self):
        for text, _ in P.REASONS.values():
            self.assertRegex(text, r'^[A-Z][a-z]+( [a-z]+)*$')

    def test_jobs(self):
        self.assertEqual(P.describe_job(5, {'state': 'printing'}), ('printing', 'Printing'))
        self.assertEqual(P.describe_job(5, {'state': 'attention', 'detail': 'Out of paper'}),
                         ('stopped', 'Waiting for paper'))
        self.assertEqual(P.describe_job(5, {'state': 'offline'}), ('stopped', 'Waiting for the printer'))
        self.assertEqual(P.describe_job(6, None), ('stopped', 'Stopped'))
        self.assertEqual(P.describe_job(4, None), ('held', 'On hold'))
        self.assertEqual(P.describe_job(3, {'state': 'attention'}), ('pending', 'Waiting'))
        self.assertEqual(P.describe_job(3, {'state': 'paused'}), ('pending', 'Printer paused'))

    def test_supplies(self):
        self.assertEqual(P.supplies({
            'marker-names': ['Black ink', 'Cyan', 'Photo', 'Waste', 'Yellow'],
            'marker-levels': [62, 9, -3, 90, 20], 'marker-low-levels': [10, 10, 10, 0, 25],
            'marker-types': ['ink', 'ink', 'ink', 'waste-ink', 'ink'],
            'marker-colors': ['#101010', 'none', '#FFFFFF', 'none', '#ffff00#000000']}), [
            dict(name='Black ink', level=62, color='#101010', low=False),
            dict(name='Cyan', level=9, color='#00AEEF', low=True),
            dict(name='Yellow', level=20, color='#FFFF00', low=True)])
        self.assertEqual(P.supplies({'marker-levels': 50, 'marker-names': 'Toner'}),
                         [dict(name='Toner', level=50, color='#808080', low=False)])
        self.assertEqual(P.supplies({}), [])


class ProblemTests(unittest.TestCase):
    def test_what_keeps_a_job_waiting(self):
        attention = P.describe_printer(4, ['media-empty-error'])
        for state, printer, problem in (
                ('stopped', attention, 'Out of paper'),
                ('pending', attention, 'Out of paper'),  # behind someone else's stuck document
                ('stopped', P.describe_printer(4, ['made-up-error']), 'Check the printer'),
                ('stopped', P.describe_printer(4, ['offline-report']), 'Offline'),
                ('pending', P.describe_printer(5, ['paused']), 'Paused'),
                ('printing', P.describe_printer(3, ['none'], False), ''),  # refuses new work, prints its own
                ('pending', P.describe_printer(3, ['none'], False), ''),
                ('held', attention, ''),                                   # held on purpose
                ('printing', P.describe_printer(4), ''),
                ('pending', P.describe_printer(3, ['media-low-warning']), ''),
                ('pending', None, '')):
            with self.subTest(state=state, printer=printer):
                self.assertEqual(P.job_problem(state, printer), problem)


class AddressTests(unittest.TestCase):
    def test_accepted(self):
        for typed, uri in {
                ' printer.local ': 'ipp://printer.local/ipp/print',
                '192.168.1.20': 'ipp://192.168.1.20/ipp/print',
                'fd00::20': 'ipp://[fd00::20]/ipp/print',
                'ipp://printer': 'ipp://printer/ipp/print',
                'printer.local:8631': 'ipp://printer.local:8631/ipp/print',
                '10.0.0.2:631': 'ipp://10.0.0.2:631/ipp/print',
                '[fd00::20]:8631': 'ipp://[fd00::20]:8631/ipp/print',
                'IPPS://printer.local:443/ipp/print': 'ipps://printer.local:443/ipp/print',
                'ipp://[fd00::20]:631/printers/Office': 'ipp://[fd00::20]:631/printers/Office'}.items():
            self.assertEqual(P.parse_address(typed), uri)

    def test_rejected(self):
        for typed in ('', 'file:/etc/passwd', 'file:///etc/passwd', 'lpd://host/queue', 'socket://10.0.0.2:9100',
                      'http://printer/', 'ipp://sam:secret@printer/ipp/print', 'sam@printer', 'ipp://', 'ipp:///x',
                      'ipp://host:99999/', 'ipp://host:0/', 'ipp://host/ipp?waitjob=false', 'ipp://host/a b',
                      'ipp://host/a\nb', 'printer 1', '-oops', '192.168.1.999', 'a' * 300, 'fe80::1%eth0',
                      'ipp://host/' + 'a' * 600, 'printer;reboot', 'host:0', 'host:99999', 'host:port',
                      'sam@host:631', 'file:/631', None, 7, ['x']):
            with self.subTest(typed=typed), self.assertRaises(P.PrinterError) as caught:
                P.parse_address(typed)
            self.assertIn('ipp://', str(caught.exception))

    def test_queue_names(self):
        self.assertEqual(P.queue_name('Brother HL-L2350DW (2nd floor)'), 'Brother_HL_L2350DW_2nd_floor')
        self.assertEqual(P.queue_name('プリンター'), 'Printer')
        self.assertEqual(P.queue_name(''), 'Printer')
        self.assertLessEqual(len(P.queue_name('x' * 500)), 127)
        self.assertRegex(P.queue_name('-d /etc #1'), r'^[A-Za-z0-9_]+$')
        self.assertFalse(P.queue_name('-d x').startswith('-'))
        self.assertEqual(P.unique_name('Office Laser', ['office_laser', 'Office_Laser_2']), 'Office_Laser_3')

    def test_credentials(self):
        self.assertEqual(P.strip_credentials('ipps://sam:p%40ss@host:631/ipp/print'), 'ipps://host:631/ipp/print')
        self.assertEqual(P.strip_credentials('ipp://host/ipp'), 'ipp://host/ipp')
        device = P.make_device('ipp://sam:secret@10.0.0.2/ipp', 'X', '', driverless=True, key='x')
        self.assertNotIn('secret', json.dumps(device))
        self.assertEqual(device['detail'], 'Network · 10.0.0.2')

    def test_searched_devices(self):
        network = {'device-class': 'network', 'device-make-and-model': 'Unknown'}
        self.assertIsNone(P.searched_device('ipp', network))
        self.assertIsNone(P.searched_device('cups-brf:/', {'device-class': 'file'}))
        self.assertIsNone(P.searched_device('testfile:/tmp/lpr-testfile.out', {
            'device-class': 'direct', 'device-info': 'Unknown', 'device-make-and-model': 'Unknown'}))
        found = P.searched_device('ipps://Sim%20Printer._ipps._tcp.local/', dict(
            network, **{'device-make-and-model': 'Acme 100, driverless, cups-filters 1.28.17'}))
        self.assertEqual((found['key'], found['name'], found['model'], found['driverless']),
                         ('Sim_Printer', 'Sim Printer', 'Acme 100', True))
        usb = P.searched_device('usb://Acme/100?serial=1', {
            'device-class': 'direct', 'device-info': 'Acme 100', 'device-make-and-model': 'Acme 100'})
        self.assertEqual((usb['detail'], usb['driverless']), ('USB · Needs a driver', False))
        raw = P.searched_device('socket://10.0.0.9:9100', dict(network, **{'device-info': 'Old Laser'}))
        self.assertEqual(raw['detail'], 'Network · 10.0.0.9 · Needs a driver')
        # The driverless way to reach the same printer replaces the USB one.
        self.assertEqual([d['name'] for d in P.merge_devices([usb], [found, raw])], ['Sim Printer', 'Old Laser'])

    def test_connection(self):
        self.assertEqual(P.connection('usb://Acme/100'), 'USB')
        self.assertEqual(P.connection('ipp://localhost:60000/ipp/print'), 'USB')
        self.assertEqual(P.connection('hp:/net/Envy?ip=1'), 'Network')
        self.assertEqual(P.connection('hp:/usb/Envy?serial=1'), 'USB')
        self.assertEqual(P.connection('file:/dev/null'), 'Local')


class ServiceCase(unittest.TestCase):
    def service(self, backend=None, **kwargs):
        self.states = []
        service = P.PrinterService(backend=backend, on_change=lambda: self.states.append(service.snapshot()),
                                   **kwargs)
        self.addCleanup(service.shutdown)
        return service

    def open(self, service):
        service.message('pageActive', True)
        spin(lambda: service._loaded and not service._queued)
        self.states.clear()


class FixtureTests(ServiceCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        path = Path(folder.name, 'printers.json')
        path.write_text(json.dumps(dict(SAMPLE, delay=.01, search=[
            dict(id='far', name='Attic Laser', detail='Network', driverless=True)])))
        with patch.dict(os.environ, LUMEN_PRINTERS_FIXTURE=str(path)):
            self.s = self.service(enabled=False)
        self.open(self.s)

    def printer(self, name, state=None):
        return next((p for p in (state or self.s.snapshot())['printers'] if p['id'] == name), None)

    def settle(self):
        spin(lambda: not self.s._pending and not self.s._searching)

    def test_sample_matches_contract(self):
        state = self.s.snapshot()
        json.dumps(state)
        self.assertEqual(set(state), {'available', 'reason', 'loading', 'busy', 'searching', 'error', 'canAdvanced',
                                      'default', 'printers', 'jobs', 'nearby'})
        self.assertEqual((state['available'], state['busy'], state['default']), (True, False, 'Office_Laser'))
        self.assertFalse(state['loading'])
        for printer in state['printers']:
            self.assertEqual(set(printer), PRINTER_KEYS)
        self.assertEqual([p['jobs'] for p in state['printers']], [0, 2, 0])
        self.assertEqual([p['default'] for p in state['printers']], [True, False, False])
        self.assertEqual(set(state['jobs'][0]), {'id', 'printer', 'printerName', 'title', 'owner', 'mine', 'state',
                                                 'status', 'canCancel', 'operation'})
        self.assertEqual(state['nearby'], [dict(d, operation='') for d in SAMPLE['nearby']])

    def test_printer_operations(self):
        for operation, name, check in (
                ('default', 'Studio_Inkjet', lambda p: p['default']),
                ('pause', 'Office_Laser', lambda p: p['status'] == 'Paused'),
                ('resume', 'Office_Laser', lambda p: p['status'] == 'Ready'),
                ('test', 'Office_Laser', lambda p: p['jobs'] == 1 and p['state'] == 'printing'),
                ('remove', 'Label_Printer', lambda p: p is None)):
            with self.subTest(operation=operation):
                self.states.clear()
                self.s.message(operation, name)
                self.assertEqual(self.printer(name, self.states[0])['operation'], operation)
                self.assertTrue(self.states[0]['busy'])
                self.settle()
                spin(lambda: not self.states[-1]['busy'])
                final = self.printer(name, self.states[-1])
                self.assertTrue(check(final))
                self.assertEqual(final['operation'] if final else '', '')

    def test_cancel(self):
        self.s.message('job.cancel', 41)
        self.assertEqual([j['operation'] for j in self.states[0]['jobs']], ['cancel', ''])
        self.settle()
        self.assertEqual([j['id'] for j in self.s.snapshot()['jobs']], [42])

    def test_add_nearby(self):
        self.s.message('add', 'n1')
        self.assertEqual(self.states[0]['nearby'][0]['operation'], 'add')
        self.settle()
        state = self.s.snapshot()
        self.assertEqual(self.printer('Kitchen_Inkjet')['name'], 'Kitchen Inkjet')
        self.assertEqual([d['id'] for d in state['nearby']], ['n2'])

    def test_add_refuses_a_driver(self):
        self.s.message('add', 'n2')
        self.assertIn('driver', self.states[-1]['error'])
        self.assertFalse(self.states[-1]['busy'])

    def test_add_address_and_error_clears(self):
        self.s.message('addAddress', 'socket://10.0.0.2')
        self.assertIn('ipp://', self.states[-1]['error'])
        self.s.message('addAddress', 'laser.example')
        self.assertTrue(self.states[-1]['busy'])
        self.settle()
        self.assertIsNotNone(self.printer('laser_example'))
        self.assertEqual(self.s.snapshot()['error'], '')
        self.s.message('addAddress', '')
        self.assertTrue(self.s.snapshot()['error'])
        self.s.message('refresh')
        self.assertEqual(self.states[-1]['error'], '')

    def test_search(self):
        self.s.message('search', True)
        self.assertTrue(self.states[-1]['searching'])
        self.settle()
        found = self.s.snapshot()['nearby']
        self.assertEqual([d['name'] for d in found], ['Attic Laser', 'Kitchen Inkjet', 'Old Plotter'])
        self.assertEqual([d['id'] for d in found if d['name'] == 'Kitchen Inkjet'], ['n1'])

    def test_search_stops(self):
        for stop in (('search', False), ('pageActive', False)):
            with self.subTest(stop=stop[0]):
                self.s.message('search', True)
                self.s.message(*stop)
                self.assertFalse(self.states[-1]['searching'])
                spin(lambda: 'search' not in self.s._queued)
                self.assertNotIn('Attic Laser', [d['name'] for d in self.s.snapshot()['nearby']])
                self.assertFalse(self.s.snapshot()['searching'])

    def test_unknown_values_are_ignored(self):
        before = self.s.snapshot()
        for key, value in (('pause', 'Nope'), ('pause', 3), ('remove', None), ('default', ['Office_Laser']),
                           ('test', {}), ('job.cancel', 99), ('job.cancel', '41'), ('job.cancel', True),
                           ('add', 'n9'), ('add', None), ('add', []), ('bogus', 1)):
            self.s.message(key, value)
        self.assertEqual(self.s.snapshot(), before)
        self.assertFalse(self.s._pending)

    def test_bad_fixture_is_not_fatal(self):
        self.assertFalse(P.FixtureBackend('/nonexistent').data['available'])


class FakeBackend:
    can_advanced = True

    def __init__(self):
        self.calls, self.fail = [], None

    def read(self):
        self.calls.append('read')
        if self.fail:
            raise self.fail
        printer = dict(P.describe_printer(3), id='A', uri='ipp://sam:x@host/', name='A', model='', location='',
                       connection='Network', jobs=0, supplies=[])
        return dict(printers=[printer], jobs=[], default='')

    def discover(self):
        self.calls.append('discover')
        return []

    def pause(self, name):
        raise P.PrinterError('No.')

    def resume(self, name):
        pass

    def remove(self, name):
        raise KeyError('Quarterly report.pdf')


class LifecycleTests(ServiceCase):
    def test_preview(self):
        service = self.service(enabled=False)
        service.message('pageActive', True)
        service.message('refresh')
        service.message('addAddress', 'host')
        state = self.states[-1]
        self.assertEqual((state['available'], state['reason'], state['busy']), (False, 'preview', False))
        self.assertIsNone(service._thread)

    def test_failure_then_success(self):
        service = self.service(FakeBackend())
        self.open(service)
        self.assertNotIn('uri', service.snapshot()['printers'][0])
        service.message('pause', 'A')
        spin(lambda: not service._pending)
        self.assertEqual(service.snapshot()['error'], 'No.')
        service.message('resume', 'A')
        spin(lambda: not service._pending)
        self.assertEqual(service.snapshot()['error'], '')

    def test_unexpected_failure_is_private(self):
        service = self.service(FakeBackend())
        self.open(service)
        with patch('builtins.print') as log:
            service.message('remove', 'A')
            spin(lambda: not service._pending)
        self.assertNotIn('Quarterly', str(log.call_args_list))
        self.assertTrue(service.snapshot()['error'])

    def test_unavailable_and_recovery(self):
        backend = FakeBackend()
        backend.fail = P.Unavailable('stopped')
        service = self.service(backend)
        self.open(service)
        state = service.snapshot()
        self.assertEqual((state['available'], state['reason'], state['busy']), (False, 'stopped', False))
        backend.fail = None
        service.message('refresh')
        spin(lambda: service.snapshot()['available'])

    def test_missing_pycups(self):
        service = self.service(P.CupsBackend())
        with patch.dict(sys.modules, cups=None):
            self.open(service)
        self.assertEqual(service.snapshot()['reason'], 'missing')

    def test_polls_only_while_open(self):
        backend = FakeBackend()
        # Seconds are the timer's unit, so swap the timer for a fast one.
        with patch.object(P.GLib, 'timeout_add_seconds', lambda _s, call: GLib.timeout_add(10, call)):
            service = self.service(backend)
            self.assertEqual(backend.calls, [])
            service.set_active(True)
            spin(lambda: backend.calls.count('read') > 3)
            service.set_active(False)
        spin(lambda: not service._queued)
        count = len(backend.calls)
        end = time.monotonic() + .15
        spin(lambda: time.monotonic() > end)
        self.assertEqual(len(backend.calls), count)

    def test_hung_backend_does_not_block(self):
        backend, release = FakeBackend(), threading.Event()
        self.addCleanup(release.set)
        backend.read = lambda: release.wait() and dict(printers=[], jobs=[], default='')
        service = self.service(backend)
        start = time.monotonic()
        service.message('pageActive', True)
        spin(lambda: service._running[0] == 'read')
        for _ in range(20):
            service._tick()
        self.assertTrue(service.snapshot()['busy'])
        self.assertTrue(service.snapshot()['loading'])  # nothing known yet, so the pane claims nothing
        self.assertEqual(service._work.qsize(), 1)  # discovery; reads do not pile up
        with patch.object(P, 'STALLED_SECONDS', -1):
            service._tick()
        self.assertEqual(service.snapshot()['reason'], 'stopped')
        service.shutdown()
        self.assertLess(time.monotonic() - start, 1)


class WatchBackend(FakeBackend):
    """A backend with a queue the test edits, as a printer or another program would."""

    def __init__(self, *jobs):
        super().__init__()
        self.jobs, self.outcomes, self.subscribed, self.reads = list(jobs), {}, [True], 0
        self.gate = threading.Event()
        self.gate.set()

    def read(self):
        self.gate.wait()
        self.reads += 1
        data = super().read()
        return dict(data, jobs=[dict(j) for j in self.jobs])

    def outcome(self, number):
        return self.outcomes.get(number, '')

    def subscribe(self):
        self.calls.append('subscribe')
        answer = self.subscribed.pop(0) if len(self.subscribed) > 1 else self.subscribed[0]
        if isinstance(answer, Exception):
            raise answer
        return answer

    def unsubscribe(self):
        self.calls.append('unsubscribe')

    def cancel(self, number):
        self.finish(number, 'canceled')

    def finish(self, number, outcome):
        self.jobs = [j for j in self.jobs if j['id'] != number]
        self.outcomes[number] = outcome


def job(number, title='Report', *, mine=True, problem='', state='printing', status='Printing', printer='A'):
    return dict(id=number, printer=printer, printerName=printer, title=title, owner='sam', mine=mine,
                state=state, status=status, problem=problem, canCancel=True)


class WatchTests(ServiceCase):
    """Following the person's own documents with the page closed."""

    def setUp(self):
        for name in ('SETTLE_MILLISECONDS', 'WATCH_SECONDS'):
            patcher = patch.object(P, name, 1 if name == 'SETTLE_MILLISECONDS' else 3600)
            patcher.start()
            self.addCleanup(patcher.stop)
        # No system bus: announcements arrive through notice().
        patcher = patch.object(P.Gio, 'bus_get_sync', side_effect=GLib.Error('no bus'))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.reports = []

    def watch(self, *jobs, backend=None):
        self.backend = backend or WatchBackend(*jobs)
        service = self.service(self.backend)
        service.watch(lambda queued, ended: self.reports.append((queued, ended)))
        spin(lambda: not service._queued)
        return service

    def announce(self, service):
        service.notice()
        spin(lambda: not service._settle and not service._queued)

    def test_an_idle_queue_costs_one_read(self):
        service = self.watch(job(7, mine=False))
        self.assertEqual((self.backend.calls, self.reports), (['subscribe', 'read'], []))
        self.assertEqual((service._interval, service._timer), (0, 0))  # no polling
        self.assertFalse(service._active)
        end = time.monotonic() + .1
        spin(lambda: time.monotonic() > end)
        self.assertEqual(self.backend.reads, 1)

    def test_own_jobs_are_followed_to_their_end(self):
        service = self.watch(job(41, 'Report'), job(42, 'Pass'), job(43, 'Theirs', mine=False))
        queued, ended = self.reports[-1]
        self.assertEqual(([j['id'] for j in queued], ended), ([41, 42], []))
        self.assertFalse(any(j['canceling'] for j in queued))
        self.assertEqual(service._interval, P.WATCH_SECONDS)  # a safety net while they print

        self.backend.finish(41, 'completed')
        self.announce(service)
        queued, ended = self.reports[-1]
        self.assertEqual([j['id'] for j in queued], [42])
        self.assertEqual([(j['title'], how) for j, how in ended], [('Report', 'completed')])

        self.assertTrue(service.cancel(42))
        self.assertFalse(service.cancel(42))  # accepted once
        self.assertTrue(self.reports[-1][0][0]['canceling'])
        spin(lambda: not service._pending)
        queued, ended = self.reports[-1]
        self.assertEqual((queued, [(j['id'], how) for j, how in ended]), ([], [(42, 'canceled')]))
        self.assertEqual((service._interval, service._timer), (0, 0))
        self.assertFalse(service.cancel(43))  # never another person's
        count = len(self.reports)
        self.announce(service)
        self.assertEqual(len(self.reports), count)  # nothing left to say

    def test_announcements_share_a_read(self):
        service = self.watch()
        for _ in range(50):
            service.notice()
        spin(lambda: not service._settle and not service._queued)
        self.assertEqual(self.backend.reads, 2)
        # One that arrives during a read is not lost: the read may have passed its subject.
        self.backend.gate.clear()
        service.notice()
        spin(lambda: service._running[0] == 'read')
        self.backend.jobs.append(job(9))
        service.notice()
        service.notice()
        self.backend.gate.set()
        spin(lambda: self.backend.reads == 4 and not service._queued)
        self.assertEqual([j['id'] for j in self.reports[-1][0]], [9])

    def test_a_stopped_service_drops_its_rows(self):
        service = self.watch(job(41))
        self.backend.fail = P.Unavailable('stopped')
        self.announce(service)
        queued, ended = self.reports[-1]
        self.assertEqual((queued, [(j['id'], how) for j, how in ended]), ([], [(41, '')]))

    def test_the_page_and_the_watch_share_the_timer(self):
        service = self.watch(job(41))
        service.set_active(True)
        self.assertEqual(service._interval, P.POLL_SECONDS)
        spin(lambda: not service._queued)
        self.assertIn('discover', self.backend.calls)
        service.set_active(False)
        self.assertEqual(service._interval, P.WATCH_SECONDS)
        before = self.backend.calls.count('discover')
        self.announce(service)
        self.assertEqual(self.backend.calls.count('discover'), before)  # nearby printers are the page's business

    def test_subscription_is_renewed_by_the_wall_clock(self):
        backend = WatchBackend()
        backend.subscribed = [False, True]
        service = self.watch(backend=backend)
        self.assertEqual(backend.calls, ['subscribe'])  # no notifier: nothing to read for
        self.assertFalse(service._subscribed)
        service._lease_due()
        spin(lambda: not service._queued)
        self.assertEqual(backend.calls, ['subscribe', 'subscribe', 'read'])
        self.assertGreater(service._renew_at, time.time() + P.LEASE_SECONDS / 3)
        service._lease_due()
        self.assertFalse(service._queued)  # not due
        with patch.object(P.time, 'time', return_value=time.time() + P.LEASE_SECONDS):
            service._lease_due()
        spin(lambda: not service._queued)
        self.assertEqual(backend.calls.count('subscribe'), 3)
        self.assertEqual(backend.calls.count('read'), 1)  # a renewal reads nothing

    def test_without_a_print_service_only_the_page_asks_again(self):
        backend = WatchBackend()
        backend.subscribed = [P.Unavailable('missing'), True]
        service = self.watch(backend=backend)
        service._lease_due()
        self.assertFalse(service._queued)
        service.set_active(True)
        spin(lambda: service._subscribed and not service._queued)

    def test_shutdown_gives_the_subscription_back(self):
        service = self.watch(job(41))
        service.shutdown()
        self.assertEqual(self.backend.calls[-1], 'unsubscribe')
        self.assertEqual((service._timer, service._settle, service._lease_timer), (0, 0, 0))
        service.notice()
        self.assertEqual(service._settle, 0)

    def test_fixture_jobs_end_like_real_ones(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        path = Path(folder.name, 'printers.json')
        path.write_text(json.dumps(dict(SAMPLE, delay=.01)))
        service = self.watch(backend=P.FixtureBackend(str(path)))
        self.assertEqual([(j['id'], j['problem']) for j in self.reports[-1][0]],
                         [(41, 'Out of paper'), (42, 'Out of paper')])
        self.assertNotIn('problem', service.snapshot()['jobs'][0])  # not part of the page's contract
        service.backend.finish(41, 'failed')
        self.announce(service)
        self.assertEqual([(j['id'], how) for j, how in self.reports[-1][1]], [(41, 'failed')])


class FeedbackTests(unittest.TestCase):
    """What the shell shows for print jobs, with the real Activities controller and notification store."""

    def setUp(self):
        self.activities = activities.ActivitiesController(
            types.SimpleNamespace(), desktop_dirs=[], enable_socket=False, enable_mpris=False)
        self.addCleanup(self.activities.shutdown)
        self.store = notifications.Store()
        self.store.present = MagicMock(return_value=True)
        self.service = MagicMock(page_open=False)
        self.shown = []
        self.feedback = P.PrintFeedback(self.service, activities=self.activities, notices=self.store,
                                        show=lambda: self.shown.append(True))
        self.service.watch.assert_called_once_with(self.feedback.update)
        patcher = patch.object(P, 'BLOCKED_SECONDS', 0)
        patcher.start()
        self.addCleanup(patcher.stop)

    def update(self, *jobs, ended=()):
        self.feedback.update([dict(j, canceling=j.get('canceling', False)) for j in jobs], list(ended))

    def rows(self):
        return [(a.app_name, a.label, a.status, a.can_stop, a.stopping) for a in self.activities.items()]

    def notes(self):
        return [(e.section, e.name, e.summary, e.body) for e in self.store.entries.values()]

    def test_a_row_per_document(self):
        self.update(job(41, 'Report'), job(42, 'Pass', state='pending', status='Waiting'))
        self.assertEqual(self.rows(), [('Printers', 'Report', 'Printing · A', True, False),
                                       ('Printers', 'Pass', 'Waiting · A', True, False)])
        first = self.activities.items()[0]
        self.assertEqual((first.kind, first.total, first.app_key), ('job', 0, 'org.lumenstep.settings.desktop'))
        self.assertEqual(self.store.counts(), (0, 0))  # activity alone never lights the bell
        seq = first.started_seq
        self.update(job(41, 'Report', status='Connecting'), job(42, 'Pass', state='pending', status='Waiting'))
        self.assertEqual(self.activities.items()[0].status, 'Connecting · A')
        self.assertEqual(self.activities.items()[0].started_seq, seq)  # updated in place
        self.update(job(42, 'Pass'))
        self.assertEqual(self.rows(), [('Printers', 'Pass', 'Printing · A', True, False)])
        self.update()
        self.assertEqual((self.rows(), self.activities._local_handlers), ([], {}))

    def test_rows_open_the_page_and_cancel(self):
        self.update(job(41))
        self.assertTrue(self.activities.show('print:41'))
        self.assertEqual(self.shown, [True])
        self.service.cancel.return_value = True
        self.assertTrue(self.activities.stop('print:41'))
        self.service.cancel.assert_called_once_with(41)
        self.update(dict(job(41), canceling=True))
        self.assertEqual(self.rows(), [('Printers', 'Report', 'Canceling · A', False, True)])

    def test_a_stuck_printer_needs_attention_once(self):
        stuck = job(41, 'Report', problem='Out of paper', state='stopped', status='Waiting for paper',
                    printer='Studio Inkjet')
        with patch.object(P, 'BLOCKED_SECONDS', 60):
            self.update(stuck)
            self.assertEqual(self.notes(), [])  # a printer that is waking up is not news
        self.feedback._waiting['Studio Inkjet'] -= 61
        self.update(stuck)
        self.assertEqual(self.notes(), [('Needs attention', 'Printers', 'Studio Inkjet · Out of paper',
                                         '“Report” is waiting to print.')])
        self.assertEqual(self.store.counts(), (1, 0))
        self.store.present.assert_called_once()
        self.assertEqual(self.rows()[0][2], 'Waiting for paper · Studio Inkjet')  # the row keeps its controls
        entry = next(iter(self.store.entries.values()))
        self.update(stuck, dict(stuck, id=42, title='Pass'))
        self.assertIs(next(iter(self.store.entries.values())), entry)  # one entry per trouble
        # Opening it shows the page. The entry stays while the trouble does.
        self.assertTrue(self.store.activate(entry, 'default'))
        self.assertEqual((self.shown, self.store.live(entry)), ([True], True))
        # Dismissed, it does not come back for the same trouble.
        self.store.close(entry)
        self.update(stuck)
        self.assertEqual(self.notes(), [])
        # A different trouble is news again, and recovery withdraws it.
        self.update(dict(stuck, problem='Paper jam'))
        self.assertEqual(self.notes()[0][2], 'Studio Inkjet · Paper jam')
        self.update(dict(stuck, problem='', state='printing', status='Printing'))
        self.assertEqual((self.notes(), self.store.counts()), ([], (0, 0)))

    def test_several_documents_share_the_entry(self):
        stuck = job(41, problem='Offline', printer='B')
        self.update(stuck, dict(stuck, id=42), job(43, printer='C'))
        self.assertEqual(self.notes(), [('Needs attention', 'Printers', 'B · Offline',
                                         '2 documents are waiting to print.')])
        self.update(job(43, printer='C'))  # both left the queue
        self.assertEqual(self.notes(), [])

    def test_the_open_page_is_the_source(self):
        self.service.page_open = True
        stuck = job(41, problem='Paused')
        self.update(stuck)
        self.update(ended=[(job(40, 'Done'), 'completed')])
        self.assertEqual(self.notes(), [])
        self.service.page_open = False
        self.update(stuck)
        self.assertEqual(self.notes()[0][2], 'A · Paused')

    def test_results(self):
        self.update(ended=[(job(41, 'Report'), 'completed'), (job(42, 'Pass'), 'canceled'),
                           (job(43, 'Lost'), ''), (job(44, 'Photo'), 'failed')])
        self.assertEqual(self.notes(), [
            ('Quiet', 'Printers', 'Printed “Report”', 'A'),
            ('New', 'Printers', 'Could not print “Photo”',
             'A stopped before the document finished. Check the printer, then print it again.')])
        self.assertEqual(self.store.counts(), (0, 1))
        self.store.present.assert_called_once()  # only the failure earns a cue
        failed = [e for e in self.store.entries.values() if e.section == 'New'][0]
        self.assertTrue(self.store.activate(failed, 'default'))
        self.assertEqual((self.shown, self.store.live(failed)), ([True], False))

    def test_notification_preferences_apply(self):
        self.store.names[P.PrintFeedback.SOURCE] = 'Printers'
        self.store.set_preference(P.PrintFeedback.SOURCE, 'off')
        self.update(job(41, problem='Offline'), ended=[(job(44), 'failed')])
        self.assertEqual(self.notes(), [])
        self.assertEqual(len(self.rows()), 1)  # Activities stays usable


class SubscriptionTests(unittest.TestCase):
    """The CUPS calls behind watch(), against a stand-in for pycups."""

    def setUp(self):
        self.backend = P.CupsBackend()
        self.cups = FakeCups()
        self.conn = MagicMock()
        self.cups.Connection = lambda: self.conn
        self.backend._module = self.cups
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.lease = Path(folder.name, 'lumenstep-printers-subscription')
        patcher = patch.object(P.GLib, 'get_user_runtime_dir', return_value=folder.name)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_one_subscription_per_login(self):
        self.conn.createSubscription.return_value = 17
        self.assertTrue(self.backend.subscribe())
        self.conn.createSubscription.assert_called_once_with(
            '/', events=P.EVENTS, recipient_uri='dbus://', lease_duration=P.LEASE_SECONDS)
        self.assertEqual(self.lease.read_text(), '17')
        self.assertTrue(self.backend.subscribe())  # a restarted shell, or the renewal
        self.conn.renewSubscription.assert_called_once_with(17, lease_duration=P.LEASE_SECONDS)
        self.conn.createSubscription.assert_called_once()

    def test_an_expired_subscription_is_replaced(self):
        self.lease.write_text('17')
        self.conn.renewSubscription.side_effect = self.cups.IPPError(1030, 'not found')
        self.conn.createSubscription.return_value = 18
        self.assertTrue(self.backend.subscribe())
        self.assertEqual(self.lease.read_text(), '18')

    def test_no_notifier(self):
        self.conn.createSubscription.side_effect = self.cups.IPPError(1034, 'no dbus scheme')
        self.assertFalse(self.backend.subscribe())
        self.assertFalse(self.lease.exists())

    def test_a_subscription_that_cannot_be_noted_is_given_back(self):
        self.conn.createSubscription.return_value = 19
        with patch.object(P.GLib, 'get_user_runtime_dir', return_value='/nonexistent/runtime'):
            self.assertFalse(self.backend.subscribe())
        self.conn.cancelSubscription.assert_called_once_with(19)

    def test_unsubscribe(self):
        self.backend.unsubscribe()  # nothing to give back
        self.conn.cancelSubscription.assert_not_called()
        self.lease.write_text('17')
        self.conn.cancelSubscription.side_effect = self.cups.IPPError(1030, 'not found')
        self.backend.unsubscribe()
        self.conn.cancelSubscription.assert_called_once_with(17)
        self.assertFalse(self.lease.exists())

    def test_outcomes(self):
        for state, outcome in ((9, 'completed'), (8, 'failed'), (7, 'canceled'), (5, ''), (None, '')):
            self.conn.getJobAttributes.return_value = {'job-state': state} if state else {}
            self.assertEqual(self.backend.outcome(41), outcome)
        self.conn.getJobAttributes.side_effect = self.cups.IPPError(1030, 'purged')
        self.assertEqual(self.backend.outcome(41), '')

    def test_a_temporary_queue_explains_its_jobs(self):
        self.cups.IPP_NOT_FOUND = 1030
        self.conn.getPrinters.return_value = {'Hall': {
            'printer-info': 'Hall Printer', 'printer-state': 4, 'printer-state-reasons': ['media-empty-error'],
            'device-uri': 'ipp://hall.local/ipp/print'}}
        self.conn.getPrinterAttributes.return_value = {'printer-is-temporary': True}
        self.conn.getJobs.return_value = {7: {
            'job-name': 'Report', 'job-state': 5, 'job-printer-uri': 'ipp://localhost/printers/Hall',
            'job-originating-user-name': 'sam'}}
        with patch.object(P.CupsBackend, '_default', return_value=''):
            data = self.backend.read()
        self.assertEqual(data['printers'], [])  # used from a print dialog, never added
        found = data['jobs'][0]
        self.assertEqual((found['printerName'], found['status'], found['problem'], found['mine']),
                         ('Hall Printer', 'Waiting for paper', 'Out of paper', True))


class FakeCups(types.SimpleNamespace):
    class IPPError(Exception):
        pass

    class HTTPError(Exception):
        pass


class PrivilegeTests(unittest.TestCase):
    def setUp(self):
        self.backend = P.CupsBackend()
        self.cups = FakeCups(IPP_FORBIDDEN=1025, IPP_NOT_AUTHENTICATED=1026, IPP_NOT_AUTHORIZED=1027,
                             IPP_AUTHENTICATION_CANCELED=4096)
        self.conn = MagicMock()
        self.cups.Connection = lambda: self.conn
        self.backend._module = self.cups
        self.bus = MagicMock()
        patcher = patch.object(P.Gio, 'bus_get_sync', return_value=self.bus)
        patcher.start()
        self.addCleanup(patcher.stop)

    def refuse(self, code=1025):
        self.conn.disablePrinter.side_effect = self.cups.IPPError(code, 'Forbidden')

    def message(self):
        with self.assertRaises(P.PrinterError) as caught:
            self.backend.pause('A')
        return str(caught.exception)

    def test_allowed_changes_skip_the_helper(self):
        self.backend.pause('A')
        self.conn.disablePrinter.assert_called_once_with('A')
        self.bus.call_sync.assert_not_called()

    def test_helper_repeats_a_refused_change(self):
        self.bus.call_sync.return_value = GLib.Variant('(s)', ('',))
        for code in (1025, 1026, 1027, 4096):
            self.refuse(code)
            self.backend.pause('A')
            args = self.bus.call_sync.call_args.args
            self.assertEqual((args[0], args[1], args[3]), (P.HELPER, '/', 'PrinterSetEnabled'))
            self.assertEqual(args[4].unpack(), ('A', False))
            self.assertGreaterEqual(args[7], 60_000)

    def test_no_password_is_asked_when_none_is_needed(self):
        self.refuse()
        with patch.object(P.as_root, 'call', return_value=['']) as root:
            self.backend.pause('A')
        self.assertEqual(root.call_args.args, (P.HELPER, '/', 'PrinterSetEnabled', 'sb', 'A', False))
        # A change that root could not make is not asked for again with a password.
        for failure in (dict(return_value=['client-error-not-found']),
                        dict(side_effect=P.subprocess.CalledProcessError(1, 'as-root'))):
            with patch.object(P.as_root, 'call', **failure):
                self.assertEqual(self.message(), P.FAILED['pause'])
        self.bus.call_sync.assert_not_called()

    def test_helper_failures(self):
        self.refuse()
        self.bus.call_sync.side_effect = Gio.DBusError.new_for_dbus_error(
            'org.freedesktop.DBus.Error.ServiceUnknown', 'missing')
        self.assertEqual(self.message(), P.NOT_ALLOWED)
        self.assertIn('lpadmin', P.NOT_ALLOWED)
        self.bus.call_sync.side_effect = Gio.DBusError.new_for_dbus_error(P.HELPER + '.NotPrivileged', 'no')
        self.assertEqual(self.message(), P.NOT_APPROVED)
        self.bus.call_sync.side_effect = None
        self.bus.call_sync.return_value = GLib.Variant('(s)', ('client-error-not-found',))
        self.assertEqual(self.message(), P.FAILED['pause'])

    def test_a_new_queue_is_opened(self):
        device = P.make_device('ipp://10.0.0.2/ipp/print', 'Hall', '', driverless=True, key='hall')
        self.conn.getPrinters.return_value = {}
        # CUPS 2.4.10 opens a new queue by itself.
        self.conn.getPrinterAttributes.return_value = {'printer-state': 3, 'printer-is-accepting-jobs': True}
        self.backend.add(device)
        self.conn.addPrinter.assert_called_once_with(
            'Hall', device='ipp://10.0.0.2/ipp/print', ppdname='everywhere', info='Hall', location='')
        self.conn.enablePrinter.assert_not_called()
        self.conn.acceptJobs.assert_not_called()
        # CUPS 2.4.21 leaves it paused and refusing documents.
        self.conn.getPrinterAttributes.return_value = {'printer-state': 5, 'printer-is-accepting-jobs': False}
        self.backend.add(device)
        self.conn.enablePrinter.assert_called_once_with('Hall')
        self.conn.acceptJobs.assert_called_once_with('Hall')
        # A queue that cannot be opened is not left behind half added.
        self.conn.enablePrinter.side_effect = self.cups.IPPError(1030, 'gone')
        self.conn.getPrinters.side_effect = [{}, {'Hall': {}}]
        with self.assertRaises(P.PrinterError):
            self.backend.add(device)
        self.conn.deletePrinter.assert_called_once_with('Hall')

    def test_other_errors_do_not_ask_for_a_password(self):
        self.refuse(1030)
        self.assertEqual(self.message(), P.FAILED['pause'])
        self.bus.call_sync.assert_not_called()


class WiringTests(unittest.TestCase):
    """settings.py routes the pane's messages and keeps polling tied to the page."""

    def setUp(self):
        os.environ.setdefault('XDG_RUNTIME_DIR', tempfile.mkdtemp())
        import gi
        gi.require_version('Gtk', '3.0')
        gi.require_version('GtkLayerShell', '0.1')
        import settings
        self.module = settings
        self.s = s = settings.Settings.__new__(settings.Settings)
        s.channel, s.process, s.last, s.note, s.note_page = MagicMock(), MagicMock(), None, '', 0
        s.process.poll.return_value = None
        s.undo, s.redo, s.revealed_serial = [], [], ''
        s.desktop, s.appearance, s.inputs, s.online = MagicMock(), MagicMock(), None, MagicMock()
        s.popover, s.displays, s.publish = MagicMock(), MagicMock(), MagicMock()
        s.printer_service = MagicMock()

    def test_messages(self):
        self.assertEqual(self.module.PAGES['printers'], 18)
        for key, value in (('default', 'A.b'), ('job.cancel', 41), ('addAddress', 'host'), ('refresh', None)):
            self.s.dispatch(self.s.channel, ['printers.' + key, value])
            self.s.printer_service.message.assert_called_with(key, value)
            self.assertEqual(self.s.note_page, 18)

    def test_page_activity(self):
        active = self.s.printer_service.set_active
        with patch.object(self.module.subprocess, 'Popen'):
            self.s.show('printers')
            active.assert_called_with(True)
            self.s.show(3)
            active.assert_called_with(False)
            self.s.show(18)
        self.s.closed(self.s.channel)
        active.assert_called_with(False)


if __name__ == '__main__':
    if sys.argv[1:] == ['sample']:
        print(json.dumps(SAMPLE, indent=2, ensure_ascii=False))
    else:
        unittest.main()
