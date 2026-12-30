# SPDX-License-Identifier: GPL-2.0-or-later
"""Walk every page of System Settings with large text, and in the smallest window.

Every page is filled with sample content. No control may reach past the window or lie on another one,
and in the smallest window Tab must reach every control and bring it into view. The pictures show
each page whole, for a person to read what a program cannot judge.
"""
from __future__ import annotations

import copy
import json
import os
from pathlib import Path
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/settings-walk-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import OUT, Driver  # noqa: E402
from usage_samples import samples, usage  # noqa: E402

LARGE = 26              # twice LMTypeLabelSize: every text at 200%
SMALLEST = (320, 300)   # the window's own minimum
ALWAYS = {'search', 'back'}


def phone(n, name, **kw):
    return dict(dict(id=n, name=name, category='phone', online=True, battery=62, networkType='Wi-Fi'), **kw)


def bluetooth(n, name, kind, label, **kw):
    return dict(dict(path=n, name=name, address='11:22:33:44:55:0' + n[-1], category=kind, categoryLabel=label, paired=True,
                     connected=False, trusted=True, blocked=False, battery=None, connecting=False, operation=''), **kw)


def tv(n, name, kind, protocol, label, **kw):
    return dict(dict(id=n, name=name, kind=kind, protocol=protocol, protocolLabel=label, model='Sample Model 14,1', online=True,
                     paired=False, manual=False, requiresPin=False, active=False), **kw)


def app(name, mode='panel', organize=0):
    return dict(id=name.lower(), name=name, mode=mode, organize=organize)


def choices(*names):
    return dict(names=list(names), index=0)


def pages():
    """Each page's number and what the shell would say about a computer in everyday use."""
    connected = [bluetooth('/d1', 'Studio Headphones', 'headphones', 'Headphones', connected=True, battery=85)]
    known = [bluetooth('/d2', 'Living Room Keyboard', 'keyboard', 'Keyboard', battery=62),
             bluetooth('/d3', 'Travel Mouse', 'mouse', 'Mouse', battery=15)]
    mic = dict(id='mic', label='Built-in Microphone', volume=80, mute=False, available=True)
    out = dict(id='out', label='Speakers', volume=40, mute=False, available=True)
    rule = dict(ruleProfile=1, displayOff=1, lockDelay=1, sleepDelay=1, lidAction=0, lidActions=['Suspend', 'Lock screen', 'Do nothing'])
    inputs = {'layoutNames': ['System default', 'English (US)', 'German'], 'layout': 1, 'secondNames': ['None', 'French'], 'second': 0,
              'composeNames': ['System default', 'Right Alt'], 'compose': 1, 'repeatRate': 25, 'repeatDelay': 600,
              'summonNames': ['Super+F12', 'F12'], 'summon': 0, 'summonHeight': 55, 'mouse.speed': 50, 'mouse.accelProfile': 1,
              'mouse.leftHanded': 0, 'mouse.naturalScroll': 1, 'pad.speed': 55, 'pad.leftHanded': 0, 'pad.naturalScroll': 1,
              'pad.scrollMethod': 0, 'pad.clickMethod': 0, 'pad.tap': 1, 'pad.disableWhileTyping': 1, 'pad.sendEventsMode': 0,
              'stick.speed': 60, 'stick.accelProfile': 1}
    dictation = dict(enabled=1, cleanSpeech=1, shortcut='Alt+D / Super+D', engineLabel='Processor',
                     modelNames=['Small English (Fast · 252 MB)', 'Large v3 Turbo (Accurate · 547 MB)'], modelIndex=0, modelReady=1,
                     selectedModelReady=1, canPrepare=1)
    printer = dict(id='Office_Laser', name='Office Laser', model='Sample HL-2350', location='Hallway', connection='Network', default=True,
                   state='idle', status='Ready', detail='', severity='', jobs=0, operation='', accepting=True,
                   supplies=[dict(name='Black', level=62, color='#000000', low=False)])
    about = dict(brand=dict(id='generic', badge='SAMPLE', vendor='Sample', accent='1766D8'), model='Sample Laptop 16', vendor='Sample',
                 modelNumber='SL16', chassis='Laptop', serial='', serialProtected=True, canRevealSerial=True, cpu='Sample CPU (8 cores)',
                 architecture='x86_64', gpus=['Sample GPU'], memory='32 GB', displays=['Built-in Display · 2880 × 1800 @ 60 Hz'],
                 disks=['Sample SSD · 2 TB'], storage=dict(percent=40, summary='800 GB of 2 TB used'), desktop='LumenStep',
                 os='Ubuntu 26.04 LTS', kernel='Linux 6.12', windowing='Wayland (native)', renderer='AppKit (native)', hostname='sample',
                 uptime='3 hours', heroSpecs='Sample CPU · 32 GB · 2 TB', heroSubtitle='Sample · Laptop · sample',
                 heroOs='LumenStep · Ubuntu 26.04 LTS', busy=False, copyText='Sample Laptop 16')
    account = dict(id='a1', email='alex.rivera@example.com', provider='Google', status='', enabled=['mail', 'calendar'],
                   available=['mail', 'calendar', 'contacts', 'files'], drive={})
    apps = [app('Calendar'), app('Mail', 'history', 1)]
    agent = [dict(protocol='inference', name='On This Device', id='local'), dict(protocol='claude_stream', name='Claude Code', id='claude')]
    readings = samples()
    defaults = {name: choices(first, 'Another App') for name, first in (
        ('Web links', 'Web Browser'), ('Email', 'Mail'), ('Folders', 'Files'), ('Plain text', 'Editor'), ('PDF', 'Preview'),
        ('Images', 'Preview'), ('Audio', 'Listen'), ('Video & streams', 'Watch'))}
    actions = dict(page=17, assistant=dict(providers=agent, providerNames=['On This Device', 'Claude Code']),
                   mcp=dict(enabled=True, tierWrite='ask'), localModels=dict(available=True, allowed=True, models=[
                       dict(id='sample', name='Sample Model · 1B', detail='Sample terms', size='0.81 GB', installed=False, terms='')], services=[]),
                   actionsProviders=[dict(id='translate', label='Translate', provider='Sample Model', location='device', enabled=True)])
    return dict(
        network=dict(page=0, manager=1, canScan=1, wireless=1, wifiHardware=1, wifiAllowed=1, connection='Studio Wi-Fi', internet='Full',
                     ip='192.0.2.10', gateway='192.0.2.1', saved=[], networks=[
                         dict(id='u1', name='Studio Wi-Fi', bars=4, state='connected'), dict(id='u2', name='Cabin', bars=2, state='saved'),
                         dict(id='00:11:22:33:44:55', name='Neighbor Net', bars=3, state='password')]),
        firewall=dict(page=23, firewall=dict(enabled=True, mode='managed', network='Studio Wi-Fi',
            uuid='c6a6c070-207f-4806-a172-29aba4e736fc', profile='public', rules=[
                dict(id='sample-rule', active=True, action='allow', direction='in', proto='tcp', port=3000,
                     peer='192.0.2.12', scope='network', uuid='c6a6c070-207f-4806-a172-29aba4e736fc',
                     expires=int(time.time()) + 900, label='Website Preview')])),
        bluetooth=dict(page=15, bluetooth=dict(
            available=True, present=True, powered=True, name='Sample Laptop', discoverable=False, discovering=False, connected=connected,
            paired=known, myDevices=connected + known, nearby=[bluetooth('/d4', 'Desk Speaker', 'speaker', 'Speaker', paired=False)],
            pairingRequest=None, error='', busy=False)),
        continuity=dict(page=16, continuity=dict(
            enabled=True, service='ready', pairedDevices=[phone('p1', 'Alex’s Phone'), phone('p2', 'Studio Tablet', online=False)],
            nearbyDevices=[phone('p3', 'Sample Phone', battery=None)])),
        casting=dict(page=20, casting=dict(enabled=True, devices=[
            tv('c1', 'Living Room TV', 'tv', 'googlecast', 'Google Cast', active=True),
            tv('c2', 'Alex’s MacBook', 'computer', 'airplay2', 'AirPlay 2', requiresPin=True),
            tv('c3', 'Kitchen', 'speaker', 'airplay2', 'AirPlay 2', paired=True)], qualityIndex=1, includeAudio=1,
            session=dict(state='casting', status='Casting', targetName='Living Room TV', protocolLabel='Google Cast', targetId='c1'))),
        sound=dict(page=1, source=dict(devices=[mic], selected=mic, can_test=True), sink=dict(devices=[out], selected=out, can_test=True)),
        displays=dict(page=3, screens=dict(
            names=['Built-in display', 'Desk Display'], selected=0, enabled=True, connectors=['eDP-1', 'DP-1'],
            positions=[['eDP-1', 0, 0, 1280, 800, 0], ['DP-1', 1280, 0, 1920, 1080, 1]],
            workspace='Looks like 1280 × 800', modes=['2560 × 1600 (Recommended)', '1920 × 1200'], mode=0,
            rates=['120 Hz', '60 Hz'], rate=1, scale_labels=['100%', '200%'], scale=1,
            transforms=['Landscape', 'Portrait left'], transform=0)),
        keyboard=dict(page=10, tab=0, inputs=inputs, dictation=dictation),
        mouse=dict(page=10, tab=1, inputs=inputs, dictation=dictation),
        touchpad=dict(page=10, tab=2, inputs=inputs, dictation=dictation),
        stick=dict(page=10, tab=3, inputs=inputs, dictation=dictation),
        dictation=dict(page=10, tab=4, inputs=inputs, dictation=dictation),
        stylus=dict(
            page=10, tab=6,
            inputs=dict(inputs, **{
                'stylus.shown': 1, 'stylus.present': 1, 'stylus.deviceName': 'Lenovo Precision Pen 2',
                'stylus.outputNames': ['Automatic (Built-in display)', 'All displays', 'eDP-1'], 'stylus.outputIndex': 0,
                'stylus.pressure': 1, 'stylus.palmRejection': 1, 'stylus.button1': 0, 'stylus.button2': 0,
            }),
            dictation=dictation,
            peripheralBatteries=dict(
                devices=[dict(id='p1', name='Lenovo Precision Pen 2', category='stylus', capacity=78,
                              charging=False, full=False, low=False, critical=False, cached=False,
                              hasBattery=True, status='78% · Ready')],
                byCategory=dict(
                    stylus=[dict(id='p1', name='Lenovo Precision Pen 2', category='stylus', capacity=78,
                                 charging=False, full=False, low=False, critical=False, cached=False,
                                 hasBattery=True, status='78% · Ready')],
                    keyboard=[], mouse=[], touchpad=[],
                ),
                stylus=dict(present=True, name='Lenovo Precision Pen 2', hasBattery=True, capacity=78,
                            charging=False, full=False, low=False, critical=False, cached=False,
                            status='78% · Ready', shortStatus='78%'),
            ),
        ),
        printers=dict(page=18, printers=dict(
            available=True, reason='', loading=False, busy=False, searching=False, error='', canAdvanced=True, default='Office_Laser',
            printers=[printer], jobs=[dict(id=41, printer='Office_Laser', printerName='Office Laser', title='Quarterly report.pdf', owner='alex',
                                           mine=True, state='pending', status='Waiting', canCancel=True, operation='')],
            nearby=[dict(id='n1', name='Kitchen Inkjet', detail='Network', driverless=True, operation='')])),
        appearance=dict(page=4, wallpaper='Dusk', accent='1766D8', tinted=0, mode='auto', light_time='07:00', dark_time='19:00'),
        typography=dict(page=5, terminalSize=12, terminalIndex=0, fonts=['Google Sans Flex', 'Sample Mono'], terminalFace='SampleMono', font_family='Google Sans Flex', terminalFont=0,
                        terminalFonts=['Sample Mono'], terminal_font='Google Sans Flex', terminal_size=12),
        desktop=dict(page=7, size=1, position=1, dodge=1, tabletDock=0, widgetsEnabled=1, widgetsCount=0),
        defaults=dict(page=8, defaults=defaults),
        assistant=dict(actions, tab=0), permissions=dict(actions, tab=1), device=dict(actions, tab=2),
        recall=dict(actions, tab=3, ambient=dict(enabled=True, managed=True, notes=True, documents=True)),
        connections=dict(actions, tab=4),
        usage=dict(actions, tab=5, assistant=dict(actions['assistant'], usage=usage(*(readings[name] for name in (
            'out', 'low', 'groups', 'requests', 'many', 'silent'))))),
        clipboard=dict(page=13, clipboard=dict(available=True, enabled=True, persist=True, images=True, panel=True, clearOnLock=False, count=3)),
        notifications=dict(page=12, notifications=dict(chime=1, apps=apps, topics=dict(promotions=1, news=0, social=0, suggested=1))),
        region=dict(page=21, clockFormat=1, placeLabel='Lisbon, Portugal',
                    timeZone=dict(zone='America/Chicago', editable=True, reason='', busy=False, result=''),
                    formats=dict(country='US', language='en_US.UTF-8', words=False, busy=False, result='')),
        privacy=dict(page=19, recent=dict(enabled=True, days=30, excluded=['/home/alex/Personal Records'], retention=[1, 7, 30, 90, 0], limit=200)),
        power=dict(page=6, batteryPresent=1, brightness=64, powerProfiles=['Power Saver', 'Balanced', 'Performance'], powerProfileIndex=1,
                   powerProfileLabel='Balanced', power=dict(
                       battery='82% · 5 hr 10 min left', source='battery', health='94% · 212 cycles', lidPresent=1, chargeLimitSupported=1,
                       hibernateSupported=1, hibernateAfter=3, hibernateChoices=['Never', '30 minutes', '1 hour', '2 hours', '4 hours'],
                       chargeLimited=0, chargeLimitPending=0, kbdBrightness=50, autoSaverLevels=['Never', 'At 20%'], autoSaverLevel=1,
                       agentKeepAwake=1, sshKeepAwake=1, stayAwakeDurations=['30 minutes', '1 hour'], sources=dict(battery=rule, ac=rule),
                       displayOffChoices=['2 minutes', '5 minutes'], lockDelayChoices=['5 minutes', '10 minutes'],
                       sleepDelayChoices=['15 minutes', '30 minutes'])),
        lock=dict(page=2, startups=['Restore my session', 'None'], startup=0, idle=1, lock=1, idleChoices=['1 minute', '5 minutes'], lockChoices=['Immediately', 'After 1 minute']),
        about=dict(page=14, about=about, computerName=dict(name='sample', editable=True, reason='', busy=False, result='')),
        backups=dict(page=22, backups=dict(
            available=True, local_enabled=True, snapshot_count=4,
            oldest='2026-12-01T09:00:00-06:00', latest='2026-12-29T13:00:00-06:00',
            history_bytes=1400000000, excluded=['/home/alex/Downloads'],
            auto_excluded=['Caches', 'Trash', 'Containers', 'Downloaded AI models', 'Virtual machines'],
            scrub=dict(state='healthy', checked='2026-12-28T09:00:00-06:00', errors=0),
            backup_drive=dict(configured=False, connected=False), removable_drives=[])),
        accounts=dict(page=9, accounts=1, online=dict(loaded=True, busy=False, accounts=[account])),
        users=dict(page=11, profile=dict(login='alex', name='Alex Rivera', email='alex@example.com', admin=True, photo='', removable=True,
                                         passwordSet=True), webcam=dict(devices=[], selected=None)))


def frames():
    return json.loads(Path(OUT, 'settings-frames.json').read_text())


def misplaced(width):
    """Controls past an edge of the window, and pairs that lie on each other without one holding the other."""
    found, boxes = [], {}
    for key, (x, y, w, h) in frames().items():
        if key in ALWAYS or w < 2 or h < 2:
            continue
        boxes[key] = (x - w / 2, y - h / 2, x + w / 2, y + h / 2)
        if boxes[key][0] < -1 or boxes[key][2] > width + 1:
            found.append(f'{key} reaches past the window: {boxes[key]}')
    keys = sorted(boxes)
    for i, one in enumerate(keys):
        for two in keys[i + 1:]:
            a, b = boxes[one], boxes[two]
            wide, high = min(a[2], b[2]) - max(a[0], b[0]), min(a[3], b[3]) - max(a[1], b[1])
            inside = any(p[0] <= q[0] + 1 and p[1] <= q[1] + 1 and p[2] >= q[2] - 1 and p[3] >= q[3] - 1 for p, q in ((a, b), (b, a)))
            if wide > 2 and high > 2 and not inside:
                found.append(f'{one} lies on {two}')
    return found


def reach(d, name):
    """Tab once around the page. Every control that answers must take the keyboard, in view."""
    from settings_ui_driver import Atspi
    seen, hidden, first = {}, [], None
    for _ in range(70):
        d.xdo('key', '--clearmodifiers', 'Tab')
        time.sleep(0.12)
        here = [n for n in d.nodes() if n.get_state_set().contains(Atspi.StateType.FOCUSED)]
        if not here:
            continue
        box = here[-1].get_extents(Atspi.CoordType.SCREEN)
        what = (here[-1].get_name(), here[-1].get_role_name())
        if what == first and len(seen) > 1:
            break
        first = first or what
        seen[what] = box
        if box.y + box.height <= 10 or box.y >= 10 + SMALLEST[1] or box.x + box.width > 10 + SMALLEST[0] + 1 or box.x < 9:
            hidden.append(f'{what} has the keyboard out of sight at {box.x},{box.y} {box.width}x{box.height}')
    roles = {Atspi.Role.PUSH_BUTTON, Atspi.Role.CHECK_BOX, Atspi.Role.TOGGLE_BUTTON, Atspi.Role.SWITCH, Atspi.Role.COMBO_BOX, Atspi.Role.SLIDER,
             Atspi.Role.ENTRY, Atspi.Role.TEXT, Atspi.Role.PASSWORD_TEXT}
    reached = {what[0] for what in seen}

    def left():
        found = {}
        for node in d.nodes():
            states = node.get_state_set()
            if node.get_role() in roles and states.contains(Atspi.StateType.ENABLED) and states.contains(Atspi.StateType.SHOWING) \
                    and node.get_name() and node.get_name().removesuffix(', selected') not in reached:
                found[node.get_name()] = node.get_role_name()
        return found

    reached = {name.removesuffix(', selected') for name in reached}
    missing = left()
    # Tabs and pictures to choose from are one stop, and the arrow keys go from one to the next.
    for _ in range(len(seen) + 1 if missing else 0):
        d.xdo('key', '--clearmodifiers', 'Tab')
        for _ in range(6):
            here = [n for n in d.nodes() if n.get_state_set().contains(Atspi.StateType.FOCUSED)]
            if not here or 'button' not in here[-1].get_role_name():
                break
            before = here[-1].get_name().removesuffix(', selected')
            reached.add(before)
            d.xdo('key', '--clearmodifiers', 'Right')
            time.sleep(0.1)
            now = [n.get_name().removesuffix(', selected') for n in d.nodes() if n.get_state_set().contains(Atspi.StateType.FOCUSED)]
            if not now or now[-1] in reached:
                break
            reached.add(now[-1])
        missing = {name: role for name, role in missing.items() if name.removesuffix(', selected') not in reached}
        if not missing:
            break
    hidden += [f'the keyboard never reaches {name!r} ({role})' for name, role in missing.items()]
    return hidden


def sidebar(d):
    d.resize(1200, 760)
    d.push({}, wait=0.6, **dict(pages()['users'], font_size=13, mode='light'))

    def center():
        return frames()['user.gallery'][0]

    wide = center()
    assert wide > 680, frames()
    d.shot('wide')
    # The X11 test backend maps the AppKit command modifier to Alt.
    d.key('alt+b')
    assert abs(center() - 600) < 14, frames()
    d.shot('folded')
    d.resize(900, 1440)
    assert abs(center() - 450) < 14, frames()
    d.shot('portrait')
    d.resize(1200, 760)
    assert abs(center() - 600) < 14, frames()
    d.shot('returned')
    d.xdo('mousemove', '--window', d.window, '8', '380', 'sleep', '.15',
          'mousedown', '1', 'sleep', '.1', 'mouseup', '1', 'mousemove_relative', '1', '0', 'sleep', '.45')
    d.shot('reopened')
    assert center() == wide, frames()
    d.resize(900, 1440)
    d.resize(1200, 760)
    assert center() == wide, frames()
    print('Settings sidebar keyboard, grip and portrait restoration passed')


def main():
    look, only = sys.argv[4], os.environ.get('WALK_ONLY', '').split()
    every = pages()
    names = [name for name in every if not only or name in only]
    names.sort(key='network'.__eq__)
    if look.startswith('keys'):
        part = int(look[4:])
        names = names[part::3]
    d, wrong = Driver(), []
    if look == 'sidebar':
        try:
            sidebar(d)
        finally:
            d.close()
        return
    width, height, size = dict(large=(900, 3400, LARGE), small=(320, 3400, 13)).get(look, (*SMALLEST, 13))
    d.resize(width, height)
    try:
        # In a narrow window the first page, Network, is behind the list of pages until another one was open.
        d.push({}, wait=0.5, **dict(copy.deepcopy(every['users']), font_size=size, mode='light'))
        for name in names:
            content = dict(dict(font_size=size, mode='light'), **copy.deepcopy(every[name]))
            d.push(content.pop('printers', {}), wait=0.5, **content)
            time.sleep(0.3)
            if name == 'network' and width < 400:
                d.key('Return')  # the list has the keyboard, on Network
                time.sleep(0.5)
            if look.startswith('keys'):
                found = reach(d, name)
            else:
                found = misplaced(width)
                d.shot(name)
            print(f'{name}: ' + ('; '.join(found) or 'fine'))
            wrong += [f'{name}: {what}' for what in found]
    finally:
        d.close()
    assert not wrong, '\n' + '\n'.join(wrong)
    print(f'Walked {len(names)} pages, {look}')


main()
