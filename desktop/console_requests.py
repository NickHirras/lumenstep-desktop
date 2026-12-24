# SPDX-License-Identifier: GPL-2.0-or-later
"""Route requests from the main console prompt. No implicit Assistant handoff."""
from datetime import date, timedelta
import re

from console_cli import HELP, INTERACTIVE
from console_intents import parse
from terminal_mcp import redact_terminal_scrollback


_DOWNLOADS = re.compile(
    r'(?:(?:can|could|would|will) you )?(?:please )?'
    r'(?:find|show|locate|look for|search for|where (?:is|are)) (?:me )?'
    r'(?:(?:my|the|a|all) )?(?:'
    r'(?:pdfs?(?: files?)? (?:that )?(?:i downloaded|downloaded|in (?:my )?downloads)'
    r'|downloaded pdfs?(?: files?)?) (today|yesterday)'
    r"|(today|yesterday)['’]s (?:downloaded pdfs?|pdfs? in (?:my )?downloads)"
    r'|pdfs? (?:from )?(today|yesterday) in (?:my )?downloads)(?:,? please)?[.!?]?')


def route(view, raw):
    """Called after local diagnosis, before ordinary command and plan dispatch."""
    if not raw or raw.startswith('/') or not raw.isprintable() or len(raw) > 4096:
        return False
    text = ' '.join(raw.casefold().split())
    if match := _DOWNLOADS.fullmatch(text):
        if view.record:
            raise ValueError('Finish recording before opening Find.')
        from console_find import Find
        day = date.today() - timedelta(days=1 if 'yesterday' in match.groups() else 0)
        view.panel = Find(view, [], download_day=day)
        view.last = view.last_result = None
        view.actions = []
        view.set_line('')
        view.sweep.trigger()
        return True

    # Keep bare command syntax. A longer or unsupported download request
    # must not silently turn into a desktop-wide Find or Recall query.
    first = raw.partition(' ')[0]
    quiet = first == 'quiet' and re.search(r'\b(?:until|till)\b', text)
    downloads = first == 'find' and re.search(r'\bdownloaded\b', text)
    if (first in HELP or first in INTERACTIVE) and not (quiet or downloads):
        return False
    steps = parse(raw)
    if any(row[0] != '?' for row in steps) or view.record:
        view.propose(steps)
        return True

    # Never echo the request to the transcript, add an action containing it
    # to history or pass it to an agent. Even y only fills the local prompt.
    view.actions = []
    view.last = view.last_result = None
    view.set_line('')
    view.append(['No local match. Try /help or describe a desktop plan with /plan.'], 'muted')
    if (len(raw) <= 4096 - len('/ask ') and redact_terminal_scrollback(raw) == raw
            and not view.hide_suggestions):
        def draft():
            if not view.private_desktop():
                raise ValueError('Check screen sharing and desktop access before drafting.')
            view.set_line('/ask ' + raw)

        view.append(['Edit an /ask draft locally. Return opens it unsent in Assistant.'], 'muted')
        view.pending = 'Draft /ask', draft
    return True
