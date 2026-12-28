# SPDX-License-Identifier: GPL-2.0-or-later
"""What a person reads before they allow an action, and what their answer covers.

A model chooses the arguments, their length and their order. So everything it asked for is on the card:
short values come first and whole, and a long one says how much of it is not shown. Nothing is dropped
in silence. See "Consequence tiers" in docs/hig/assistant.md.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

VALUE_CHARS = 1600   # one value: the start and the end of a file. What runs is shown whole
LINE_CHARS = 200     # a value above this goes below the short ones
MAX_VALUES = 40
DETAIL_CHARS = 12_000
COMMAND_CHARS = 32_000   # a command shows whole up to here. Above it nobody is asked, and it does not run
HIDDEN = 'are not shown here'

_TITLES = {
    'windows_close': 'Close this window?',
    'screen_capture_image': 'Take a picture of the screen?',
    'files_write_text': 'Save this file?',
    'files_trash': 'Move this to Trash?',
    'files_batch_rename': 'Rename these files?',
    'recorder_start_recording': 'Start recording sound?',
    'clip_export_subtitles': 'Save these subtitles?',
    'calendar_save_event': 'Add this event to your calendar?',
    'contacts_save_person': 'Save this contact?',
    'watch_record_stream': 'Record this channel?',
    'settings_set_preference': 'Change this setting?',
    'widgets_install': 'Add this widget?',
    'widgets_update': 'Change this widget?',
    'widgets_remove': 'Remove this widget?',
    'projectcenter_create_project': 'Create this project?',
    'projectcenter_build_project': 'Build this project?',
    'projectcenter_compose_gorm': 'Save this interface?',
    # The agents' own tools.
    'Bash': 'Run this command?',
    'Write': 'Save this file?',
    'Edit': 'Change this file?',
    'MultiEdit': 'Change this file?',
    'NotebookEdit': 'Change this file?',
    'Read': 'Read this file?',
    'WebFetch': 'Open this web page?',
    'WebSearch': 'Search the web?',
}
_LABELS = {
    'path': 'Where', 'file_path': 'Where', 'notebook_path': 'Where', 'paths': 'Items', 'source': 'From',
    'destination': 'To', 'output_path': 'Save as', 'content': 'Text', 'new_string': 'New text', 'old_string': 'Old text',
    'source_py': 'Program', 'command': 'Command', 'url': 'Address', 'cwd': 'Folder',
}
# These run whatever their arguments say, so a yes to one is no yes to the next.
_RUNS_ARGUMENTS = frozenset({'Bash', 'PowerShell', 'Shell', 'execute', 'projectcenter_build_project',
                             'widgets_install', 'widgets_update'})

_COMMANDS = frozenset({'Bash', 'PowerShell', 'Shell', 'execute'})
TOO_LONG = 'This command is too long to show the person in full, so it was not run. Split it into shorter ones.'


def _clip(text: str, limit: int) -> str:
    if len(text) <= limit:
        return text
    tail = limit // 4
    hidden = len(text) - limit
    return f'{text[:limit - tail]}\n… {hidden:,} more characters {HIDDEN} …\n{text[-tail:]}'


def _visible(text: str) -> str:
    """Show what would otherwise hide or reorder the rest: control and direction characters."""
    return ''.join(ch if ch.isprintable() or ch in '\n\t' else f'\\u{ord(ch):04x}' for ch in text)


def _value(value) -> str:
    if isinstance(value, bool):
        return 'Yes' if value else 'No'
    if isinstance(value, str):
        return value
    if isinstance(value, list) and all(isinstance(item, (str, int, float)) for item in value):
        return '\n'.join(str(item) for item in value) if len(value) > 1 else ''.join(map(str, value))
    return json.dumps(value, ensure_ascii=False, indent=1)


def describe(args: dict, *, notes: tuple[str, ...] = (), whole: bool = False) -> str:
    """Every argument, one to a line: short ones first in their own order, long ones below.

    `whole` leaves nothing out, however long.
    """
    short, long = [], []
    for key, value in args.items():
        if value is None:
            continue
        text = _visible(_value(value))
        label = _visible(_LABELS.get(key) or str(key).replace('_', ' ')[:60].capitalize())
        if len(text) <= LINE_CHARS and '\n' not in text:
            short.append(f'{label}: {text}')
        else:
            # Indented, so a line of a file cannot pass for one of the labels above it.
            body = (text if whole else _clip(text, VALUE_CHARS)).replace('\n', '\n    ')
            long.append(f'{label}:\n    {body}')
    lines = [*notes, *short, *long]
    if whole:
        return '\n'.join(lines)
    if len(lines) > MAX_VALUES:
        lines = [*lines[:MAX_VALUES], f'… {len(lines) - MAX_VALUES} more details {HIDDEN} …']
    return _clip('\n'.join(lines), DETAIL_CHARS)


def title(tool: str, args: dict | None = None) -> str:
    """A question in plain words. A tool of a server the person added keeps that server's name."""
    if tool == 'files_move_or_copy':
        return 'Move this?' if str((args or {}).get('operation') or 'copy').lower() == 'move' else 'Copy this?'
    known = _TITLES.get(tool)
    if known:
        return known
    if tool.startswith('mcp__') and '__' in tool[5:]:
        server, name = tool[5:].split('__', 1)
        return f'Allow {server} to use {name}?'
    return f'Allow {tool.replace("_", " ") if tool.islower() else tool}?'


def grant(tool: str, args: dict) -> str:
    """What "Allow in Thread" covers: this tool, or for one that runs its arguments, this same request."""
    if tool not in _RUNS_ARGUMENTS:
        return tool
    # A model may word the description differently each time. It does not change what runs.
    same = {key: value for key, value in args.items() if key != 'description'}
    raw = json.dumps(same, ensure_ascii=False, sort_keys=True, default=str).encode('utf-8', 'surrogatepass')
    return f'{tool} {hashlib.sha256(raw).hexdigest()}'


def request(tool: str, args: dict, *, home: Path | None = None) -> dict:
    """The arguments for a conversation's permission requester.

    Raises PermissionError for a command too long for a person to be shown all of it.
    """
    notes = []
    if tool == 'files_write_text' and home is not None:
        try:
            target = Path(str(args.get('path') or '')).expanduser()
            if (target if target.is_absolute() else home / target).exists():
                notes.append('This replaces the file that is there now.')
        except (OSError, RuntimeError, ValueError):
            pass
    elif tool == 'projectcenter_build_project':
        notes.append('Building runs the commands in the project’s own files.')
    shown = args
    if tool in ('widgets_install', 'widgets_update') and isinstance(args.get('bundle'), dict):
        # What a widget may reach stands on its own. In the bundle it could sit in the part that is cut.
        bundle = args['bundle']
        shown = {'name': bundle.get('name'), 'may_use': bundle.get('grants') or 'Nothing private',
                 'gets_its_data_from': bundle.get('source') or 'Itself', **args}
    command = tool in _COMMANDS
    detail = describe(shown, notes=tuple(notes), whole=command)
    if command and len(detail) > COMMAND_CHARS:
        raise PermissionError(TOO_LONG)
    return dict(title=title(tool, args), detail=detail, tool_name=grant(tool, args))
