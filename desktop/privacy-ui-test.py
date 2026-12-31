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


def privacy_state(*, crash_enabled: int = 0, font_size: int = 14) -> dict:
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
                                  **privacy_state(crash_enabled=0)))
    try:
        d.resize(920, 980)
        d.push({}, **privacy_state(crash_enabled=0))
        assert page() == 'Privacy', f'Expected Privacy page, got {page()!r}'
        d.shot('privacy-off-light')

        # 1. Search by "crash reports" reaches Privacy and focuses Automatic crash reports.
        d.goto('crash reports')
        assert page() == 'Privacy', page()
        d.focused(SWITCH)

        # Toggle on via keyboard Space: sends ['crashReports.enabled', True/1].
        msgs = d.press('space')
        assert any(m[0] == 'crashReports.enabled' and bool(m[1]) is True for m in msgs), msgs
        d.push({}, **privacy_state(crash_enabled=1))
        d.shot('privacy-on-light')

        # 2. Search "what is sent" reaches Review What Is Sent… and opens the read-only preview sheet.
        d.goto('what is sent')
        assert page() == 'Privacy', page()
        d.focused(REVIEW)
        assert d.press('space') == []
        assert settled(d, SHEET, True), d.names()
        assert any('Personal data: removed' in t for t in texts(d)), texts(d)
        d.shot('privacy-review-sheet-light')

        # Read-only sheet closes on Return with zero outbound messages.
        assert d.press('Return') == []
        assert settled(d, SHEET, False), d.names()

        # 3. Pointer activation on Review What Is Sent… and Escape dismissal in Dark mode.
        appearance('dark')
        d.push({}, **privacy_state(crash_enabled=1))
        d.shot('privacy-on-dark')
        for _ in range(2):
            d.xdo('mousemove', '--window', d.window, '360', '520', 'sleep', '.2', 'click', '1', 'sleep', '.2')
        assert d.click('crashReports.review') == []
        assert settled(d, SHEET, True), d.names()
        d.shot('privacy-review-sheet-dark')
        assert d.press('Escape') == []
        assert settled(d, SHEET, False), d.names()

        # 4. Compact 320px width check (page + review sheet).
        appearance('light')
        d.resize(320, 720)
        d.push({}, **privacy_state(crash_enabled=1))
        d.goto('crash reports')
        d.shot('privacy-compact-320')
        d.goto('what is sent')
        assert d.press('space') == []
        assert settled(d, SHEET, True), d.names()
        d.shot('privacy-review-sheet-compact-320')
        assert d.press('Escape') == []
        assert settled(d, SHEET, False), d.names()

        print('Verified Privacy page Diagnostics & Crash Reports switch, search, keyboard, pointer, '
              'read-only payload inspection sheet, light/dark themes, and 320px compact layout.')
    finally:
        d.close()


if __name__ == '__main__':
    main()
