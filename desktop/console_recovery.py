# SPDX-License-Identifier: GPL-2.0-or-later
"""Local, edit-only recovery for failed slash commands."""
from difflib import get_close_matches
import re

from console_cli import CHOICES, HELP, INTERACTIVE, candidates


def corrections(verb, *, public=False):
    # Only the top-level vocabulary is local. Never fetch argument completions
    # or expand a custom template to offer a spelling correction.
    vocabulary = HELP | INTERACTIVE if public else candidates([], interactive=True)
    names = get_close_matches(verb.casefold(), vocabulary, n=3, cutoff=.56)
    return [('/' + name, vocabulary[name][1]) for name in names]


def replace_command(line, word):
    """Leave arguments, quoting and whitespace exactly as typed."""
    end = re.match(r'\s*/\s*\S+', line).end()
    draft = line[:line.index('/')] + word + (line[end:] or ' ')
    if len(draft) > 4096:
        raise ValueError('Shorten the draft before inserting this command.')
    return draft


def advice(argv, error):
    """Use known validation failures only. A lost reply can mean an action ran."""
    verb = argv[0]
    if verb in ('windows', 'workspace') and error.startswith(('No matching workspace', 'Multiple matching workspaces')):
        return 'Use /workspace list to find the desktop number, then enter it in place of the name.'
    if verb == 'windows' and error.startswith(('No matching window', 'Multiple matching windows')):
        return 'Use /windows list to find the window’s @ID, then enter it in place of the name.'
    if verb == 'open' and error.startswith(('Choose an app', 'Choose an exact application')):
        return 'Type /open @ to choose an app by ID, or quote a name like /open "System Settings".'
    if verb == 'audio' and ('device' in error or 'unavailable' in error.lower()):
        return 'Check /audio for available devices. Use /audio use @ID for output or /audio input use @ID for input.'
    if verb in ('network', 'bluetooth') and error.startswith('Choose one available target'):
        return f'Check /{verb} for available targets. Replace the name with the matching @ID.'
    if verb in ('network', 'bluetooth', 'power', 'displays') and 'unavailable' in error.lower():
        return f'Check /{verb} for current controls or /doctor {verb} for service details.'
    if error.startswith(('Try lumen ', f'Use {verb} ', f'Use /{verb} ', 'Choose ', 'Enter ', 'Expected ',
                         'Invalid command arguments')):
        if verb == 'audio' and 'volume' in argv:
            return 'Try /audio volume 50 for output or /audio input volume 50 for input.'
        if verb == 'windows' and argv[1:] in (['focus'], ['move'], ['tile']):
            return f'Type a space after /windows {argv[1]} to choose a window by @ID.'
        if len(argv) > 1 and verb in CHOICES and argv[1] not in CHOICES[verb]:
            similar = get_close_matches(argv[1].casefold(), CHOICES[verb], n=1, cutoff=.7)
            if similar:
                return f'Did you mean /{verb} {similar[0]}? Edit the command below.'
        if verb in HELP:
            return f'Use /help {verb} for syntax and options. Edit the command below.'
    return None


def offer(view, line, argv, exc):
    """Keep diagnostics in the transcript and the failed draft in the prompt."""
    verb = argv[0]
    error = str(exc)
    if not line.lstrip().startswith('/') or view.record:
        return False
    options = []
    if verb not in HELP and verb not in INTERACTIVE:
        if not error.startswith(('No such command.', 'Start with a lowercase letter.')):
            return False
        # Never splice through a quoted or escaped command name.
        if line.lstrip()[1:].split(maxsplit=1)[0] == verb:
            options = corrections(verb, public=view.hide_suggestions)
        error = 'Unknown command. Did you mean…' if options else 'Unknown command. Use /help to browse commands.'
        hint = ''
    else:
        hint = advice(argv, error)
        if not hint:
            return False
    view.set_line(line)
    view.corrections = options
    view.append([error], 'error')
    if hint:
        view.append([hint], 'muted')
    # Do not fetch completions or let ordinary completion override a correction.
    view.dismissed = True
    return True
