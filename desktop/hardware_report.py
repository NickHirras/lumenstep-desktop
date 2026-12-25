# SPDX-License-Identifier: GPL-2.0-or-later
"""The hardware report in System Settings: reading it, and sending it when asked.

Welcome's helper does both. It collects the report, knows the one program that
sends it and remembers the day a report was sent, so Welcome and System
Settings cannot disagree about any of that. The helper belongs to
lumenstep-welcome, which need not be installed: without it, or without its
sender, there is no report to offer and `read` says so.

LUMEN_WELCOME_HELPER names a stand-in for the helper. With it set the report is
offered outside an installed sign-in too, so tests and nested sessions can show
the row without a real account.
"""
from __future__ import annotations

import datetime
import json
import os
import subprocess

HELPER = '/usr/lib/lumenstep/welcome/helper'
# Collecting reads a few hundred small files. Sending has the helper's own limit of 30 seconds.
READ_SECONDS, SEND_SECONDS = 20, 45


def stand_in() -> str:
    """The helper a test or nested session uses in place of the installed one."""
    return os.environ.get('LUMEN_WELCOME_HELPER', '')


def _ask(action: str, text: str = '', seconds: int = READ_SECONDS) -> dict:
    """The helper's last answer to one request, or {} when it is not there or did not answer."""
    program = stand_in() or HELPER
    if not os.access(program, os.X_OK):
        return {}
    try:
        done = subprocess.run([program, action], input=text.encode(), stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, timeout=seconds, cwd='/', check=False)
        answer = json.loads(done.stdout.decode().splitlines()[-1])
    except (OSError, subprocess.TimeoutExpired, ValueError, IndexError):
        return {}
    return answer if isinstance(answer, dict) else {}


def day_words(day) -> str:
    """2026-12-25 as December 25, 2026, or '' for anything that is not a day."""
    try:
        return datetime.date.fromisoformat(day).strftime('%B %-d, %Y')
    except (TypeError, ValueError):
        return ''


def read() -> dict:
    """The report as it would be sent and the day one like it was sent, or {} with nothing to offer."""
    answer = _ask('report')
    text = answer.get('text')
    if answer.get('event') != 'report' or not answer.get('sender') or not isinstance(text, str) or not text.strip():
        return {}
    return dict(text=text, sent=day_words(answer.get('sent')))


def send(text: str) -> bool:
    """Send this text, exactly. True only when the helper says it went."""
    return _ask('send', text, SEND_SECONDS).get('event') == 'sent'
