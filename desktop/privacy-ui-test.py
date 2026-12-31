# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> Privacy across light, dark, keyboard, pointer and compact 320px layouts."""
from __future__ import annotations

import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from settings_ui_driver import Atspi, Driver, appearance, page

SHEET = 'What Crash Reports Include'
REVIEW = 'Review What Is Sent…'
SWITCH = 'Automatic crash reports'
PULSE_SHEET = 'What Weekly Summaries Include'
PULSE_REVIEW = 'Review Weekly Summary…'
PULSE_SWITCH = 'Weekly usage summary'

PREVIEW_TEXT = (
    'LumenStep diagnostic report (lumenstep-native & lumenstep-shell)\n'
    'Kind: error\n'
    'LumenStep: 26.04.1-3 (x86_64, installed)\n'
    'Component: Files\n'
    'Signal: SIGSEGV\n'
    'Fault: SIGSEGV — Segmentation fault\n'
    'Stack trace (most recent call last):\n'
    '  main (files/main.m:1842)\n'
    '  -[FilesController openSelected:] (files/main.m:914)\n'
    'Personal data: removed (no computer name, account name, local variables or home paths)\n'
)

PULSE_PREVIEW_TEXT = (
    'LumenStep weekly usage summary\n'
    'Status: Example (no weekly summaries sent from this account yet)\n'
    'ISO week: 2026-W53\n'
    'Weekly deduplication token: 00000000000000000000000000000000 (random per week, discarded next week)\n'
    'LumenStep: 26.04.1-3 (x86_64)\n'
    'Install age bucket: First week (< 7 days)\n'
    'Displays: 1 at 100% scale\n'
    'Appearance: Light · Reduce motion: Off · XWayland installed: Yes\n'
    'Bundled app launches: Editor (3), Files (5), Terminal (4)\n'
    'Desktop features: assistant (2), screenshot (1)\n'
    'Input categories: keyboard (1), touchpad (1)\n'
    'Unhandled file types: none recorded this week\n'
    'Personal data: none (no persistent ID, computer name, account name, filenames or web addresses)\n'
)


def privacy_state(*, crash_enabled: int = 0, pulse_enabled: int = 0, font_size: int = 14) -> dict:
    return dict(
        page=19,
        font_size=font_size,
        recent=dict(
            enabled=1,
            days=30,
            limit=200,
            retention=[1, 7, 30, 90, 0],
            excluded=['/home/maya/Documents/Private'],
        ),
        demo=['history', 'banners', 'titles'],
        crashReports=dict(
            enabled=crash_enabled,
            preview=PREVIEW_TEXT,
        ),
        usagePulse=dict(
            enabled=pulse_enabled,
            preview=PULSE_PREVIEW_TEXT,
        ),
    )


def settled(d: Driver, title: str, present: bool) -> bool:
    end = time.monotonic() + 8
    while time.monotonic() < end:
        if (title in d.names()) == present:
            time.sleep(0.25)
            return True
        time.sleep(0.1)
    return False


def texts(d: Driver) -> list[str]:
    found = []
    for node in d.nodes():
        try:
            if node.is_text():
                found.append(Atspi.Text.get_text(node, 0, -1))
        except Exception:
            continue
    return found


def main() -> None:
    appearance('light')
    d = Driver(initial_state=dict(accounts=0, personal=1, seat=1, manager=0, inputs={}, note='', printers={},
                                  **privacy_state(crash_enabled=0, pulse_enabled=0)))
    try:
        d.resize(920, 1020)
        d.push({}, **privacy_state(crash_enabled=0, pulse_enabled=0))
        assert page() == 'Privacy', f'Expected Privacy page, got {page()!r}'
        d.shot('privacy-off-light')

        # 1. Search by "crash reports" reaches Privacy and focuses Automatic crash reports.
        d.goto('crash reports')
        assert page() == 'Privacy', page()
        d.focused(SWITCH)

        # Toggle on via keyboard Space: sends ['crashReports.enabled', True/1].
        msgs = d.press('space')
        assert any(m[0] == 'crashReports.enabled' and bool(m[1]) is True for m in msgs), msgs
        d.push({}, **privacy_state(crash_enabled=1, pulse_enabled=0))

        # 2. Search "weekly usage" focuses Weekly usage summary and toggles it on via Space.
        d.goto('weekly usage')
        assert page() == 'Privacy', page()
        d.focused(PULSE_SWITCH)
        msgs = d.press('space')
        assert any(m[0] == 'usagePulse.enabled' and bool(m[1]) is True for m in msgs), msgs
        d.push({}, **privacy_state(crash_enabled=1, pulse_enabled=1))
        d.shot('privacy-on-light')

        # 3. Search "what is sent" opens What Crash Reports Include read-only preview sheet.
        d.goto('what is sent')
        assert page() == 'Privacy', page()
        d.focused(REVIEW)
        assert d.press('space') == []
        assert settled(d, SHEET, True), d.names()
        assert any('Personal data: removed' in t for t in texts(d)), texts(d)
        d.shot('privacy-review-sheet-light')
        assert d.press('Return') == []
        assert settled(d, SHEET, False), d.names()

        # 4. Search "review weekly" opens What Weekly Summaries Include read-only preview sheet.
        d.goto('review weekly')
        assert page() == 'Privacy', page()
        d.focused(PULSE_REVIEW)
        assert d.press('space') == []
        assert settled(d, PULSE_SHEET, True), d.names()
        assert any('Bundled app launches:' in t for t in texts(d)), texts(d)
        d.shot('privacy-weekly-sheet-light')
        assert d.press('Return') == []
        assert settled(d, PULSE_SHEET, False), d.names()

        # 5. Pointer activation on both review buttons and Escape dismissal in Dark mode.
        appearance('dark')
        d.push({}, **privacy_state(crash_enabled=1, pulse_enabled=1))
        d.shot('privacy-on-dark')
        for _ in range(2):
            d.xdo('mousemove', '--window', d.window, '360', '520', 'sleep', '.2', 'click', '1', 'sleep', '.2')
        assert d.click('crashReports.review') == []
        assert settled(d, SHEET, True), d.names()
        d.shot('privacy-review-sheet-dark')
        assert d.press('Escape') == []
        assert settled(d, SHEET, False), d.names()

        assert d.click('usagePulse.review') == []
        assert settled(d, PULSE_SHEET, True), d.names()
        d.shot('privacy-weekly-sheet-dark')
        assert d.press('Escape') == []
        assert settled(d, PULSE_SHEET, False), d.names()

        # 6. Compact 320px width check (page + weekly review sheet).
        appearance('light')
        d.resize(320, 720)
        d.push({}, **privacy_state(crash_enabled=1, pulse_enabled=1))
        d.goto('weekly usage')
        d.shot('privacy-compact-320')
        d.goto('review weekly')
        assert d.press('space') == []
        assert settled(d, PULSE_SHEET, True), d.names()
        d.shot('privacy-weekly-sheet-compact-320')
        assert d.press('Escape') == []
        assert settled(d, PULSE_SHEET, False), d.names()

        print('Verified Privacy page Diagnostics & Crash Reports and Weekly usage summary switches, search, '
              'keyboard, pointer, read-only payload inspection sheets, light/dark themes, and 320px compact layout.')
    finally:
        d.close()


if __name__ == '__main__':
    main()
