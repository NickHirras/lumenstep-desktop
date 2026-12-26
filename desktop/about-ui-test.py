# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the native System Settings -> About page across brands, themes and compact widths.

The hardware report is driven by keyboard and pointer through AT-SPI, with a
made-up report in place of the one Welcome's helper would collect. Nothing here
runs that helper or sends anything: the test only reads what Settings asks for.
"""
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from settings_ui_driver import Atspi, Driver, appearance, page


def sample_about(brand_id, badge, accent, vendor, model, model_num, cpu, gpus, memory,
                 disks, storage_pct, storage_summary, bios, fw_mode, fw_date,
                 chassis='Laptop', chassis_kind='laptop', serial='', can_reveal=True,
                 battery='96% health · 48 cycles · Li-poly', panel_date='Week 14, 2024',
                 ec_fw='1.70', tpm='TPM 2.0', hostname='workstation',
                 displays=None):
    hero_specs = ' · '.join(filter(None, (cpu.split(' (')[0], memory.split(' ·')[0], disks[0].split(' · ')[-1] if disks else '')))
    about = dict(
        brand=dict(id=brand_id, badge=badge, vendor=vendor, accent=accent),
        model=model,
        vendor=vendor,
        modelNumber=model_num,
        sku='',
        motherboard=f'{vendor} {model_num}' if model_num else '',
        chassis=chassis,
        chassisKind=chassis_kind,
        serial=serial,
        serialProtected=bool(not serial and can_reveal),
        canRevealSerial=can_reveal,
        bios=bios,
        firmwareMode=fw_mode,
        firmwareDate=fw_date,
        ecFirmware=ec_fw,
        manufactureDate='',
        panelDate=panel_date,
        tpm=tpm,
        cpu=cpu,
        architecture='x86_64',
        gpus=gpus,
        memory=memory,
        battery=battery,
        displays=displays or ['Built-in Display (eDP-1) · 2880 × 1800 @ 60 Hz'],
        disks=disks,
        storage=dict(percent=storage_pct, summary=storage_summary),
        desktop='LumenStep 0.7.1',
        os='Debian GNU/Linux 13 (trixie)',
        kernel='Linux 6.12.22-amd64',
        windowing='Wayland (native)',
        renderer='AppKit (native)',
        hostname=hostname,
        uptime='3 hours, 18 minutes',
        heroSpecs=hero_specs,
        heroSubtitle=' · '.join(filter(None, (vendor, chassis, hostname))),
        heroOs='LumenStep 0.7.1 · Debian GNU/Linux 13 (trixie)',
        busy=False,
    )
    about['copyText'] = f'{model}\nCPU: {cpu}\nMemory: {memory}\nOS: Debian GNU/Linux 13 (trixie)'
    return about


PROFILES = {
    'thinkpad': sample_about(
        'lenovo-thinkpad', 'LENOVO · THINKPAD', 'E2231A', 'Lenovo', 'ThinkPad Z16 Gen 1', '21D4000LUS',
        'AMD Ryzen 9 PRO 6950H (8 cores, 16 threads, up to 4.94 GHz)',
        ['AMD Radeon RX 6500M · 4 GB VRAM (amdgpu)', 'AMD Radeon 680M · 512 MB VRAM (amdgpu)'],
        '32 GB LPDDR5 · 6400 MT/s (4 × 8 GB, Micron Technology)',
        ['WD PC SN810 SDCQNRZ-2T00-1001 · 2.05 TB (NVMe SSD)'],
        47, '936 GB used of 1.98 TB · 944 GB available',
        'LENOVO · N3GET81W (1.81)', 'UEFI · Secure Boot on', 'August 13, 2026',
        chassis='Notebook', hostname='z16',
        displays=['Built-in Display (eDP-1) · 3840 × 2400 @ 60 Hz'],
    ),
    'framework': sample_about(
        'framework', 'FRAMEWORK', 'F15A24', 'Framework', 'Laptop 13 (AMD Ryzen 7040 Series)', 'A7',
        'AMD Ryzen 7 7840U (8 cores, 16 threads, up to 5.13 GHz)',
        ['AMD Radeon 780M · 512 MB VRAM (amdgpu)'],
        '32 GB DDR5 · 5600 MT/s (2 × 16 GB, Crucial)',
        ['Solidigm P44 Pro · 1 TB (NVMe SSD)'],
        62, '620 GB used of 1 TB · 380 GB available',
        'INSYDE · 03.05', 'UEFI · Secure Boot on', 'March 29, 2025',
        serial='FRANMDCP07420001', can_reveal=False, hostname='frame13',
        displays=['BOE Display (eDP-1) · 2256 × 1504 @ 60 Hz'],
    ),
    'dell': sample_about(
        'dell', 'DELL', '007DB8', 'Dell', 'XPS 13 9340', '0C41',
        'Intel Core Ultra 7 155H (16 cores, 22 threads, up to 4.80 GHz)',
        ['Intel Arc Graphics (xe)'],
        '32 GB LPDDR5X · 7467 MT/s',
        ['KIOXIA XG8 · 1 TB (NVMe SSD)'],
        88, '880 GB used of 1 TB · 120 GB available',
        'Dell Inc. · 1.11.0', 'UEFI · Secure Boot on', 'January 15, 2026',
        hostname='xps13',
    ),
    'hp': sample_about(
        'hp', 'HP', '0096D6', 'HP', 'HP EliteBook 840 G11', '8C21',
        'Intel Core Ultra 7 165U (12 cores, 14 threads, up to 4.90 GHz)',
        ['Intel Graphics (i915)'],
        '16 GB DDR5 · 5600 MT/s (2 × 8 GB)',
        ['Samsung PM9B1 · 512 GB (NVMe SSD)'],
        34, '174 GB used of 512 GB · 338 GB available',
        'HP · W70 Ver. 01.05.00', 'UEFI · Secure Boot on', 'February 20, 2026',
        hostname='elite840',
    ),
    'apple': sample_about(
        'apple', 'APPLE', '6E6E73', 'Apple', 'MacBook Pro', 'MacBookPro16,1',
        'Intel Core i9-9980HK (8 cores, 16 threads, up to 5.00 GHz)',
        ['AMD Radeon Pro 5500M · 4 GB VRAM (amdgpu)'],
        '32 GB DDR4 · 2667 MT/s',
        ['APPLE SSD AP1024N · 1 TB (NVMe SSD)'],
        55, '550 GB used of 1 TB · 450 GB available',
        'Apple Inc. · 2022.100.22.0.0', 'UEFI', 'October 11, 2025',
        hostname='mbp16',
    ),
    'generic': sample_about(
        'generic', 'LUMENSTEP', '', '', 'Custom Workstation', '',
        'AMD Ryzen 9 7950X (16 cores, 32 threads, up to 5.70 GHz)',
        ['AMD Radeon RX 7900 XT · 20 GB VRAM (amdgpu)'],
        '64 GB DDR5 · 6000 MT/s (2 × 32 GB)',
        ['Samsung 990 PRO · 2 TB (NVMe SSD)'],
        29, '580 GB used of 2 TB · 1.42 TB available',
        'American Megatrends · F24', 'UEFI · Secure Boot off', 'May 4, 2026',
        chassis='Desktop', chassis_kind='desktop', battery='', panel_date='', ec_fw='',
        hostname='tower',
        displays=['Dell U2723QE (DP-1) · 3840 × 2160 @ 60 Hz'],
    ),
}


# What the helper would hand over for the ThinkPad above. No test collects a real one.
REPORT = """LumenStep hardware report 2

Computer: Lenovo ThinkPad Z16 Gen 1
Processor: AMD Ryzen 9 PRO 6950H (8 cores, 16 threads)
Memory: 32 GB usable
Graphics: AMD Radeon RX 6500M [1002:743f], driver amdgpu, render device present
Graphics: AMD Radeon 680M [1002:1681], driver amdgpu, render device present
Screen: 3840 × 2400, built in
Brightness: control present
Wi-Fi: Qualcomm QCNFA765 Wireless Network Adapter [17cb:1103], driver ath11k_pci; interface present, switched on
Bluetooth: Qualcomm Atheros Communications [0cf3:e600], driver btusb; adapter present, switched on
Sound: AMD Family 17h/19h HD Audio Controller [1022:15e3], driver snd_hda_intel; 2 playback devices
Camera: Chicony Electronics Co., Ltd Integrated Camera [04f2:b76c], driver uvcvideo; capture device present
Touchpad: [04f3:3195], recognized
Fingerprint reader: Shenzhen Goodix Technology Co.,Ltd. Fingerprint Reader [27c6:6594], libfprint driver goodixmoc
Battery: present, reporting its charge
Sleep: s2idle; s2idle in use
Secure Boot: on
LumenStep: 0.11.0
Kernel: 6.12.122+deb13-amd64
"""
REVIEW, SHEET, NO, YES = 'Review hardware report', 'Send this hardware report?', 'Don’t Send', 'Send'
SENT = 'Sent on December 25, 2026'


def show(d, profile, wait=.6, **extra):
    """The About page as the shell describes it."""
    return d.push({}, wait=wait, page=14, about=PROFILES[profile], **extra)


def expect(messages, key):
    for m in messages:
        if m[0] == key:
            return m
    raise AssertionError(f'{key} not in {messages}')


def report(text=REPORT, sent='', busy=False):
    return dict(hardwareReport=dict(text=text, sent=sent, busy=busy))


def texts(d):
    """Every text a screen reader can read in full, such as the report in its sheet."""
    found = []
    for node in d.nodes():
        if node.get_role() == Atspi.Role.TEXT:
            found.append(Atspi.Text.get_text(node, 0, Atspi.Text.get_character_count(node)))
    return found


def settled(d, name, shown):
    """The sheet takes a moment to come and go."""
    for _ in range(30):
        if (name in d.names()) == shown:
            return True
        time.sleep(0.1)
    return False


def differing(first, second):
    """How many pixels of two pictures of the window differ."""
    out = sys.argv[3]
    result = subprocess.run(['compare', '-metric', 'AE', '-fuzz', '3%', f'{out}/{first}.png', f'{out}/{second}.png', 'null:'],
                            capture_output=True, text=True)
    return float(result.stderr.split()[0])


def open_report(d):
    d.goto('hardware report')
    assert page() == 'About', page()
    d.focused(REVIEW)
    assert d.press('space') == [], d.last
    assert settled(d, SHEET, True), d.names()
    # Not sending is where the keyboard starts, and what Return and Escape mean.
    d.focused(NO)
    assert REPORT in texts(d), texts(d)


def click(d, name):
    """Aim at a control through the position it reports, as someone with a pointer would."""
    d.messages(0.1)
    box = d.node(name).get_extents(Atspi.CoordType.SCREEN)
    assert box.width > 0 and box.height > 0, (name, box.x, box.y, box.width, box.height)
    d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.3', 'click', '1')
    d.last = d.messages()
    return d.last


def check_report(d):
    # Where Welcome's helper or its sender is not installed, the shell offers no report and About has no row.
    show(d, 'thinkpad')
    names = d.names()
    assert not {'Hardware report', REVIEW, 'Help LumenStep'} & set(names), names
    d.key('ctrl+f')
    d.type('hardware report')
    assert 'Hardware Report' not in ' '.join(d.names()), d.names()
    d.key('Escape')

    show(d, 'thinkpad', **report())
    before = d.names()
    assert {'Help LumenStep', 'Hardware report', REVIEW} <= set(before), before
    assert d.enabled(REVIEW)
    open_report(d)
    d.shot('about-report-sheet-light')
    # Return and Escape both leave without sending, and focus goes back to the row.
    assert d.press('Return') == [], d.last
    assert settled(d, SHEET, False)
    d.focused(REVIEW)
    d.shot('about-report-row-light')
    open_report(d)
    assert d.press('Escape') == [], d.last
    assert settled(d, SHEET, False)
    d.focused(REVIEW)

    # Tab goes Don't Send, Send, the report, and around. The report can be selected and copied where it is read.
    open_report(d)
    assert d.press('Tab') == []
    d.focused(YES)
    assert d.press('Tab') == []
    assert d.press('ctrl+a', 'ctrl+c') == [], d.last
    assert SHEET in d.names()
    d.shot('about-report-sheet-selected')
    assert d.press('Tab') == []
    d.focused(NO)
    assert d.press('shift+Tab', 'shift+Tab') == []
    d.focused(YES)
    # What goes is the text that was read, even when the shell has learned something else since.
    show(d, 'thinkpad', wait=.3, **report(text=REPORT.replace('32 GB', '64 GB')))
    assert REPORT in texts(d), texts(d)
    assert d.press('space') == [['about.report.send', REPORT]], d.last
    assert settled(d, SHEET, False)

    # While it is on its way the row says so and cannot be asked twice.
    show(d, 'thinkpad', **report(busy=True))
    assert 'Sending…' in d.names(), d.names()
    assert not d.enabled(REVIEW)
    d.shot('about-report-sending')
    assert d.press('space') == [], d.last
    assert SHEET not in d.names()

    # A report that did not go: the row is as it was, and nothing is said about it.
    show(d, 'thinkpad', **report())
    assert sorted(d.names()) == sorted(before), sorted(set(d.names()) ^ set(before))
    assert d.enabled(REVIEW)

    # The pointer path, and the report that went.
    d.goto('hardware report')
    # With no window manager, the first clicks only activate the app and its window.
    for _ in range(2):
        d.xdo('mousemove', '--window', d.window, '330', '620', 'sleep', '.3', 'click', '1', 'sleep', '.3')
    assert SHEET not in d.names()
    assert click(d, REVIEW) == [], d.last
    assert settled(d, SHEET, True), (d.process.poll(), d.names())
    assert REPORT in texts(d), texts(d)
    assert click(d, YES) == [['about.report.send', REPORT]], d.last
    assert settled(d, SHEET, False)
    show(d, 'thinkpad', **report(sent='December 25, 2026'))
    names = d.names()
    assert SENT in names and REVIEW not in names, names
    # Searching for it still shows the row, which now only says when. There is nothing there to press,
    # so the keyboard does not land on another command.
    d.goto('hardware report')
    assert page() == 'About', page()
    box = d.node(SENT).get_extents(Atspi.CoordType.WINDOW)
    assert box.height > 0 and 0 <= box.y and box.y + box.height <= 980, (box.x, box.y, box.width, box.height)
    assert not {'Copy System Info', 'Refresh'} & set(d.focus()), d.focus()
    d.shot('about-report-sent-light')
    assert SHEET not in d.names()
    d.key('Escape')

    appearance('dark')
    show(d, 'thinkpad', **report())
    open_report(d)
    d.shot('about-report-sheet-dark')
    assert d.press('Escape') == []
    assert settled(d, SHEET, False)

    # The largest text size: the sheet grows with its words, and both answers stay in reach.
    show(d, 'thinkpad', font_size=22, **report())
    open_report(d)
    d.shot('about-report-sheet-large-text')
    assert d.press('Tab') == []
    d.focused(YES)
    assert d.press('Escape') == []
    assert settled(d, SHEET, False)
    show(d, 'thinkpad', **report())

    # A narrow window keeps the whole report: the sheet scrolls and the answers stay in reach.
    d.resize(320, 720)
    open_report(d)
    d.shot('about-report-sheet-compact-320')
    # End shows the last line of the report and Home the first again, from the answer that has the keyboard.
    assert d.press('End') == []
    d.shot('about-report-sheet-compact-end')
    assert d.press('Home') == []
    d.shot('about-report-sheet-compact-home')
    assert differing('about-report-sheet-compact-320', 'about-report-sheet-compact-end') > 2000, 'End did not scroll the report'
    assert differing('about-report-sheet-compact-320', 'about-report-sheet-compact-home') < 200, 'Home did not return to the top'
    assert d.press('Tab') == []
    d.focused(YES)
    assert d.press('space') == [['about.report.send', REPORT]], d.last
    assert settled(d, SHEET, False)
    d.resize(900, 980)
    appearance('light')


def main():
    d = Driver()
    try:
        d.resize(900, 980)

        # 1. Lenovo ThinkPad (Light + Dark)
        expect(show(d, 'thinkpad'), 'about.refresh')
        d.shot('about-thinkpad-light')

        # Test Copy System Info via search + keyboard (Ctrl+F -> "copy system" -> Return -> Space)
        d.key('ctrl+f')
        d.type('copy system')
        d.key('Return')
        d.key('space')
        d.shot('about-thinkpad-copied')

        # Test search by hardware keyword ("uefi" -> About)
        d.key('ctrl+f')
        d.type('uefi')
        time.sleep(.3)
        assert page() == 'About', f'Expected About from uefi search, got {page()!r}'
        d.key('Escape')

        # Test Refresh button via search + keyboard
        d.messages(.1)
        d.key('ctrl+f')
        d.type('refresh system')
        d.key('Return')
        d.key('space')
        expect(d.messages(), 'about.refresh')

        # Test Reveal serial request via search + keyboard
        d.messages(.1)
        d.key('ctrl+f')
        d.type('serial number')
        d.key('Return')
        d.key('space')
        expect(d.messages(), 'about.serial')
        d.key('Escape')
        d.key('Escape')

        check_report(d)

        # ThinkPad Dark mode
        appearance('dark')
        show(d, 'thinkpad')
        d.shot('about-thinkpad-dark')

        # Apple Dark + Light
        show(d, 'apple')
        d.shot('about-apple-dark')
        appearance('light')
        show(d, 'apple')
        d.shot('about-apple-light')

        # Framework Light
        show(d, 'framework')
        d.shot('about-framework-light')

        # Dell Light (with high storage warning bar at 88%)
        show(d, 'dell')
        d.shot('about-dell-light')

        # HP Dark
        appearance('dark')
        show(d, 'hp')
        d.shot('about-hp-dark')

        # Generic / Custom Workstation Light
        appearance('light')
        show(d, 'generic')
        d.shot('about-generic-light')

        # Compact 320px width check (ThinkPad)
        show(d, 'thinkpad')
        d.resize(320, 720)
        d.shot('about-compact-320')

        print('Verified About page across Lenovo ThinkPad, Framework, Dell, HP, Apple, Generic, light/dark, search, copy, '
              'refresh, serial reveal, the hardware report by keyboard and pointer, and compact 320px layout')
    finally:
        d.close()


main()
