#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Live checks for exact record links. Run inside the session made by calendar/test-deep-links."""
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import time
import traceback
import unittest

sys.path.insert(0, '/work/desktop')
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by calendar/test-deep-links')
import testenv
testenv.isolate(integration=True)
import lumen_mcp
import recall

HOME, OUT, RUN = Path.home(), Path('/out'), Path(os.environ['LUMEN_RUN'])
PHASE = sys.argv[1]
START = {'Calendar': 'calendar', 'Contacts': 'contacts', 'Mail': 'mail'}
FIELDS = {'Calendar': ('selected_event', 'uid'), 'Contacts': ('selected_contact', 'contact_id'),
          'Mail': ('selected_message', 'id')}
# Quotes, a backslash, brackets and an accent all have to survive the trip.
ODD_UID = '-<odd "é\\1">@example.invalid'


def write(path, data):
    path = HOME / path
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())


def seed():
    def event(uid, title, start, extra=''):
        return (f'BEGIN:VEVENT\r\nUID:{uid}\r\nSUMMARY:{title}\r\nDTSTART:{start}\r\nDURATION:PT45M\r\n'
                f'LOCATION:Studio 2\r\n{extra}END:VEVENT\r\n')

    def store(*events):
        return ('BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//LumenStep//Test//EN\r\n'
                + ''.join(events) + 'END:VCALENDAR\r\n')

    stores = 'GNUstep/Library/LumenCalendar/Stores/'
    write(stores + 'Work.ics', store(
        event('review-1', 'Zephyr design review', '20270112T100000'),
        event('review-2', 'Zephyr design review', '20270218T150000'),
        event('standup', 'Standup', '20261220T091500', 'RRULE:FREQ=DAILY\r\n'),
        event(ODD_UID.replace('\\', '\\\\'), 'Odd one', '20270305T110000')))
    write(stores + 'Hidden.ics', store(event('secret-1', 'Offsite planning', '20270420T130000')))

    names = ('Aiden Alina Amara Bram Camila Celine Clara Darius Dina Elena Elias Emiko '
             'Farah Felix Freya Hana Hugo Iris Jonas Juno').split()

    def person(uid, first, last, email, **more):
        return {'UID': uid, 'FirstName': first, 'LastName': last,
                'Email': [{'Label': 'Work', 'Value': email}], **more}

    people = [person(f'p-{i}', name, 'Moreau', f'{name.lower()}@example.invalid') for i, name in enumerate(names)]
    people += [person('tessa-1', 'Tessa', 'Vance', 'tessa@zephyr.example.invalid', Organization='Zephyr Works'),
               person('tessa-2', 'Tessa', 'Vance', 'tessa@harbor.example.invalid', Organization='Harbor Sound')]
    write('GNUstep/Library/LumenContacts/AddressBook.plist',
          plistlib.dumps({'version': 1, 'people': people, 'groups': []}))

    def message(n, subject, body='A short note.'):
        return (f'From ada@example.invalid Mon Dec 14 10:{n:02d}:00 2026\nFrom: Ada Moore <ada@example.invalid>\n'
                f'To: alex@example.invalid\nSubject: {subject}\nMessage-ID: <note-{n}@example.invalid>\n'
                f'Date: Mon, 14 Dec 2026 10:{n:02d}:00 +0000\n\n{body}\n\n')

    write('Mailboxes/Inbox', ''.join(
        message(n, 'Zephyr quote' if n in (3, 20) else f'Note {n}',
                'From the desk of Ada\n\nHello.' if n == 1 else 'A short note.') for n in range(40)))
    write('Mailboxes/Projects', message(50, 'Zephyr drawings', 'The final drawings.') + message(51, 'Budget'))
    # Mail has no bus name in a sample session. This is the installed launcher's forwarding.
    write('bin/lumen-mail', '#!/bin/bash\nexport LUMEN_APP_ID=org.lumenstep.mail\n'
          '/opt/lumen/lumen-open-dispatch "$LUMEN_APP_ID" "$@" || exec bash /work/mail/start "$@"\n')
    (HOME / 'bin/lumen-mail').chmod(0o755)


control = lumen_mcp.MCPController(None, runtime_dir=RUN, home_dir=HOME, personal=False)
running = {}


def bus(app):
    return f'org.lumenstep.{START[app]}'


def launch(app, *args, env=None):
    script = [str(HOME / 'bin/lumen-mail')] if app == 'Mail' else ['bash', f'/work/{START[app]}/start']
    with open(OUT / f'{PHASE}-{START[app]}.log', 'ab') as log:
        return subprocess.Popen([*script, *args], env={**os.environ, **(env or {})}, stdout=log, stderr=log)


def selected(app):
    field, key = FIELDS[app]
    context = control._dbus_app_mcp_get_context(bus(app)) or {}
    return (context.get(field) or {}).get(key), context


def expect(app, record, note, seconds=12, **context):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        found, seen = selected(app)
        if found == record and all(seen.get(key) == value for key, value in context.items()):
            print(f'ok {app}: {note}', flush=True)
            return seen
        time.sleep(0.1)
    raise AssertionError(f'{app}: {note}: wanted {record} {context}, got {selected(app)}')


def equal(actual, wanted, note):
    if actual != wanted:
        raise AssertionError(f'{note}: wanted {wanted}, got {actual}')
    print(f'ok {note}', flush=True)


def forward(app, *args):
    """Run the launcher again. It must hand over to the running application and leave."""
    if launch(app, *args).wait(timeout=8):
        raise AssertionError(f'{app} did not take {args}')
    if running[app].poll() is not None:
        raise AssertionError(f'{app} stopped')


def perform(app, operation, **args):
    return control._dbus_app_mcp_perform(bus(app), operation, args)


def shot(name):
    time.sleep(0.9)  # Let the selection and window springs settle.
    subprocess.run(['grim', str(OUT / f'{name}.png')], check=True)


def keys(*args):
    subprocess.run(['wtype', *args], check=True)
    time.sleep(0.5)


def stop(app):
    process = running.pop(app)
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def calendar():
    app = 'Calendar'
    hidden = ['LumenCalendar', 'LumenCalendarHidden']
    subprocess.run(['defaults', 'write', *hidden, '("local:Hidden")'], check=True)
    running[app] = launch(app, '-SelectEvent', 'review-2', '-SelectDate', '2027-02-18')
    expect(app, 'review-2', 'cold start selects the second of two namesakes', selected_date='2027-02-18')
    shot('calendar-cold')
    forward(app, '-SelectEvent', 'review-1')
    expect(app, 'review-1', 'the running window switches to the first', selected_date='2027-01-12')
    shot('calendar-forwarded')
    forward(app, '-SelectEvent', ODD_UID, '-SelectDate', '2027-03-05')
    expect(app, ODD_UID, 'an unusual UID survives forwarding')
    forward(app, '-SelectEvent', 'standup', '-SelectDate', '2027-01-20')
    expect(app, 'standup', 'a series opens on the asked day', selected_date='2027-01-20')
    forward(app, '-SelectEvent', 'offsite PLAN')
    expect(app, 'secret-1', 'words find an event in a hidden calendar', selected_date='2027-04-20')
    shown = subprocess.run(['defaults', 'read', *hidden], capture_output=True, text=True).stdout
    equal('local:Hidden' in shown, False, 'Calendar: that calendar is shown again')
    reply = perform(app, 'open_event', event_id='gone', query='Zephyr design review', date='2027-02-18')
    equal(reply.get('ok'), True, 'Calendar: title and date replace a stale UID')
    expect(app, 'review-2', 'the title and date select the second namesake')
    equal(perform(app, 'open_event', event_id='gone'), {'ok': False, 'error': 'Event not found.'},
          'Calendar: unknown event')
    expect(app, 'review-2', 'a failed request keeps the selection')


def contacts():
    app = 'Contacts'
    running[app] = launch(app, '-SelectContact', 'tessa-2')
    expect(app, 'tessa-2', 'cold start selects the second of two namesakes')
    shot('contacts-cold')
    forward(app, '-SelectContact', 'tessa-1')
    expect(app, 'tessa-1', 'the running window switches to the first')
    shot('contacts-forwarded')
    keys('-M', 'ctrl', '-k', 'f', '-m', 'ctrl')
    keys('emiko')
    expect(app, 'p-11', 'a search hides the others')
    forward(app, '-SelectContact', 'TESSA@harbor.example.invalid')
    expect(app, 'tessa-2', 'an address clears the search and opens the card')
    equal(perform(app, 'open_contact', contact_id='gone', query='freya moreau').get('ok'), True,
          'Contacts: name replaces a stale id')
    expect(app, 'p-14', 'the name selects the card')
    equal(perform(app, 'open_contact', contact_id='gone'), {'ok': False, 'error': 'Contact not found.'},
          'Contacts: unknown contact')


def mail():
    app = 'Mail'
    running[app] = launch(app, '-SelectMessage', 'mbox:Inbox:3')
    seen = expect(app, 'mbox:Inbox:3', 'cold start selects the older of two namesakes')
    equal(seen['selected_message']['subject'], 'Zephyr quote', 'Mail: the index agrees with the subject')
    shot('mail-cold')
    forward(app, '-SelectMessage', 'mbox:Inbox:20')
    expect(app, 'mbox:Inbox:20', 'the running window switches to the newer')
    forward(app, '-SelectMessage', 'mbox:Projects:0')
    expect(app, 'mbox:Projects:0', 'the containing folder opens')
    shot('mail-forwarded')
    forward(app, '-SelectMessage', '<note-7@example.invalid>')
    expect(app, 'mbox:Inbox:7', 'a Message-ID opens its message')
    keys('-M', 'ctrl', '-k', 'f', '-m', 'ctrl')
    keys('Note 12')
    time.sleep(0.6)
    equal(perform(app, 'open_message', message_id='mbox:Inbox:9', query='Zephyr drawings').get('ok'), True,
          'Mail: a request during a search is accepted')
    expect(app, 'mbox:Projects:0', 'the subject corrects a stale id and the search clears')
    equal(perform(app, 'open_message', message_id='gone@example.invalid'),
          {'ok': False, 'error': 'Message not found.'}, 'Mail: unknown message')
    # Mail that arrives after the folder was read.
    with open(HOME / 'Mailboxes/Projects', 'a') as box:
        box.write('From ada@example.invalid Mon Dec 14 12:00:00 2026\nSubject: Just in\n'
                  'Message-ID: <new@example.invalid>\n\nHi\n')
    equal(perform(app, 'open_message', message_id='new@example.invalid').get('ok'), True, 'Mail: new mail is found')
    expect(app, 'mbox:Projects:2', 'new mail is read before giving up')


def search():
    control.set_enabled(True)
    chips = []
    token = control.register_session(thread_id='links', mode_getter=lambda: 'full_access',
                                     outcome_recorder=chips.append)
    control.execute_tool('desktop_search', {'query': 'zephyr', 'kinds': ['event', 'contact', 'mail'], 'limit': 20},
                         session_token=token)
    equal(len(chips), 3, 'desktop_search: three chips')
    wanted = {'event': ('open_calendar', 'Calendar'), 'contact': ('open_contacts', 'Contacts'),
              'mail': ('open_mail', 'Mail')}
    for kind, (action, app) in wanted.items():
        chips.clear()
        control.execute_tool('desktop_search', {'query': 'zephyr', 'kinds': [kind]}, session_token=token)
        if not chips:
            raise AssertionError(f'desktop_search: no {kind} chip')
        key = FIELDS[app][1] if app != 'Mail' else 'message_id'
        key = {'uid': 'event_id'}.get(key, key)
        for chip in list(chips):
            equal(chip['action'], action, f'desktop_search: {chip["label"]}')
            result = recall.activate_deep_link_outcome(chip, mcp=control)
            equal(result.get('ok'), True, f'{app}: chip activated')
            expect(app, chip[key], f'chip opened {chip[key]}')
    for tool, args, app, record in (
            ('calendar_open_event', {'query': 'Standup', 'date': '2027-01-06'}, 'Calendar', 'standup'),
            ('contacts_open_contact', {'query': 'Hugo'}, 'Contacts', 'p-16'),
            ('mail_open_message', {'message_id': 'mbox:Projects:1'}, 'Mail', 'mbox:Projects:1')):
        control.execute_tool(tool, args, session_token=token)
        expect(app, record, f'{tool} tool')
    (RUN / 'locked').touch()
    equal(recall.activate_deep_link_outcome(chips[0], mcp=control).get('ok'), False, 'a locked session opens nothing')
    equal((perform('Mail', 'open_message', message_id='mbox:Projects:0') or {}).get('ok', False), False,
          'Mail refuses while locked')
    (RUN / 'locked').unlink()
    expect('Mail', 'mbox:Projects:1', 'the selection is unchanged after unlocking')


def online():
    """Accounts answer after the request, so the applications must wait for their rows."""
    sys.path.insert(0, '/work/contacts')
    import importlib.util
    spec = importlib.util.spec_from_file_location('contacts_hub', '/work/contacts/online-hub.py')
    book = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(book)
    deep = book.make_10k_contacts()[5420]
    cases = (
        ('Calendar', ['/work/calendar/online-hub.py'], ('-SelectEvent', 'Kickoff 2027', '-SelectDate', '2027-01-05'),
         'Kickoff 2027', 'open_event', {'query': 'Customer demo', 'date': '2026-12-15'}, 'Customer demo'),
        ('Contacts', ['/work/contacts/online-hub.py'], ('-SelectContact', 'Aara Abbott'),
         'Aara Abbott', 'open_contact', {'contact_id': deep['id'], 'query': deep['title']}, deep['title']),
        ('Mail', ['/work/mail/fake-library.py', '{run}/library.sock', '{run}/log'], ('-SelectMessage', 'm3'),
         None, 'open_message', {'message_id': 'hub:abc:m120'}, None),
    )
    title = {'Calendar': 'title', 'Contacts': 'name', 'Mail': 'subject'}
    for app, hub, cold, cold_title, operation, later, later_title in cases:
        run = Path(f'/tmp/online-{START[app]}')
        run.mkdir(mode=0o700)
        env = {'LUMEN_RUN': str(run), 'LUMEN_INSTALLED': '1', 'LUMEN_CALENDAR_TEST_DATE': '1'}
        with open(OUT / f'{START[app]}-hub.log', 'wb') as log:
            server = subprocess.Popen(['python3', *(part.format(run=run) for part in hub)],
                                      env={**os.environ, **env}, stdout=log, stderr=log)

        def settle(record, name, note):
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                found, seen = selected(app)
                shown = (seen.get(FIELDS[app][0]) or {}).get(title[app])
                if (not record or found == record) and (not name or shown == name) and found:
                    print(f'ok {app} online: {note}', flush=True)
                    return
                time.sleep(0.1)
            raise AssertionError(f'{app} online: {note}: wanted {record} {name}, got {selected(app)}')

        for _ in range(50):
            if (run / 'library.sock').exists():
                break
            time.sleep(0.1)
        running[app] = launch(app, *cold, env=env)
        settle('m3' if app == 'Mail' else None, cold_title, 'a cold start waits for the account')
        equal((perform(app, operation, **later) or {}).get('ok'), True, f'{app} online: request accepted')
        settle(later.get('contact_id') or ('m120' if app == 'Mail' else None), later_title,
               'a record outside the loaded rows is fetched and selected')
        shot(f'{START[app]}-online')
        stop(app)
        server.kill()
        server.wait()


def main():
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1360x900'], check=True)
    seed()
    helper = subprocess.Popen(['/opt/lumen/gpbs', '--no-fork'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    os.environ['PATH'] = f"{HOME / 'bin'}:{os.environ['PATH']}"
    os.environ['LUMEN_PERSONAL'] = '1'
    try:
        if PHASE == 'online':
            online()
        else:
            calendar()
            contacts()
            mail()
            search()
        (OUT / f'{PHASE}.passed').touch()
    except BaseException:
        subprocess.run(['grim', str(OUT / f'{PHASE}-failure.png')], check=False)
        print('FAIL', flush=True)
        traceback.print_exc()
    finally:
        for app in list(running):
            stop(app)
        helper.kill()
        subprocess.run(['pkill', '-TERM', 'labwc'], check=False)


if __name__ == '__main__':
    main()
