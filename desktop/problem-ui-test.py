# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> About -> Report a Problem… across keyboard, pointer, themes and 320px compact width."""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import problem_report
from settings_ui_driver import OUT, Atspi, Driver, appearance, page

ABOUT_FIXTURE = dict(
    brand=dict(id='lenovo-thinkpad', badge='LENOVO · THINKPAD', vendor='Lenovo', accent='E2231A'),
    model='ThinkPad Z16 Gen 1',
    vendor='Lenovo',
    modelNumber='21D4000LUS',
    sku='',
    motherboard='Lenovo 21D4000LUS',
    chassis='Notebook',
    chassisKind='laptop',
    serial='',
    serialProtected=True,
    canRevealSerial=True,
    bios='LENOVO · N3GET81W (1.81)',
    firmwareMode='UEFI · Secure Boot on',
    firmwareDate='August 13, 2026',
    ecFirmware='1.70',
    manufactureDate='',
    panelDate='Week 14, 2024',
    tpm='TPM 2.0',
    cpu='AMD Ryzen 9 PRO 6950H (8 cores, 16 threads, up to 4.94 GHz)',
    architecture='x86_64',
    gpus=['AMD Radeon RX 6500M · 4 GB VRAM (amdgpu)', 'AMD Radeon 680M · 512 MB VRAM (amdgpu)'],
    memory='32 GB LPDDR5 · 6400 MT/s',
    battery='96% health · 48 cycles · Li-poly',
    displays=['Built-in Display (eDP-1) · 3840 × 2400 @ 60 Hz'],
    disks=['WD PC SN810 · 2.05 TB (NVMe SSD)'],
    storage=dict(percent=47, summary='936 GB used of 1.98 TB · 944 GB available'),
    desktop='LumenStep 26.04.1',
    os='Ubuntu 26.04 LTS',
    kernel='Linux 6.12.22-amd64',
    windowing='Wayland (native)',
    renderer='AppKit (native)',
    hostname='z16',
    uptime='3 hours, 18 minutes',
    heroSpecs='AMD Ryzen 9 PRO 6950H · 32 GB LPDDR5 · 2.05 TB (NVMe SSD)',
    heroSubtitle='Lenovo · Notebook · z16',
    heroOs='LumenStep 26.04.1 · Ubuntu 26.04 LTS',
    busy=False,
    copyText='ThinkPad Z16 Gen 1\nCPU: AMD Ryzen 9 PRO 6950H\nMemory: 32 GB LPDDR5\nOS: Ubuntu 26.04 LTS',
)

HARDWARE_TEXT = """LumenStep hardware report 2

Computer: Lenovo ThinkPad Z16 Gen 1
Processor: AMD Ryzen 9 PRO 6950H (8 cores, 16 threads)
Memory: 32 GB usable
Graphics: AMD Radeon RX 6500M [1002:743f], driver amdgpu, render device present
Graphics: AMD Radeon 680M [1002:1681], driver amdgpu, render device present
Screen: 3840 × 2400, built in
Wi-Fi: Qualcomm QCNFA765 Wireless Network Adapter [17cb:1103], driver ath11k_pci; interface present, switched on
LumenStep: 26.04.1
Kernel: 6.12.22-amd64
"""

BUTTON = 'Report a Problem…'
FORM_TITLE = 'Report a Problem'
FORM_CONFIRM = 'Review Report…'
SUMMARY_FIELD = 'What went wrong'
DETAILS_FIELD = 'Steps or details (optional)'
CONTACT_FIELD = 'Email for follow-up (optional)'
HW_CHECK = 'Include hardware summary'
LOGS_CHECK = 'Include scrubbed recent error lines'
EMPTY_REMEDY = 'Describe what went wrong in a few words.'

REVIEW_TITLE = 'Send this problem report?'
NO = 'Don’t Send'
YES = 'Send Report'
SENT_NOTE = 'Problem report sent. Thank you.'
FAILED_NOTE = 'Couldn’t send the problem report. You can still copy the text or try again.'


def build_sample_draft():
    with tempfile.TemporaryDirectory(prefix='lumen-problem-ui-logs-') as log_dir:
        Path(log_dir, 'session.log').write_text(
            'Starting session\n'
            'WARNING: Wi-Fi link lost for /home/maya/Documents/trip.pdf with token=secret123\n'
            'ERROR: Reconnect timed out for incidental@private.example in /run/user/1000/bus\n',
            encoding='utf-8',
        )
        old_logs = os.environ.get('LUMEN_LOGS')
        old_ver = os.environ.get('LUMEN_SESSION_VERSION')
        old_inst = os.environ.get('LUMEN_INSTALLED')
        os.environ['LUMEN_LOGS'] = log_dir
        os.environ['LUMEN_SESSION_VERSION'] = '26.04.1-1'
        os.environ['LUMEN_INSTALLED'] = '1'
        try:
            return problem_report.prepare_report(
                'Hardware, Display or Wi-Fi',
                'Wi-Fi disconnects after waking from suspend',
                details='Happens after closing the lid for ten minutes.',
                contact='maya@example.org',
                include_hardware=True,
                include_logs=True,
                hardware_text=HARDWARE_TEXT,
            )
        finally:
            if old_logs is None:
                os.environ.pop('LUMEN_LOGS', None)
            else:
                os.environ['LUMEN_LOGS'] = old_logs
            if old_ver is None:
                os.environ.pop('LUMEN_SESSION_VERSION', None)
            else:
                os.environ['LUMEN_SESSION_VERSION'] = old_ver
            if old_inst is None:
                os.environ.pop('LUMEN_INSTALLED', None)
            else:
                os.environ['LUMEN_INSTALLED'] = old_inst


DRAFT = build_sample_draft()


def problem_state(*, available=True, busy=False, has_hardware=True):
    if not available:
        return {}
    return dict(
        problemReport=dict(
            available=True,
            busy=busy,
            hasHardware=has_hardware,
            categories=list(problem_report.CATEGORIES),
        )
    )


def show(d, *, wait=0.5, with_hardware=True, available=True, busy=False, **extra):
    payload = dict(page=14, about=ABOUT_FIXTURE)
    if with_hardware:
        payload['hardwareReport'] = dict(text=HARDWARE_TEXT, sent='', busy=False)
    payload.update(problem_state(available=available, busy=busy, has_hardware=with_hardware))
    payload.update(extra)
    return d.push({}, wait=wait, **payload)


def texts(d):
    found = []
    for node in d.nodes():
        if node.get_role() == Atspi.Role.TEXT:
            found.append(Atspi.Text.get_text(node, 0, Atspi.Text.get_character_count(node)))
    return found


def settled(d, name, shown):
    for _ in range(35):
        if (name in d.names()) == shown:
            return True
        time.sleep(0.1)
    return False


def click_name(d, name):
    d.messages(0.1)
    box = d.node(name).get_extents(Atspi.CoordType.SCREEN)
    assert box.width > 0 and box.height > 0, (name, box.x, box.y, box.width, box.height)
    d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.3', 'click', '1')
    d.last = d.messages()
    return d.last


def differing(first, second):
    result = subprocess.run(
        ['compare', '-metric', 'AE', '-fuzz', '3%', f'{OUT}/{first}.png', f'{OUT}/{second}.png', 'null:'],
        capture_output=True, text=True,
    )
    return float(result.stderr.split()[0])


def prepare_and_open_review(d, summary='Wi-Fi disconnects after waking from suspend'):
    d.goto('report a problem')
    assert page() == 'About', page()
    d.focused(BUTTON)
    assert d.press('space') == [], d.last
    assert settled(d, FORM_TITLE, True), d.names()
    d.focused(SUMMARY_FIELD)
    d.type(summary)
    msgs = d.press('Return')
    assert len(msgs) == 1 and msgs[0][0] == 'about.problem.prepare', msgs
    show(d, problemDraft=DRAFT)
    assert settled(d, REVIEW_TITLE, True), d.names()
    d.focused(NO)
    assert DRAFT in texts(d), texts(d)


def main():
    assert '/home/maya' not in DRAFT and 'secret123' not in DRAFT and 'incidental@private.example' not in DRAFT
    assert 'Contact: maya@example.org' in DRAFT

    d = Driver()
    try:
        d.resize(900, 980)

        # 1. When neither hardwareReport nor problemReport is offered (e.g. Preview), Help LumenStep is omitted.
        show(d, with_hardware=False, available=False)
        names = d.names()
        assert not {'Help LumenStep', 'Report a problem', BUTTON} & set(names), names

        # 2. When problemReport is offered WITHOUT hardwareReport, Help LumenStep and Report a problem still appear.
        show(d, with_hardware=False, available=True)
        names = d.names()
        assert {'Help LumenStep', 'Report a problem', BUTTON} <= set(names), names
        assert 'Hardware report' not in names, names
        d.goto('report a problem')
        assert page() == 'About', page()
        d.focused(BUTTON)
        assert d.press('space') == [], d.last
        assert settled(d, FORM_TITLE, True), d.names()
        form_names = d.names()
        assert LOGS_CHECK in form_names and HW_CHECK not in form_names, form_names
        assert d.press('Escape') == [], d.last
        assert settled(d, FORM_TITLE, False), d.names()
        d.focused(BUTTON)

        # 3. With hardwareReport also available, Help LumenStep groups both rows cleanly.
        show(d, with_hardware=True, available=True)
        names = d.names()
        assert names.count('Help LumenStep') == 1, names
        assert {'Hardware report', 'Review hardware report', 'Report a problem', BUTTON} <= set(names), names
        d.goto('report a problem')
        d.focused(BUTTON)
        d.shot('problem-about-row-light')

        # 4. Open LMFormSheet by keyboard, verify empty-summary inline validation, then fill all fields.
        assert d.press('space') == [], d.last
        assert settled(d, FORM_TITLE, True), d.names()
        d.focused(SUMMARY_FIELD)
        form_names = d.names()
        assert {
            'Area, Apps', SUMMARY_FIELD, DETAILS_FIELD, CONTACT_FIELD,
            HW_CHECK, LOGS_CHECK, 'Cancel', FORM_CONFIRM,
        } <= set(form_names), form_names

        # Empty summary is rejected inline without closing or messaging the shell.
        assert d.press('Return') == [], d.last
        assert FORM_TITLE in d.names() and EMPTY_REMEDY in d.names(), d.names()
        d.focused(SUMMARY_FIELD)
        d.shot('problem-form-validation-light')

        # Choose Area = Hardware, Display or Wi-Fi, then fill summary, details, contact and checkboxes.
        d.key('shift+Tab')
        d.focused('Area, Apps')
        d.key('space')
        assert d.menu() == list(problem_report.CATEGORIES), d.menu()
        d.key('Down', 'Down', 'Return')
        d.focused('Area, Hardware, Display or Wi-Fi')

        d.key('Tab')
        d.focused(SUMMARY_FIELD)
        d.type('Wi-Fi disconnects after waking from suspend')
        assert EMPTY_REMEDY not in d.names(), d.names()

        d.key('Tab')
        d.focused(DETAILS_FIELD)
        d.type('Happens after closing the lid for ten minutes.')

        d.key('Tab')
        d.focused(CONTACT_FIELD)
        d.type('maya@example.org')

        d.key('Tab')
        d.focused(HW_CHECK)
        d.key('space')

        d.key('Tab')
        d.focused(LOGS_CHECK)
        d.key('space')
        d.shot('problem-form-filled-light')

        d.key('Tab')
        d.focused('Cancel')
        d.key('Tab')
        d.focused(FORM_CONFIRM)
        prepared = d.press('space')
        assert prepared == [['about.problem.prepare', {
            'category': 'Hardware, Display or Wi-Fi',
            'summary': 'Wi-Fi disconnects after waking from suspend',
            'details': 'Happens after closing the lid for ten minutes.',
            'contact': 'maya@example.org',
            'includeHardware': True,
            'includeLogs': True,
        }]], prepared
        assert settled(d, FORM_TITLE, False), d.names()

        # 5. Publishing problemDraft opens LMReview with Don't Send focused; Return & Escape cancel safely.
        show(d, problemDraft=DRAFT)
        assert settled(d, REVIEW_TITLE, True), d.names()
        d.focused(NO)
        assert DRAFT in texts(d), texts(d)
        d.shot('problem-review-sheet-light')

        assert d.press('Return') == [], d.last
        assert settled(d, REVIEW_TITLE, False), d.names()
        d.focused(BUTTON)

        prepare_and_open_review(d)
        assert d.press('Escape') == [], d.last
        assert settled(d, REVIEW_TITLE, False), d.names()
        d.focused(BUTTON)

        # 6. Select All + Copy works on the review text plate, and Send Report sends the exact frozen document.
        prepare_and_open_review(d)
        assert d.press('Tab') == []
        d.focused(YES)
        assert d.press('Tab') == []
        assert d.press('ctrl+a', 'ctrl+c') == [], d.last
        assert REVIEW_TITLE in d.names()
        d.shot('problem-review-selected-light')
        # Even if background state changes while reviewing, Send Report sends the exact document shown.
        show(d, wait=0.3, problemDraft=DRAFT.replace('32 GB', '64 GB'))
        assert DRAFT in texts(d), texts(d)
        assert d.press('Tab') == []
        d.focused(NO)
        assert d.press('Tab') == []
        d.focused(YES)
        assert d.press('space') == [['about.problem.send', DRAFT]], d.last
        assert settled(d, REVIEW_TITLE, False), d.names()

        # 7. Calm row status sentences under about.problem for sent and failure states.
        show(d, note=SENT_NOTE, notePage=14, noteFor='about.problem.send', noteError=False)
        d.under('about.problem', SENT_NOTE, error=False)
        d.shot('problem-row-sent-light')

        show(d, note=FAILED_NOTE, notePage=14, noteFor='about.problem.send', noteError=True)
        d.under('about.problem', FAILED_NOTE, error=True)
        d.shot('problem-row-failed-light')

        show(d)

        # 8. Pointer path: open form sheet, confirm Review Report…, and click Send Report on LMReview.
        d.goto('report a problem')
        for _ in range(2):
            d.xdo('mousemove', '--window', d.window, '330', '620', 'sleep', '.3', 'click', '1', 'sleep', '.3')
        assert FORM_TITLE not in d.names()
        assert click_name(d, BUTTON) == [], d.last
        assert settled(d, FORM_TITLE, True), d.names()
        d.type('Bluetooth speaker stutters')
        ptr_prep = click_name(d, FORM_CONFIRM)
        assert len(ptr_prep) == 1 and ptr_prep[0][0] == 'about.problem.prepare', ptr_prep
        assert ptr_prep[0][1]['summary'] == 'Bluetooth speaker stutters', ptr_prep
        assert settled(d, FORM_TITLE, False), d.names()
        show(d, problemDraft=DRAFT)
        assert settled(d, REVIEW_TITLE, True), d.names()
        assert click_name(d, YES) == [['about.problem.send', DRAFT]], d.last
        assert settled(d, REVIEW_TITLE, False), d.names()

        # 9. Dark appearance screenshots for both form and review sheets.
        appearance('dark')
        show(d)
        d.goto('report a problem')
        assert d.press('space') == [], d.last
        assert settled(d, FORM_TITLE, True), d.names()
        d.type('Dark mode contrast check')
        d.shot('problem-form-sheet-dark')
        assert len(d.press('Return')) == 1
        show(d, problemDraft=DRAFT)
        assert settled(d, REVIEW_TITLE, True), d.names()
        d.shot('problem-review-sheet-dark')
        assert d.press('Escape') == []
        assert settled(d, REVIEW_TITLE, False), d.names()

        # 10. Compact 320px width: form sheet and scrolling review sheet keep actions reachable.
        appearance('light')
        show(d)
        d.resize(320, 720)
        d.goto('report a problem')
        assert d.press('space') == [], d.last
        assert settled(d, FORM_TITLE, True), d.names()
        d.type('Compact layout check')
        d.shot('problem-form-compact-320')
        assert len(d.press('Return')) == 1
        show(d, problemDraft=DRAFT)
        assert settled(d, REVIEW_TITLE, True), d.names()
        d.shot('problem-review-compact-320')
        assert d.press('End') == []
        d.shot('problem-review-compact-end')
        assert d.press('Home') == []
        d.shot('problem-review-compact-home')
        assert differing('problem-review-compact-320', 'problem-review-compact-end') > 2000, 'End did not scroll'
        assert differing('problem-review-compact-320', 'problem-review-compact-home') < 200, 'Home did not return'
        assert d.press('Tab') == []
        d.focused(YES)
        assert d.press('space') == [['about.problem.send', DRAFT]], d.last
        assert settled(d, REVIEW_TITLE, False), d.names()

        d.resize(900, 980)
        print('Verified Report a Problem… search, keyboard & pointer paths, empty-summary validation, '
              'LMReview full-report inspection, safe defaults, row feedback, Light, Dark and 320px compact layout')
    finally:
        d.close()


if __name__ == '__main__':
    main()
