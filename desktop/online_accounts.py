# SPDX-License-Identifier: GPL-2.0-or-later
"""Online Accounts model for System Settings.

The Settings window talks to this module over the shell's private settings
socket. Every account operation runs the account hub's control command in a
worker thread. Requests go to its standard input and replies come back on its
standard output, so credentials never reach argv, the environment or logs.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor

HUB = '/usr/lib/lumenstep/google/hub.py'
CONSENT = 'gnome-online-accounts-gtk'
SERVICES = ('mail', 'calendar', 'contacts', 'files')
LIST_TIMEOUT, WRITE_TIMEOUT, ADD_TIMEOUT = 20, 30, 90
# Turning Drive on waits for a sign-in in the browser. The account service gives that
# SIGN_IN_LIMIT seconds in google/drive_mount.py, then checks the account and saves it.
DRIVE_TIMEOUT = 340
UNAVAILABLE = "Online Accounts isn't installed on this computer. Install lumenstep-accounts from Store."
FAILED = 'The account service did not answer. Try again in a moment.'
# Shown under the Drive switch from the moment it is turned on until the browser sign-in is over,
# in the order it happens.
DRIVE_SIGN_IN = 'Google asks once more in your browser, to show Drive in Files. Choose the same account.'
# What the hub says for the log: a fixed word for the part, then why, in words of its own choosing.
LOG_LINE = re.compile(r"Online Accounts [a-z]+ [\w .,:'-]{1,160}")


def hub_call(request, timeout, hub=HUB, started=None):
    """Run one control request and return its reply dictionary.

    Never include the request or the service's diagnostics in a result. Either
    can carry a password or an address the person typed. The log gets only the
    lines the hub wrote for it, which say why something failed and carry neither.
    ``started`` is handed the process, for a request that can be stopped while it waits.
    """
    if not os.path.isfile(hub):
        return {'error': UNAVAILABLE}
    # A file, not a pipe: nothing the hub starts can hold it open and keep the reply waiting.
    with tempfile.TemporaryFile() as said:
        try:
            with subprocess.Popen(['/usr/bin/python3', '-B', '-E', '-s', hub, 'control'], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=said, cwd='/') as process:
                if started:
                    started(process)
                try:
                    answered = process.communicate(json.dumps(request).encode(), timeout)[0]
                except BaseException:
                    process.kill()
                    raise
            reply = json.loads(answered.decode('utf-8', 'replace'))
        except (subprocess.TimeoutExpired, OSError, ValueError):
            reply = {'error': FAILED}
        finally:
            said.seek(0)
            for line in said.read(16384).decode('utf-8', 'replace').splitlines()[:8]:
                if LOG_LINE.fullmatch(line):
                    print(line, file=sys.stderr, flush=True)
    return reply if isinstance(reply, dict) else {'error': FAILED}


def clean_account(raw):
    if not isinstance(raw, dict) or not isinstance(raw.get('id'), str) or not raw['id']:
        return None

    def services(key):
        listed = raw.get(key)
        return [s for s in SERVICES if isinstance(listed, list) and s in listed]
    drive = raw.get('drive') if isinstance(raw.get('drive'), dict) else {}
    return dict(id=raw['id'][:256], email=str(raw.get('email') or '')[:254],
                provider=str(raw.get('provider') or 'Account')[:24],
                enabled=services('enabled'), available=services('available'),
                attention=bool(raw.get('attention')), status=str(raw.get('status') or '')[:160],
                # What Drive says about itself, apart from the account. It goes under the Drive switch.
                drive=dict(status=str(drive.get('status') or '')[:160], attention=bool(drive.get('attention'))))


def port(value, default):
    text = str(value if value not in (None, '') else default).strip()
    if not text.isdecimal() or not 0 < int(text) < 65536:
        raise ValueError('Ports must be numbers from 1 to 65535.')
    return int(text)


def mail_request(form):
    """Validate the add-account form. The result contains the password."""
    if not isinstance(form, dict):
        raise ValueError('Enter the account details.')
    text = {k: str(form.get(k) or '').strip() for k in
            ('email', 'username', 'protocol', 'host', 'smtp_host')}
    protocol = text['protocol'].lower()
    email = text['email']
    password = form.get('password')
    if len(email) > 254 or not re.fullmatch(r'[^@\s<>]+@[^@\s<>]+', email):
        raise ValueError('Enter a complete email address.')
    if protocol not in ('imap', 'pop'):
        raise ValueError('Choose IMAP or POP.')
    for name in ('host', 'smtp_host'):
        if not re.fullmatch(r'[a-zA-Z0-9.-]{1,253}', text[name]):
            raise ValueError('Enter both server names without a URL or port.')
    if (not isinstance(password, str) or not password or len(password) > 1024
            or re.search(r'[\x00-\x1f]', password) or re.search(r'[\x00-\x1f]', text['username'])):
        raise ValueError('Enter the account password.')
    return dict(op='add', email=email, username=text['username'] or email, protocol=protocol,
                host=text['host'], port=port(form.get('port'), 993 if protocol == 'imap' else 995),
                smtp_host=text['smtp_host'], smtp_port=port(form.get('smtp_port'), 587),
                password=password)


class OnlineAccounts:
    """Account list, switches and add or remove flows for the Settings page.

    All state changes happen on the caller's main loop. ``schedule`` hands a
    callable from a worker thread to that loop, normally GLib.idle_add.
    """
    def __init__(self, enabled, schedule, publish, hub=HUB, consent=CONSENT):
        self.enabled = enabled
        self.schedule, self.publish = schedule, publish
        self.hub, self.consent_command = hub, consent
        self.pool = ThreadPoolExecutor(max_workers=1)
        # A failed read says why the list may be stale. A failed action stays visible
        # until the next one, even though the list reload that follows succeeds.
        self.accounts, self.error, self.problem, self.note = None, '', '', ''
        # The control the note or the problem answers, as (account, service), or nothing when it is about
        # the page. Besides a service, ``add``, ``consent`` and ``remove`` name the buttons that ask for those.
        self.about = None
        self.writes = self.pending = self.added = 0
        self.reading = False
        # Whether this computer has a registration of LumenStep's own with Google. Then the Drive sign-in is
        # ours, and ``waiting`` is the one in the browser now: its account, its process and whether the person
        # turned the switch off again.
        self.registered, self.waiting = False, None
        self.consent_process = None
        self.closed = False

    def snapshot(self):
        """What the page shows. ``row`` is what one control says, for under it; ``error`` and ``note`` are about the page."""
        said = self.problem or self.note
        row = dict(id=self.about[0], service=self.about[1], text=said, error=bool(self.problem)) if self.about and said else {}
        waiting = self.waiting
        return dict(loaded=self.accounts is not None, accounts=self.accounts or [], row=row,
                    error=self.error if row else self.problem or self.error, note='' if row else self.note,
                    busy=self.pending > 0, consent=self.consent_running(), added=self.added,
                    # The account whose Drive switch stays usable while everything else waits: off stops the sign-in.
                    signIn=waiting['id'] if waiting and not waiting['stopped'] and self.registered else '')

    def close(self):
        self.closed = True
        self.pool.shutdown(wait=False, cancel_futures=True)

    def consent_running(self):
        return self.consent_process is not None and self.consent_process.poll() is None

    def action(self, key, value):
        if not self.enabled:
            return
        if key == 'refresh':
            self.refresh()
        elif key == 'toggle':
            self.toggle(*value)
        elif key == 'remove':
            self.remove(value)
        elif key == 'add':
            self.add(value)
        elif key == 'consent':
            self.consent()

    def _submit(self, request, timeout, write, waiting=None, op=None):
        revision, op = self.writes, op or request['op']
        if write:
            self.writes += 1
            self.pending += 1
        else:
            self.reading = True

        def started(process):
            waiting['process'] = process
            # Turned off in the moment it started.
            if waiting['stopped']:
                process.terminate()

        def run():
            # A sign-in that was turned off before its turn came never opens the browser.
            reply = ({'stopped': True} if waiting and waiting['stopped'] else
                     hub_call(request, timeout, self.hub, started if waiting else None))
            if not self.closed:
                self.schedule(self._finish, op, write, revision, reply, waiting)
        try:
            self.pool.submit(run)
        except RuntimeError:
            self._finish(op, write, revision, {'error': FAILED}, waiting)

    def _listed(self, reply):
        """Take the list of accounts from a reply. Whether it had one."""
        rows = reply.get('accounts')
        if isinstance(rows, list):
            self.accounts = [a for a in map(clean_account, rows) if a]
            self.registered = reply.get('registered') is True
        elif self.accounts is None:
            self.accounts = []
        return isinstance(rows, list)

    def _finish(self, op, write, revision, reply, waiting=None):
        if op == 'tidy':
            # What it tidied up after has been said already. Only the list is taken from it.
            self.pending -= 1
            if not self._listed(reply):
                self.refresh()
            self.publish()
            return
        off = waiting and dict(op='toggle', id=waiting['id'], service='files', enabled=False)
        if waiting:
            if self.waiting is waiting:
                self.waiting = None
            if waiting['stopped']:
                # The person's last word was off, and what the sign-in said is not theirs to read. Only a
                # sign-in that says it stopped is known to have turned nothing on. One that finished in the
                # same moment, or ended without a word, is turned off again.
                self.pending -= 1
                if reply.get('stopped') is True:
                    self.refresh()
                else:
                    self._submit(off, WRITE_TIMEOUT, True)
                self.publish()
                return
        if write:
            self.pending -= 1
        else:
            self.reading = False
            # A write finished after this read began, so the list is already stale.
            if revision != self.writes:
                self.publish()
                return
        error = reply.get('error')
        error = error[:240] if isinstance(error, str) and error else ''
        if write:
            self.problem = error
            if error:
                self.note = ''
        else:
            self.error = error
        listed = self._listed(reply)
        if write and not error:
            if op == 'toggle':
                # What the person chose not to do is said under the switch, plainly.
                said = reply.get('note')
                self.note = said[:240] if isinstance(said, str) else ''
            elif op == 'add':
                # The form closes and the account's row goes, so these two are about the page.
                self.added += 1
                self.note, self.about = 'Account added.', None
            elif op == 'remove':
                self.note, self.about = 'Account disconnected from LumenStep.', None
        if waiting and reply.get('error') == FAILED:
            # A sign-in that ended without a word, cut off or out of time, can have saved its token in its
            # last moment. The person is told it did not work, so nothing of it stays.
            self._submit(off, WRITE_TIMEOUT, True, op='tidy')
        elif write and (error or not listed):
            self.refresh()
        self.publish()

    def refresh(self):
        if not self.enabled or self.reading or self.pending or self.closed:
            return
        self._submit(dict(op='list'), LIST_TIMEOUT, False)

    def known(self, account_id):
        return next((a for a in self.accounts or [] if a['id'] == account_id), None)

    def toggle(self, account_id, service, on):
        account = self.known(account_id)
        if account is None or service not in account['available'] or on not in (0, 1):
            raise ValueError()
        on = bool(on)
        waiting = self.waiting
        # Without a registration of LumenStep's own the sign-in cannot be stopped, the page offers nothing
        # while it waits, and whatever is asked all the same waits its turn, as it always did.
        if waiting and not waiting['stopped'] and self.registered:
            # While the browser has the sign-in, the one thing to do here is to turn that Drive off again.
            if (account_id, service, on) == (waiting['id'], 'files', False):
                waiting['stopped'] = True
                if waiting['process']:
                    waiting['process'].terminate()
                self.note, self.problem, self.about = '', '', None
                account['enabled'] = [s for s in account['enabled'] if s != 'files']
            return
        self.note, self.problem, self.about = '', '', (account_id, service)
        consent = service == 'files' and on
        if consent:
            self.note = DRIVE_SIGN_IN
            self.waiting = waiting = dict(id=account_id, process=None, stopped=False)
        # Move the switch immediately. The service reply settles it.
        account['enabled'] = [s for s in SERVICES if s == service and on or
                              s != service and s in account['enabled']]
        self._submit(dict(op='toggle', id=account_id, service=service, enabled=on),
                     DRIVE_TIMEOUT if consent else WRITE_TIMEOUT, True, waiting if consent else None)

    def remove(self, account_id):
        if self.known(account_id) is None:
            raise ValueError()
        self.note, self.problem, self.about = '', '', (account_id, 'remove')
        self._submit(dict(op='remove', id=account_id), WRITE_TIMEOUT, True)

    def add(self, form):
        self.about = ('', 'add')
        try:
            request = mail_request(form)
        except ValueError as error:
            self.problem, self.note = str(error), ''
            return
        finally:
            if isinstance(form, dict):
                form.pop('password', None)
        self.problem, self.note = '', 'Checking the mail server…'
        self._submit(request, ADD_TIMEOUT, True)

    def consent(self):
        """Open the provider's own browser sign-in window, then reload the list."""
        if self.consent_running():
            return
        self.about = ('', 'consent')
        binary = shutil.which(self.consent_command)
        if not binary:
            self.problem = "The window for adding these accounts isn't installed. Install gnome-online-accounts-gtk from Store."
            return
        try:
            process = subprocess.Popen([binary], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                       stderr=subprocess.DEVNULL, close_fds=True)
        except OSError:
            self.problem = 'Could not open the account sign-in window.'
            return
        self.consent_process, self.problem, self.note = process, '', ''

        def wait():
            process.wait()
            if not self.closed:
                self.schedule(self._consented)
        threading.Thread(target=wait, daemon=True).start()

    def _consented(self):
        self.refresh()
        self.publish()
