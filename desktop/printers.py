# SPDX-License-Identifier: GPL-2.0-or-later
"""Everyday driverless printing through CUPS for System Settings → Printers.

CUPS calls block, so PrinterService runs each one on a single worker thread and
hands the result back to the GLib main loop. Job titles, device URIs and typed
addresses are private: nothing in this module logs them.

With the page closed the service polls nothing. It asks cupsd to announce
changes on the system bus and reads only when one arrives, so PrintFeedback can
show the person's own documents in Activities and say when one is stuck.
"""
from __future__ import annotations

import getpass
import http.client
import io
import ipaddress
import json
import os
import queue
import re
import shutil
import socket
import ssl
import subprocess
import threading
import time
from typing import Callable
from urllib.parse import unquote, urlsplit, urlunsplit

from gi.repository import Gio, GLib

import as_root

POLL_SECONDS = 4
WATCH_SECONDS = 10          # with the page closed, while one of the person's documents is queued
STALLED_SECONDS = 15        # a status read slower than this means CUPS is not answering
SETTLE_MILLISECONDS = 400   # cupsd announces one change several times
BLOCKED_SECONDS = 20        # a printer that is waking up is offline for a moment
LEASE_SECONDS = 86400       # cupsd forgets a subscription nobody renews
LEASE_CHECK_SECONDS = 900
SEARCH_SECONDS = 8
PROBE_SECONDS = 10
PROBE_BYTES = 4 << 20
PROMPT_MILLISECONDS = 300_000  # leave time to type an administrator password

HELPER = 'org.opensuse.CupsPkHelper.Mechanism'
NOTIFIER = 'org.cups.cupsd.Notifier'
NOTIFIER_PATH = '/org/cups/cupsd/Notifier'
# The -state-changed events include created, completed, stopped and restarted.
EVENTS = ['job-state-changed', 'printer-state-changed', 'printer-added', 'printer-deleted', 'printer-modified']
WEB_INTERFACE = 'http://localhost:631/'

ADDRESS_HELP = ('Enter a host name, an IP address or an ipp:// address, '
                'such as 192.168.1.20 or ipp://printer.local/ipp/print.')
UNREACHABLE = ('Could not reach a printer at that address. '
               'Check that it is turned on and connected to the network.')
NEEDS_DRIVER = 'This printer needs a driver. Choose Advanced… to add it.'
NOT_ALLOWED = ('Your account is not allowed to manage printers. '
               'An administrator can add it to the lpadmin group.')
NOT_APPROVED = 'Administrator approval is needed to manage printers.'
FAILED = {
    'default': 'Could not change the default printer. Try again.',
    'pause': 'Could not pause this printer. Try again.',
    'resume': 'Could not resume this printer. Try again.',
    'test': 'Could not print a test page. Check the printer and try again.',
    'remove': 'Could not remove this printer. Try again.',
    'cancel': 'Could not cancel this document. It may have finished printing.',
    'add': 'Could not add this printer. Check that it is turned on and try again.',
    'search': 'Could not search for printers. Try again.',
}

# IPP printer-state-reasons without their suffix: (wording, stops printing).
REASONS = {
    'media-empty': ('Out of paper', True),
    'media-needed': ('Out of paper', True),
    'media-jam': ('Paper jam', True),
    'media-low': ('Low paper', False),
    'input-tray-missing': ('Paper tray missing', True),
    'output-tray-missing': ('Output tray missing', True),
    'output-area-full': ('Output tray full', True),
    'output-area-almost-full': ('Output tray almost full', False),
    'cover-open': ('Cover open', True),
    'door-open': ('Door open', True),
    'interlock-open': ('Cover open', True),
    'marker-supply-low': ('Low ink', False),
    'marker-supply-empty': ('Out of ink', True),
    'marker-waste-almost-full': ('Waste container almost full', False),
    'marker-waste-full': ('Waste container full', True),
    'toner-low': ('Low toner', False),
    'toner-empty': ('Out of toner', True),
    'developer-low': ('Low developer', False),
    'developer-empty': ('Out of developer', True),
    'opc-near-eol': ('Drum nearly worn out', False),
    'opc-life-over': ('Drum needs replacing', True),
    'fuser-over-temp': ('Too hot', True),
    'fuser-under-temp': ('Warming up', False),
    'spool-area-full': ('Print queue full', True),
}
OFFLINE = {'offline', 'shutdown', 'timed-out'}
# Normal progress and bookkeeping. CUPS also adds its own cups-* reasons.
QUIET = {'', 'none', 'paused', 'moving-to-paused', 'stopping', 'stopped-partly',
         'connecting-to-device', 'hold-new-jobs', 'identify-printer-requested'}
SEVERITIES = ('', 'warning', 'error')

PRINTER_IDLE, PRINTER_PROCESSING, PRINTER_STOPPED = 3, 4, 5
JOB_HELD, JOB_PROCESSING, JOB_STOPPED = 4, 5, 6
OUTCOMES = {7: 'canceled', 8: 'failed', 9: 'completed'}
TYPE_CLASS = 1
SUPPLY_COLORS = {'black': '#000000', 'cyan': '#00AEEF', 'magenta': '#EC008C', 'yellow': '#FFD400'}


class PrinterError(Exception):
    """A failure whose text is a sentence for the person."""


class Unavailable(Exception):
    """CUPS cannot be used. The text is the contract's `reason`."""


class _Denied(Exception):
    """CUPS wants an administrator."""


# --- Wording -----------------------------------------------------------------

def _items(value) -> list:
    """pycups returns a lone value where IPP allows several."""
    if value is None:
        return []
    return list(value) if isinstance(value, (list, tuple)) else [value]


def clean_text(value, fallback: str = '') -> str:
    """Printers and other people choose these strings. Keep them on one short line."""
    text = ''.join(c if c.isprintable() else ' ' for c in str(value or ''))
    return ' '.join(text.split())[:127] or fallback


def clean_model(value) -> str:
    text = clean_text(value)
    text = re.sub(r'(?:,\s*driverless.*|\s*\(driverless\)|\s+-\s+IPP Everywhere)$', '', text, flags=re.I)
    return '' if text.lower() in ('unknown', 'printer', 'local raw printer') else text


def describe_printer(state: int, reasons=(), accepting: bool = True, toner: bool = False) -> dict:
    """Turn IPP printer state into the contract's state, status, detail and severity."""
    bases, detail, rank, blocked = set(), '', -1, False
    for keyword in _items(reasons):
        base, _, suffix = str(keyword).rpartition('-')
        if suffix not in ('report', 'warning', 'error'):
            base, suffix = str(keyword), 'error'
        bases.add(base)
        if base in QUIET or base in OFFLINE or base.startswith('cups-'):
            continue
        if base in REASONS:
            text, stops = REASONS[base]
            if toner and base.startswith('marker-supply'):
                text = text.replace('ink', 'toner')
        elif suffix == 'report':
            continue
        else:
            text, stops = 'Check the printer', str(keyword).endswith('-error')
        severity = 0 if suffix == 'report' else 1 if suffix == 'warning' or not stops else 2
        blocked = blocked or bool(stops and severity)
        # Prefer what stops printing, then what is most severe.
        score = severity + 3 * bool(stops and severity)
        if score > rank:
            detail, rank = text, score
    severity = SEVERITIES[rank % 3] if rank > 0 else ''
    if state == PRINTER_STOPPED:
        kind, status = 'paused', 'Paused'
    elif not accepting:
        kind, status = 'paused', 'Not accepting documents'
    elif bases & OFFLINE:
        kind, status, severity = 'offline', 'Offline', severity or 'warning'
    elif blocked:
        kind, status = 'attention', 'Needs attention'
    elif state == PRINTER_PROCESSING:
        kind = 'printing'
        status = 'Connecting' if 'connecting-to-device' in bases else 'Printing'
    else:
        kind, status = 'idle', 'Ready'
    return dict(state=kind, status=status, detail=detail, severity=severity)


def describe_job(state: int, printer: dict | None) -> tuple[str, str]:
    """Return the contract's (state, status) for an active job."""
    if state == JOB_HELD:
        return 'held', 'On hold'
    where = (printer or {}).get('state')
    if state in (JOB_PROCESSING, JOB_STOPPED):
        # CUPS keeps a job "processing" while its printer waits for a person.
        if where == 'attention':
            paper = printer.get('detail') == 'Out of paper'
            return 'stopped', 'Waiting for paper' if paper else 'Waiting for the printer'
        if where == 'offline':
            return 'stopped', 'Waiting for the printer'
        return ('printing', 'Printing') if state == JOB_PROCESSING else ('stopped', 'Stopped')
    return 'pending', 'Printer paused' if where == 'paused' else 'Waiting'


def job_problem(state: str, printer: dict | None) -> str:
    """Why a job cannot print until someone acts, in the printer's own words. Empty when it can."""
    where = (printer or {}).get('state')
    if state == 'held' or where not in ('attention', 'offline', 'paused'):
        return ''
    if where == 'paused':
        # A printer that only refuses new documents still prints the ones it has.
        return 'Paused' if state == 'pending' and printer['status'] == 'Paused' else ''
    return printer['detail'] if where == 'attention' and printer['detail'] else printer['status']


def supplies(attrs: dict) -> list[dict]:
    """Ink and toner with a known level. Waste containers count the other way, so skip them."""
    names, levels, kinds, colors, lows = (
        _items(attrs.get('marker-' + key)) for key in ('names', 'levels', 'types', 'colors', 'low-levels'))
    result = []
    for i, level in enumerate(levels):
        kind = str(kinds[i]) if i < len(kinds) else ''
        if type(level) is not int or not 0 <= level <= 100 or 'waste' in kind:
            continue
        name = clean_text(names[i] if i < len(names) else '', 'Supply')
        match = re.match(r'#[0-9A-Fa-f]{6}', str(colors[i]) if i < len(colors) else '')
        color = match.group().upper() if match else next(
            (value for word, value in SUPPLY_COLORS.items() if word in name.lower()), '#808080')
        low = lows[i] if i < len(lows) and type(lows[i]) is int and lows[i] > 0 else 15
        result.append(dict(name=name, level=level, color=color, low=level <= low))
    return result


# --- Names and addresses (untrusted input) -----------------------------------

def queue_name(label: str) -> str:
    """Match libcups' name for a discovered printer, so print dialogs list it once."""
    name = re.sub(r'[^A-Za-z0-9]+', '_', label)[:100]
    if len(name) > 1:
        name = name.removesuffix('_')
    return 'Printer' if name in ('', '_') else name


def unique_name(label: str, taken) -> str:
    """CUPS compares queue names without case."""
    base = name = queue_name(label)
    used = {str(t).casefold() for t in taken}
    number = 2
    while name.casefold() in used:
        name = f'{base}_{number}'
        number += 1
    return name


def strip_credentials(uri: str) -> str:
    try:
        parts = urlsplit(uri)
    except ValueError:
        return ''
    return urlunsplit(parts._replace(netloc=parts.netloc.rpartition('@')[2])) if '@' in parts.netloc else uri


def _host(text: str) -> str:
    """Return a host ready for a URI, or raise ValueError."""
    try:
        address = ipaddress.ip_address(text)
    except ValueError:
        labels = text.removesuffix('.').split('.')
        if (len(text) > 253 or labels[-1].isdigit()
                or not all(re.fullmatch(r'[A-Za-z0-9_](?:[A-Za-z0-9_-]{0,61}[A-Za-z0-9_])?', label)
                           for label in labels)):
            raise ValueError('host') from None
        return text.removesuffix('.')
    if getattr(address, 'scope_id', None):
        raise ValueError('host')
    return f'[{address}]' if address.version == 6 else str(address)


def parse_address(text: str) -> str:
    """Accept a host, an IP address or a plain ipp(s) URI. The result reaches a root daemon."""
    try:
        text = text.strip()
        if '://' not in text:
            try:
                return f'ipp://{_host(text)}/ipp/print'
            except ValueError:
                # Not a bare host. Allow host:port, with an IPv6 address in brackets.
                if not re.fullmatch(r'(?:\[[0-9A-Fa-f:.]+\]|[^:\[\]/]+):[0-9]{1,5}', text):
                    raise
                text = 'ipp://' + text
        if not re.fullmatch(r'ipps?://[A-Za-z0-9._:\[\]-]+(?:/[A-Za-z0-9._~%/+-]*)?', text, re.I):
            raise ValueError('uri')
        parts = urlsplit(text)
        port = parts.port
        if len(text) > 500 or port == 0:
            raise ValueError('uri')
        path = parts.path if parts.path not in ('', '/') else '/ipp/print'
        return f"{parts.scheme}://{_host(parts.hostname or '')}{f':{port}' if port else ''}{path}"
    except (AttributeError, ValueError):
        raise PrinterError(ADDRESS_HELP) from None


# --- Devices -----------------------------------------------------------------

def connection(uri: str, name: str = '') -> str:
    try:
        parts = urlsplit(uri)
        scheme, host, port = parts.scheme.lower(), unquote(parts.hostname or ''), parts.port or 0
    except ValueError:
        return 'Local'
    # ipp-usb serves a USB printer on this computer from port 60000 up.
    here = {'localhost', '127.0.0.1', '::1', socket.gethostname().lower(), socket.gethostname().lower() + '.local'}
    if (scheme in ('usb', 'ippusb', 'hp') and not parts.path.startswith('/net/')
            or host in here and port >= 60000 or '(usb)' in (host + name).lower()):
        return 'USB'
    return 'Network' if host or scheme == 'hp' else 'Local'


def make_device(uri: str, name: str, model: str, *, driverless: bool, key: str, location: str = '') -> dict:
    """A nearby printer. `key`, `uri`, `model` and `location` stay inside this module."""
    detail = [connection(uri, name)]
    try:
        detail.append(str(ipaddress.ip_address(urlsplit(uri).hostname or '')))
    except ValueError:
        pass
    if not driverless:
        detail.append('Needs a driver')
    return dict(key=key, uri=strip_credentials(uri), model=model, location=clean_text(location),
                name=clean_text(name, 'Printer'), detail=' · '.join(detail), driverless=driverless)


def searched_device(uri: str, attrs: dict) -> dict | None:
    """Describe one CUPS-Get-Devices result, or None for a bare backend or a virtual printer."""
    scheme, separator, _ = uri.partition(':')
    kind = attrs.get('device-class', '')
    if not separator or kind not in ('network', 'direct') or scheme in ('serial', 'parallel', 'hpfax'):
        return None
    model = clean_model(attrs.get('device-make-and-model'))
    name = clean_model(attrs.get('device-info')) or model
    key = uri
    try:
        host = unquote(urlsplit(uri).netloc.rpartition('@')[2])
    except ValueError:
        return None
    if '._tcp' in host:
        name = re.sub(r'\._[^.]+\._tcp.*$', '', host)
        key = queue_name(name)
    if not name:
        return None  # nothing a person could recognize, such as the testfile backend in CUPS 2.4.21
    return make_device(uri, name, model, key=key, driverless=scheme in ('ipp', 'ipps', 'ippusb'),
                       location=attrs.get('device-location', ''))


def merge_devices(*groups) -> list[dict]:
    """One entry per printer, preferring the driverless way to reach it."""
    merged: dict[str, dict] = {}
    for device in (d for group in groups for d in group):
        if device['key'] not in merged or device['driverless'] and not merged[device['key']]['driverless']:
            merged[device['key']] = device
    ready = {d['model'].casefold() for d in merged.values() if d['driverless'] and d['model']}
    return sorted((d for d in merged.values() if d['driverless'] or d['model'].casefold() not in ready),
                  key=lambda d: (not d['driverless'], d['name'].casefold()))


# --- Backends. Every method runs on the service's worker thread. -------------

class CupsBackend:
    """The local CUPS service through pycups, with cups-pk-helper for administrators' work."""

    def __init__(self):
        self._module = None

    @property
    def can_advanced(self) -> bool:
        return bool(shutil.which('system-config-printer') or shutil.which('xdg-open'))

    def open_advanced(self) -> None:
        tool = shutil.which('system-config-printer')
        command = [tool] if tool else ['xdg-open', WEB_INTERFACE]
        subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def _connect(self):
        if self._module is None:
            try:
                import cups
            except ImportError:
                raise Unavailable('missing') from None
            # libcups keeps this per thread. Without it a refusal would prompt on a terminal.
            cups.setPasswordCB(lambda _prompt: '')
            self._module = cups
        try:
            # cupsd exits when idle, so a kept connection would go stale.
            return self._module.Connection()
        except RuntimeError:
            installed = shutil.which('cupsd', path='/usr/sbin:/usr/bin:/sbin') or os.path.exists('/run/cups/cups.sock')
            raise Unavailable('stopped' if installed else 'missing') from None

    def _call(self, action: str, function, *args, **kwargs):
        cups = self._module
        try:
            return function(*args, **kwargs)
        except cups.IPPError as error:
            if error.args and error.args[0] in (
                    cups.IPP_FORBIDDEN, cups.IPP_NOT_AUTHENTICATED, cups.IPP_NOT_AUTHORIZED,
                    cups.IPP_AUTHENTICATION_CANCELED):
                raise _Denied from None
            raise PrinterError(FAILED[action]) from None
        except cups.HTTPError as error:
            if error.args and error.args[0] in (401, 403):
                raise _Denied from None
            raise PrinterError(FAILED[action]) from None
        except RuntimeError:
            raise PrinterError(FAILED[action]) from None

    def _helper(self, action: str, method: str, signature: str, *args) -> tuple:
        """Repeat a refused change as an administrator. polkit's agent asks for the password when one is needed."""
        try:
            answer = as_root.call(HELPER, '/', method, signature.strip('()'), *args, seconds=PROMPT_MILLISECONDS // 1000)
        except (subprocess.SubprocessError, ValueError):
            raise PrinterError(FAILED[action]) from None
        if answer:
            error, *result = answer
            if error:
                raise PrinterError(FAILED[action])
            return tuple(result)
        try:
            bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
            error, *result = bus.call_sync(
                HELPER, '/', HELPER, method, GLib.Variant(signature, args), None,
                Gio.DBusCallFlags.NONE, PROMPT_MILLISECONDS, None).unpack()
        except GLib.Error as failure:
            remote = Gio.dbus_error_get_remote_error(failure) or ''
            if remote.endswith('.NotPrivileged'):
                raise PrinterError(NOT_APPROVED) from None
            if remote.startswith(HELPER) or failure.matches(Gio.io_error_quark(), Gio.IOErrorEnum.TIMED_OUT):
                raise PrinterError(FAILED[action]) from None
            raise PrinterError(NOT_ALLOWED) from None
        if error:
            raise PrinterError(FAILED[action])
        return tuple(result)

    def _change(self, action: str, function, args: tuple, method: str, signature: str, *helper_args):
        try:
            self._call(action, function, *args)
        except _Denied:
            self._helper(action, method, signature, *helper_args)

    def read(self) -> dict:
        conn = self._connect()
        try:
            return self._read(conn)
        except (self._module.IPPError, self._module.HTTPError, RuntimeError):
            raise Unavailable('stopped') from None

    def _read(self, conn) -> dict:
        cups = self._module
        fields = ['job-id', 'job-name', 'job-state', 'job-printer-uri', 'job-originating-user-name']
        # CUPS hides titles and owners from an anonymous request, even your own.
        # Asking for just your jobs names you, and shows them.
        everyone = conn.getJobs(which_jobs='not-completed', requested_attributes=fields)
        mine = conn.getJobs(which_jobs='not-completed', my_jobs=True, requested_attributes=fields)
        jobs = [(number, unquote(str(attrs.get('job-printer-uri', '')).rpartition('/')[2]), attrs)
                for number, attrs in sorted({**everyone, **mine}.items())]
        printers, queues = {}, {}
        for name, queue_attrs in conn.getPrinters().items():
            if queue_attrs.get('printer-type', 0) & TYPE_CLASS:
                continue
            try:
                attrs = conn.getPrinterAttributes(name, requested_attributes=[
                    'printer-is-temporary', 'printer-is-accepting-jobs', 'marker-names', 'marker-levels',
                    'marker-types', 'marker-colors', 'marker-low-levels'])
            except cups.IPPError as error:
                if error.args[0] == cups.IPP_NOT_FOUND:
                    continue  # removed since getPrinters
                raise
            label = clean_text(queue_attrs.get('printer-info'), name.replace('_', ' '))
            # A printer used straight from a print dialog has a temporary queue.
            # It is not an added printer, but its jobs wait on it all the same.
            queues[name] = dict(name=label, **describe_printer(
                queue_attrs.get('printer-state', PRINTER_IDLE), queue_attrs.get('printer-state-reasons'),
                bool(attrs.get('printer-is-accepting-jobs', True)),
                any('toner' in str(kind) for kind in _items(attrs.get('marker-types')))))
            if attrs.get('printer-is-temporary'):
                continue
            uri = str(queue_attrs.get('device-uri', ''))
            printers[name] = dict(
                queues[name], id=name, uri=strip_credentials(uri),
                model=clean_model(queue_attrs.get('printer-make-and-model')),
                location=clean_text(queue_attrs.get('printer-location')), connection=connection(uri, label),
                jobs=sum(target == name for _, target, _ in jobs), supplies=supplies(attrs))
        shown = []
        for number, target, attrs in jobs:
            queue = queues.get(target)
            state, status = describe_job(attrs.get('job-state', 0), queue)
            shown.append(dict(
                id=number, printer=target, printerName=queue['name'] if queue else target.replace('_', ' '),
                title=clean_text(attrs.get('job-name'), 'Untitled document'),
                owner=clean_text(attrs.get('job-originating-user-name')), mine=number in mine, state=state,
                status=status, problem=job_problem(state, queue), canCancel=True))
        default = self._default(conn)
        return dict(printers=sorted(printers.values(), key=lambda p: p['name'].casefold()), jobs=shown,
                    default=default if default in printers else '')

    @staticmethod
    def _default(conn) -> str:
        """Print dialogs prefer a personal default to the system's. pycups only knows the latter."""
        try:
            with open(os.path.expanduser('~/.cups/lpoptions'), encoding='utf-8', errors='replace') as options:
                for line in options:
                    word, *rest = line.split()[:2] or ['']
                    if word.lower() == 'default' and rest:
                        return rest[0].partition('/')[0]
        except OSError:
            pass
        return (conn.getDefault() or '').partition('/')[0]

    def outcome(self, number: int) -> str:
        """How a job that left the queue ended, or '' when cupsd no longer says."""
        try:
            conn = self._connect()
        except Unavailable:
            return ''
        try:
            state = conn.getJobAttributes(number, requested_attributes=['job-state']).get('job-state')
        except (self._module.IPPError, self._module.HTTPError, RuntimeError):
            return ''
        return OUTCOMES.get(state, '')

    @staticmethod
    def _lease() -> str:
        return os.path.join(GLib.get_user_runtime_dir(), 'lumenstep-printers-subscription')

    def subscribe(self) -> bool:
        """Have cupsd announce changes on the system bus, renewing this login's subscription if it has one."""
        conn, cups = self._connect(), self._module
        try:
            with open(self._lease(), encoding='ascii') as lease:
                conn.renewSubscription(int(lease.read()), lease_duration=LEASE_SECONDS)
            return True
        except (OSError, ValueError, cups.IPPError, cups.HTTPError, RuntimeError):
            pass  # none yet, or it ran out while the computer slept
        try:
            number = conn.createSubscription('/', events=EVENTS, recipient_uri='dbus://',
                                             lease_duration=LEASE_SECONDS)
        except (cups.IPPError, cups.HTTPError, RuntimeError):
            return False  # cupsd has no D-Bus notifier
        try:
            with open(self._lease(), 'w', encoding='ascii') as lease:
                lease.write(str(number))
        except OSError:
            # Without the note, each later attempt would add another subscription.
            try:
                conn.cancelSubscription(number)
            except (cups.IPPError, cups.HTTPError, RuntimeError):
                pass
            return False
        return True

    def unsubscribe(self) -> None:
        try:
            with open(self._lease(), encoding='ascii') as lease:
                number = int(lease.read())
            os.unlink(self._lease())
            conn = self._connect()
        except (OSError, ValueError, Unavailable):
            return
        try:
            conn.cancelSubscription(number)
        except (self._module.IPPError, self._module.HTTPError, RuntimeError):
            pass  # it runs out by itself

    def discover(self) -> list[dict]:
        # Takes a second. cups.enumDests offers the same with a time limit, but it
        # holds the interpreter lock throughout and would freeze the shell.
        conn = self._connect()
        try:
            dests = conn.getDests()
        except (self._module.IPPError, RuntimeError):
            return []
        found = []
        for (name, instance), dest in dests.items():
            options = dest.options
            saved = 'printer-uri-supported' in options and options.get('printer-is-temporary') != 'true'
            if name and not instance and not saved and options.get('device-uri'):
                found.append(make_device(
                    options['device-uri'], options.get('printer-info') or name.replace('_', ' '),
                    clean_model(options.get('printer-make-and-model')), key=name, driverless=True,
                    location=options.get('printer-location', '')))
        return found

    def search(self) -> list[dict]:
        conn = self._connect()
        try:
            devices = self._call('search', conn.getDevices, timeout=SEARCH_SECONDS)
        except _Denied:
            flat, = self._helper('search', 'DevicesGet', '(iiasas)', SEARCH_SECONDS, 0, [], [])
            devices = {}
            for key, uri in flat.items():
                if key.startswith('device-uri:'):
                    number = key.rpartition(':')[2]
                    devices[uri] = {field: flat.get(f'{field}:{number}', '') for field in (
                        'device-class', 'device-info', 'device-make-and-model', 'device-location')}
        return [d for d in (searched_device(uri, attrs) for uri, attrs in devices.items()) if d]

    def default(self, name: str) -> None:
        conn = self._connect()
        self._change('default', conn.setDefault, (name,), 'PrinterSetDefault', '(s)', name)
        if self._default(conn) != name:
            # Replace the personal choice that would override this one.
            try:
                subprocess.run(['lpoptions', '-d', name], check=True, timeout=10, stdin=subprocess.DEVNULL,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except (OSError, subprocess.SubprocessError):
                raise PrinterError(FAILED['default']) from None

    def pause(self, name: str) -> None:
        self._change('pause', self._connect().disablePrinter, (name,), 'PrinterSetEnabled', '(sb)', name, False)

    def resume(self, name: str) -> None:
        conn = self._connect()
        self._change('resume', conn.acceptJobs, (name,), 'PrinterSetAcceptJobs', '(sbs)', name, True, '')
        self._change('resume', conn.enablePrinter, (name,), 'PrinterSetEnabled', '(sb)', name, True)

    def test(self, name: str) -> None:
        try:
            self._call('test', self._connect().printTestPage, name)
        except _Denied:
            raise PrinterError('Your account is not allowed to print on this printer.') from None

    def remove(self, name: str) -> None:
        self._change('remove', self._connect().deletePrinter, (name,), 'PrinterDelete', '(s)', name)

    def cancel(self, number: int) -> None:
        self._change('cancel', self._connect().cancelJob, (number,), 'JobCancelPurge', '(ib)', number, False)

    def add(self, device: dict) -> None:
        """Create an IPP Everywhere queue. cupsd asks the printer what it can do and writes the PPD."""
        conn = self._connect()
        name, uri, label = queue_name(device['name']), device['uri'], device['name']
        queues = self._call('add', conn.getPrinters)
        temporary = name in queues and self._call(
            'add', conn.getPrinterAttributes, name,
            requested_attributes=['printer-is-temporary']).get('printer-is-temporary')
        if any(q.get('device-uri') == uri for other, q in queues.items() if not (temporary and other == name)):
            raise PrinterError('This printer is already added.')
        if temporary:
            # An app printed to it straight from a dialog. Adding on top would leave
            # the queue temporary, and CUPS would delete it again.
            active = self._call('add', conn.getJobs, which_jobs='not-completed',
                                requested_attributes=['job-id', 'job-printer-uri'])
            if any(str(job.get('job-printer-uri', '')).endswith('/' + name) for job in active.values()):
                raise PrinterError('This printer is busy. Add it when its documents have finished printing.')
            self._delete(conn, name)
            queues.pop(name)
        name = unique_name(label, queues)
        try:
            try:
                self._call('add', conn.addPrinter, name, device=uri, ppdname='everywhere', info=label,
                           location=device['location'])
            except _Denied:
                self._helper('add', 'PrinterAdd', '(sssss)', name, uri, 'everywhere', label, device['location'])
            # CUPS 2.4.21 leaves a new queue paused and refusing documents. 2.4.10 opened it.
            state = self._call('add', conn.getPrinterAttributes, name,
                               requested_attributes=['printer-state', 'printer-is-accepting-jobs'])
            if state.get('printer-state') == PRINTER_STOPPED:
                self._change('add', conn.enablePrinter, (name,), 'PrinterSetEnabled', '(sb)', name, True)
            if not state.get('printer-is-accepting-jobs', True):
                self._change('add', conn.acceptJobs, (name,), 'PrinterSetAcceptJobs', '(sbs)', name, True, '')
        except PrinterError:
            # cupsd keeps a broken queue behind when the printer does not answer.
            if name in self._call('add', self._connect().getPrinters):
                self._delete(conn, name)
            raise

    def _delete(self, conn, name: str) -> None:
        self._change('add', conn.deletePrinter, (name,), 'PrinterDelete', '(s)', name)

    def add_address(self, uri: str) -> None:
        self._connect()
        self.add(self._probe(uri))

    def _probe(self, uri: str) -> dict:
        """Ask the printer for its name and formats. pycups can only query CUPS servers."""
        cups, parts = self._module, urlsplit(uri)
        request, body = cups.IPPRequest(cups.IPP_OP_GET_PRINTER_ATTRIBUTES), bytearray()
        for tag, name, value in (
                (cups.IPP_TAG_CHARSET, 'attributes-charset', 'utf-8'),
                (cups.IPP_TAG_LANGUAGE, 'attributes-natural-language', 'en'),
                (cups.IPP_TAG_URI, 'printer-uri', uri),
                (cups.IPP_TAG_KEYWORD, 'requested-attributes', [
                    'printer-dns-sd-name', 'printer-info', 'printer-name', 'printer-make-and-model',
                    'printer-location', 'document-format-supported'])):
            request.add(cups.IPPAttribute(cups.IPP_TAG_OPERATION, tag, name, value))
        request.writeIO(lambda data: (body.extend(data), len(data))[1])
        if parts.scheme == 'ipps':
            context = ssl.create_default_context()
            context.check_hostname, context.verify_mode = False, ssl.CERT_NONE  # printers sign their own
            conn = http.client.HTTPSConnection(parts.hostname, parts.port or 631, timeout=PROBE_SECONDS,
                                               context=context)
        else:
            conn = http.client.HTTPConnection(parts.hostname, parts.port or 631, timeout=PROBE_SECONDS)
        try:
            deadline, reply = time.monotonic() + PROBE_SECONDS, bytearray()
            conn.request('POST', parts.path, bytes(body), {'Content-Type': 'application/ipp'})
            response = conn.getresponse()
            while chunk := response.read1(65536):
                reply += chunk
                if len(reply) > PROBE_BYTES or time.monotonic() > deadline:
                    raise ValueError('reply')
            answer = cups.IPPRequest()
            answer.readIO(io.BytesIO(reply).read)
            if response.status != 200 or answer.statuscode > 0xff:
                raise ValueError('reply')
            attrs = {a.name: a.values for a in answer.attributes}
        except (OSError, http.client.HTTPException, ValueError, RuntimeError):
            raise PrinterError(UNREACHABLE) from None
        finally:
            conn.close()

        def first(name: str) -> str:
            return clean_text((attrs.get(name) or [''])[0])
        if not {'image/pwg-raster', 'image/urf', 'application/pdf'} & set(attrs.get('document-format-supported') or ()):
            raise PrinterError(NEEDS_DRIVER)
        model = clean_model(first('printer-make-and-model'))
        name = (first('printer-dns-sd-name') or first('printer-info') or model or first('printer-name')
                or parts.hostname)
        return make_device(uri, name, model, key=uri, driverless=True, location=first('printer-location'))


class FixtureBackend:
    """Mutable sample printers for tests, screenshots and demos.

    The file holds the contract's state. Two extra keys are optional: `delay`,
    the seconds each change takes, and `search`, more entries like those in
    `nearby` that only a device search finds.
    """

    def __init__(self, path: str):
        try:
            with open(path, encoding='utf-8') as source:
                data = json.load(source)
            self.data = data if isinstance(data, dict) else {'available': False, 'reason': 'missing'}
        except (OSError, ValueError):
            self.data = {'available': False, 'reason': 'missing'}
        self.can_advanced = bool(self.data.get('canAdvanced', True))
        self.delay = float(self.data.get('delay', .4))
        self.printers = [dict(p) for p in self.data.get('printers', ())]
        self.jobs = [dict(j) for j in self.data.get('jobs', ())]
        self.default_id = self.data.get('default') or next((p['id'] for p in self.printers if p.get('default')), '')
        self.outcomes: dict[int, str] = {}

    def open_advanced(self) -> None:
        pass

    def read(self) -> dict:
        if not self.data.get('available', True):
            raise Unavailable(self.data.get('reason') or 'stopped')
        printers = {p['id']: p for p in self.printers}
        return dict(printers=[dict(p, uri='', jobs=sum(j['printer'] == p['id'] for j in self.jobs))
                              for p in self.printers],
                    jobs=[dict(j, problem=job_problem(j['state'], printers.get(j['printer']))) for j in self.jobs],
                    default=self.default_id)

    def outcome(self, number: int) -> str:
        return self.outcomes.get(number, '')

    def finish(self, number: int, outcome: str = 'completed') -> None:
        """For tests: a job leaves the queue the way a printer would end it."""
        self.jobs = [j for j in self.jobs if j['id'] != number]
        self.outcomes[number] = outcome

    def subscribe(self) -> bool:
        return True

    def unsubscribe(self) -> None:
        pass

    def _devices(self, key: str) -> list[dict]:
        return [dict(key=d['id'], uri='', model='', location='', name=d['name'], detail=d['detail'],
                     driverless=d['driverless']) for d in self.data.get(key, ())]

    def discover(self) -> list[dict]:
        return self._devices('nearby')

    def search(self) -> list[dict]:
        time.sleep(self.delay * 4)
        return self._devices('search')

    def _printer(self, name: str) -> dict:
        time.sleep(self.delay)
        return next(p for p in self.printers if p['id'] == name)

    def default(self, name: str) -> None:
        self.default_id = self._printer(name)['id']

    def pause(self, name: str) -> None:
        self._printer(name).update(describe_printer(PRINTER_STOPPED))

    def resume(self, name: str) -> None:
        self._printer(name).update(describe_printer(PRINTER_IDLE))

    def test(self, name: str) -> None:
        printer = self._printer(name)
        if printer['state'] == 'idle':
            printer.update(describe_printer(PRINTER_PROCESSING))
        state, status = describe_job(JOB_PROCESSING if printer['state'] == 'printing' else 3, printer)
        self.jobs.append(dict(
            id=max((j['id'] for j in self.jobs), default=0) + 1, printer=name, printerName=printer['name'],
            title='Test Page', owner=getpass.getuser(), mine=True, state=state, status=status, canCancel=True))

    def remove(self, name: str) -> None:
        self.printers.remove(self._printer(name))
        self.jobs = [j for j in self.jobs if j['printer'] != name]
        if self.default_id == name:
            self.default_id = ''

    def cancel(self, number: int) -> None:
        time.sleep(self.delay)
        self.finish(number, 'canceled')
        for printer in self.printers:
            if printer['state'] == 'printing' and not any(j['printer'] == printer['id'] for j in self.jobs):
                printer.update(describe_printer(PRINTER_IDLE))

    def add(self, device: dict) -> None:
        time.sleep(self.delay)
        name = unique_name(device['name'], [p['id'] for p in self.printers])
        self.printers.append(dict(id=name, name=device['name'], model='', location='',
                                  connection=device['detail'].partition(' · ')[0], supplies=[],
                                  **describe_printer(PRINTER_IDLE)))

    def add_address(self, uri: str) -> None:
        self.add(make_device(uri, urlsplit(uri).hostname or '', '', key=uri, driverless=True))


# --- Service. Every method runs on the GLib main loop. -----------------------

class PrinterService:
    """Publishes the Printers page state and carries out its messages."""

    def __init__(self, *, enabled: bool = True, backend=None, on_change: Callable[[], None] | None = None):
        fixture = os.getenv('LUMEN_PRINTERS_FIXTURE')
        self.backend = backend or (FixtureBackend(fixture) if fixture else CupsBackend() if enabled else None)
        self._on_change = on_change
        self._work: queue.SimpleQueue = queue.SimpleQueue()
        self._thread: threading.Thread | None = None
        self._running: tuple[str, float] = ('', 0.0)  # written by the worker
        self._data: dict = dict(printers=[], jobs=[], default='')
        self._reason = '' if self.backend else 'preview'
        self._loaded = False
        self._error = ''
        self._can_advanced = False
        self._pending: dict[tuple, str] = {}  # (kind, id) -> operation
        self._queued: set[str] = set()        # reads waiting for the worker
        self._nearby: list[dict] = []
        self._found: list[dict] = []
        self._tokens: dict[str, str] = {}
        self._searching = False
        self._active = self._stopped = False
        self._timer = self._interval = 0
        self._last: dict = {}
        # Following the person's own jobs with the page closed. See watch().
        self._listener: Callable[[list, list], None] | None = None
        self._mine: dict[int, dict] = {}      # replaced, never changed: the worker reads it
        self._ended: list[tuple[dict, str]] = []
        self._reported = False
        self._subscribed = self._again = False
        self._renew_at = 0.0
        self._bus = None
        self._signals = self._settle = self._lease_timer = 0

    def snapshot(self) -> dict:
        data, default = self._data, self._data['default']
        available = not self._reason
        # Until the first answer there is nothing to show but progress.
        loading = available and self._active and not self._loaded
        return dict(
            available=available, reason=self._reason, loading=loading, busy=bool(self._pending) or loading,
            searching=self._searching, error=self._error, canAdvanced=self._can_advanced, default=default,
            printers=[dict({k: v for k, v in p.items() if k != 'uri'}, default=p['id'] == default,
                           supplies=[dict(s) for s in p['supplies']],
                           operation=self._pending.get(('printer', p['id']), ''))
                      for p in data['printers']],
            jobs=[dict({k: v for k, v in j.items() if k != 'problem'},
                       operation=self._pending.get(('job', j['id']), '')) for j in data['jobs']],
            nearby=[dict(id=self._tokens[d['key']], name=d['name'], detail=d['detail'], driverless=d['driverless'],
                         operation=self._pending.get(('nearby', d['key']), ''))
                    for d in self._devices()])

    def _devices(self) -> list[dict]:
        """Discovered printers that are not added yet, each with a token for the pane."""
        names = {p['id'].casefold() for p in self._data['printers']}
        uris = {p['uri'] for p in self._data['printers'] if p.get('uri')}
        devices = [d for d in merge_devices(self._nearby, self._found)
                   if queue_name(d['name']).casefold() not in names and d['uri'] not in uris]
        for device in devices:
            self._tokens.setdefault(device['key'], f'n{len(self._tokens) + 1}')
        return devices

    def _changed(self, force: bool = False) -> None:
        self._report()
        state = self.snapshot()
        if (force or state != self._last) and self._on_change is not None and not self._stopped:
            self._last = state
            self._on_change()

    # Worker

    def _submit(self, kind: str, work: Callable, done: Callable) -> None:
        """Run work() on the worker, then done(result, reason, error) on the main loop."""
        if self._thread is None:
            self._thread = threading.Thread(target=self._serve, name='printers', daemon=True)
            self._thread.start()
        self._work.put((kind, work, done))

    def _serve(self) -> None:
        while (item := self._work.get()) is not None:
            kind, work, done = item
            if done is None:  # the last request before the shell leaves
                try:
                    work()
                except Exception:
                    pass
                continue
            if self._stopped:
                continue
            self._running = (kind, time.monotonic())
            result, reason, error = None, '', ''
            try:
                result = work()
            except Unavailable as failure:
                reason = str(failure)
            except PrinterError as failure:
                error = str(failure)
            except Exception as failure:  # keep serving; the text could hold private data
                print('Printers:', type(failure).__name__, flush=True)
                error = 'Printing did not respond as expected. Try again.'
            self._running = ('', 0.0)
            GLib.idle_add(self._finish, done, result, reason, error)

    def _finish(self, done: Callable, result, reason: str, error: str) -> bool:
        if not self._stopped:
            done(result, reason, error)
            self._changed()
        return False

    def _apply(self, data: dict | None, reason: str) -> None:
        self._loaded = True
        self._reason = reason
        ended = {}
        if reason:
            self._data, self._nearby, self._found = dict(printers=[], jobs=[], default=''), [], []
        elif data is not None:
            ended = data.pop('ended', {})
            self._data = data
        else:
            return
        mine = {j['id']: j for j in self._data['jobs'] if j['mine']} if self._listener else {}
        self._ended += [(job, ended.get(number, '')) for number, job in self._mine.items() if number not in mine]
        self._mine = mine
        self._pace()

    # Reading

    def _read(self) -> dict:
        """On the worker: the status, and how each of the person's jobs that left the queue ended."""
        watched = tuple(self._mine)
        data = self.backend.read()
        listed = {j['id'] for j in data['jobs']}
        data['ended'] = {number: self.backend.outcome(number) for number in watched if number not in listed}
        return data

    def _poll(self) -> None:
        """Queue a status read unless one is waiting, and a discovery while the page shows nearby printers."""
        def read_done(data, reason, _error):
            self._queued.discard('read')
            self._apply(data, reason)
            if self._again:
                # An announcement arrived while this read may already have passed its subject.
                self._again = False
                self.notice()

        def discover_done(devices, _reason, _error):
            self._queued.discard('discover')
            if self._active and devices is not None:
                self._nearby = devices

        for kind, work, done in (('read', self._read, read_done),
                                 ('discover', self.backend.discover, discover_done)):
            if kind not in self._queued and (kind == 'read' or self._active):
                self._queued.add(kind)
                self._submit(kind, work, done)

    def _tick(self) -> bool:
        kind, started = self._running
        if kind == 'read' and time.monotonic() - started > STALLED_SECONDS:
            self._apply(None, 'stopped')
            self._changed()
        self._poll()
        return True

    def _pace(self) -> None:
        """Poll while the page is open, and slowly while a document of the person's is queued.

        Otherwise never: each request would wake a cupsd that exits when idle.
        """
        seconds = 0 if self._stopped else POLL_SECONDS if self._active else WATCH_SECONDS if self._mine else 0
        if seconds != self._interval:
            if self._timer:
                GLib.source_remove(self._timer)
            self._interval = seconds
            self._timer = GLib.timeout_add_seconds(seconds, self._tick) if seconds else 0

    def set_active(self, active: bool) -> None:
        """The page opened or closed."""
        if self.backend is None or self._stopped or active == self._active:
            return
        self._active = active
        self._pace()
        if active:
            self._can_advanced = self.backend.can_advanced
            self._poll()
            if self._listener and not self._subscribed:
                self._subscribe()  # the print service may have been installed or started since
        else:
            self._searching, self._found = False, []

    # Following jobs with the page closed

    def watch(self, listener: Callable[[list, list], None]) -> None:
        """Follow the person's own documents from sign-in without polling.

        `listener(jobs, ended)` gets their queued jobs after every read that
        could have changed them, and each (job, outcome) that left the queue.
        """
        if self.backend is None or self._stopped or self._listener is not None:
            return
        self._listener = listener
        try:
            # Anyone on the system bus can send this signal. It only ever prompts a
            # read, at most one per SETTLE_MILLISECONDS, and nothing it carries is used.
            self._bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
            self._signals = self._bus.signal_subscribe(
                None, NOTIFIER, None, NOTIFIER_PATH, None, Gio.DBusSignalFlags.NONE, lambda *_: self.notice())
        except GLib.Error:
            self._bus = None  # a session without a system bus has no print service either
        self._subscribe()
        self._lease_timer = GLib.timeout_add_seconds(LEASE_CHECK_SECONDS, self._lease_due)

    def notice(self) -> None:
        """The print service announced a change. Read once the announcements settle."""
        if self.backend is None or self._stopped or self._settle:
            return
        if 'read' in self._queued:
            self._again = True
            return

        def settled():
            self._settle = 0
            self._poll()
            return False

        self._settle = GLib.timeout_add(SETTLE_MILLISECONDS, settled)

    def _subscribe(self) -> None:
        if 'subscribe' in self._queued:
            return

        def done(subscribed, reason, _error):
            self._queued.discard('subscribe')
            first, self._subscribed = not self._subscribed, bool(subscribed)
            # Timers stop while the computer sleeps, so the renewal goes by the wall clock.
            # Without a print service, wait for the page to ask again.
            self._renew_at = time.time() + (LEASE_SECONDS / 2 if subscribed else 0 if reason != 'missing'
                                            else float('inf'))
            if subscribed and first:
                self._poll()  # documents queued before the shell started

        self._queued.add('subscribe')
        self._submit('subscribe', self.backend.subscribe, done)

    def _lease_due(self) -> bool:
        if time.time() >= self._renew_at:
            self._subscribe()
        return True

    def _report(self) -> None:
        if self._listener is None:
            return
        jobs = [dict(j, canceling=self._pending.get(('job', j['id'])) == 'cancel') for j in self._mine.values()]
        ended, self._ended = self._ended, []
        if jobs or ended or self._reported:
            self._reported = bool(jobs)
            self._listener(jobs, ended)

    @property
    def page_open(self) -> bool:
        return self._active

    def cancel(self, number: int) -> bool:
        """Cancel one of the person's own documents from outside the page."""
        if self._stopped or number not in self._mine or ('job', number) in self._pending:
            return False
        self._change('job', number, 'cancel', number)
        self._changed()
        return True

    # Changing

    def _change(self, kind: str, target, operation: str, *args) -> None:
        if (kind, target) in self._pending:
            return
        self._pending[kind, target] = operation
        backend = self.backend

        def work():
            error = ''
            try:
                getattr(backend, operation)(*args)
            except PrinterError as failure:
                error = str(failure)
            return error, self._read()

        def done(result, reason, error):
            self._pending.pop((kind, target), None)
            data = None
            if result is not None:
                error, data = result
            if data is not None or reason:
                self._apply(data, reason)
            self._error = error

        self._submit('change', work, done)

    def _search(self, start: bool) -> None:
        self._searching = start
        # A search cannot be interrupted. Starting again joins the one still running.
        if not start or 'search' in self._queued:
            return

        def done(devices, reason, error):
            self._queued.discard('search')
            if not self._searching:
                return
            self._searching = False
            self._error = error
            if reason:
                self._apply(None, reason)
            elif devices is not None:
                self._found = devices

        self._queued.add('search')
        self._submit('search', self.backend.search, done)

    def message(self, key: str, value=None) -> None:
        """Handle one `printers.*` message. Values come from another process, so check them."""
        if key == 'pageActive':
            self.set_active(bool(value))
        elif self.backend is not None and not self._stopped:
            self._dispatch(key, value)
        self._changed(force=True)

    def _dispatch(self, key: str, value) -> None:
        if key == 'refresh':
            self._error = ''
            self._poll()
        elif self._reason:
            return
        elif key in ('default', 'pause', 'resume', 'test', 'remove'):
            if isinstance(value, str) and any(p['id'] == value for p in self._data['printers']):
                self._change('printer', value, key, value)
        elif key == 'job.cancel':
            if type(value) is int and any(j['id'] == value for j in self._data['jobs']):
                self._change('job', value, 'cancel', value)
        elif key == 'search':
            self._search(value is True or value == 1)
        elif key == 'add':
            device = next((d for d in self._devices() if self._tokens[d['key']] == value), None)
            if device and not device['driverless']:
                self._error = NEEDS_DRIVER
            elif device:
                self._change('nearby', device['key'], 'add', device)
        elif key == 'addAddress':
            try:
                uri = parse_address(value)
            except PrinterError as failure:
                self._error = str(failure)
            else:
                self._change('address', '', 'add_address', uri)
        elif key == 'advanced' and self._can_advanced:
            try:
                self.backend.open_advanced()
            except OSError:
                self._error = 'Could not open the advanced printer tool.'

    def shutdown(self) -> None:
        self.set_active(False)
        self._stopped = True
        self._pace()
        for source in (self._settle, self._lease_timer):
            if source:
                GLib.source_remove(source)
        if self._signals:
            self._bus.signal_unsubscribe(self._signals)
        self._settle = self._lease_timer = self._signals = 0
        if self._subscribed:
            self._work.put(('unsubscribe', self.backend.unsubscribe, None))
        self._work.put(None)
        if self._subscribed and self._thread is not None:
            self._thread.join(1)  # a busy cupsd keeps nobody: the subscription runs out by itself


# --- Feedback outside the page -----------------------------------------------

class PrintFeedback:
    """Shows the person's own documents in Activities and says when one needs them.

    Each queued document is a row that opens the Printers page and can be
    canceled. Documents that wait on a printer share one Needs attention entry
    for that printer, withdrawn when they can print again. A finished document
    leaves a quiet line in history, a failed one an ordinary notification.
    Other people's documents never appear.
    """

    APP = dict(app_key='org.lumenstep.settings.desktop', app_id='org.lumenstep.settings',
               app_name='Printers', icon_key='LumenSettings')
    SOURCE = 'org.lumenstep.printers'

    def __init__(self, service: PrinterService, *, activities, notices, show: Callable[[], None]):
        self._service, self._activities, self._notices, self._show = service, activities, notices, show
        self._rows: set[int] = set()
        self._waiting: dict[str, float] = {}  # printer -> when its trouble was first seen
        self._alerted: dict[str, str] = {}    # printer -> the trouble already reported
        service.watch(self.update)

    def update(self, jobs: list[dict], ended: list[tuple[dict, str]]) -> None:
        for job in jobs:
            status = 'Canceling' if job['canceling'] else job['status']
            self._activities.set_local(
                f"print:{job['id']}", **self.APP, label=job['title'], status=f"{status} · {job['printerName']}",
                can_stop=job['canCancel'] and not job['canceling'], stopping=job['canceling'],
                command=lambda name, _item, number=job['id']: self._command(number, name))
        queued = {job['id'] for job in jobs}
        for number in self._rows - queued:
            self._activities.drop_local(f'print:{number}')
        self._rows = queued
        self._attention(jobs)
        for job, outcome in ended:
            self._result(job, outcome)

    def _command(self, number: int, name: str) -> bool:
        if name == 'show':
            self._show()
            return True
        return name == 'stop' and self._service.cancel(number)

    def _attention(self, jobs: list[dict]) -> None:
        now, stuck = time.monotonic(), {}
        for job in jobs:
            if job['problem']:
                stuck.setdefault(job['printer'], []).append(job)
        for printer in [p for p in self._waiting if p not in stuck]:
            del self._waiting[printer]
            if self._alerted.pop(printer, None):
                self._notices.clear_notice(f'printer:{printer}')
        for printer, waiting in stuck.items():
            problem, since = waiting[0]['problem'], self._waiting.setdefault(printer, now)
            # Once per trouble, when it lasts, and not while the page already shows it.
            if (self._alerted.get(printer) == problem or self._service.page_open
                    or now - since < BLOCKED_SECONDS):
                continue
            self._alerted[printer] = problem
            self._notices.shell_notice(
                f'printer:{printer}', source=self.SOURCE, level='attention',
                summary=f"{waiting[0]['printerName']} · {problem}",
                body=(f"“{waiting[0]['title']}” is waiting to print." if len(waiting) == 1
                      else f'{len(waiting)} documents are waiting to print.'),
                action='Open Printers', opens=self._show)

    def _result(self, job: dict, outcome: str) -> None:
        key, title, printer = f"print:{job['id']}", job['title'], job['printerName']
        if outcome == 'failed':
            self._notices.shell_notice(
                key, source=self.SOURCE, summary=f'Could not print “{title}”',
                body=f'{printer} stopped before the document finished. Check the printer, then print it again.',
                action='Open Printers', opens=self._show)
        elif outcome == 'completed' and not self._service.page_open:
            # The page shows its own queue. A canceled document was the person's choice.
            self._notices.shell_notice(
                key, source=self.SOURCE, level='quiet', summary=f'Printed “{title}”', body=printer,
                action='Open Printers', opens=self._show)
