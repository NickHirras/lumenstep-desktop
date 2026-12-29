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
- `Recorder.observe` looks for protected files in every event, even in Full Access. An action that names
  one keeps nothing but its kind and that file's name. One whose result says that it prints the contents
  of one keeps its row and no detail. Either holds for good.
- A label is the name of a tool in the table below or a word for its kind. No other name an agent uses is one.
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
from urllib.parse import unquote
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
MAX_PATH = 4096              # characters
MAX_DETAIL_BYTES = 1024 * 1024     # of one file, with the marks that JSON adds
MAX_LINKS = 2000             # words of one event that are followed when they are links
MAX_HELD_CHARS = 4 * 1024 * 1024   # of arguments, for actions that still run
MAX_COMPARED_CHARS = 1024 * 1024   # longer texts are not compared line by line

LUMEN_PREFIX = 'lumen-mcp · '
_ID = re.compile(r'^[A-Za-z0-9_-]{1,64}$')


# --- Kinds -------------------------------------------------------------------

# The names of tools across the agents, and what each does.
_VOCABULARY = {name: kind for kind, names in {
    'command': 'bash shell powershell exec execute exec_command shell_command run_command run_shell_command '
               'run_terminal_cmd run_terminal_command command_execution terminal monitor',
    'read': 'read read_file read_many_files view view_file view_image image_view notebook_read open_file',
    'edit': 'edit multi_edit edit_file write write_file create_file create str_replace str_replace_editor search_replace '
            'replace apply_patch notebook_edit file_change delete_file delete move_file move',
    'search': 'grep grep_tool glob glob_tool search search_files search_file_content codebase_search file_search '
              'find_files ripgrep rg ls list_dir list_directory list_files web_search google_web_search',
    'fetch': 'web_fetch fetch open_page browse',
    'agent': 'task agent spawn_agent spawn_subagent subagent delegate',
    'plan': 'todo_write todo_read update_plan update_todo_list write_todos plan task_create task_update task_list '
            'task_get exit_plan_mode enter_plan_mode',
}.items() for name in names.split()}
_NAMES = {name.replace('_', ''): kind for name, kind in _VOCABULARY.items()}
# With the words for a kind, and tools whose kind says nothing. A label is one of these or a tool of the desktop.
_SPELLED = {name.replace('_', ''): name for name in (*_VOCABULARY, *(
    'app command tool inspect skill tool_search lsp kill_shell bash_output task_output task_stop ask_user_question '
    'enter_worktree exit_worktree send_message').split())}
# How agents write the name of a tool that belongs to the desktop.
_APP_NAME = re.compile(r'^(?:mcp__?lumenstep__?|lumenstep(?:__|[-./:])|lumen-mcp · )(\w+)$')
_APP_TITLE = re.compile(r'^(\w+) \(lumenstep MCP Server\)$', re.I)
_MCP_TOOL_TITLE = re.compile(r'^MCP Tool (\w+)$')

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
    if match:
        return match[1]
    mcp_match = _MCP_TOOL_TITLE.match(name or '')
    if mcp_match and is_our_tool(mcp_match[1]):
        return mcp_match[1]
    return ''


def kind_of(name: str) -> str:
    if app_tool(name):
        return 'app'
    if name.startswith('mcp__'):
        return 'other'   # `mcp__git__search` says nothing about what it searches
    return _NAMES.get(re.sub(r'[^a-z0-9]', '', name.lower()), 'other')


def known_name(label: str) -> str:
    """The tool that a label names, such as “Read file”, or an empty string.

    It is spelled from the vocabulary and never copied: `open SECRET` is not a name because `open file` is.
    """
    if not re.fullmatch('[A-Za-z][A-Za-z_ -]{0,40}', label):
        return ''
    name = _SPELLED.get(re.sub('[^a-z]', '', label.lower()))
    if not name:
        return ''
    pascal = ''.join(word.capitalize() for word in name.split('_'))
    usual = {name, pascal, pascal[0].lower() + pascal[1:], *([name.upper()] if len(name) <= 3 else [])}
    return next((spelling for spelling in usual if spelling == label), name.replace('_', ' ').capitalize())


def is_our_tool(name: str) -> bool:
    from lumen_mcp import TOOL_BY_NAME
    return name in TOOL_BY_NAME


@lru_cache(maxsize=4096)
def tool_label(name: str, kind: str = '') -> str:
    """The label of a tool: its name when this code knows it, or a word for its kind."""
    if not name or is_our_tool(app_tool(name) or name):
        return name
    known = known_name(name)
    return known if known not in ('', 'Tool') else _GENERIC.get(kind, 'Tool')


def old_label(label: str, provider: str = '') -> str:
    """A label from before steps, when that of Codex could be the command itself."""
    return tool_label(label, 'command' if provider == 'codex' and not re.fullmatch(r'[\w.-]*', label) else '')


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
    part: bool = False          # the texts are a piece of the file, or may be. Where they end says nothing of its end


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
    raw: object = None          # what else the event says about what was asked for
    result: object = None       # all that came back. Both are only looked through for protected files


def _news(call: Call) -> dict:
    """What a call says. An exit code of 0 is something it says."""
    values = ((item.name, getattr(call, item.name)) for item in fields(Call) if item.name not in ('raw', 'result'))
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
        path = re.sub('^//+', '/', path.removeprefix('file://').replace('\0', ''))
        return os.path.normpath(os.path.join(self.cwd, os.path.expanduser(path)))

    def short(self, path: str) -> str:
        whole = self.whole(path)
        for folder in self.folders:
            if whole == folder:
                return '.'
            if folder != '/' and whole.startswith(folder + '/'):
                return whole[len(folder) + 1:]
        return whole


_PATCH_HEADS = re.compile(r'^(?:\*\*\* (?:Add|Update|Delete) File: |\*\*\* Move to: |Index: |(?:rename|copy) (?:from|to) )'
                          r'([^\t\r\n]+)', re.M)
_OLD_AND_NEW = re.compile(r'^--- ([^\t\r\n]+)[^\n]*\n\+\+\+ ([^\t\r\n]+)', re.M)   # a pair, or it is a line that goes
_GIT_HEADS = re.compile(r'^diff --git "?(?:a/)?(.+?)"? "?b/(.+?)"?\r?$', re.M)


def _first_line(text: str) -> str:
    """The row of a command. What a script or an inline patch goes on to say belongs in its detail."""
    return next((line.strip() for line in text.splitlines() if line.strip()), '')


def _patch_paths(text: str) -> list[str]:
    """The files that the headers of a patch name, in any of the formats agents write."""
    found = [name.strip().strip('"') for name in _PATCH_HEADS.findall(text)]
    found += [name.strip().strip('"') for pair in (*_OLD_AND_NEW.findall(text), *_GIT_HEADS.findall(text)) for name in pair]
    return [name[2:] if name.startswith(('a/', 'b/')) else name for name in dict.fromkeys(found) if name != '/dev/null']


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
            found.append(Change(own or path, old or '', new or '', part=True))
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
            if change.part:
                ended = [text + '\n' if text and not text.endswith('\n') else text or '' for text in (old, new)]
                old, new = ended if ended[0] != ended[1] else (old, new)
            made = unified_diff(rel, old, new, coarse=(old or '').count('\n') * (new or '').count('\n') > 4_000_000)
            body, plus, minus = made['diff'], made['added_lines'], made['removed_lines']
            if change.part:   # left when the end of its last line is all that changed
                body = body.replace('\n\\ No newline at end of file\n', '\n')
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


def _todos(args: dict) -> list[dict]:
    return [t for value in (args.get('todos') or args.get('plan'),) if isinstance(value, list)
            for t in value if isinstance(t, dict)]


def _plan_title(args: dict) -> str:
    todos = _todos(args)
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
                     for t in _todos(args))


def _kind(call: Call) -> str:
    if app_tool(call.name) or app_tool(call.title):
        return 'app'
    return call.tool if call.tool in KINDS else kind_of(call.name)


def understand(call: Call, places: _Places) -> _Facts:
    """Read a call: its kind, the one line that names it, and what a person sees on asking for more."""
    name = call.name or ''
    app = app_tool(name) or app_tool(call.title)
    tool = _kind(call)
    args = call.args if isinstance(call.args, dict) else {} if call.args is None else {'input': call.args}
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
        whole_command = _unwrapped(command) or said
        source = _first_line(whole_command)
        said = _first_line(said)
        shown = {key, 'description', 'cwd', 'timeout', 'timeout_ms', 'yield_time_ms'}
        text = readable(command or whole_command)
        if said and command and said not in (_first_line(command), source) and not call.note and not note:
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
        source, text = _plan_title(args) or said, _plan_text(args) or str(args.get('text') or '')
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
    more = (whole_command if tool == 'command' else source).strip() != title or (tool != 'command' and bool(left))
    path = whole(places.whole(path)) if path else ''
    return _Facts(tool=tool, title=title, note=one_line(note), path=path if len(path) <= MAX_PATH else '',
                  input=squeeze(text, MAX_INPUT_BYTES)[0], more=more, diff=_clip_patch(diff), counts=counts)


# --- Protected files ---------------------------------------------------------

_GENERIC = {'command': 'Command', 'read': 'Read', 'edit': 'Edit', 'search': 'Search', 'fetch': 'Fetch', 'app': 'App',
            'agent': 'Agent', 'plan': 'Plan', 'other': 'Tool'}
_APART = re.compile(r'''[\s\0|&;<>()\[\]{}"'`“”‘’=,:@\\]+''')


@lru_cache(maxsize=1)
def _telltales() -> tuple[tuple[str, ...], re.Pattern]:
    """What the path of every protected file has in it, so that a long text is read once and not word by word."""
    import assistant_checkpoints
    import recall
    folders = (*protected_paths._PROTECTED_REL_PREFIXES, *assistant_checkpoints._AUTH_DIRS)
    names = {'.env', '/shadow', '/gshadow', 'lumenstep/assistant', protected_paths.preview_steps('/').name,
             *(folder.split('/')[0] for folder in folders), *assistant_checkpoints._SECRET_NAMES,
             *recall._CREDENTIAL_PARTS, *recall._CREDENTIAL_STEMS}
    names = tuple(sorted(name.lower() for name in names if not any(other != name and other in name for other in names)))
    return names, re.compile('|'.join(map(re.escape, names)), re.I)


def _tells(text: str) -> bool:
    low = text.lower()
    return any(name in low for name in _telltales()[0])


def _strings(event):
    """Every string of an event, whatever its shape: the names of its fields too, and JSON inside a string."""
    left, seen = [event], set()
    while left:
        item = left.pop()
        if isinstance(item, str):
            item = whole(item)
            if item and item not in seen:
                seen.add(item)
                yield item
                if '\\' in item and item.lstrip()[:1] in ('{', '['):
                    try:
                        left.append(json.loads(item))
                    except (ValueError, RecursionError):
                        pass
        elif isinstance(item, dict):
            left += [*item, *item.values()]
        elif isinstance(item, (list, tuple)):
            left += item


def _words_of(text: str):
    """The words of a text that could be a path. In a long one, those that look like a protected file."""
    if '$' in text:
        text = text.replace('${HOME}', '~').replace('$HOME', '~')
    if len(text) <= MAX_PATH:
        words = _APART.split(text)
        yield from words
        if '%' in text:
            yield from map(unquote, words)
        yield text.strip()     # a name with a space in it
    elif _tells(text):
        for word in filter(_tells, dict.fromkeys(_APART.split(text))):
            at = _telltales()[1].search(word)
            yield word[max(0, at.start() - MAX_PATH):at.end() + MAX_PATH] if at else word


def _is_protected(word: str, places: _Places, shielded, *, follow: bool = True) -> bool:
    """Whether a word is the path of a protected file, by `assistant_checkpoints.is_shielded`, or a link to one."""
    path = places.whole(word)
    if not re.search('[/._]', word) and not os.path.lexists(path):
        return False   # a word such as “keyrings”, and no file here
    return (_tells(path) or follow and _tells(os.path.realpath(path))) and shielded(path)


def protected_name(asked, places: _Places, shielded) -> str | None:
    """The name of the first protected file that anything in `asked` names, or None.

    `asked` is what an action was given, in any shape. Every string of it counts.
    """
    seen: set[str] = set()
    for text in _strings(asked):
        for word in _words_of(text):
            word = word.rstrip('.!?')
            if not word or word in seen:
                continue
            seen.add(word)
            if _is_protected(word, places, shielded, follow=len(seen) <= MAX_LINKS):
                name = os.path.basename(places.whole(word))
                return '' if _APART.search(name) else one_line(name, 80)
    return None


_TEXT_KEYS = frozenset((*_OLD_KEYS, *_NEW_KEYS, *_WHOLE_KEYS, *_PATCH_KEYS, 'old', 'new', 'text', 'body', 'code', 'lines',
                       'line', 'find', 'search', 'replace', 'replacement', 'insert', 'insert_text', 'old_contents',
                       'new_contents', 'file_content', 'code_edit', 'originalFile', 'oldString', 'newString',
                       'structuredPatch', 'gitDiff', 'unified_diff', 'note', 'notes', 'title', 'description', 'instruction',
                       'instructions', 'reason', 'explanation'))
# The fields that say which file an edit changes, without `_` and in lower case.
_FILE_FIELDS = frozenset('filepath path notebookpath absolutepath targetfile filename file oldpath newpath sourcepath '
                         'destinationpath destination movepath paths files filepaths locations'.split())
_PROTOCOL = ('sessionUpdate', 'toolCallId', 'id', 'type', 'kind', 'status')   # what an event says of itself
_WRITES = re.compile(r'(?:^|_)(?:write|edit|edits|create|new|save|draft|update|patch|trash|move|rename)(?:_|$)')


def is_edit(call: Call, tool: str = '') -> bool:
    """Whether an action writes, moves or deletes, whichever tool does it. `tool` is its kind as far as it is known."""
    if app := app_tool(call.name) or app_tool(call.title):
        return bool(_WRITES.search(app))
    if call.name.startswith('mcp__'):
        return kind_of(call.name.rsplit('__', 1)[-1]) == 'edit'
    return (_kind(call) if call.tool in KINDS or call.name else tool) == 'edit'


def _targets(call: Call):
    """The files that an edit is to change, as (path, whether it surely is one).

    The text it writes or replaces is content, whatever that mentions. What a field that nobody knows says may
    be a path or a mode, so it is looked at and does not count as the file.
    """
    for path in (*call.files, *(path for change in call.changes
                                for path in (change.path, change.moved, *_patch_paths(change.patch)))):
        yield path, True
    raw = call.raw
    if isinstance(raw, dict):
        raw = {key: value for key, value in raw.items() if key not in _PROTOCOL}
    left = [('', call.args), ('', raw)]
    while left:
        key, value = left.pop()
        if isinstance(value, str):
            if value.lstrip()[:1] in ('{', '['):
                try:
                    left.append((key, json.loads(value)))
                    continue
                except (ValueError, RecursionError):
                    pass
            if key in _PATCH_KEYS or not key:
                yield from ((path, True) for path in _patch_paths(value))
            sure = key.replace('_', '').lower() in _FILE_FIELDS
            if '\n' not in value and (sure or key not in _TEXT_KEYS and not re.search(r'\s', value)):
                yield value, sure
        elif isinstance(value, dict):
            for name, item in value.items():
                name = str(name)
                named = bool(re.search('[/.]', name))   # a file, and what goes in it
                if named:
                    yield name, False
                if name not in _TEXT_KEYS or name in _PATCH_KEYS:
                    if not (named and isinstance(item, str)):
                        left.append((name, item))
        elif isinstance(value, (list, tuple)):
            left += [(key, item) for item in value]


def protected_target(call: Call, places: _Places, shielded, *, known: bool = False) -> tuple[str | None, bool]:
    """The name of the protected file that an edit is to change, or None, and whether its file is known.

    `known` says that an earlier event named it. Until one has, the title is all there is to tell.
    """
    for target, sure in _targets(call):
        if not (target := whole(str(target)).strip()):
            continue
        known = known or sure
        target = target.replace('${HOME}', '~').replace('$HOME', '~')
        for path in {target, unquote(target)}:
            if _is_protected(path, places, shielded):
                return one_line(os.path.basename(places.whole(path)), 80), True
    return None if known else protected_name(call.title, places, shielded), known


def _asked(call: Call) -> list:
    """What a call says about what an action that is no edit is to do, and to which files."""
    return [call.name, call.title, call.note, call.args, call.files, call.raw, *(
        [change.path, change.moved, *_patch_paths(change.patch)] for change in call.changes)]


_SEARCHES = re.compile(r'\b(?:[efz]?grep|ugrep|rg|ripgrep|ag|ack|findstr)\b')
_HIT = re.compile(r'^([^:\n]{1,1024}):(?=[^\s:])', re.M)                             # `file:text` and `file:12:text`
_NEAR = re.compile(r'^([^:\n]{1,1024}?)-(?=\d+-)', re.M)                            # `file-11-text`, a line near a hit
_ANY_HIT = re.compile(r'^([^:\n]{1,1024}):(?:([^:\n]{1,1024}):)?(?=[^\n]*\S)', re.M)   # `file:  text`, `commit:file:text`
_HEADED = re.compile(r'^(?:File: )?([^\n]{1,1024}?):?\n(?=[ \t]*(?:L|Line )?\d+[:-])', re.M)   # the file, and its lines below
_BANNER = re.compile(r'^==> (.+) <==$', re.M)                                       # `head` and `tail`
_NUMBERED = re.compile(r'^[ \t]*\d+[\t→]', re.M)                                    # by a tool that reads files
_FILE_KEYS = (*_PATH_KEYS, 'uri', 'name')
_CONTENT_KEYS = ('line', 'lines', 'text', 'content', 'contents', 'match', 'matches', 'submatches', 'snippet', 'preview',
                 'context', 'patch', 'diff', 'structuredPatch', 'hunks', 'oldText', 'newText', 'output')


def _printed_files(text: str, places: _Places, searches: bool):
    """The files whose contents a text says it prints. One that it only mentions or lists is not among them."""
    text = readable(text)
    yield from _HIT.findall(text)
    yield from _NEAR.findall(text)
    if searches:
        for name, second in _ANY_HIT.findall(text):
            yield name
            if second and _tells(second) and not name.isdigit() and not os.path.lexists(places.whole(name)):
                yield second   # after a commit. After a file or a number, it would be the text of the line
    yield from _HEADED.findall(text)
    plain = _NUMBERED.sub('', text)
    yield from _BANNER.findall(plain)
    yield from _patch_paths(plain)


def prints_protected(result, places: _Places, shielded, *, searches: bool = False, edits: bool = False) -> bool:
    """Whether what came back says that it prints a protected file: a search hit, the header of a patch or a banner.

    `searches` says that the action is a search, which writes `file:text` whatever the text begins with.
    `edits` says that it is an edit, whose result may hold the texts of its file once more.
    """
    seen: set[str] = set()

    def protected(name) -> bool:
        name = name.get('text') if isinstance(name, dict) else name
        if not isinstance(name, str) or not (name := name.strip()) or name in seen or len(name) > MAX_PATH:
            return False
        seen.add(name)
        if len(seen) > MAX_LINKS and not _tells(name):
            return False
        if re.search(r'\s', name) and not os.path.lexists(places.whole(name)):
            return False   # a sentence with a colon in it
        return _is_protected(name, places, shielded)

    left = [result]
    while left:
        item = left.pop()
        if isinstance(item, dict):
            if edits:
                left += [value for key, value in item.items() if key not in _TEXT_KEYS]
                continue
            if any(isinstance(item.get(key), (str, list, dict)) and item[key] for key in _CONTENT_KEYS) and any(protected(item.get(key)) for key in _FILE_KEYS):
                return True
            left += item.values()
        elif isinstance(item, (list, tuple)):
            left += item
        elif isinstance(item, str) and item:
            if any(map(protected, _printed_files(whole(item), places, searches))):
                return True
            if item.lstrip()[:1] in ('{', '['):   # JSON, or a line of it for each hit
                for part in (item, *item.splitlines()) if '\n' in item else (item,):
                    if part.lstrip()[:1] in ('{', '['):
                        try:
                            left.append(json.loads(part))
                        except (ValueError, RecursionError):
                            continue
                        if part is item:
                            break
    return False


# --- Recording a turn --------------------------------------------------------

def _weight(value, depth: int = 0) -> int:
    if isinstance(value, str):
        return len(value)
    if isinstance(value, (dict, list)) and depth < 8:
        parts = [*value, *value.values()] if isinstance(value, dict) else value
        return sum(_weight(item, depth + 1) + 8 for item in parts)
    return 8


@dataclass
class _Action:
    """One tool call while it can still change. What is large about it is on disk."""
    step_id: str
    call: Call
    facts: _Facts
    exit: int | None = None
    kept: bool = False      # it has a detail
    marked: bool = False    # it named a protected file, and stays marked
    shut: bool = False      # it printed one, and never has a detail again
    searches: bool = False
    edits: bool = False     # it writes, whatever its kind
    aimed: bool = False     # the file that it changes is known
    held: int = 0           # characters of `call`
    fixed: bool = False     # `call` is gone, and later news are only about its result


class Recorder:
    """The steps of one reply.

    `observe` reads an event, compares texts and writes the detail, so call it without the broker's
    lock. The other methods change the message and need it. Hold `gate` from before `observe` until
    after `apply`: `finish` waits for it, and nothing is recorded after that.
    """

    def __init__(self, details: 'StepDetails', thread_id: str, message_id: str, *, cwd: str, folder: str = ''):
        self.details, self.thread_id, self.message_id = details, thread_id, message_id
        self.places = _Places(cwd, folder)
        self.gate = threading.RLock()
        self.done = False
        self.failed: set[str] = set()   # the ids of actions with an exit code that is not 0
        self._actions: dict[str, _Action] = {}   # those that are steps, so there are at most MAX_STEPS
        self._taken: set[str] = set()
        self._count = 0
        self._held = 0
        self._plan = ''        # the to-do list at the end of the steps, which the next one replaces
        self._full = False
        self._half: dict[str, str] = {}   # the first half of a character that two pieces share

    def finish(self) -> None:
        """The turn is over. Its agent may still be on its way out, and nothing it sends counts any more."""
        with self.gate:
            self.done = True
            self._actions.clear()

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
        self._half = {kind: half for kind, half in self._half.items() if kind == step['kind']}
        message.setdefault('steps', []).append(step)
        self._count += 1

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
                steps[-1]['text'] = _limited(steps[-1]['text'] + delta)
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
        action.call = replace(action.call, **({} if first else news) | {'output': None, 'raw': None, 'result': None})
        facts = understand(action.call, self.places)
        action.searches = action.searches or facts.tool == 'search' or bool(
            _SEARCHES.search(f'{action.call.name}\n{facts.title}\n{facts.input}'))
        action.facts = replace(facts, input='', diff='')
        self._held -= action.held
        action.held = _weight([action.call.args, action.call.title, action.call.note, action.call.files,
                               *([c.old, c.new, c.patch, c.path, c.moved] for c in action.call.changes)])
        self._held += action.held
        if self._held > MAX_HELD_CHARS:
            self._let_go(action)
        return facts

    def _mark(self, action: _Action, name: str) -> None:
        """It named a protected file. Nothing is kept for it from now on, and what was kept goes."""
        generic = _GENERIC[action.facts.tool]
        action.marked = True
        action.facts = _Facts(tool=action.facts.tool, title=f'{generic} · {name}' if name else generic)
        self.details.remove(self.thread_id, self.message_id, action.step_id)
        action.kept = False
        self._let_go(action)

    def _let_go(self, action: _Action) -> None:
        action.call = Call(name=action.call.name, tool=action.call.tool, quiet=action.call.quiet)
        self._held -= action.held
        action.held, action.fixed = 0, True

    def observe(self, agent_id: str, label: str, state: str, call: Call | None = None) -> dict:
        """Read one event of a tool. Pass the result to `apply`."""
        call = call or Call()
        agent_id = short_id(agent_id)
        todos = call.quiet and call.tool == 'plan' and not agent_id   # the list that the next one replaces
        if todos:
            agent_id = self._plan
        action = self._actions.get(agent_id) if agent_id else None
        change = dict(action=None, label=label, state=state, dropped=set(), detail=None, todos=todos)
        if action is None and self._count >= MAX_STEPS:
            return change
        if action is None and not (call.name or call.tool):
            call = replace(call, name=label)
        edits = is_edit(call, action.facts.tool if action else '') or bool(action and action.edits)
        name, aimed = None, bool(action and action.aimed)
        if edits and not (action and action.marked):
            name, aimed = protected_target(call, self.places, self.details.shielded, known=aimed)
        elif not (action and action.marked):
            name = protected_name(_asked(call), self.places, self.details.shielded)
        if action is None:
            action = _Action('', call, _Facts(), edits=edits)
            facts = self._learn(action, call, first=True)
            action.step_id = self._step_id(agent_id)   # not before the call was understood, or the id would be lost
            self._actions[agent_id or action.step_id] = action
        else:
            if name is not None:
                self._mark(action, name)   # first, whatever else about the event cannot be understood
            if todos and not action.marked:
                action.fixed = False   # each list replaces the one before
            facts = self._learn(action, call)
        action.aimed = aimed
        if isinstance(call.exit, int):
            action.exit = call.exit
            (self.failed.add if call.exit else self.failed.discard)(agent_id)
        if name is not None and not action.marked:
            self._mark(action, name)
        if not action.marked and not action.shut and prints_protected(
                [call.output, call.result], self.places, self.details.shielded, searches=action.searches, edits=edits):
            action.shut, action.kept = True, False
            self.details.remove(self.thread_id, self.message_id, action.step_id)
        if action.marked or action.shut:
            change['detail'] = False
        elif facts is not None or call.output is not None:
            self._keep(action, facts, call.output, change)
        if state in STATES and state != 'running' and not action.fixed:
            self._let_go(action)   # an argument can be a whole file. What a person can see of it is on disk
        return change | dict(action=action, label=tool_label(label, action.facts.tool))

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

    def apply(self, message: dict, change: dict) -> str:
        """Bring the step up to date. Return the state it has now, or an empty string when there is none."""
        if over(message):
            return ''
        action, state = change['action'], change['state']
        if action is None:
            if not self._full:
                self._full = True
                self._append(message, 'note', text='Further actions are not listed')
            return ''
        facts, now = action.facts, clock()
        steps = message.setdefault('steps', [])
        step = next((s for s in reversed(steps) if s['id'] == action.step_id), None)
        fresh = step is None
        if fresh:
            step = {'id': action.step_id, 'kind': 'tool', 'tool': facts.tool, 'label': change['label'] or 'Tool',
                    'title': '', 'state': 'running', 'started': now, 'detail': False}
            self._plan = action.step_id if change['todos'] else ''
            if self._plan:
                self._actions.setdefault(self._plan, action)
        step.update(tool=facts.tool, title=facts.title)
        if change['detail'] is not None:
            step['detail'] = change['detail']
        if change['label']:
            step['label'] = change['label']
        if facts.note:
            step['note'] = facts.note
        if action.exit or action.exit == 0 and facts.tool == 'command':
            step['exit'] = action.exit
        if facts.counts:
            step['added'], step['removed'] = facts.counts
        if state in STATES and state != 'running':
            step['state'] = state
            step.setdefault('ended', now)
        if step['state'] == 'done':
            step['state'] = ended_state(step)
        if step['state'] in ('error', 'cancelled') or action.marked:
            # What it set out to change is not what changed. The diff still says it.
            step.pop('added', None)
            step.pop('removed', None)
        if action.marked:
            step.pop('note', None)
        if fresh:
            self._add(message, step)
        return step['state']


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
    if 'tools' in message:
        # Earlier releases kept the start of what a tool was given or returned.
        message['tools'] = [tool | ({'found': found} if (found := old.get('found') or counted(old.get('detail'))) else {})
                            for tool, old in zip(tools_of(message), entries(message, 'tools'))]
    if 'steps' in message:
        message['steps'] = list(filter(_is_step, entries(message, 'steps')))
        for step in message['steps']:
            if step['kind'] == 'tool':
                step['label'] = tool_label(str(step.get('label') or 'Tool'), step['tool'])
        close(message, 'cancelled', when)


def entries(message: dict, key: str) -> list[dict]:
    """The `tools` or `steps` of a reply, whatever a file that something else wrote has there."""
    found = message.get(key)
    return [entry for entry in found if isinstance(entry, dict)] if isinstance(found, list) else []


def _is_step(step: dict) -> bool:
    """Whether a saved step is of a kind that this code writes."""
    if not isinstance(step.get('id'), str) or not step['id']:
        return False
    if step.get('kind') == 'tool':
        return step.get('tool') in KINDS and step.get('state') in STATES
    return step.get('kind') in ('text', 'thinking', 'note') and isinstance(step.get('text'), str)


def unfinished(message: dict) -> bool:
    """Whether an action of a saved reply had not ended. Ask before `restore`, which ends them all.

    Anything that `restore` would leave out counts as one that had not, since nobody can tell what it did.
    """
    for key in ('tools', 'steps'):
        found = entries(message, key)
        if key in message and (not isinstance(message[key], list) or len(found) != len(message[key])):
            return True
        for entry in found:
            action = key == 'tools' or entry.get('kind') == 'tool'
            if key == 'steps' and not _is_step(entry) or (action or 'state' in entry) and entry.get('state') not in STATES[1:]:
                return True
    return False


def ended_state(step: dict) -> str:
    """How an action ended that nothing went wrong with, unless its exit code says otherwise."""
    return 'error' if step.get('exit') else 'done'


def close(message: dict, state: str = 'cancelled', when: float | None = None) -> None:
    """End a reply, however it ended. `when` is the last sign of life of a turn nobody saw the end of."""
    if 'started' not in message or over(message):
        return
    steps = message.get('steps') or []
    Recorder._settle(message)
    seen = [message['started'], *(step.get(key) for step in steps for key in ('started', 'ended'))]
    message['ended'] = max([min(when or clock(), clock()), *(at for at in seen if type(at) in (int, float))])
    for step in steps:
        if step.get('kind') == 'tool' and step.get('state') == 'running':
            step.update(state=ended_state(step) if state == 'done' else state, ended=message['ended'])


# --- What leaves the conversation --------------------------------------------

def copied(value):
    """A copy that shares nothing which can still change. The window's thread writes it out without the lock."""
    if isinstance(value, dict):
        return {key: copied(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [copied(item) for item in value]
    return value


def tools_of(message: dict) -> list[dict]:
    """The names and states of a reply's tools. In one from before steps, a name could be a command."""
    provider = str(message.get('provider') or '')
    return [{key: old_label(str(value or ''), provider) if key == 'label' else value
             for key, value in tool.items() if key in ('id', 'label', 'state')}
            for tool in entries(message, 'tools')]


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
                          'label': step.get('label', ''), 'state': step.get('state', 'done'), 'detail': False,
                          **{key: step[key] for key in ('started', 'ended') if key in step}})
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


@contextmanager
def private_folder(root: Path, inside: str = '', *, create: bool = False):
    """An open folder of Assistant's own records, or one in it. From `root` on, a link is refused."""
    from assistant_checkpoints import _open_folder
    fd = _open_folder(root.parent, create=create)
    try:
        for name in filter(None, (root.name, inside)):
            inner = _enter(fd, name, create=create)
            os.close(fd)
            fd = inner
        yield fd
    finally:
        os.close(fd)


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

    def _folder(self, thread_id: str = '', *, create: bool = False):
        if thread_id and not _ID.match(thread_id):
            raise OSError('Not a conversation.')
        return private_folder(self.root, thread_id, create=create)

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
                    if len(raw) > min(MAX_DETAIL_BYTES, MAX_THREAD_BYTES):   # `get` would not read it
                        self._drop(folder, name, index)
                        return False, dropped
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

    def _read(self, thread_id: str, name: str) -> bytes | None:
        try:
            with self._folder(thread_id) as folder:
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=folder)
            with os.fdopen(fd, 'rb') as handle:
                return handle.read(MAX_DETAIL_BYTES) if stat.S_ISREG(os.fstat(fd).st_mode) else None
        except OSError:
            return None

    def get(self, thread_id: str, message_id: str, step_id: str) -> dict | None:
        found = _ID.match(message_id) and self._read(
            thread_id, self._name(message_id, step_id))
        try:
            detail = json.loads(found) if found else None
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

    def sweep(self, threads: list[dict]) -> None:
        """Remove the folders of conversations that are gone, such as one deleted just before a crash.

        Only call it with a history that was read whole, or it would take a conversation that could not
        be read for one that is gone. It looks at no file inside a folder that stays.
        """
        kept = {thread['id'] for thread in threads}
        with self._lock:
            try:
                with self._folder() as folder:
                    for name in os.listdir(folder):
                        if name not in kept and _ID.match(name):
                            self._remove_thread(folder, name)
            except OSError:
                pass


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
            # Requests are answered side by side, so an older one can come last. The window numbers them.
            number = {'request': msg['request']} if type(msg.get('request')) is int else {}
            self._reply(conn, {'op': 'get_step_detail', 'thread_id': thread_id, 'message_id': message_id,
                               'step_id': step_id, 'result': result} | number)

        # Every turn holds a worker of the pool until it ends, so a request there could wait for one.
        threading.Thread(target=run, name='assistant-step', daemon=True).start()
