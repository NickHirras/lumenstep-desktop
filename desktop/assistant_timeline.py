# SPDX-License-Identifier: GPL-2.0-or-later
"""What an agent wrote and did during a turn, in the order it happened.

`Recorder` turns a driver's events into the `steps` of a message. `StepDetails` keeps what is too
large or too private for the conversation itself: whole commands, their output and diffs.
`StepActions` adds the user command `get_step_detail` to `AssistantBroker`.

A driver says what it knows about an action in a `Call`. The kinds, the titles and every bound are
decided here, so no driver has a copy of them.

Safety & privacy invariants:
- A step's title, note and thinking are payloads. They stay in the conversation. Status, export,
  search, naming, notifications and `lumen-mcp` use labels, counts and prose.
- Details are owner-only (`0600` files in `0700` folders). Personal sessions keep them in
  `$XDG_STATE_HOME/lumenstep/assistant-steps/<thread>/`, Preview sessions under the runtime
  folder. They never enter `threads.json` or the state sent to the window. No folder on the way
  to one may be a link.
- What was in a credential file is never kept, even in Full Access. Only its name is.
- A label is the name of a tool or a generic word, never something the tool was given.

While a turn runs, a journal beside its details gets one short line for each change. The whole
history is written when a turn begins and ends, and the journal is what a crash leaves of the rest.
"""
from __future__ import annotations

from contextlib import contextmanager
from dataclasses import dataclass, field, fields, replace
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import threading
import time
import uuid

import assistant_approvals
import protected_paths

KINDS = ('command', 'read', 'edit', 'search', 'fetch', 'app', 'agent', 'plan', 'other')
STATES = ('running', 'done', 'error', 'cancelled')

MAX_LINE = 240               # characters in a title and in a note
MAX_THINKING = 2000          # characters in one reasoning summary
MAX_STEPS = 2000             # in one reply. Every change sends the whole list again
MAX_INPUT_BYTES = 8 * 1024
MAX_OUTPUT_BYTES = 32 * 1024
MAX_DIFF_BYTES = 64 * 1024
MAX_THREAD_BYTES = 16 * 1024 * 1024
MAX_THREAD_DETAILS = 2000
MAX_ID = 128                 # an agent's id for an action
MAX_JOURNAL_BYTES = 64 * 1024 * 1024
MAX_PATHS = 2000             # looked at in one action
MAX_HELD_CHARS = 4 * 1024 * 1024   # of arguments, for actions that still run
MAX_COMPARED_CHARS = 1024 * 1024   # longer texts are not compared line by line

LUMEN_PREFIX = 'lumen-mcp · '
_ID = re.compile(r'^[A-Za-z0-9_-]{1,64}$')


# --- Kinds -------------------------------------------------------------------

# Tool names without case, spaces or underscores, across the agents.
_NAMES = {name: kind for kind, names in {
    'command': 'bash shell powershell exec execute execcommand shellcommand runcommand runshellcommand '
               'runterminalcmd runterminalcommand commandexecution terminal monitor',
    'read': 'read readfile readmanyfiles view viewfile viewimage imageview notebookread openfile',
    'edit': 'edit multiedit editfile write writefile createfile create strreplace strreplaceeditor searchreplace '
            'replace applypatch notebookedit filechange deletefile delete movefile move',
    'search': 'grep greptool glob globtool search searchfiles searchfilecontent codebasesearch filesearch findfiles '
              'ripgrep rg ls listdir listdirectory listfiles websearch googlewebsearch',
    'fetch': 'webfetch fetch openpage browse',
    'agent': 'task agent spawnagent spawnsubagent subagent delegate',
    'plan': 'todowrite todoread updateplan updatetodolist writetodos plan taskcreate taskupdate tasklist taskget '
            'exitplanmode enterplanmode',
}.items() for name in names.split()}
# How agents write the name of a tool that belongs to the desktop.
_APP_NAME = re.compile(r'^(?:mcp__lumenstep__|lumenstep(?:__|[-./:])|lumen-mcp · )(\w+)$')
_APP_TITLE = re.compile(r'^(\w+) \(lumenstep MCP Server\)$', re.I)

_PATH_KEYS = ('file_path', 'path', 'notebook_path', 'filePath', 'absolute_path', 'target_file', 'filename', 'file',
              'dir_path', 'directory', 'target_directory')
_COMMAND_KEYS = ('command', 'cmd', 'script')
_PATTERN_KEYS = ('pattern', 'query', 'regex', 'search_term', 'glob_pattern', 'q')
_URL_KEYS = ('url', 'uri', 'address')
_OLD_KEYS = ('old_string', 'oldText', 'old_str', 'old_text')
_NEW_KEYS = ('new_string', 'newText', 'new_str', 'new_text', 'new_source')
_WHOLE_KEYS = ('content', 'contents', 'file_text')
_PATCH_KEYS = ('patch', 'diff', 'patch_text', 'patchText', 'input')
_MAIN_KEYS = (*_PATH_KEYS, *_PATTERN_KEYS, 'title', 'name', 'subject', 'word', 'package', 'app', *_URL_KEYS,
              *_COMMAND_KEYS, 'question', 'description', 'text', 'date', 'id')


def app_tool(name: str) -> str:
    """The desktop tool that a name stands for, or an empty string."""
    match = _APP_NAME.match(name or '') or _APP_TITLE.match(name or '')
    return match[1] if match else ''


def kind_of(name: str) -> str:
    if app_tool(name):
        return 'app'
    if name.startswith('mcp__'):
        return 'other'   # `mcp__git__search` says nothing about what it searches
    return _NAMES.get(re.sub(r'[^a-z0-9]', '', name.lower()), 'other')


# Words an agent's own tools have, and those that stand in for a name nobody can vouch for.
_WORDS = _NAMES.keys() | set('command delete move fetch tool inspect skill toolsearch lsp killshell bashoutput taskoutput '
                             'taskstop askuserquestion enterworktree exitworktree sendmessage'.split())
_BARE = re.compile(r'(?:[\w.-]{1,64} · )?[A-Za-z][\w.-]{0,63}')


def is_known_name(label: str) -> bool:
    """Whether it is the name of a tool that agents have, such as “Read file”, and nothing else."""
    return bool(re.fullmatch('[A-Za-z][A-Za-z_ -]{0,40}', label)) and re.sub('[^a-z]', '', label.lower()) in _WORDS


def is_our_tool(name: str) -> bool:
    from lumen_mcp import TOOL_BY_NAME
    return name in TOOL_BY_NAME


def tool_label(name: str) -> str:
    """The label of a tool whose agent says its name. Anything longer than a name is not one."""
    return name if _BARE.fullmatch(name) or is_known_name(name) else 'Tool' if name else ''


@lru_cache(maxsize=4096)
def old_label(label: str, provider: str = '') -> str:
    """A label from before steps, when some were the command itself or a file. Only known names stay."""
    if is_known_name(label) or is_our_tool(app_tool(label) or label):
        return label
    if provider == 'claude' and ' · ' in label and _BARE.fullmatch(label):
        return label   # Claude Code names the server and the tool
    return 'Command' if provider == 'codex' and not _BARE.fullmatch(label) else 'Tool'


def counted(raw) -> str:
    """How much a tool found or wrote, as “3 matches”. Reads the number and forwards nothing else."""
    if not isinstance(raw, str) or not 0 < len(raw) <= 64 * 1024 or not raw.lstrip().startswith('{'):
        return ''
    try:
        data = json.loads(raw)
    except (ValueError, RecursionError):
        return ''
    for key, unit in (('bytes', 'byte'), ('count', 'item'), ('matches', 'match'), ('windows', 'window'), ('items', 'item')):
        n = data.get(key)
        n = len(n) if isinstance(n, list) else n
        if type(n) is int and 0 <= n < 2**53:
            return f'{n:,} {unit if n == 1 else "matches" if unit == "match" else unit + "s"}'
    return ''


def app_words(name: str) -> str:
    """`calendar_list_events` as "Calendar · list events". The window's chips say the same."""
    words = name.split('_')
    if len(words) < 2 or not all(re.fullmatch('[a-z0-9]+', word) for word in words):
        return name
    app = words[0].upper() if len(words[0]) <= 2 else words[0].capitalize()
    return f'{app} · {" ".join(words[1:])}'


# --- Text --------------------------------------------------------------------

_ESCAPES = re.compile(r'\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)?|[@-Z\\-_])')
_CONTROLS = re.compile('[\x00-\x08\x0b-\x1f\x7f-\x9f]')
_DIRECTIONS = re.compile('[\u200e\u200f\u202a-\u202e\u2066-\u2069]')


_HALVES = re.compile('[\ud800-\udfff]')


def whole(text: str) -> str:
    """Text that can be written as UTF-8. JSON can carry half of a character, or one as two halves."""
    if not _HALVES.search(text):
        return text
    return text.encode('utf-16-le', 'surrogatepass').decode('utf-16-le', 'replace')


def short_id(agent_id) -> str:
    """An agent's id for an action, whatever its length."""
    agent_id = whole(str(agent_id or ''))
    return agent_id if len(agent_id) <= MAX_ID else f'h-{hashlib.sha256(agent_id.encode()).hexdigest()[:32]}'


def one_line(text, limit: int = MAX_LINE) -> str:
    """Text for one row: no line breaks, no control characters, nothing that turns the direction."""
    if not isinstance(text, str):
        return ''
    complete = len(text) <= limit * 8
    text = _DIRECTIONS.sub('', _ESCAPES.sub('', whole(text[:limit * 8])))
    text = ' '.join(_CONTROLS.sub(' ', text).replace('\u2028', ' ').replace('\u2029', ' ').split())
    return text if complete and len(text) <= limit else text[:limit - 1].rstrip() + '…'


def readable(text: str) -> str:
    """Output as a terminal would leave it: no colors, and one state of each progress line."""
    text = _ESCAPES.sub('', whole(text)).replace('\r\n', '\n')
    if '\r' in text:
        text = '\n'.join(line.rstrip('\r').rsplit('\r', 1)[-1] for line in text.split('\n'))
    return _DIRECTIONS.sub(lambda m: f'\\u{ord(m[0]):04x}', _CONTROLS.sub('', text))


def _cut(text: str, size: int, *, tail: bool = False) -> str:
    raw = text.encode('utf-8', 'replace')
    return (raw[len(raw) - size:] if tail else raw[:size]).decode('utf-8', 'ignore')


def squeeze(text: str, limit: int) -> tuple[str, int]:
    """Keep the beginning and the end within `limit` bytes. Return the text and how many characters went."""
    text = whole(text)
    if len(text) <= limit // 4 or len(text.encode('utf-8', 'replace')) <= limit:
        return text, 0
    half = (limit - 64) // 2
    head, tail = _cut(text, half), _cut(text, half, tail=True)
    # Whole lines, unless a line is as long as all that is kept.
    head = head[:head.rfind('\n') + 1] if head.rfind('\n') > len(head) // 2 else head
    start = tail.find('\n') + 1
    tail = tail[start:] if start and start < len(tail) // 2 else tail
    omitted = len(text) - len(head) - len(tail)
    return f'{head}{"" if head.endswith(chr(10)) else chr(10)}… {omitted:,} characters left out …\n{tail}', omitted


def text_of(value) -> str:
    """The text in a tool's result, whichever of the usual shapes it has."""
    if value is None:
        return ''
    if isinstance(value, str):
        return value
    if isinstance(value, list):
        return '\n'.join(filter(None, (text_of(item) for item in value)))
    if isinstance(value, dict):
        if value.get('type') in ('image', 'audio', 'input_image', 'inputImage'):
            return '[Sound]' if value['type'] == 'audio' else '[Picture]'
        for key in ('text', 'output', 'aggregated_output', 'stdout', 'content', 'detailedContent', 'message', 'error'):
            if isinstance(value.get(key), (str, list, dict)) and value[key]:
                return text_of(value[key])
        if value.get('type') == 'text':
            return ''
    try:
        return json.dumps(value, ensure_ascii=False, indent=1, default=str)
    except (TypeError, ValueError, RecursionError):
        return ''


# --- What a driver reports ---------------------------------------------------

@dataclass
class Change:
    """One file of an edit: both texts, or a patch the agent made itself. None means there was no file."""
    path: str = ''
    old: str | None = None
    new: str | None = None
    patch: str = ''
    moved: str = ''             # where the file went


@dataclass
class Call:
    """What a driver knows about one action. What a later event leaves empty stays as it was."""
    name: str = ''              # the tool's own name, which tells its kind
    tool: str = ''              # the kind, when the agent says it
    args: object = None         # what the tool was given
    title: str = ''             # the agent's own words, for when the arguments tell nothing
    note: str = ''
    files: list = field(default_factory=list)      # the paths it named beside the arguments
    changes: list = field(default_factory=list)    # `Change` for each file of an edit
    lines: tuple | None = None  # the first and last line that a read returned
    output: str | None = None
    exit: int | None = None
    quiet: bool = False         # a step only. `tools` never listed this one


def _news(call: Call) -> dict:
    """What a call says. An exit code of 0 is something it says."""
    values = ((item.name, getattr(call, item.name)) for item in fields(Call))
    return {name: value for name, value in values if value is not None and value is not False and value not in ('', [])}


def plan_call(entries) -> Call:
    """A to-do list as agents send it: the whole list each time, with a state for each entry."""
    todos = []
    for entry in entries if isinstance(entries, list) else ():
        if isinstance(entry, dict):
            words = next((entry[k] for k in ('content', 'step', 'text') if isinstance(entry.get(k), str)), '')
            todos.append(dict(content=words, status=entry.get('status')))
    return Call(name='plan', tool='plan', args=dict(todos=todos), quiet=True)


def structured_patch(hunks) -> str:
    """Claude Code's `structuredPatch` as the text of a patch."""
    out = []
    for hunk in hunks if isinstance(hunks, list) else ():
        if isinstance(hunk, dict) and isinstance(hunk.get('lines'), list):
            spans = [hunk.get(key) for key in ('oldStart', 'oldLines', 'newStart', 'newLines')]
            if all(type(n) is int for n in spans):
                out.append('@@ -{},{} +{},{} @@'.format(*spans))
                out += [str(line) for line in hunk['lines']]
    return '\n'.join(out) + '\n' if out else ''


# --- Titles, inputs and diffs ------------------------------------------------

def _first(args: dict, keys) -> tuple[str, str]:
    for key in keys:
        value = args.get(key)
        if isinstance(value, str) and value.strip():
            return key, value
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return key, str(value)
    return '', ''


def _unwrapped(command: str) -> str:
    """The person's command in `/bin/bash -lc '…'`."""
    if re.match(r'\S*\b(?:ba|z|da)?sh\s+-l?c\s', command[:80]):
        try:
            parts = shlex.split(command)
        except ValueError:
            return command
        if len(parts) == 3:
            return parts[2]
    return command


class _Places:
    """The folders a turn works in. Compares names only and never opens a file."""

    def __init__(self, cwd: str, folder: str = ''):
        self.cwd = os.path.normpath(cwd or '/')
        self.folders = [os.path.normpath(p) for p in (folder, cwd) if p]

    def whole(self, path: str) -> str:
        path = path.removeprefix('file://').replace('\0', '')
        return os.path.normpath(os.path.join(self.cwd, os.path.expanduser(path)))

    def short(self, path: str) -> str:
        whole = self.whole(path)
        for folder in self.folders:
            if whole == folder:
                return '.'
            if folder != '/' and whole.startswith(folder + '/'):
                return whole[len(folder) + 1:]
        return whole


_ALL_PATH_KEYS = frozenset((*_PATH_KEYS, 'uri', 'paths', 'files', 'file_paths', 'filePaths', 'source', 'destination',
                           'old_path', 'oldPath', 'new_path', 'newPath', 'from', 'to'))
_PATCH_HEADS = re.compile(r'^(?:\*\*\* (?:Add|Update|Delete) File: |\*\*\* Move to: |--- |\+\+\+ |Index: '
                          r'|(?:rename|copy) (?:from|to) )([^\t\r\n]+)', re.M)
_GIT_HEADS = re.compile(r'^diff --git "?(?:a/)?(.+?)"? "?b/(.+?)"?\r?$', re.M)
_SHELL_WORD = re.compile(r'''[^\s|&;<>()`"'=,:]+''')
_HIT = re.compile(r'^([^:\s][^:\n]{0,511}):', re.M)   # `file:line: text`, as a search prints it


def _patch_paths(text: str) -> list[str]:
    """The files that the headers of a patch name, in any of the formats agents write."""
    found = [name.strip().strip('"') for name in _PATCH_HEADS.findall(text)]
    found += [name for pair in _GIT_HEADS.findall(text) for name in pair]
    return [name[2:] if name.startswith(('a/', 'b/')) else name for name in dict.fromkeys(found) if name != '/dev/null']


def _all_paths(call: Call, args: dict, command: str) -> list[str]:
    """Every path that an action names, whatever part of it does. Its result may hold what any of them held."""
    found = [str(path) for path in call.files]
    for change in call.changes:
        found += [change.path, change.moved, *_patch_paths(change.patch)]

    def look(value, key='', depth=0):
        if isinstance(value, str):
            if key in _ALL_PATH_KEYS:
                found.append(value)
            if key in _PATCH_KEYS or '*** Begin Patch' in value:
                found.extend(_patch_paths(value))
        elif isinstance(value, dict) and depth < 6:
            for name, item in value.items():
                look(item, str(name), depth + 1)
        elif isinstance(value, list) and depth < 6:
            for item in value:
                look(item, key, depth + 1)

    look(args)
    if command:   # `cat .env`, `--env-file=.env` and `< .env`, as far as the words of the command tell
        found += [word for word in _SHELL_WORD.findall(command[:64 * 1024]) if '.' in word or '/' in word or word.startswith('id_')]
        found += _patch_paths(command)
    return list(dict.fromkeys(path for path in found if path))


def _changes(call: Call, args: dict, path: str) -> list[Change]:
    if call.changes:
        return call.changes
    edits = args.get('edits') if isinstance(args.get('edits'), list) else [args]
    found = []
    for edit in edits:
        if not isinstance(edit, dict):
            continue
        _, own = _first(edit, _PATH_KEYS)
        old = next((edit[k] for k in _OLD_KEYS if isinstance(edit.get(k), str)), None)
        new = next((edit[k] for k in _NEW_KEYS if isinstance(edit.get(k), str)), None)
        if old is not None or new is not None:
            found.append(Change(own or path, old or '', new or ''))
    if found:
        return found
    patch = next((args[k] for k in _PATCH_KEYS if isinstance(args.get(k), str)
                  and re.search(r'^(?:@@|\*\*\* |--- |diff )', args[k], re.M)), '')
    if patch:
        return [Change(path, patch=patch)]
    whole = next((args[k] for k in _WHOLE_KEYS if isinstance(args.get(k), str)), None)
    return [Change(path, None, whole)] if whole is not None and path else []


def _count(patch: str) -> tuple[int, int]:
    """Added and removed lines. `---` heads a file only outside a hunk."""
    added = removed = 0
    inside = '\n@@' not in '\n' + patch
    for line in patch.split('\n'):
        if line.startswith('@@'):
            inside = True
        elif line.startswith('*** '):
            inside = True
        elif line.startswith('diff '):
            inside = False
        elif inside and line[:1] in '+-' and line and not (line.startswith(('--- a/', '+++ b/', '--- /dev', '+++ /dev'))):
            added += line[0] == '+'
            removed += line[0] == '-'
    return added, removed


def _patch(changes: list[Change], places: _Places) -> tuple[str, int, int]:
    """One unified diff for all the files, and the lines it adds and removes."""
    from assistant_checkpoints import unified_diff

    parts, added, removed, last = [], 0, 0, None
    for change in changes:
        rel = places.short(change.path) if change.path else 'file'
        rel = rel.lstrip('/') or 'file'
        if change.patch:
            body = change.patch if change.patch.endswith('\n') else change.patch + '\n'
            plus, minus = _count(body)
            if not re.match(r'diff |--- |\*\*\* |Index:', body):
                body = f'--- a/{rel}\n+++ b/{rel}\n{body}'
        else:
            old, new = change.old, change.new
            if len(old or '') + len(new or '') > MAX_COMPARED_CHARS:
                added, removed = added + (new or '').count('\n'), removed + (old or '').count('\n')
                continue
            made = unified_diff(rel, old, new, coarse=(old or '').count('\n') * (new or '').count('\n') > 4_000_000)
            body, plus, minus = made['diff'], made['added_lines'], made['removed_lines']
            if last == rel and '\n@@' in body:
                body = body[body.index('\n@@') + 1:]   # another place in the same file
        last = rel
        added, removed = added + plus, removed + minus
        parts.append(body)
    return ''.join(parts), added, removed


def _clip_patch(patch: str) -> str:
    patch = whole(patch)
    if len(patch.encode('utf-8', 'replace')) <= MAX_DIFF_BYTES:
        return patch
    lines = patch.split('\n')
    if not lines[-1]:
        lines.pop()
    kept, size = [], 0
    for line in lines:
        size += len(line.encode('utf-8', 'replace')) + 1
        if size > MAX_DIFF_BYTES - 64:
            break
        kept.append(line)
    rest = len(lines) - len(kept)
    return '\n'.join([*kept, f'… {rest:,} more {"line" if rest == 1 else "lines"} not shown']) + '\n'


@dataclass
class _Facts:
    """The parts of a step and of its detail that follow from what the tool was given."""
    tool: str = 'other'
    title: str = ''
    note: str = ''
    path: str = ''
    paths: list = field(default_factory=list)   # all that the action names
    input: str = ''
    more: bool = False   # the input says more than the title
    diff: str = ''
    counts: tuple | None = None


def _span(call: Call, args: dict) -> str:
    start, count = args.get('offset'), args.get('limit')
    first = start if type(start) is int and start > 0 else 1
    if call.lines:
        return f':{call.lines[0]}–{call.lines[1]}'
    if type(count) is int and count > 0:
        return f':{first}–{first + count - 1}'
    return f':{first}–' if first > 1 else ''


def _plan_title(args: dict) -> str:
    todos = [t for t in args.get('todos') or args.get('plan') or () if isinstance(t, dict)]
    if not todos:
        subject = _first(args, ('subject', 'title', 'explanation'))[1]
        task = _first(args, ('taskId', 'task_id'))[1]
        state = str(args.get('status') or '').replace('_', ' ')
        return ' · '.join(filter(None, (subject or task and f'Task {task}', state)))
    done = sum(t.get('status') in ('completed', 'done') for t in todos)
    now = next((t for t in todos if t.get('status') in ('in_progress', 'inProgress')), {})
    return ' · '.join(filter(None, (f'{done} of {len(todos)} done',
                                    _first(now, ('activeForm', 'content', 'step'))[1])))


def _plan_text(args: dict) -> str:
    marks = {'completed': '✓', 'done': '✓', 'in_progress': '●', 'inProgress': '●'}
    return '\n'.join(f'{marks.get(t.get("status"), "○")} {_first(t, ("content", "step"))[1]}'
                     for t in args.get('todos') or args.get('plan') or () if isinstance(t, dict))


def understand(call: Call, places: _Places) -> _Facts:
    """Read a call: its kind, the one line that names it, and what a person sees on asking for more."""
    name = call.name or ''
    app = app_tool(name) or app_tool(call.title)
    tool = 'app' if app else call.tool if call.tool in KINDS else kind_of(name)
    args = call.args if isinstance(call.args, dict) else {} if call.args is None else {'input': call.args}
    given = args
    said = call.title.strip().strip('`').strip()
    shown: set[str] = set()     # the arguments that the title already tells
    note = call.note or (args.get('description') if tool == 'command' else '')
    files = [str(p) for p in call.files if p] or [c.path for c in call.changes if c.path]
    if tool == 'edit' and not files:
        files = [name for k in _PATCH_KEYS if isinstance(args.get(k), str) for name in _patch_paths(args[k])]
    key, path = _first(args, _PATH_KEYS) if tool in ('read', 'edit', 'search', 'app') else ('', '')
    if key:
        shown.add(key)
    path = path or (files[0] if files else '')
    text, diff, counts, command = '', '', None, ''

    if tool == 'command':
        key = next((k for k in _COMMAND_KEYS if args.get(k)), '')
        value = args.get(key)
        command = shlex.join(map(str, value)) if isinstance(value, list) else str(value or '')
        source = _unwrapped(command) or said
        shown = {key, 'description', 'cwd', 'timeout', 'timeout_ms', 'yield_time_ms'}
        text = readable(command or said)
        if said and command and said not in (command, source) and not call.note and not note:
            note = said
    elif tool == 'read':
        source = places.short(path) + _span(call, args) if path else said
        shown |= {'offset', 'limit'}
    elif tool == 'edit':
        target = _first(args, ('destination', 'new_path', 'newPath', 'to'))[1]
        source_path = path or _first(args, ('source', 'old_path', 'oldPath', 'from'))[1]
        path = path or source_path
        names = list(dict.fromkeys(places.short(p) for p in files or [path] if p))
        source = ', '.join(names[:2]) + (f' and {len(names) - 2} more' if len(names) > 2 else '')
        if target and names:
            source = f'{names[0]} → {places.short(target)}'
        changes = _changes(call, args, path)
        if changes:
            diff, *counts = _patch(changes, places)
            counts = tuple(counts)
            if not path:
                path = changes[0].path
            args = {k: v for k, v in args.items() if k not in
                    (*_OLD_KEYS, *_NEW_KEYS, *_WHOLE_KEYS, *_PATCH_KEYS, 'edits')}
        source = source or said
    elif tool == 'search':
        key, pattern = _first(args, _PATTERN_KEYS)
        where = places.short(path) if path else ''
        globs = _first(args, ('glob', 'include', 'type'))[1] if key != 'glob' else ''
        where = ', '.join(filter(None, ('' if where == '.' else where, globs)))
        source = (f'{pattern} in {where}' if where else pattern) if pattern else where or said
        shown |= {key, 'glob', 'include', 'type'}
    elif tool == 'fetch':
        key, source = _first(args, (*_URL_KEYS, *_PATTERN_KEYS))
        source = source or said
        shown.add(key)
    elif tool == 'agent':
        key, source = _first(args, ('description', 'title', 'task_name', 'name', 'prompt', 'message', 'task'))
        source = source or said
        shown.add(key)
    elif tool == 'plan':
        source, text = _plan_title(args) or said, _plan_text(args)
    else:
        key, main = _first(args, _MAIN_KEYS)
        shown.add(key)
        if key in _PATH_KEYS:
            path, main = main, places.short(main)
        source = ' · '.join(filter(None, (app_words(app), main))) if app else main or (said if said != name else '')
        path = path if key in _PATH_KEYS or files else ''

    title = one_line(source)
    left = {k: v for k, v in args.items() if k not in shown and v not in (None, '', False, [], {})}
    if tool != 'command' and not text and args:
        text = assistant_approvals.describe(args, whole=True)
    if not text and source.strip() != title:   # the row has no room for it, and nothing else says it
        text = readable(source)
    more = source.strip() != title or (tool != 'command' and bool(left))
    paths = [places.whole(p) for p in dict.fromkeys((*filter(None, [path]), *_all_paths(call, given, _unwrapped(command))))]
    return _Facts(tool=tool, title=title, note=one_line(note), path=whole(places.whole(path)) if path else '', paths=paths,
                  input=squeeze(text, MAX_INPUT_BYTES)[0], more=more, diff=_clip_patch(diff), counts=counts)


# --- Recording a turn --------------------------------------------------------

def _weight(value, depth: int = 0) -> int:
    if isinstance(value, str):
        return len(value)
    if isinstance(value, (dict, list)) and depth < 8:
        return sum(_weight(item, depth + 1) + 8 for item in (value.values() if isinstance(value, dict) else value))
    return 8


@dataclass
class _Action:
    """One tool call while it can still change. What is large about it is on disk."""
    step_id: str
    call: Call
    facts: _Facts
    exit: int | None = None
    kept: bool = False      # it has a detail
    private: bool = False   # it named a credential file
    held: int = 0           # characters of `call`
    fixed: bool = False     # `call` is gone, and later news are only about its result


class Recorder:
    """The steps of one reply.

    `observe` reads an event, compares texts and writes the detail, so call it without the broker's
    lock. The other methods change the message and need it. Hold `gate` from before `observe` until
    after `apply`: `finish` waits for it, and nothing is recorded after that.
    """

    def __init__(self, details: 'StepDetails', thread_id: str, message_id: str, *, cwd: str, folder: str = '',
                 journal: bool = False):
        self.details, self.thread_id, self.message_id = details, thread_id, message_id
        self.places = _Places(cwd, folder)
        self.gate = threading.RLock()
        self.done = False
        self.unkept = False    # the journal could not be written
        self._actions: dict[str, _Action] = {}   # those that are steps, so there are at most MAX_STEPS
        self._taken: set[str] = set()
        self._count = 0
        self._held = 0
        self._plan = ''        # the to-do list at the end of the steps, which the next one replaces
        self._full = False
        self._half: dict[str, str] = {}   # the first half of a character that two pieces share
        self._journal = _Journal(details, thread_id, message_id) if journal else None

    def log(self, what: str, value) -> None:
        if self._journal is not None:
            self._journal.add(what, value)

    def flush(self, *, sync: bool = False) -> bool:
        """Write the journal. False means that a crash from now on would lose what the turn did."""
        return self._journal is None or self._journal.flush(sync=sync)

    def finish(self) -> None:
        """The turn is over. Its agent may still be on its way out, and nothing it sends counts any more."""
        with self.gate:
            self.done = True
            self._actions.clear()
            if self._journal is not None:
                self._journal.close()

    # Prose, reasoning and notes

    def _joined(self, kind: str, delta: str) -> str:
        delta = self._half.pop(kind, '') + delta
        if delta and '\ud800' <= delta[-1] <= '\udbff':
            self._half[kind], delta = delta[-1], delta[:-1]
        return whole(delta)

    def _append(self, message: dict, kind: str, **values) -> dict:
        number = self._count + 1
        while f's{number}' in self._taken:
            number += 1
        step = {'id': f's{number}', 'kind': kind, **values}
        self._taken.add(step['id'])
        self._plan = ''
        self._add(message, step)
        return step

    def _add(self, message: dict, step: dict) -> None:
        self._settle(message)
        self._half.clear()
        message.setdefault('steps', []).append(step)
        self._count += 1
        self.log('s', step)

    @staticmethod
    def _settle(message: dict) -> None:
        """Prose is over once something else follows it."""
        steps = message.get('steps') or ()
        if steps and steps[-1]['kind'] == 'text' and steps[-1]['text'].endswith(('\n', '\r')):
            steps[-1]['text'] = steps[-1]['text'].rstrip('\r\n')
            message['text'] = prose(steps)

    def text(self, message: dict, delta: str) -> None:
        if over(message):
            return
        delta = self._joined('text', delta)
        steps = message.setdefault('steps', [])
        if steps and steps[-1]['kind'] == 'text':
            if delta:
                _extend(steps[-1], 'text', delta)
                _extend(message, 'text', delta)
                self.log('t', delta)
        elif delta.strip():
            delta = delta.lstrip('\r\n')
            self._append(message, 'text', text=delta)
            message['text'] = f'{message["text"]}\n\n{delta}' if message.get('text') else delta

    def thinking(self, message: dict, delta: str) -> None:
        if over(message):
            return
        delta = self._joined('thinking', delta)
        steps = message.setdefault('steps', [])
        if steps and steps[-1]['kind'] == 'thinking':
            if delta and len(steps[-1]['text']) < MAX_THINKING:
                text = steps[-1]['text'] + delta
                steps[-1]['text'] = _limited(text)
                self.log(*(('t', delta) if len(text) <= MAX_THINKING else ('s', steps[-1])))
        elif delta.strip() and self._count < MAX_STEPS:
            self._append(message, 'thinking', text=_limited(delta.lstrip()))

    def note(self, message: dict, text: str) -> None:
        text = one_line(text)
        if text and not over(message) and self._count < MAX_STEPS:
            self._append(message, 'note', text=text)

    # Actions

    def _step_id(self, agent_id: str) -> str:
        """The agent's own id while it can serve as one, so that a log and the window agree."""
        wanted = agent_id if re.fullmatch(r'[\x21-\x7e]+', agent_id) else f't-{uuid.uuid4().hex[:12]}'
        while wanted in self._taken:
            wanted = f't-{uuid.uuid4().hex[:12]}'
        self._taken.add(wanted)
        return wanted

    def _learn(self, action: _Action, call: Call, *, first: bool = False) -> _Facts | None:
        """Take in what an event says about an action, beside its result. None when that is nothing."""
        news = _news(call)
        if not first and (action.fixed or not news.keys() - {'output', 'exit', 'quiet'}):
            return None
        action.call = replace(action.call, **({} if first else news) | {'output': None})
        facts = understand(action.call, self.places)
        action.private = action.private or self._shielded(facts.paths)
        action.facts = replace(facts, input='', diff='', paths=[])
        self._held -= action.held
        action.held = _weight([action.call.args, action.call.title, action.call.note, action.call.files,
                               *([c.old, c.new, c.patch, c.path, c.moved] for c in action.call.changes)])
        self._held += action.held
        if self._held > MAX_HELD_CHARS:
            self._let_go(action)
        return facts

    def _shielded(self, paths) -> bool:
        paths = list(dict.fromkeys(paths))
        return len(paths) > MAX_PATHS or any(map(self.details.shielded, paths))

    def _let_go(self, action: _Action) -> None:
        action.call = Call(name=action.call.name, tool=action.call.tool, quiet=action.call.quiet)
        self._held -= action.held
        action.held, action.fixed = 0, True

    def observe(self, agent_id: str, label: str, state: str, call: Call | None = None) -> dict:
        """Read one event of a tool. Pass the result to `apply`."""
        call = call or Call()
        agent_id = short_id(agent_id)
        if call.quiet and call.tool == 'plan' and not agent_id:
            agent_id = self._plan
        action = self._actions.get(agent_id) if agent_id else None
        change = dict(action=None, label=label, state=state, dropped=set(), detail=None)
        if action is None:
            if self._count >= MAX_STEPS:
                return change
            action = _Action(self._step_id(agent_id), call if call.name or call.tool else replace(call, name=label), _Facts())
            facts = self._learn(action, call, first=True)
            self._actions[agent_id or action.step_id] = action
        else:
            if call.quiet and call.tool == 'plan':
                action.fixed = False   # each list replaces the one before
            facts = self._learn(action, call)
        if isinstance(call.exit, int):
            action.exit = call.exit
        if action.exit and state != 'running' and state != 'cancelled':
            change['failed'] = True
        if call.output is not None and not action.private and action.facts.tool in ('search', 'command'):
            # A search of a whole folder, or a diff of it, names its files only in what it prints.
            shown = squeeze(readable(call.output), MAX_OUTPUT_BYTES)[0]
            action.private = self._shielded(self.places.whole(p) for p in (*_HIT.findall(shown), *_patch_paths(shown)))
        if action.private:
            if action.kept:
                self.details.remove(self.thread_id, self.message_id, action.step_id)
            action.kept = change['detail'] = False
        elif facts is not None or call.output is not None:
            self._keep(action, facts, call.output, change)
        if state in STATES and state != 'running' and not action.fixed:
            self._let_go(action)   # an argument can be a whole file. What a person can see of it is on disk
        return change | dict(action=action)

    def _keep(self, action: _Action, facts: _Facts | None, output: str | None, change: dict) -> None:
        detail = {}
        if action.kept and (facts is None or output is None):
            detail = self.details.get(self.thread_id, self.message_id, action.step_id) or {}
        if facts is None and not action.kept and not action.fixed:
            facts = understand(action.call, self.places)   # until now the row told all of it
        if facts is not None:
            detail |= {'input': facts.input, 'diff': facts.diff, 'path': facts.path}
        if output is not None:
            detail['output'], detail['omitted'] = squeeze(readable(output), MAX_OUTPUT_BYTES)
        if str(detail.get('output') or '').strip() or detail.get('diff') or action.facts.more or action.fixed:
            kept, change['dropped'] = self.details.put(self.thread_id, self.message_id, action.step_id, {
                'input': '', 'output': '', 'omitted': 0} | {k: v for k, v in detail.items() if v})
            action.kept = change['detail'] = kept
        else:
            change['detail'] = action.kept

    def apply(self, message: dict, change: dict) -> None:
        if over(message):
            return
        action, state = change['action'], change['state']
        if action is None:
            if not self._full:
                self._full = True
                self._append(message, 'note', text='Further actions are not listed')
            return
        facts, now = action.facts, clock()
        steps = message.setdefault('steps', [])
        step = next((s for s in reversed(steps) if s['id'] == action.step_id), None)
        fresh = step is None
        if fresh:
            step = {'id': action.step_id, 'kind': 'tool', 'tool': facts.tool, 'label': change['label'] or 'Tool',
                    'title': '', 'state': 'running', 'started': now, 'detail': False}
            self._plan = action.step_id if facts.tool == 'plan' and action.call.quiet else ''
            if self._plan:
                self._actions.setdefault(self._plan, action)
        before = dict(step)
        step.update(tool=facts.tool, title=facts.title)
        if change['detail'] is not None:
            step['detail'] = change['detail']
        if change['label']:
            step['label'] = change['label']
        if facts.note:
            step['note'] = facts.note
        if facts.tool == 'command' and action.exit is not None:
            step['exit'] = action.exit
        if facts.counts:
            step['added'], step['removed'] = facts.counts
        if state in STATES and state != 'running':
            step['state'] = state
            step.setdefault('ended', now)
        if change.get('failed') and step['state'] == 'done':
            step['state'] = 'error'
        if step['state'] in ('error', 'cancelled'):   # what it set out to change, not what changed. The diff still says it
            step.pop('added', None)
            step.pop('removed', None)
        if fresh:
            self._add(message, step)
        elif step != before:
            self.log('s', step)


def _extend(holder: dict, key: str, piece: str) -> None:
    """Add to a long text in place. With a second reference to it, Python would copy all of it each time."""
    text = holder[key]
    holder[key] = None
    text += piece
    holder[key] = text


def _limited(text: str) -> str:
    return text if len(text) <= MAX_THINKING else text[:MAX_THINKING - 1] + '…'


def clock() -> float:
    return round(time.time(), 2)


def over(message: dict) -> bool:
    """A reply that has ended keeps what it has. An agent on its way out may still send something."""
    return 'ended' in message


def prose(steps) -> str:
    return '\n\n'.join(step['text'] for step in steps if step.get('kind') == 'text')


def begin(message: dict) -> dict:
    message.update(started=clock(), steps=[])
    return message


def restore(message: dict, when: float) -> None:
    """Read a saved reply. A turn cannot go on in a new broker, so `when` the file was written ends it."""
    if message.get('tools'):
        # Earlier releases kept the start of what a tool was given or returned.
        message['tools'] = [tool | ({'found': found} if (found := old.get('found') or counted(old.get('detail'))) else {})
                            for tool, old in zip(tools_of(message), [t for t in message['tools'] if isinstance(t, dict)])]
    if 'steps' in message:
        steps = message['steps'] if isinstance(message['steps'], list) else []
        message['steps'] = [s for s in steps if isinstance(s, dict) and s.get('id') and s.get('kind')
                            and (s['kind'] not in ('text', 'thinking', 'note') or isinstance(s.get('text'), str))]
        close(message, 'cancelled', when)


def replay(message: dict, records: list) -> dict:
    """Rebuild a reply that a crash cut off from its journal. Return what it says about the session."""
    message['steps'], tools, session = [], {}, {}
    steps, places = message['steps'], {}
    message['text'] = ''
    for what, value in records:
        if what == 's' and isinstance(value, dict) and value.get('id'):
            if value['id'] in places:
                steps[places[value['id']]] = value
            else:
                Recorder._settle(message)
                places[value['id']] = len(steps)
                steps.append(value)
        elif what == 't' and isinstance(value, str) and steps and isinstance(steps[-1].get('text'), str):
            _extend(steps[-1], 'text', value)
        elif what == 'l' and isinstance(value, dict):
            tools[value.get('id')] = value
        elif what == 'r' and isinstance(value, dict):
            session |= value
    message['text'], message['tools'] = prose(steps), list(tools.values())
    return session


def close(message: dict, state: str = 'cancelled', when: float | None = None) -> None:
    """End a reply, however it ended. `when` is the last sign of life of a turn nobody saw the end of."""
    if 'started' not in message or over(message):
        return
    steps = message.get('steps') or []
    Recorder._settle(message)
    seen = [message['started'], *(step.get(key) or 0 for step in steps for key in ('started', 'ended'))]
    message['ended'] = max(min(when or clock(), clock()), *seen)
    for step in steps:
        if step.get('kind') == 'tool' and step.get('state') == 'running':
            step.update(state=state, ended=message['ended'])


# --- What leaves the conversation --------------------------------------------

def copied(value):
    """A copy that shares nothing which can still change. The window's thread writes it out without the lock."""
    if isinstance(value, dict):
        return {key: copied(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [copied(item) for item in value]
    return value


def tools_of(message: dict) -> list[dict]:
    """The names and states of a reply's tools. A reply without steps is from when a name could be a command."""
    old, provider = 'steps' not in message, str(message.get('provider') or '')
    return [{key: old_label(str(value or ''), provider) if old and key == 'label' else value
             for key, value in tool.items() if key in ('id', 'label', 'state')}
            for tool in message.get('tools') or () if isinstance(tool, dict)]


def public(message: dict) -> dict:
    """The message as the window gets it, many times a second. Call it with the broker's lock."""
    light = {key: copied(value) for key, value in message.items() if key not in ('thinking', 'tools')}
    if 'tools' in message:
        light['tools'] = tools_of(message)
    return light


def for_branch(message: dict) -> dict:
    """The order of a copied reply: its prose, and what kind of action came between. No payload, no reasoning."""
    if not isinstance(message.get('steps'), list):
        return {}
    steps = []
    for step in message['steps']:
        number = f's{len(steps) + 1}'
        if step.get('kind') == 'text':
            steps.append({'id': number, 'kind': 'text', 'text': step['text']})
        elif step.get('kind') == 'tool':
            steps.append({'id': number, 'kind': 'tool', 'tool': step.get('tool', 'other'), 'title': '',
                          'label': step.get('label', ''), 'state': step.get('state', 'done'), 'detail': False})
    return {'steps': steps} | {key: message[key] for key in ('started', 'ended') if key in message}


def for_export(message: dict) -> list:
    """Prose as text, and each run of actions between as (label, state, count) rows. Nothing else."""
    out: list = []
    for step in message.get('steps') or ():
        if step.get('kind') == 'text':
            out.append(step['text'].strip())
        elif step.get('kind') == 'tool':
            if not out or isinstance(out[-1], str):
                out.append({})
            key = (step.get('label') or '', step.get('state') or '')
            out[-1][key] = out[-1].get(key, 0) + 1
    if 'steps' not in message:
        out = [text] if (text := str(message.get('text') or '').strip()) else []
        if tools := tools_of(message):
            out.append({(tool.get('label') or '', tool.get('state') or '', n): 1 for n, tool in enumerate(tools)})
    return [part if isinstance(part, str) else [(*key[:2], count) for key, count in part.items()] for part in out]


# --- Details on disk ---------------------------------------------------------

def _enter(parent: int, name: str, *, create: bool) -> int:
    """Open a private folder in an open one. Never through a link."""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
    try:
        fd = os.open(name, flags, dir_fd=parent)
    except FileNotFoundError:
        if not create:
            raise
        try:
            os.mkdir(name, 0o700, dir_fd=parent)
        except FileExistsError:
            pass
        fd = os.open(name, flags, dir_fd=parent)
    try:
        info = os.fstat(fd)
        if info.st_uid != os.getuid():
            raise PermissionError(f'{name} belongs to someone else.')
        if stat.S_IMODE(info.st_mode) != 0o700:
            os.fchmod(fd, 0o700)
    except BaseException:
        os.close(fd)
        raise
    return fd


class StepDetails:
    """What each action was given and what came back, outside the conversation file.

    Every access starts from an open folder and names one entry in it, so a link put in the way of
    the store leads nowhere: reading and writing fail, and nothing behind it is listed or removed.
    """

    def __init__(self, *, home_dir: Path, runtime_dir: Path, personal: bool):
        self.home = Path(os.path.realpath(home_dir))
        root = protected_paths.assistant_steps(home_dir) if personal else protected_paths.preview_steps(runtime_dir)
        # Someone may keep `~/.local` on another disk. From the store's own folder on, a link is refused.
        self.root = Path(os.path.realpath(root.parent)) / root.name
        self._lock = threading.Lock()
        self._sizes: dict[str, dict[str, int]] = {}   # by conversation, the oldest first
        self._gone: set[str] = set()

    @contextmanager
    def _folder(self, thread_id: str = '', *, create: bool = False):
        from assistant_checkpoints import _open_folder
        if thread_id and not _ID.match(thread_id):
            raise OSError('Not a conversation.')
        fd = _open_folder(self.root.parent, create=create)
        try:
            for name in filter(None, (self.root.name, thread_id)):
                inner = _enter(fd, name, create=create)
                os.close(fd)
                fd = inner
            yield fd
        finally:
            os.close(fd)

    @staticmethod
    def _name(message_id: str, step_id: str) -> str:
        # An agent chooses its ids, so none becomes a file name.
        return f'{message_id}.{hashlib.sha256(step_id.encode("utf-8", "replace")).hexdigest()[:32]}.json'

    def shielded(self, path: str) -> bool:
        from assistant_checkpoints import is_shielded
        try:
            return any(is_shielded(Path(p), self.home) for p in {path, os.path.realpath(path)})
        except (OSError, ValueError):
            return True

    def _index(self, thread_id: str, folder: int) -> dict[str, int]:
        if thread_id not in self._sizes:
            found = []
            with os.scandir(folder) as entries:
                for entry in entries:
                    if entry.name.endswith('.json') and entry.is_file(follow_symlinks=False):
                        info = entry.stat(follow_symlinks=False)
                        found.append((info.st_mtime_ns, entry.name, info.st_size))
            self._sizes[thread_id] = {name: size for _when, name, size in sorted(found)}
        return self._sizes[thread_id]

    def put(self, thread_id: str, message_id: str, step_id: str, detail: dict) -> tuple[bool, set[str]]:
        """Keep one detail. Return whether it was kept, and the names of the older ones that made room."""
        dropped: set[str] = set()
        if not _ID.match(message_id):
            return False, dropped
        raw = json.dumps(detail, ensure_ascii=False).encode('utf-8', 'replace')
        name = self._name(message_id, step_id)
        with self._lock:
            if thread_id in self._gone:
                return False, dropped
            try:
                with self._folder(thread_id, create=True) as folder:
                    index = self._index(thread_id, folder)
                    temp = f'.{uuid.uuid4().hex}'
                    try:
                        with os.fdopen(self._open(folder, temp, os.O_EXCL), 'wb') as out:
                            out.write(raw)
                        os.replace(temp, name, src_dir_fd=folder, dst_dir_fd=folder)
                    except OSError:
                        # An older version of it would tell a person less than what happened.
                        self._drop(folder, temp, {})
                        self._drop(folder, name, index)
                        raise
                    index[name] = len(raw)
                    while len(index) > 1 and (len(index) > MAX_THREAD_DETAILS or sum(index.values()) > MAX_THREAD_BYTES):
                        oldest = next(key for key in index if key != name)
                        self._drop(folder, oldest, index)
                        dropped.add(oldest)
            except OSError:
                return False, dropped
        return True, dropped

    @staticmethod
    def _open(folder: int, name: str, flags: int) -> int:
        return os.open(name, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC | flags, 0o600, dir_fd=folder)

    @staticmethod
    def _drop(folder: int, name: str, index: dict[str, int]) -> None:
        index.pop(name, None)
        try:
            os.unlink(name, dir_fd=folder)
        except OSError:
            pass

    def _read(self, thread_id: str, name: str, limit: int) -> tuple[bytes, float] | None:
        try:
            with self._folder(thread_id) as folder:
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=folder)
            with os.fdopen(fd, 'rb') as handle:
                info = os.fstat(fd)
                return (handle.read(limit), info.st_mtime) if stat.S_ISREG(info.st_mode) else None
        except OSError:
            return None

    def get(self, thread_id: str, message_id: str, step_id: str) -> dict | None:
        found = _ID.match(message_id) and self._read(
            thread_id, self._name(message_id, step_id), 4 * (MAX_INPUT_BYTES + MAX_OUTPUT_BYTES + MAX_DIFF_BYTES))
        try:
            detail = json.loads(found[0]) if found else None
        except ValueError:
            return None
        return detail if isinstance(detail, dict) else None

    def remove(self, thread_id: str, message_id: str, step_id: str) -> None:
        with self._lock:
            try:
                with self._folder(thread_id) as folder:
                    self._drop(folder, self._name(message_id, step_id), self._index(thread_id, folder))
            except OSError:
                pass

    # The journal of a running turn

    def open_journal(self, thread_id: str, message_id: str) -> int:
        with self._lock:
            if thread_id in self._gone or not _ID.match(message_id):
                raise OSError('The conversation is gone.')
            with self._folder(thread_id, create=True) as folder:
                return self._open(folder, f'{message_id}.journal', os.O_APPEND)

    def read_journal(self, thread_id: str, message_id: str) -> tuple[list, float] | None:
        """What a turn did before its broker went away, and when it last did something."""
        found = _ID.match(message_id) and self._read(thread_id, f'{message_id}.journal', 2 * MAX_JOURNAL_BYTES)
        if not found:
            return None
        records = []
        for line in found[0].split(b'\n'):
            try:
                what, value = json.loads(line)
            except (ValueError, TypeError):
                continue   # the last line, cut off with the turn
            records.append((what, value))
        return (records, found[1]) if records else None

    def drop_journal(self, thread_id: str, message_id: str) -> None:
        try:
            with self._folder(thread_id) as folder:
                self._drop(folder, f'{message_id}.journal', {})
        except OSError:
            pass

    # The life of a conversation

    def _remove_thread(self, folder: int, thread_id: str) -> None:
        try:
            shutil.rmtree(thread_id, dir_fd=folder)   # refuses a link, and follows none inside
        except OSError:
            pass

    def forget_thread(self, thread_id: str) -> None:
        with self._lock:
            self._gone.add(thread_id)   # its agent may still be on its way out
            self._sizes.pop(thread_id, None)
            try:
                with self._folder() as folder:
                    if _ID.match(thread_id):
                        self._remove_thread(folder, thread_id)
            except OSError:
                pass

    def turn_off(self, thread: dict, names: set[str]) -> None:
        """Steps whose detail made room for newer ones no longer offer it."""
        messages = {name.split('.', 1)[0] for name in names}
        for message in thread['messages'] if names else ():
            if message.get('id') in messages:
                for step in message.get('steps') or ():
                    if step.get('detail') and self._name(message['id'], step['id']) in names:
                        step['detail'] = False

    def reconcile(self, threads: list[dict], *, complete: bool = True) -> None:
        """After a restart, make the steps and the files agree. A crash can leave either without the other.

        Only call it with a history that was read. `complete` says that no conversation is missing
        from it, so that a folder of none of them belongs to nobody.
        """
        with self._lock:
            if complete:
                kept = {thread['id'] for thread in threads}
                try:
                    with self._folder() as folder:
                        for name in os.listdir(folder):
                            if name not in kept and _ID.match(name):
                                self._remove_thread(folder, name)
                except OSError:
                    pass
            for thread in threads:
                steps = [(self._name(str(message.get('id')), str(step.get('id'))), step)
                         for message in thread['messages'] for step in message.get('steps') or () if step.get('detail')]
                try:
                    with self._folder(str(thread['id'])) as folder:
                        index = self._index(thread['id'], folder)
                        for name, step in steps:
                            step['detail'] = name in index
                        for name in set(os.listdir(folder)) - {name for name, _step in steps}:
                            self._drop(folder, name, {})
                except OSError:
                    for _name, step in steps:
                        step['detail'] = False
                self._sizes.pop(thread['id'], None)   # only a conversation that goes on needs it


class _Journal:
    """What a running turn does, a line for each change. The history file is too large to write that often."""

    def __init__(self, details: StepDetails, thread_id: str, message_id: str):
        self.details, self.names = details, (thread_id, message_id)
        self._lines: list[str] = []
        self._fd = -1
        self._size = 0
        self._shut = False

    def add(self, what: str, value) -> None:
        if not self._shut:
            self._lines.append(json.dumps((what, value), ensure_ascii=False, separators=(',', ':')) + '\n')

    def flush(self, *, sync: bool = False) -> bool:
        if self._shut or not self._lines:
            return not self._shut
        raw = ''.join(self._lines).encode('utf-8', 'replace')
        self._lines.clear()
        try:
            if self._fd < 0:
                self._fd = self.details.open_journal(*self.names)
            self._size += len(raw)
            if self._size > MAX_JOURNAL_BYTES:
                raise OSError('The journal is full.')
            while raw:
                raw = raw[os.write(self._fd, raw):]
            if sync:
                os.fdatasync(self._fd)
        except OSError:
            self.close()
            return False
        return True

    def close(self) -> None:
        self._shut = True
        self._lines.clear()
        if self._fd >= 0:
            os.close(self._fd)
            self._fd = -1


# --- Broker command ----------------------------------------------------------

class StepActions:
    """`AssistantBroker`'s command for one step. Refused while the screen is locked or shared."""

    def _step_locked(self, thread_id: str, message_id: str, step_id: str) -> dict:
        if self.lock_path.exists():
            raise RuntimeError('The screen is locked. Unlock it and try again.')
        if self._presentation_hidden:
            raise RuntimeError('Conversations are hidden while the screen is shared. Stop sharing and try again.')
        thread = self._find_thread_locked(thread_id)
        message = next((m for m in thread['messages'] if m.get('id') == message_id), None) if thread else None
        step = next((s for s in message.get('steps') or () if s.get('id') == step_id), None) if message else None
        if step is None:
            raise ValueError('This action is no longer in the conversation. Open the conversation again to see what it has now.')
        if not step.get('detail'):
            raise ValueError('Nothing more is kept for this action. Ask the agent to do it again to see its result.')
        return thread

    def get_step_detail(self, thread_id: str, message_id: str, step_id: str) -> dict:
        with self._lock:
            thread = self._step_locked(thread_id, message_id, step_id)
        detail = self.step_details.get(thread['id'], message_id, step_id)
        with self._lock:   # the screen may have locked while the file was read
            self._step_locked(thread_id, message_id, step_id)
        if detail is None:
            raise ValueError('The details of this action could not be read. Ask the agent to do it again to see its result.')
        result = {'ok': True, 'input': str(detail.get('input') or ''), 'output': str(detail.get('output') or '')}
        result.update({key: detail[key] for key in ('diff', 'path') if detail.get(key)})
        return result | {'omitted': int(detail.get('omitted') or 0)}

    def _dispatch_step_op(self, thread_id: str, msg: dict, conn) -> None:
        message_id, step_id = str(msg.get('message_id') or ''), str(msg.get('step_id') or '')

        def run() -> None:
            try:
                result = self.get_step_detail(thread_id, message_id, step_id)
            except (RuntimeError, ValueError) as exc:
                result = {'ok': False, 'error': str(exc)}
            self._reply(conn, {'op': 'get_step_detail', 'thread_id': thread_id, 'message_id': message_id,
                               'step_id': step_id, 'result': result})

        # Every turn holds a worker of the pool until it ends, so a request there could wait for one.
        threading.Thread(target=run, name='assistant-step', daemon=True).start()
