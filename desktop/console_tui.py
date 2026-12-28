# SPDX-License-Identifier: GPL-2.0-or-later
"""Keyboard-first terminal view. All effects go through the CLI command handlers."""
import curses
import os
import socket
import select
import shlex
import subprocess
import sys
import time

from console_cli import (HELP, INTERACTIVE, PROJECT_COMMANDS, CHOICES, WORKFLOW_EDITS, candidates, clean,
                         execute, receive, rpc, stream_topic, subscribe)
import console_automation as automation
import console_attachments
import console_preferences as prefs
from console_library import Library
import console_composer as composer
import console_context
from console_composer import matches
from console_dashboard import Dashboard
import console_diagnose
import console_requests
import console_activity
from console_ambient import Ambient
from console_pixels import Glass
import console_desk
import console_navigation
import console_sidebar
import console_today
import console_inbox
import console_notes
import console_failures
import console_readiness
import console_pins
import console_developer
import console_center
import console_archives
import console_file_requests
import console_git
import console_delivery
import console_queue
import console_explorer
import console_followup
import console_find
import console_models
import console_builder
import console_selection_context
import console_demo
from console_find import Find
import console_troubleshoot
import console_edit
import console_events
import console_home
from console_picker import Picker
import console_lists as lists
from console_rich import width, clip, wrap
from console_sessions import Sessions, snapshot, safe_command
import console_plans as plans
import console_recipes as recipes
import console_commands
import console_recovery
import console_results
import console_transcript
import console_tabs
from console_banner import remaining
from console_compare import Compare
from console_plan_view import Planner
import console_refs
import console_services
import console_workflows as workflows
from console_chat import Chat
from console_art import FRAME_MS, WIDE_COLUMNS, PICTURE_WIDTH, Light, Palette, glow

ERRORS = (OSError, RuntimeError, ValueError)
DEV_PANELS = (console_developer.Developer, console_git.Git, console_delivery.Delivery, console_queue.Queue,
              console_failures.Failures, console_readiness.Readiness)
PERSONAL_PANELS = (console_today.Today, console_inbox.Inbox, console_notes.Notes, console_pins.Pins,
                   console_models.Models, console_builder.Builder, console_selection_context.Selection)
PRIVATE_PANELS = PERSONAL_PANELS + (console_archives.Archives, console_tabs.Check, console_requests.Request, console_followup.Review,
                  console_desk.Desk, console_activity.Activity, console_explorer.Explorer,
                  console_troubleshoot.Troubleshoot)
PRIVATE = ('notes', 'chat', 'ask', 'notify', 'logs', 'assistant', 'files', 'network', 'bluetooth')


DASHBOARDS = ('status', 'audio', 'windows', 'workspace', 'jobs', 'network', 'power')
SESSION_COMMANDS = ('session', 'resume', 'pin', 'bookmark')


def parse(text):
    raw = text.strip().removeprefix('/')
    if raw.startswith(('compare ', 'team ')):
        return raw.split(' ', 1)
    if raw.startswith('plan '):
        return ['plan', raw[5:]]
    if raw.startswith('ask '):
        return ['ask', raw[4:]]
    if raw.startswith('widgets create '):
        # An apostrophe is part of the description, not an open quote.
        return ['widgets', 'create', raw[15:].strip()]
    return shlex.split(raw)


def local_recall(argv):
    """Additional desktop commands for this prompt only. Never save their arguments."""
    # Keep the original /files command editable, including path quoting.
    # It stays private for transcript echo and named-session storage.
    if argv[:1] == ['files']:
        return len(argv) <= 2 or (len(argv) == 3 and argv[1] == 'browse')
    if any('/' in word for word in argv[1:]):
        return False
    match argv:
        case ['center' | 'dev' | 'themes' | 'sidebar'] | ['center', 'compact' | 'customize']:
            return True
        case ['dev', tool] if tool in console_developer.TOOLS:
            return True
        case ['dev', 'git', 'status' | 'branches' | 'worktrees' | 'log' | 'commit']:
            return True
        case ['dev', 'queue', task]:
            return task in console_queue.TASKS
        case ['home' | 'health' | 'preferences' | 'board' | 'chats' | 'agents' | 'commands'
              | 'comparisons' | 'schedule' | 'recipe' | 'network' | 'bluetooth' | 'clipboard'
              | 'project' | 'git' | 'build' | 'test' | 'release' | 'undo' | 'layout' | 'tabs' | 'split']:
            return True
        case ['split', view] | ['tabs', 'new', view]:
            return view in console_tabs.VIEWS
        case ['bg', 'doctor', topic]:
            return topic in CHOICES['doctor']
        case ['bg', 'doctor' | 'packages'] | ['tabs', 'next' | 'new' | 'prev' | 'list' | 'zoom']:
            return True
        case ['help' | 'dev' | 'build' | 'test' | 'git' | 'recover' | 'home' as verb, choice]:
            return choice in CHOICES[verb]
        case ['health' | 'board' | 'commands' | 'comparisons' | 'schedule' | 'recipe', 'list']:
            return True
        case ['apps' | 'open' | 'packages', _, *_]:
            return all(not word.startswith('-') for word in argv[1:])
        case ['scene', 'show' | 'apply' | 'save', _] | ['workflow' | 'recipe' | 'schedule', 'show', _]:
            return True
        case ['scene', name] if name not in CHOICES['scene']:
            return True
        case ['run' | 'edit', _] | ['jobs', 'show' | 'cancel', _]:
            return True
        case ['windows', 'focus', _] | ['windows', 'move' | 'tile', _, _]:
            return True
        case ['workspace', 'switch' | 'create', _] | ['workspace', 'create'] | ['workspace', 'rename', _, _]:
            return True
        case ['audio', 'volume', n] | ['audio', 'input', 'volume', n] | ['power', 'brightness' | 'kbd-brightness', n]:
            return n.isdecimal()
        case ['audio', 'input', 'mute' | 'unmute'] | ['power', 'profile' | 'awake' | 'saver', _]:
            return True
        case ['settings', 'set', key, _]:
            return key in console_services.KEYS
        case ['settings', 'open', _] | ['displays' | 'notifications' | 'power' | 'network' | 'bluetooth', 'open']:
            return True
    return False


def actions(data):
    """Offer commands for the exact returned IDs. Completion never submits them."""
    yield from console_services.device_actions(data)
    yield from data.get('actions', ())
    for w in data.get('windows', ()):
        target = f"@{w['id']}"
        yield f'/windows focus {target}', w['title']
        yield f'/windows tile {target}', w['app']
        yield f'/windows move {target}', w['app']
    for app in data.get('apps', ()):
        if isinstance(app, dict):
            yield '/open ' + shlex.quote(app['id']), app['name']
    for desk in data.get('workspaces', ()):
        yield '/workspace switch ' + shlex.quote(desk['name']), f"Workspace {desk['number']}"
    for name in data.get('scenes', ()):
        yield '/scene apply ' + shlex.quote(name), 'Review layout'
        yield '/scene edit ' + shlex.quote(name), 'Edit scene'
    for job in data.get('jobs', ()):
        if job['can_show']:
            yield '/jobs show ' + job['id'], job['label']
        if job['can_cancel'] and not job.get('stopping'):
            yield '/jobs cancel ' + job['id'], job['label']
    for key, label in data.get('tasks', {}).items():
        yield '/dev ' + key, label
    for key, value in data.get('settings', {}).items():
        yield '/settings set ' + key, f'Current value · {value}'
    for t in data.get('threads', ()):
        yield '/chat ' + t['id'], t['title']
        yield '/assistant open ' + t['id'], t['title']
    for name in data.get('workflows', ()):
        yield '/run ' + shlex.quote(name), 'Review workflow'
        for action in ('insert', 'move', 'delete'):
            yield f'/workflow {action} ' + shlex.quote(name), f'{action.capitalize()} step'


class Shortcuts:
    """A read-only layer over the current draft and its completion selection."""
    def __init__(self, view):
        self.offset = 0
        self.page, self.last = 1, 0
        self.rows = list(self._rows(view))

    @staticmethod
    def _rows(view):
        if view.chat:
            yield '', 'Chat'
            yield 'Return', 'Review the message'
            yield 'Ctrl+K', 'Chat actions'
            yield 'Ctrl+V', 'Attach or remove a file'
            yield 'Ctrl+W', 'Browse reply results'
            yield 'Ctrl+G', 'Choose an agent and model'
            yield 'Ctrl+P', 'Review a permission or answer a question'
            yield 'Ctrl+X', 'Review stopping the turn'
            yield 'Ctrl+T', 'Toggle tool details'
            yield 'Ctrl+Y', 'Request or inspect a plan'
            yield 'Ctrl+O', 'Open in Assistant'
            yield 'Ctrl+R', 'Refresh the conversation'
        else:
            yield '', 'Command prompt'
            yield '/center', 'Live system and desktop overview'
            yield '/dev', 'Git, builds, packages and CI'
            yield 'Alt+← / →', 'Previous or next view · /back and /forward'
            yield '/tabs', 'List tabs or save and reopen a layout'
            yield 'Space', 'Quick Look in the file picker'
            yield '/layout', 'Arrange windows on a map'
            yield '/', 'Browse commands'
            yield '@', 'Pick a target'
            yield 'Ctrl+P', 'Search commands, apps, windows and files'
            yield 'Ctrl+O', 'Choose a file or project folder'
            yield '↑ ↓', 'Recall older or newer commands to edit'
            yield 'Ctrl+R', 'Search command history'
            yield '/find', 'Search across the desktop'
            yield '/examples', 'Browse and edit desktop requests'
            yield 'Ctrl+T', 'Browse command output at an empty prompt'
            yield 'Ctrl+L', 'Clear the screen'
            yield 'Ctrl+D', 'Close an empty prompt, or use /exit or /quit'
            yield '', 'Empty prompt'
            for i, action in enumerate(view.prefs['shortcuts'], 2):
                yield f'F{i}', action or 'Off'
            yield '', 'Lists'
            yield '↑ ↓', 'Select · Home/End jump to either end'
            yield 'Enter', 'Open the selection or review the action'
            yield '→', 'Show actions · Type to search'
            yield 'Ctrl+Space', 'Mark an app or window · Ctrl+A marks all'
            yield '← / Esc', 'Go back'
            yield 'Type', 'Filter · / or Ctrl+F before a shortcut letter'
            yield '', 'Navigation and context'
            yield 'F11', 'Navigate · Esc returns · /sidebar hide collapses'
            yield 'Ctrl+G', 'Pin selected files, apps, windows or results'
            yield '/context', 'Manage pins, compare or summarize'
            yield '/today', 'Calendar, tasks, mail and focus'
            yield '/inbox', 'Read notifications · /inbox missed for quiet time'
            yield '/favorites', 'Change the F2–F6 commands'
            yield 'Ctrl+E', 'Fold or expand the last visible result at an empty prompt'
            yield '/selection', 'Review selected content after Super+F12'
            yield '/models', 'Manage local models and Local Only'
            yield '/automate', 'Build and test an automation'
            yield '/tour', 'Learn with fictional data · /demo to explore'
            yield '/themes', 'Preview and choose a theme'
            yield '', 'Workspaces and files'
            yield '/desk', 'Save or restore a workspace'
            yield '/activity', 'Review recent changes and undo'
            yield '/files', 'Browse files and folders'
        yield '', 'Tabs and panes'
        yield 'F7 / F8', 'New tab / Next tab'
        yield 'F9 / F10', 'Split or switch pane / Zoom pane'
        yield 'F12', 'Close current pane or tab'
        yield '', 'Editing'
        yield 'Tab', 'Complete the selected item'
        yield '↑ ↓', 'Move through suggestions'
        yield '→', 'Accept suggested text at the end'
        yield 'Shift+Return', 'Insert a new line'
        yield 'Ctrl+N', 'Also insert a new line'
        yield 'Ctrl+A / E', 'Move to the start or end'
        if not view.chat:
            yield 'Ctrl+← / →', 'Move by word'
            yield 'Ctrl+W', 'Delete the previous word'
            yield 'Ctrl+K', 'Delete to the end of the line'
            yield 'Ctrl+Y', 'Restore deleted text'
            yield 'Ctrl+_', 'Undo an edit'
            yield 'Alt+.', 'Insert the last argument from history'
        yield 'Ctrl+U', 'Clear the draft'
        yield 'PgUp / PgDn', 'Scroll output'
        yield 'Esc', 'Dismiss suggestions or back out'

    def key(self, key):
        if key in (curses.KEY_F1, '\x1b', '\x03', '\x04', '\n', '\r', curses.KEY_ENTER):
            return 'back'
        if key == curses.KEY_MOUSE:
            button = curses.getmouse()[4]
            if button & curses.BUTTON4_PRESSED:
                key = curses.KEY_UP
            elif button & curses.BUTTON5_PRESSED:
                key = curses.KEY_DOWN
        if key == curses.KEY_HOME:
            self.offset = 0
        elif key == curses.KEY_END:
            self.offset = self.last
        else:
            self.offset += {curses.KEY_UP: -1, curses.KEY_DOWN: 1,
                            curses.KEY_PPAGE: -self.page, curses.KEY_NPAGE: self.page}.get(key, 0)

    def draw(self, view, put, h, w, age=None):
        put(0, 2, 'Keyboard shortcuts', 'title')
        put(1, 1, '─' * (w-3), 'rule')
        rows = []
        for key, label in self.rows:
            if not key:
                rows.append([(2, label, 'title')])
                continue
            rows.append([(3, key, 'accent')])
            x = 17 if w >= 49 else 5
            for i, line in enumerate(wrap(label, w-x-2)):
                if i or w < 49:
                    rows.append([])
                rows[-1].append((x, line, 'text'))
        self.page = h-4
        self.last = max(0, len(rows)-self.page)
        self.offset = min(max(0, self.offset), self.last)
        if w >= 38:
            end = min(self.offset+self.page, len(rows))
            count = f'{self.offset+1}–{end} / {len(rows)}'
            put(0, w-len(count)-2, count, 'muted')
        for y, row in enumerate(rows[self.offset:self.offset+self.page], 2):
            for x, line, style in row:
                put(y, x, line, style)
        view.palette.rail(put, h-2, w, age)
        hint = '↑↓ Move   PgUp/PgDn Scroll   Esc Back' if w >= 42 else '↑↓ Scroll   Esc Back'
        put(h-1, 2, hint, 'accent')
        view.screen.move(h-1, 1)
        view.screen.refresh()


class Console:
    def __init__(self, screen, *, sample=None):
        self.demo_only = bool(sample)
        self.screen = screen
        self.quicklook = self.workspace = None
        self.private_check = 0
        self.masked = False
        self.prompt_active = False
        self.footer_keys = {}
        self.output = console_transcript.Output()
        self.rows = self.output.rows
        self.sessions = Sessions()
        self.last = self.last_result = None
        self.panel = self.picker = self.project_root = self.browser = None
        self.sidebar = console_sidebar.Sidebar()
        self.summoned = not self.demo_only and os.getenv('LUMEN_SUMMON') == '1'
        self.navigation = console_navigation.Trail()
        self.matches = self.file_context = None
        self.remotes = None
        self.dashboard = self.search = self.diagnosis = None
        self.hide_suggestions = self.check_sharing = False
        self.options = []
        self.actions = []
        self.record = ''
        self.steps = []
        self.live = self.stream = self.trigger = None
        self.chat = None
        self.shortcuts = self.image_view = self.results = self.compare = None
        self.library = self.preferences = None
        self.prefs = prefs.defaults() if self.demo_only else prefs.load()
        self.pending = None
        self.planner = None
        self.plan_undo = []
        self.activity = []
        self.offset = 0
        self.set_line('')
        self.palette = Palette(self.prefs['theme'])
        self.sweep = Light(self.palette.rich)
        self.focus = Light(self.palette.rich, travel=.18)
        self.highlight = None
        if sample:
            self.panel = console_demo.Demo(self, [], tour=sample == 'tour')
        else:
            self.status()
        self.sweep.trigger()

    @property
    def in_demo(self):
        return isinstance(self.panel, console_demo.Demo)

    @property
    def history(self):
        return [] if self.hide_suggestions else self.sessions.recent

    @property
    def message(self):
        return self.chat is not None or self.line.removeprefix('/').startswith('ask ')

    def status(self, state=None):
        try:
            if state is None:
                state = execute(['status'])
            self.palette.adapt(state.get('appearance'), state.get('accent'))
            self.context = state['lines'][0]
            if state['dnd']:
                self.context += ' · Quiet'
            self.session = 'Personal' if state['personal'] else 'Preview'
        except ERRORS:
            self.context = 'Local tools · /doctor'
            self.session = 'Offline'
            state = {}
        self.completion_privacy(state)
        if not self.rows and not self.dashboard:
            self.home_summary = []
            if state.get('sharing') is False:
                console_home.cache_summary(self, state)
        # Apply local choices even when the desktop is unavailable.
        enabled = (self.palette.rich and not state.get('reduced_motion', False)
                   and self.prefs['motion'] == 'system')
        for effect in (self.sweep, self.focus):
            effect.enabled = enabled
            if not enabled:
                effect.start = None

    def completion_privacy(self, state):
        # Standalone local tools work offline. Once attached to a desktop,
        # losing its privacy signal must never unhide personal suggestions.
        self.sidebar.update(state)
        if (self.summoned and state.get('sharing') is False
                and not (state.get('locked') or state.get('redacted') or state.get('protected'))):
            try:
                self.sidebar.origin = clean(rpc(['_summon_target']).get('app', ''))[:48]
            except ERRORS:
                self.sidebar.origin = ''
        self.check_sharing |= 'sharing' in state
        self.check_at = time.monotonic() + 1
        hidden = (self.check_sharing and state.get('sharing') is not False
                  or state.get('locked') or state.get('redacted') or state.get('protected'))
        if bool(hidden) != self.hide_suggestions:
            self.cache.clear()
            self.corrections = []
            self.options = []
            self.ghost = self.history_ghost = ''
            self.selected = 0
            self.navigated = False
            if self.recall:
                self.restore_draft()
        self.hide_suggestions = bool(hidden)
        if hidden:
            self.forget_context()

    def forget_context(self):
        console_pins.clear(self)
        self.navigation.clear()
        if hasattr(self, 'find_recent'):
            self.find_recent.clear()
        self.matches = self.file_context = None

    def refresh_completion_privacy(self):
        if self.check_sharing and time.monotonic() >= self.check_at:
            try:
                state = execute(['status'])
            except ERRORS:
                state = {}
            self.completion_privacy(state)

    def open_chat(self, target):
        self.chat = Chat(target, self.prefs['preferred'])
        self.chat.handoff = False
        self.offset = 0
        self.sweep.trigger()
        self.sessions.remember_thread(self.chat.id)

    def file_prompt(self, path=''):
        chat = self.chat
        if chat.attachment:
            chat.attachment = None
            chat.note = ''
            return
        if chat.state['running'] or chat.state['problem']:
            raise ValueError('Choose an idle Safe Mode chat to attach a file.')
        chat.image_mode = False
        chat.path_draft = self.line, self.pos
        chat.note = ''
        self.set_line(path)
        self.offset = 0

    def file_key(self, key):
        chat = self.chat
        if key in ('\n', '\r', curses.KEY_ENTER):
            path = console_attachments.dropped_path(self.line) or self.line
            chat.attachment = console_attachments.review(path, image=chat.image_mode)
        elif key == '\t':
            if not chat.state.get('vision'):
                raise ValueError('This agent accepts text only. Use local OCR or choose another agent.')
            chat.image_mode = not chat.image_mode
            chat.note = ''
            return
        elif key not in ('\x1b', '\x03'):
            if key != '\x0e':
                self.edit(key)
            return
        draft, pos = chat.path_draft
        chat.path_draft = None
        chat.note = ''
        self.set_line(draft)
        self.pos = pos
        self.sweep.trigger()

    @property
    def command_prompt(self):
        return not (self.chat or self.planner or self.browsing or self.search is not None)

    def set_line(self, text, *, editing=False):
        if editing and self.command_prompt:
            if text != self.line:
                self.edits.remember(self.line, self.pos)
        else:
            self.edits = console_edit.PromptEdits()
        self.line = text
        self.corrections = []
        self.ghost = self.history_ghost = ''
        self.search = None
        self.pos = len(text)
        self.recall = None
        self.selected = 0
        self.navigated = False
        self.browsing = False
        self.cache = {}
        self.dismissed = False

    def recall_command(self, delta):
        history = self.history
        if self.recall is None:
            if not history or delta >= 0:
                return
            self.recall = (self.line, self.pos)
            self.history_index = len(history)
        index = max(0, self.history_index + delta)
        if index >= len(history):
            self.restore_draft()
        elif index != self.history_index:
            self.history_index = index
            self.edits = console_edit.PromptEdits()
            self.line = history[index]
            self.pos = len(self.line)
            # A recalled command is complete, even if its last argument
            # matches a suggestion. Enter submits exactly what is shown.
            self.dismissed = True
            self.navigated = False
            self.ghost = self.history_ghost = ''

    def restore_draft(self):
        line, pos = self.recall
        self.set_line(line)
        self.pos = pos

    def suggest(self):
        if self.corrections:
            return self.corrections
        if self.chat and self.chat.path_draft is not None:
            return []
        if self.search is not None:
            recent = dict.fromkeys(reversed(self.history), ('', 'Recall'))
            return matches(recent, self.line)
        if self.dismissed or not self.line or self.pos != len(self.line):
            return []
        try:
            prefix, part = composer.split(self.line, self.message)
            head = prefix.removeprefix('/').strip()
            if not prefix:
                part = part.removeprefix('/')
            if self.message:
                if not part.startswith('@'):
                    return []
                kind, sep, query = part.partition(':')
                if not sep:
                    return matches(console_refs.KINDS, part)
                kind += sep
                if self.hide_suggestions:
                    return []
                if kind not in self.cache:
                    self.cache[kind] = console_refs.message(kind, rpc)
                return matches(self.cache[kind], query)
            if '\n' in self.line:
                return []
            reference = part.startswith('@')
            if reference and not head:
                return matches(console_refs.SHORTCUTS, part)
            words = shlex.split(head)
            if self.hide_suggestions:
                # Only public vocabulary. Even a local provider can expose
                # personal names, directories, saved sessions or templates.
                if not words:
                    public = HELP | INTERACTIVE
                elif len(words) == 1:
                    public = CHOICES.get(words[0], ())
                else:
                    return []
                return [] if part in public else matches(public, part)
            paths = composer.path_choices(words, part, self.cache)
            if paths is not None:
                return paths
            key = head, reference
            if key not in self.cache:
                if head == 'record' and self.record:
                    self.cache[key] = ('stop', 'cancel')
                elif head in ('pin remove', 'bookmark remove'):
                    saved = self.sessions.pins if head == 'pin remove' else self.sessions.bookmarks
                    self.cache[key] = {str(i): ('', label) for i, label in enumerate(saved, 1)}
                else:
                    self.cache[key] = candidates(words, interactive=True, reference=reference)
                self.cache['frequency', key] = composer.frequencies(self.history, words)
            # Keep the unfiltered / menu in its familiar catalog order.
            frequency = self.cache['frequency', key] if words or part else None
            choices = matches(self.cache[key], part.removeprefix('@'), frequency)
            if part and any(w == part for w, _ in choices):
                return []
            return choices
        except ERRORS:
            return []

    def append(self, lines, style='text'):
        self.rows.extend((style, clean(part)) for line in lines
                         for part in str(line).splitlines() or [''])
        self.output.trim()
        self.offset = 0
        if not self.live and not self.pending:
            self.sweep.trigger()

    def draw(self):
        screen = self.screen
        h, w = screen.getmaxyx()
        screen.erase()
        self.picks = {}
        self.footer_keys = {}
        self.options = []
        self.prompt_active = self.hourly = False
        palette = self.palette
        reviewing = self.chat.review if self.chat else self.pending
        if reviewing or self.live:
            self.sweep.start = None
        age = self.sweep.sample(time.monotonic())

        def put(y, x, value, style='text'):
            if 0 <= y < h and 0 <= x < w-1:
                if isinstance(style, tuple):
                    from console_image_view import cell
                    value, attr = cell(palette, style, value)
                else:
                    attr = palette.styles[style] if isinstance(style, str) else style
                screen.addstr(y, x, clip(clean(value), w-x-1), attr)

        if self.masked and self.sensitive():
            self.focus.start = None
            put(1, 1, 'Hidden · Check screen sharing and desktop access.', 'warning')
            put(3, 1, 'F7 New tab', 'accent')
            screen.refresh()
            return
        if isinstance(self.panel, Ambient) and not self.shortcuts:
            self.compact = False
            self.panel.draw(self, put, h, w)
            return
        w = self.sidebar.draw(self, put, h, w, age)
        if not w:
            self.compact = False
            screen.move(0, 1)
            screen.refresh()
            return
        overlay = self.quicklook or self.picker or (self.panel if not self.chat else None) or self.remotes or self.image_view or self.results or (self.compare if not self.chat else None)
        panel = self.browser or overlay or self.planner or self.dashboard or self.preferences or (self.library and not self.chat)
        self.compact = h < (12 if panel else 7) or w < 24
        if self.compact:
            self.focus.start = None
            put(0, 0, 'Enlarge · Esc Back' if panel or self.shortcuts else 'Enlarge · Ctrl+D exits')
            screen.refresh()
            return
        if self.quicklook:
            self.quicklook.draw(self, put, h, w, age)
            return
        if self.shortcuts:
            self.focus.start = None
            self.shortcuts.draw(self, put, h, w, age)
            return
        if self.browser:
            owner = self.list_owner()
            spec = owner.collection() if owner else None
            if spec is not None:
                self.browser.update(spec)
                self.browser.draw(self, put, h, w, age)
                return
            self.browser = None
        if overlay:
            self.focus.start = None
            overlay.draw(self, put, h, w, age)
            return
        if self.preferences or (self.library and not self.chat):
            self.focus.start = None
            if self.preferences:
                self.preferences.draw(self, put, h, w, age)
            else:
                self.library.draw(self, put, h, w, wrap, clip, width, age)
            return
        if self.planner:
            self.focus.start = None
            if not self.planner.running and self.planner.phase not in ('done', 'undone'):
                age = self.sweep.start = None
            self.planner.draw(self, put, h, w, wrap, clip, width, age)
            return
        if self.dashboard:
            self.sweep.start = self.focus.start = None
            self.dashboard.draw(self, put, h, w, wrap, clip, width)
            return
        context = 'Chat   /   ' + self.chat.state['title'] if self.chat else self.context
        if os.getenv('SSH_CONNECTION'):
            context = f'SSH · {socket.gethostname()}   /   {context}'
        if self.sidebar.origin and not self.chat:
            context = self.sidebar.origin + ' · /selection   /   ' + context
        label = f'lumen   /   {context}'
        state = f'REC  {self.record} · {len(self.steps)}' if self.record else self.session
        if self.sessions.name and not self.record:
            state = 'Saving · ' + self.sessions.name
        if not self.record and (queue := console_queue.status(self)):
            state = queue
        if self.record or self.sessions.name or console_queue.busy(self):
            state = clip(state, w-11)
            label = clip(label, max(5, w-width(state)-6))
        put(0, 2, label, 'muted')
        for x, letter in enumerate('lumen'):
            put(0, x+2, letter, palette.ink(x/4))
        if width(label) + width(state) + 5 < w:
            put(0, w-width(state)-4, '●', 'warning' if self.record else
                'muted' if self.session == 'Offline' else 'good')
            put(0, w-width(state)-2, state, 'warning' if self.record else 'muted')
        if not (self.line or reviewing or self.chat or self.live or self.browsing):
            if self.sidebar.origin and '/selection' in label and self.sidebar.available(self):
                left = width(label.partition('/selection')[0])+2
                put(0, left, '/selection', 'accent')
                for col in range(left, left+10):
                    self.footer_keys[col, 0] = '/selection'
            x = width(label) + 4
            if self.sidebar.left is None and self.sidebar.available(self) and x+14 < w-width(state)-5:
                put(0, x, 'F11 Navigate', 'accent')
                for col in range(x, x+12):
                    self.footer_keys[col, 0] = curses.KEY_F11
                x += 14
            for stack, arrow, key in ((self.navigation.past, '‹', console_edit.BACK),
                                      (self.navigation.future, '›', console_edit.FORWARD)):
                if stack:
                    title = arrow + ' ' + stack[-1].name
                    if x + width(title) < w-width(state)-5:
                        put(0, x, title, 'accent')
                        for col in range(x, x + width(title)):
                            self.footer_keys[col, 0] = key
                        x += width(title) + 2
        put(1, 1, '─' * (w-3), 'rule')
        if self.chat and not reviewing and self.chat.state['running']:
            palette.stream(put, w, self.chat.next_tick, self.sweep.enabled and not self.offset)
        if not reviewing and not self.live:
            self.prompt_active = not self.chat and not self.browsing
            self.options = self.actions if self.browsing else self.suggest()
        # A completion must be visible whenever Return or Tab can choose it.
        count = min(6, len(self.options), max(1, h-9))
        draft, cy, cx = composer.layout(self.line, self.pos, w-7, min(5, max(1, h-6-count)))
        if reviewing or self.live:
            draft, cy = [''], 0
        top = h-3-count-len(draft)
        highlight = None
        if count:
            self.selected %= len(self.options)
            highlight = self.options[self.selected][0]
        if highlight != self.highlight:
            self.highlight = highlight
            if highlight:
                self.focus.trigger()
            else:
                self.focus.start = None
        focus = self.focus.sample(time.monotonic())
        if not self.chat and not self.rows:
            columns = w >= WIDE_COLUMNS and top >= 18
            start = 3
            if top >= 14:
                art = palette.banner_rows(w, top)
                palette.banner(put, 4, w, age, art)
                self.hourly = palette.rich
                start = art+4
            shortcuts = ('windows', 'doctor', 'scene', 'chat', 'jobs', 'dev',
                         'compare', 'team', 'preferences', 'diagnose')
            if (not self.record and not self.pending and self.session != 'Offline'
                    and console_home.draw_summary(self, put, start, top-start-2, w)):
                shortcuts = ()
            for i, cmd in enumerate(shortcuts):
                y = start + (i - i%2 if columns else i)
                if y >= top:
                    break
                x = w-PICTURE_WIDTH-4 if columns and i%2 else 4
                put(y, x, '/' + cmd, palette.ink((i//2 + 5*(i%2))/9))
                if w >= 38:
                    put(y, x+14, (HELP | INTERACTIVE)[cmd][1])
                elif w >= 26:
                    put(y, x+14, '→', 'muted')
                self.picks.setdefault(y, []).append((x, '/' + cmd))
        elif not (self.chat or reviewing or self.live):
            self.output.draw(self, put, top, w, age)
        else:
            lines = []
            source = self.chat.rows(motion=self.sweep.enabled, cells=w-6) if self.chat else self.rows
            for style, line in source:
                if isinstance(style, tuple):
                    lines.append((style, line))
                else:
                    lines.extend((style, part) for part in wrap(line, w-6, bool(reviewing)))
            space = top-2
            if self.chat and reviewing and reviewing[1][1] in ('menu', 'picker'):
                # Follow either picker on selection or resize, then let Page Up
                # and the wheel scroll freely through a wrapped choice.
                menu = reviewing[1][1] == 'menu'
                picker = self.chat.menu if menu else self.chat
                focus_row = (id(picker.items if menu else picker.options), picker.index, h, w)
                if getattr(self, 'menu_focus', None) != focus_row:
                    selected = f'item-{picker.index}'
                    first = next(i for i, (style, _) in enumerate(lines) if style == selected)
                    self.offset = max(0, len(lines)-space-first)
                    self.menu_focus = focus_row
            else:
                self.menu_focus = None
            self.offset = max(0, min(self.offset, len(lines)-space))
            end = len(lines)-self.offset
            for i, (style, line) in enumerate(lines[max(0, end-space):end]):
                if isinstance(style, str) and style.startswith('item-'):
                    index = int(style[5:])
                    self.picks[i+2] = ('menu' if menu else 'picker', index)
                    selected = picker.index == index
                    if selected:
                        put(i+2, 2, '▌', 'accent')
                        put(i+2, 3, ' ' * (w-5), 'chosen')
                    put(i+2, 4, line, 'chosen' if selected else 'text')
                elif isinstance(style, tuple):
                    x = 4
                    for role, part in style:
                        put(i+2, x, part, role)
                        x += width(part)
                elif style == 'accent' and line.startswith('❯ '):
                    put(i+2, 2, '❯', 'title')
                    put(i+2, 4, line[2:], 'accent')
                else:
                    put(i+2, 4, line, style)

        palette.rail(put, top, w, age, reviewing)
        if self.prompt_active and (pins := console_pins.hint(self)):
            label = clip(' ' + pins + ' ', w-4)
            put(top, 2, label, 'accent')
            if self.sidebar.available(self):
                for col in range(2, 2+width(label)):
                    self.footer_keys[col, top] = '/context'
        hint = ' / commands   Ctrl+P palette   Ctrl+O files   Ctrl+R Search   Shift+Return new line   Ctrl+D exit'
        if not self.line and self.actions:
            hint = f' Tab actions   {self.actions[0][0]}   ·   Ctrl+R Search   Ctrl+D exit'
        if self.history and not self.chat and not self.line:
            hint = ' ↑ History  ' + hint
        if self.diagnosis and not self.line:
            hint = ' Return  Inspect proposed fix   Esc  Dismiss   PgUp  Scroll'
        cursor = 4
        self.ghost = self.history_ghost = ''
        if reviewing:
            prompt = self.chat.review_prompt() if self.chat else ' y  ' + reviewing[0] + '     Esc  Cancel'
            if self.chat and width(prompt) > w-4:
                action = reviewing[1][1]
                if action == 'answer':
                    prompt = 'y Allow once  n Deny'
                elif action in ('picker', 'menu'):
                    prompt = '↑↓ Move  Enter Pick'
            put(top+1, 2, prompt, 'warning')
            cursor = 1
            hint = ' PgUp/PgDn  Review   Esc  Cancel' if w >= 36 else ' PgUp/PgDn  Esc Back'
        elif self.live:
            label = f'Armed · {self.plan["name"]} · {self.live}' if self.trigger else 'Watching ' + self.live
            put(top+1, 2, '●  ' + label, 'accent')
            cursor = 1
            hint = ' Esc  Disarm workflow' if self.trigger else ' Esc  Stop watching'
        else:
            cursor += cx
            placeholder = 'Message Assistant · @ to reference' if self.chat else 'Describe a task · / commands · @ targets'
            if self.matches and not self.chat:
                placeholder = self.matches.hint
            elif self.file_context and not self.chat:
                placeholder = ('Folder ready · Try “Compress that folder”' if self.file_context.folder
                               else f'{len(self.file_context.items)} selected · Try “Move them into a new folder called Screenshots”')
            if self.chat and self.chat.path_draft is not None:
                placeholder = 'Path to a document or screenshot'
            if self.browsing:
                placeholder = 'Type to filter actions'
            if self.search is not None:
                placeholder = 'Search command history'
            elif (not self.message and not self.browsing and not self.dismissed
                  and not self.navigated and self.pos == len(self.line)):
                self.history_ghost = composer.history_suffix(self.history, self.line)
                self.ghost = self.history_ghost
            if not self.ghost and self.search is None and count and self.line and not self.browsing and not self.corrections:
                full = composer.completion(self.line, highlight, self.message)
                if full.startswith(self.line):
                    self.ghost = full[len(self.line):]
            composer.paint(put, top+1, draft, placeholder, self.ghost, self.search is not None)
            if count:
                first = max(0, self.selected-count+1)
                for i, (word, desc) in enumerate(self.options[first:first+count]):
                    y = top+len(draft)+1+i
                    col = max(30 if self.browsing else 18, width(word)+2)
                    if i+first == self.selected:
                        row = '› ' + word + ' ' * (col-width(word)) + desc
                        selected = clip(row, w-4)
                        put(y, 2, selected + ' ' * (w-4-width(selected)),
                            palette.selection(glow(focus, 0)))
                        put(y, 1, '▌', palette.ink(i/6, glow(focus, .18)))
                    else:
                        put(y, 4, word, 'accent')
                        put(y, 4+col, desc, 'muted')
                    self.picks[y] = i+first
                hint = f' ↑↓ choose   Tab complete   Esc dismiss     {self.selected+1}/{len(self.options)}'
                if self.browsing:
                    hint = ' ↑↓ Move   Enter Choose   → Actions   Type to filter   Tab Edit   Esc Back'
                elif self.ghost.strip():
                    hint = ' → accept  ' + hint
            elif self.line:
                key = self.line.split(' ')[0].removeprefix('/')
                if key in HELP or key in INTERACTIVE:
                    usage, desc = (HELP | INTERACTIVE)[key]
                    hint = f' /{key} {usage}   {desc}'
                if self.history_ghost:
                    hint = ' → accept   Esc dismiss   ' + hint
        hint, guide = self._footer(hint, w, count, reviewing)
        if guide:
            put(h-1, w-9, 'F1 Help', 'accent')
            self.picks[h-1] = ('help', w-9)
        if self.sidebar.available(self):
            console_sidebar.draw_bar(self, put, h-2, w)
        else:
            put(h-2, 1, '─' * (w-3), 'rule')
        put(h-1, 1, hint, 'muted')
        if hint.startswith((' ↑ ', ' Return ', ' Ctrl+', ' / commands', ' Tab actions', ' ↑↓', ' Esc ')):
            for key in ('Return', 'Shift+Return', 'Ctrl+O', 'Ctrl+X', 'Ctrl+R', 'Ctrl+K', 'Ctrl+T', 'Ctrl+P', 'Ctrl+G', 'Ctrl+Y', 'Ctrl+V',
                        '/', 'Tab', '↑', 'PgUp', 'Ctrl+D', '↑↓', 'Esc'):
                x = hint.find(' ' + key + ' ')
                if x >= 0:
                    put(h-1, x+2, key, 'accent')
        # Only expose navigation and draft editing through footer clicks.
        if not reviewing and not self.live and not self.chat:
            for label, code in (('Ctrl+P', '\x10'), ('Ctrl+O', '\x0f'), ('Ctrl+R', '\x12'),
                                ('Tab', '\t'), ('↑ History', curses.KEY_UP), ('/ commands', '/')):
                begin = hint.find(' ' + label + ' ')
                if begin >= 0:
                    left = 2 + width(hint[:begin])
                    for col in range(left, min(w-1, left+width(label))):
                        self.footer_keys[col, h-1] = code
        screen.move(top+1+cy, min(w-2, cursor))
        screen.refresh()

    def _footer(self, hint, w, count, reviewing):
        """Keep whole shortcuts visible. Reviews and file prompts own their keys."""
        if self.corrections and count:
            hint = ' ↑↓ choose   Enter/Tab edit   Esc dismiss'
            return (hint if width(hint) <= w-3 else ' ↑↓ Enter/Tab edit Esc'), False
        if self.chat and self.chat.path_draft is not None:
            if w >= 80:
                mode = 'Image' if self.chat.image_mode else 'Text'
                switch = '   Tab Switch' if self.chat.state.get('vision') else ''
                return f' {mode} mode   Ctrl+O Browse{switch}   Return Read locally   Esc Back', False
            mode = 'Image' if self.chat.image_mode else 'Text'
            if self.chat.state.get('vision'):
                return (f' {mode} mode   Tab Switch   Return Read locally   Esc Back' if w >= 58
                        else f' {mode}  Tab Swap  Esc'), False
            return (f' {mode}   Enter Read   Esc Back' if w >= 32 else f' {mode}  Enter  Esc'), False
        if reviewing or self.live:
            if self.chat:
                full = self.chat.hint()
                if width(full) <= w-3:
                    hint = full
                elif reviewing[1][1] == 'send' and self.chat.attachment and self.chat.attachment['kind'] == 'image':
                    hint = ' i Preview  Esc Back'
            return hint, False
        if self.recall and not count:
            hint = f' ↑↓ History {self.history_index+1}/{len(self.history)}   Enter Submit   Esc Back'
        if self.search is not None:
            hint = ' ↑↓ select   Return recall   Esc back' if count else ' No matches  Esc Back'
        if count and width(hint) > w-3:
            hint = ' ↑↓  Tab Pick  Esc'
        elif self.chat and not count:
            hint = self.chat.hint() if w >= 36 else ' Ctrl+K  Esc'
        if not count and not self.diagnosis and self.search is None:
            reserve = 11 if self.chat or not self.line else 3
            while width(hint) > w-reserve and '   ' in hint:
                hint = hint.rsplit('   ', 1)[0]
        return hint, width(hint)+11 <= w

    def complete(self, index):
        word = self.options[index][0]
        if self.corrections:
            self.set_line(console_recovery.replace_command(self.line, word), editing=True)
            self.dismissed = True
        elif self.search is not None:
            self.set_line(word)
            self.dismissed = True
        elif self.browsing:
            self.set_line(word + ' ')
        else:
            if self.message and word in console_context.CHOICES:
                word = console_context.summary(word, rpc)
            line = composer.completion(self.line, word, self.message)
            if len(line) > 4096:
                raise ValueError('Shorten the draft before inserting this item.')
            self.set_line(line, editing=True)
        self.sweep.trigger()

    def insert_message(self, text):
        prefix, tail = self.line[:self.pos], self.line[self.pos:]
        if prefix and not prefix[-1].isspace():
            prefix += ' '
        prefix += text + ' '
        if len(prefix + tail) > 4096:
            raise ValueError('Shorten the draft before inserting this item.')
        self.set_line(prefix + tail)
        self.pos = len(prefix)
        self.sweep.trigger()

    def external(self, command, cwd=None, task=None):
        curses.def_prog_mode()
        redisplay = False
        try:
            paste(False)
            curses.endwin()
            code = subprocess.call(command, cwd=cwd)
            if task in ('local-packages', 'packages'):
                console_activity.build(self, task, code)
            redisplay = True
            input('Press Return to return to lumen…')
        finally:
            curses.reset_prog_mode()
            paste(True)
            self.screen.clearok(True)
            if not redisplay:
                self.append(['Interrupted. Check the operation before retrying.'], 'error')
        self.append([f'Process exited with status {code}'], 'error' if code else 'text')

    def recording(self, args):
        if len(args) != 1:
            raise ValueError('Use /record NAME, /record stop or /record cancel.')
        name = args[0]
        if name in ('cancel', 'stop'):
            if not self.record:
                raise ValueError('No workflow is being recorded.')
            if name == 'stop':
                workflows.save(self.record, self.steps)
                self.append([f'Saved {self.record}. Review it with /run {shlex.quote(self.record)}.'])
            else:
                self.append(['Recording discarded. Completed actions remain in effect.'])
            self.record, self.steps = '', []
        else:
            if self.record or workflows.location(name).exists():
                raise ValueError('Already recording or that name is taken.')
            self.record = name
            self.append(['Recording supported app, theme, audio, settings and workspace actions.',
                         'Actions take effect now. Use /record stop to save or /record cancel to discard.'])

    def session_result(self, data, previous):
        if previous != self.sessions.name:
            self.output.clear()
            self.last = self.last_result = None
            self.plan_undo = []
            self.activity = []
            self.forget_context()
        self.append(data['lines'])
        self.actions = data['actions']
        if data.get('confirm'):
            self.pending = (data['confirm'], lambda: self.session_result(data['apply'](), previous))

    def result(self, argv, data):
        console_activity.record(self, argv, data)
        self.last = argv if safe_command(argv) else None
        self.last_result = snapshot(self.last, data)
        self.append(data['lines'])
        if not self.pending:
            self.output.finish(argv, data)
        self.actions = [(command, label) for command, label in actions(data) if command.isprintable()]
        if argv == ['status'] and not data.get('redacted'):
            self.actions.extend([('/jobs', 'Live activities'), ('/network', 'Connection details'),
                                 ('/audio', 'Sound controls'), ('/power', 'Battery and Keep Awake'),
                                 ('/windows', 'Workspace layout')])
        if argv == ['doctor']:
            self.actions.extend(('/doctor ' + topic, 'Inspect service') for topic in CHOICES['doctor'])

    def refresh_dashboard(self):
        self.dashboard.refresh()
        if self.dashboard.data.get('redacted'):
            self.dashboard.remembered_filter = False
            self.browser = None
            self.forget_context()
        if self.dashboard.topic in ('apps', 'workspace') and not self.browser:
            if spec := self.dashboard.collection():
                self.browser = lists.Browser(spec, root=True)
        self.status(self.dashboard.status)
        self.next_tick = time.monotonic() + 1

    def dashboard_key(self, key, browser=None):
        panel = self.dashboard
        if key == curses.KEY_LEFT and panel.monitor:
            key = '\x1b'
        if key == '\x1b' and panel.monitor:
            console_followup.remember_results(self, panel)
            if panel.back():
                return
        command = None
        if key not in lists.BACK:
            panel.remembered_filter = False
        if key not in ('\x1b', '\x03', '\x04', '\t', '/', '@', '\x12'):
            command = panel.key(key)
            if isinstance(command, lists.Browser):
                self.browser = command
                return
            if not command:
                return
        if not browser and not getattr(panel, 'remembered_filter', False):
            self.navigation.remember(self)
        if panel.topic in ('apps', 'windows') and not getattr(panel, 'remembered_filter', False):
            console_followup.remember_results(self, panel, browser)
        self.dashboard = None
        if not panel.data.get('redacted'):
            data = panel.data
            if panel.topic in ('apps', 'windows', 'workspace'):
                data = dict(data, lines=[f'{len(panel.items)} results'])
            self.result([panel.topic], data)
        if key == '\x04':
            return self.key(key)
        if key == '\t' and self.actions:
            self.browsing = True
        elif key == '\x12':
            self.key(key)
        elif key in ('/', '@'):
            self.set_line(key)
        elif command:
            self.set_line(command)
            if panel.topic != 'power':
                self.submit()

    def troubleshoot(self, question):
        if self.record:
            raise ValueError('Finish recording before opening diagnostics.')
        self.panel = console_troubleshoot.Troubleshoot(self, question, execute)
        self.last = self.last_result = None
        self.set_line('')
        self.actions = []
        self.sweep.trigger()

    def investigate(self, question):
        if console_troubleshoot.guided(question):
            self.troubleshoot(question)
            return
        report = console_diagnose.diagnose(question, execute)
        self.set_line('')
        self.actions = []
        self.output.begin('Local diagnosis')
        self.append(['', '❯ Local diagnosis'], 'accent')
        self.append(report['lines'])
        if report['steps']:
            self.diagnosis = report
            self.append(['Return to inspect the suggested fix. Nothing has changed.'], 'muted')

    def perform(self, argv):
        data = execute(argv, interactive=True)
        if argv[0] == 'dev' and 'exec' in data:
            label = 'Start APT upgrade' if data['task'] == 'upgrade-local' else 'Run checkout'
            self.pending = (label, lambda: self.external(data['exec'], data['checkout'], data['task']))
        elif argv[0] == 'capture' and len(argv) > 1:
            self.external(data['capture'])
            return
        elif argv[0] == 'run' and len(argv) == 2:
            self.pending = ('Run workflow', lambda: self.append(workflows.apply(data['steps'], execute)['lines']))
        self.result(argv, data)
        if self.record and workflows.recordable(argv):
            self.steps.append(argv)
            self.append([f'✓ Recorded step {len(self.steps)}'], 'muted')

    def plan_chat(self, request):
        if not self.private_desktop():
            raise ValueError('Check screen sharing and desktop access before drafting.')
        self.set_line(request)
        self.open_chat('new')
        self.chat.handoff = True
        self.review_request()

    def review_request(self):
        chat = self.chat
        if chat.state['mode'] != 'safe':
            raise ValueError('Use a Safe Mode conversation for a desktop plan.')
        if not self.private_desktop():
            raise ValueError('Check screen sharing and desktop access before drafting.')
        chat.planning = True
        chat.preview(plans.prompt(self.line.strip()), plan=True)

    def propose(self, commands, source='On this device', *, private=False):
        if self.record:
            raise ValueError('Finish recording before making a plan.')
        proposal = plans.prepare(commands, rpc)
        self.planner = Planner(rpc, proposal, source=source, private=private)
        self.actions = []
        self.set_line('')

    def browse_results(self, argv):
        # Give explicit list queries keyboard focus. Keep other command output
        # in the transcript, with follow-up actions available through Tab.
        if not self.actions or self.pending or self.record or self.line:
            return
        if argv[0] in ('widgets', 'bluetooth', 'dev', 'settings', 'scene', 'workflow', 'run',
                       'schedule', 'recipe', 'commands', 'comparisons', 'pin', 'bookmark', 'session'):
            if argv[1:] == ['list'] or len(argv) == 1 and argv[0] not in ('pin', 'bookmark'):
                self.selected = 0
                self.browsing = True

    def submit(self):
        raw = self.line.strip()
        self.output.begin()
        self.diagnosis = None
        if console_pins.route(self, raw):
            return
        if console_selection_context.route(self, raw) or console_builder.route(self, raw):
            self.file_context = self.matches = None
            return
        if console_today.route(self, raw) or console_inbox.route(self, raw) or console_failures.route(self, raw):
            self.file_context = self.matches = None
            return
        if console_file_requests.route(self, raw):
            return
        self.file_context = None
        if console_find.route(self, raw) or console_followup.route(self, raw):
            return
        self.matches = None
        if raw.removeprefix('/').startswith('recipe save ') and '\n' in raw:
            first, *rest = raw.removeprefix('/').splitlines()
            fields = shlex.split(first)
            if len(fields) < 3:
                raise ValueError('Choose a recipe name on the first line.')
            step = fields[3:]
            head = shlex.join(step) if step and step[0].startswith('/') else ' '.join(step)
            template = '\n'.join([head, *rest])
            self.recipe(['save', fields[2], template])
            return
        if '\n' in raw and not self.message and not raw.removeprefix('/').startswith(('compare ', 'team ')):
            # Only a reviewed plan may contain several operations.
            rows = [line.strip() for line in raw.splitlines() if line.strip()]
            if raw.startswith('/plan '):
                rows[0] = rows[0][6:]
            if any(row.startswith('/') for row in rows):
                raise ValueError('Use one slash command at a time, or describe a plan in words.')
            self.propose(plans.parse('; '.join(rows)))
            return
        first = raw.partition(' ')[0]
        if first in ('diagnose', '/diagnose') and ' ' in raw:
            self.investigate(raw.partition(' ')[2])
            return
        if not raw.startswith('/') and first not in HELP and first not in INTERACTIVE and console_diagnose.matches(raw):
            self.investigate(raw)
            return
        if console_requests.route(self, raw):
            return
        # Keep slash commands explicit. In particular, a sentence beginning
        # with "open" must not accidentally launch apps before a review.
        if (raw and not raw.startswith('/') and first not in INTERACTIVE
                and (first not in HELP or first == 'open' or raw.startswith(('quiet for ', 'quiet mode'))
                     or (first == 'run' and 'workflow' in raw.casefold().split()))):
            self.propose(plans.parse(raw))
            return
        argv = parse(raw)
        if not argv:
            self.set_line('/')
            return
        surprises = {'/fireplace': 'hearth', '/campfire': 'campfire', '/letitsnow': 'christmas'}
        if raw in surprises:
            argv = ['ambient', surprises[raw]]
        if argv[0] in ('ambient', 'inbox', 'today', 'context', 'selection', 'models', 'ai', 'automate', 'demo', 'tour', 'find'):
            self.set_line('')
            return self._submit_command(raw, argv)
        if argv[0] in HELP or argv[0] in INTERACTIVE:
            self.output.begin('/' + argv[0])
        line = self.line
        try:
            result = self._submit_command(raw, argv)
        except ERRORS as exc:
            self.output.fail(argv)
            if not isinstance(exc, OSError) and console_recovery.offer(self, line, argv, exc):
                return
            raise
        if local_recall(argv):
            self.sessions.remember_local('/' + raw.removeprefix('/'))
        return result

    def _submit_command(self, raw, argv):
        verb, *args = argv
        if verb in ('back', 'forward'):
            if args or self.record:
                raise ValueError('Use /back or /forward outside a recording.')
            self.set_line('')
            return self.navigation.travel(self, verb == 'forward', execute)
        self.navigation.future.clear()
        if verb == 'sidebar':
            if self.record:
                raise ValueError('Finish recording before opening navigation.')
            self.set_line('')
            self.sidebar.configure(args)
            self.sweep.trigger()
            return
        if verb in ('tour', 'demo'):
            if self.record or args:
                raise ValueError(f'Use /{verb} without arguments outside a recording.')
            self.panel = console_demo.Demo(self, [], tour=verb == 'tour')
            self.sweep.trigger()
            return
        panels = {'ambient': Ambient, 'selection': console_selection_context.Selection, 'automate': console_builder.Builder,
                  'models': console_models.Models, 'ai': console_models.Models,
                  'center': console_center.Center, 'today': console_today.Today,
                  'inbox': console_inbox.Inbox, 'notes': console_notes.Notes, 'context': console_pins.Pins}
        if verb in panels or verb == 'dev' and (not args or args[0] in console_developer.TOOLS):
            if self.record:
                raise ValueError('Finish recording before opening this view.')
            if verb in panels:
                self.panel = panels[verb](self, args)
            elif args[:1] == ['failures']:
                self.panel = console_failures.Failures(self, args[1:])
            elif args[:1] == ['release']:
                self.panel = console_readiness.Readiness(self, args[1:])
            elif not args:
                self.panel = console_developer.Developer(self)
            elif args[0] == 'git':
                self.panel = console_git.Git(self, args[1:])
            elif args[0] == 'queue':
                self.panel = console_queue.Queue(self, args[1:])
            else:
                self.panel = console_delivery.Delivery(self, ['packages' if args[0] == 'debs' else 'ci', *args[1:]])
            self.actions = []
            self.last = self.last_result = None
            self.set_line('')
            self.sweep.trigger()
            return
        if verb == 'desk':
            return console_desk.open_desk(self, args)
        if verb == 'activity' or (verb == 'files' and (not args or args[0] == 'browse')):
            if self.record:
                raise ValueError('Finish recording before opening this view.')
            panel = console_activity.Activity if verb == 'activity' else console_explorer.Explorer
            self.panel = panel(self, args)
            self.last = self.last_result = None
            self.actions = []
            self.set_line('')
            self.sweep.trigger()
            return
        if (verb == 'doctor' and len(args) == 1 and args[0] in console_troubleshoot.TOPICS
                and (self.check_sharing or args[0] not in ('storage', 'updates'))):
            self.troubleshoot(args[0])
            self.sessions.remember(argv)
            return
        if verb in ('tabs', 'split', 'bg'):
            if self.workspace is None:
                self.workspace = console_tabs.Workspace(self)
            return self.workspace.command(self, verb, args)
        if (verb in PROJECT_COMMANDS or verb in ('home', 'health', 'board', 'find', 'transcript', 'layout', 'examples')
                or verb == 'vm' and verb in HELP):
            if self.record:
                raise ValueError('Finish recording before opening this view.')
            if verb == 'vm':
                from console_vm import Machines
                self.panel = Machines(self, args)
            elif verb == 'layout':
                from console_layout import Layout
                self.panel = Layout(self, args)
            elif verb == 'examples':
                from console_examples import Examples
                self.panel = Examples(self, args)
            elif verb == 'find':
                self.panel = Find(self, args)
            elif verb == 'transcript':
                self.panel = console_transcript.Transcript(self, args, execute)
            elif verb == 'home':
                self.panel = console_home.Home(self, args)
            elif verb == 'health':
                from console_health import Health
                self.panel = Health(self, args)
            elif verb == 'board':
                from console_board import Board
                self.panel = Board(self, args)
            else:
                from console_project import Project
                self.panel = Project(self, verb, args)
                if verb == 'project':
                    console_home.remember_project(self)
            self.last = self.last_result = None
            self.set_line('')
            self.sweep.trigger()
            return
        if verb in ('edit', 'schedule', 'remote'):
            if self.record:
                raise ValueError('Finish recording before opening this view.')
            if verb == 'edit':
                from console_workflow_view import WorkflowEditor
                if len(args) != 1:
                    raise ValueError('Use /edit NAME to create or edit a workflow.')
                self.planner = WorkflowEditor(args[0])
            elif verb == 'schedule':
                self.recipe_result(automation.schedule(args))
            else:
                import console_remote
                if args[:1] in (['add'], ['remove']):
                    self.recipe_result(console_remote.change(args))
                else:
                    self.remotes = console_remote.Remotes(args)
            self.last = self.last_result = None
            self.set_line('')
            if verb == 'schedule':
                self.browse_results(argv)
            return
        if verb == 'comparisons' and args and args != ['list']:
            if self.record:
                raise ValueError('Finish recording before managing comparisons.')
            import console_comparisons
            if len(args) != 2 or args[0] not in ('open', 'remove'):
                raise ValueError('Use /comparisons list, open NAME or remove NAME.')
            name = args[1]
            if args[0] == 'open':
                self.compare = Compare.restore(name, rpc)
                self.sweep.trigger()
            else:
                remove = console_comparisons.remove(name)

                def forget():
                    remove()
                    self.append([f'Forgot {name}. Conversations are still in /chats.'])
                    self.actions = []

                self.append([f'Remove the saved comparison “{name}”?', 'All conversations will remain in /chats.'])
                self.pending = 'Remove bookmark', forget
            self.set_line('')
            return
        if verb in ('compare', 'team'):
            if self.record:
                raise ValueError('Finish recording before comparing models.')
            self.compare = Compare(' '.join(args), rpc, kind=verb)
            self.set_line('')
            self.sweep.trigger()
            return
        if verb == 'commands':
            if self.record:
                raise ValueError('Finish recording before managing commands.')
            data = console_commands.handle(args)
            self.set_line('')
            self.last = self.last_result = None
            self.recipe_result(data)
            self.browse_results(argv)
            return
        if raw.startswith('/') and verb not in HELP and verb not in INTERACTIVE:
            if self.record:
                raise ValueError('Finish recording before using custom commands.')
            draft = console_commands.expand(verb, args)
            if draft['chat']:
                self.open_chat('new')
            self.set_line(draft['draft'])
            return
        if verb == 'recipe':
            self.recipe(args)
            self.browse_results(argv)
            return
        if verb == 'diagnose':
            self.set_line('/diagnose ')
            self.append(["Try “Why aren't my headphones working?” or “Why is Wi-Fi offline?”"], 'muted')
            return
        if verb == 'plan':
            if not args:
                self.set_line('/plan ')
                self.append(['Describe your desktop task. Try “Switch to dark mode and mute audio”.'], 'muted')
            else:
                console_requests.plan(self, args[0])
            return
        if argv == ['undo', 'plan']:
            if self.record or not self.plan_undo:
                raise ValueError('No plan to undo here. Finish any active recording first.')
            self.planner = Planner(rpc, receipts=self.plan_undo)
            self.set_line('')
            return
        self.actions = []
        self.set_line('')
        if verb in ('chats', 'agents', 'preferences', 'themes', 'favorites'):
            if self.record:
                raise ValueError('Finish recording before opening this view.')
            if verb in ('preferences', 'themes', 'favorites'):
                if args:
                    raise ValueError(f'Use /{verb} without arguments.')
                self.preferences = prefs.Preferences(rpc, gallery=verb == 'themes', favorites=verb == 'favorites')
            else:
                self.library = Library(verb, rpc, ' '.join(args))
            self.offset = 0
            self.sweep.trigger()
            return
        if verb == 'chat':
            if self.record:
                raise ValueError('Finish recording before opening chat.')
            if len(args) > 1:
                raise ValueError('Use /chat [new|ID].')
            self.open_chat(args[0] if args else '')
            return
        if verb in ('exit', 'quit'):
            if self.record:
                raise ValueError('Save or cancel the recording first.')
            self.set_line('')
            return True
        if verb == 'clear':
            self.forget_context()
            self.output.clear()
            self.status()
            self.sweep.trigger()
            return
        if verb in SESSION_COMMANDS:
            if self.record:
                raise ValueError('Finish recording before managing sessions.')
            previous = self.sessions.name
            self.session_result(self.sessions.handle(argv, last=self.last, result=self.last_result), previous)
            self.browse_results(argv)
            return
        private = (verb in PRIVATE or verb == 'history' or (verb == 'scene' and args[:1] == ['edit'] and 'document' in args)
                   or (verb == 'workflow' and args[:1] == ['insert']))
        title = '/' + verb if private else raw
        command = '/' + raw.removeprefix('/') if not private and (safe_command(argv) or local_recall(argv)) else ''
        self.output.begin(title, command)
        self.append(['', '❯ ' + title], 'accent')
        if verb == 'history':
            query = ' '.join(args).casefold()
            self.append([line for line in self.history if query in line.casefold()] or ['No matching commands.'])
            return
        self.last = self.last_result = None
        if not private:
            self.sessions.remember(argv)
        if not self.record and (verb == 'apps' or verb in DASHBOARDS and not args
                                or verb in ('windows', 'workspace') and args == ['list']):
            self.dashboard = Dashboard(verb, execute)
            self.refresh_dashboard()
            if verb == 'apps' and args and self.browser:
                self.browser.filter(' '.join(args))
            return
        if verb == 'scene' and len(args) == 1 and args[0] not in CHOICES['scene']:
            args.insert(0, 'apply')
            argv = [verb, *args]
        if verb == 'record':
            self.recording(args)
        elif topic := stream_topic(argv):
            self.watch(topic)
        elif verb == 'trigger' and args[-1:] != ['--dry-run']:
            if self.record:
                raise ValueError('Finish recording before arming a trigger.')
            plan = execute(argv)
            self.append(plan['lines'])
            self.pending = ('Arm workflow', lambda: self.watch(plan['topic'], plan))
        elif console_services.device_review(argv):
            data = execute([*argv, '--dry-run'])
            self.append(data['lines'])
            self.pending = (data['confirm'], lambda: self.perform([*argv, '--revision', data['revision']]))
        elif verb == 'scene' and args[:1] == ['apply'] and '--revision' in args[2:]:
            raise ValueError('Use /scene apply NAME to review the current layout.')
        elif verb == 'scene' and len(args) == 2 and args[0] == 'apply':
            data = execute([*argv, '--dry-run'])
            self.append(data['lines'])
            if data['changes']:
                self.pending = ('Apply scene', lambda: self.perform([*argv, '--revision', data['revision']]))
        elif (verb == 'workflow' and args and args[0] in WORKFLOW_EDITS
              and (len(args) < 3 or args[-1] != '--dry-run')):
            data = execute([*argv, '--dry-run'])
            self.append(data['lines'])
            label = 'Remove workflow' if args[0] == 'remove' else 'Save workflow'
            self.pending = (label, lambda: self.append(
                execute([*argv, '--revision', data['revision']])['lines']))
        elif (verb == 'scene' and args[:1] == ['remove']) or (verb == 'jobs' and args[:1] == ['cancel']):
            self.pending = ('Remove scene' if verb == 'scene' else 'Cancel job', lambda: self.perform(argv))
        elif self.record and workflows.recordable(argv) and len(self.steps) >= 32:
            raise ValueError('Recording full. Use /record stop.')
        else:
            self.perform(argv)
            self.browse_results(argv)
        if not self.live:
            self.status()

    def recipe(self, args):
        if self.record:
            raise ValueError('Finish recording before opening recipes.')
        data = recipes.handle(args)
        if 'commands' in data:
            self.propose(data['commands'], source='Recipe · ' + data['name'])
            return
        self.set_line('')
        self.last = self.last_result = None
        self.recipe_result(data)

    def recipe_result(self, data):
        self.append(data['lines'])
        self.actions = data['actions']
        if 'confirm' in data:
            self.pending = data['confirm'], lambda: self.recipe_result(data['apply']())

    def watch(self, topic, plan=None):
        self.live = topic
        self.anchor = len(self.rows)
        self.plan = plan
        if plan:
            self.trigger = automation.Trigger(plan)
        if topic in console_events.TOPICS:
            self.stream = subscribe(topic)
        self.refresh()

    def stop(self):
        self.forget_context()
        self.quicklook = None
        self.browser = self.picker = None
        if self.panel:
            self.panel.close()
            self.panel = None
        if self.remotes:
            self.remotes.close()
            self.remotes = None
        self.shortcuts = self.image_view = self.compare = self.results = None
        self.library = self.preferences = None
        self.dashboard = None
        if self.stream:
            self.stream.close()
        if self.trigger:
            self.append(['Workflow disarmed'], 'muted')
        self.live = self.stream = self.trigger = self.plan = None

    def refresh(self):
        if self.stream:
            data = receive(self.stream)
        else:
            data = execute([self.live])
            self.next_tick = time.monotonic()+1
        if self.trigger:
            if self.trigger.feed(data):
                result = workflows.apply(self.plan['steps'], execute)
                self.append([f'✓ Ran {self.plan["name"]}', *result['lines']], 'good')
            return
        del self.rows[self.anchor:]
        self.append(data['lines'])
        self.anchor = max(0, len(self.rows) - len(data['lines']))

    def mouse(self, click=None):
        _, x, y, _, event = click or curses.getmouse()
        if event & curses.BUTTON1_CLICKED and (x, y) in self.footer_keys:
            code = self.footer_keys[x, y]
            if isinstance(code, str) and code.startswith('/') and len(code) > 1:
                if self.sidebar.available(self):
                    return self.open_destination(code[1:])
                return
            return self.key(self.footer_keys[x, y])
        if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED) and (self.options or self.list_owner()):
            return self.key(curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN)
        if event & curses.BUTTON4_PRESSED:
            self.offset += 3
        elif event & curses.BUTTON5_PRESSED:
            self.offset -= 3
        elif event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and y in self.picks:
            item = self.picks[y]
            if isinstance(item, tuple) and item[0] == 'result':
                self.output.toggle(self, item[1])
            elif isinstance(item, tuple) and item[0] == 'help':
                if item[1] <= x < item[1]+7:
                    self.key(curses.KEY_F1)
            elif isinstance(item, tuple) and item[0] in ('menu', 'picker'):
                picker = self.chat.menu if item[0] == 'menu' else self.chat
                picker.index = item[1]
                if event & curses.BUTTON1_DOUBLE_CLICKED:
                    self.chat_key('\n')
            elif isinstance(item, int):
                if self.browsing and event & curses.BUTTON1_CLICKED:
                    self.selected = item
                elif event & curses.BUTTON1_DOUBLE_CLICKED:
                    self.selected = item
                    self.navigated = True
                    self.key('\n')
                else:
                    self.complete(item)
            else:
                for left, command in reversed(item):
                    if x >= left:
                        self.set_line(command + ' ')
                        break

    def sensitive(self):
        return (getattr(self.chat, 'handoff', False)
                or isinstance(self.panel, PRIVATE_PANELS)
                or self.check_sharing and isinstance(self.panel, DEV_PANELS + (Find,))
                or getattr(self.planner, 'private', False)
                or getattr(self.chat, 'planning', False) is True)

    def private_desktop(self):
        try:
            state = execute(['status'])
            return (state.get('sharing') is False and not any(
                state.get(k) for k in ('locked', 'protected', 'redacted', 'offline', 'unavailable', 'error')))
        except ERRORS:
            return False

    def preview_allowed(self):
        self.preview_check = time.monotonic() + .75
        if self.private_desktop():
            return True
        if self.panel and not self.chat:
            self.panel.close()
            self.panel = None
        self.browser = self.picker = self.quicklook = None
        self.error(ValueError('Preview hidden. Check screen sharing and your desktop session.'))
        return False

    def preview_key(self, key):
        preview = self.quicklook
        try:
            result = preview.key(key)
            if time.monotonic() >= self.preview_check and not self.preview_allowed():
                return
            if not result:
                return
            if result == 'back':
                self.quicklook = None
                if self.panel and not self.chat:
                    self.panel.refresh()
                return
            if not self.preview_allowed():
                return
            action, path = result
            if action == 'copy':
                try:
                    subprocess.run(['/usr/bin/wl-copy', '--type', 'text/plain;charset=utf-8'],
                                   input=path.encode(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                   check=True, timeout=2)
                    preview.note = 'Copied path'
                except (OSError, subprocess.SubprocessError):
                    preview.note = 'Could not copy the path.'
                return
            if action == 'attach':
                if not self.chat:
                    self.open_chat('new')
                    self.file_prompt(path)
                else:
                    self.set_line(path)
                self.chat.handoff = True
            else:
                rpc(['edit' if action == 'editor' else 'files', path])
            if self.panel and not self.picker:
                self.panel.close()
                self.panel = None
            self.picker = self.quicklook = None
        except ERRORS as exc:
            preview.note = str(exc)

    def panel_key(self, key, origin=None):
        panel = self.picker or self.panel
        if self.picker:
            before = panel.index, panel.folder, panel.query
        result = panel.key(self, key)
        if self.picker and before != (panel.index, panel.folder, panel.query):
            self.sweep.trigger()
        if not result:
            return
        if result == 'back':
            console_followup.remember_panel(self, panel)
            self.navigation.remember(self, origin)
        if result == 'actions':
            return self.key(curses.KEY_RIGHT)
        run = False
        if result != 'back':
            action, value = result
            if action in ('quicklook', 'preview'):
                from console_quicklook import QuickLook
                if self.preview_allowed():
                    try:
                        expected = getattr(panel, 'identities', {}).get(('files', value))
                        preview = QuickLook(value, expected=expected)
                        if self.preview_allowed():
                            self.quicklook = preview
                    except ERRORS as exc:
                        panel.note = str(exc)
                return
            if action in ('run', 'draft'):
                self.navigation.remember(self, origin)
            if action == 'run':
                saved = None
                if isinstance(panel, Find):
                    console_followup.remember(self, panel)
                    saved = self.matches
                if panel is self.panel:
                    panel.close()
                    self.panel = None
                result = self.choose_command(value)
                if saved and not self.hide_suggestions:
                    self.matches = saved
                return result
            if action == 'open_chat':
                self.open_chat(value)
                return
            if action == 'chat':
                self.open_chat('new')
                self.chat.handoff = isinstance(panel, (console_transcript.Transcript, console_troubleshoot.Troubleshoot,
                                                       console_git.Git, console_failures.Failures, console_pins.Pins))
                if isinstance(panel, console_pins.Pins):
                    panel.bind(self.chat)
                self.set_line(value)
            elif action == 'draft':
                self.set_line(value)
                run = isinstance(panel, console_home.Home) and panel.primary(value)
            elif action == 'team':
                self.compare = Compare(value, rpc, kind='team')
            elif action == 'local-plan':
                self.propose(value, source='On-device model', private=True)
            elif action == 'assistant-plan':
                self.panel = None
                panel.close()
                self.plan_chat(value)
                return
            elif action == 'plan':
                self.propose(plans.parse(value))
            else:
                raise ValueError('Unknown panel action.')
        panel.close()
        if self.picker:
            self.picker = None
        else:
            self.panel = None
        self.sweep.trigger()
        if run:
            self.submit()

    def collection(self):
        rows = [lists.Item(i, word, label) for i, (word, label) in enumerate(self.actions)]

        def choices(i):
            line = self.actions[i][0]
            command = lists.action_command(line)
            if not command:
                return [('Fill prompt', '\t')]
            return [('Open or review', command), ('Edit command', '\t')]

        return lists.Collection('Commands', rows, self.selected, choices,
                                select=lambda i: setattr(self, 'selected', i))

    def list_owner(self):
        if self.shortcuts or self.image_view:
            return
        if self.picker or self.results:
            return self.picker or self.results
        if self.chat:
            if self.chat.review and self.chat.review[1][1] in ('menu', 'picker'):
                return self.chat
            return
        panel = (self.panel or self.remotes or self.compare or self.planner
                 or self.dashboard or self.preferences or self.library)
        if not panel and self.browsing:
            return self
        return panel

    def open_destination(self, verb):
        # The sidebar only supplies fixed view names, never an editable command.
        self.navigation.remember(self)
        if self.panel:
            self.panel.close()
        self.panel = self.dashboard = self.browser = None
        self.set_line('/' + verb)
        self.submit()

    def choose_command(self, command):
        self.browser = self.picker = None
        self.dashboard = None
        self.set_line(command.line + (' ' if command.draft else ''))
        if not command.draft:
            return self.submit()

    def list_key(self, owner, spec, key):
        browser = self.browser
        if browser:
            browser.update(spec)
            leaving_filter = (key in lists.BACK and browser.query and not browser.stack and not browser.marked)
            if owner is self.dashboard and leaving_filter:
                self.navigation.remember(self)
                console_followup.remember_results(self, owner, browser)
                owner.remembered_filter = True
            elif owner is self.dashboard and key not in lists.BACK:
                owner.remembered_filter = False
            result = browser.key(key)
            self.sweep.trigger()
            if result is None:
                return
            origin = console_navigation.capture(self)
            if (owner is self.dashboard and not getattr(owner, 'remembered_filter', False)
                    or owner is self.panel and isinstance(result, lists.Command)):
                self.navigation.remember(self, origin)
            if isinstance(result, lists.Review):
                self.propose(result.commands, source=result.source, private=True)
                self.dashboard = self.browser = self.picker = None
                return
            self.browser = None
            if result == 'back':
                if browser.root:
                    self.dashboard_key('\x1b', browser)
                return
            if isinstance(result, lists.Command):
                if owner is self.panel:
                    owner.close()
                    self.panel = None
                return self.choose_command(result)
            index = browser.positions[browser.selected]
            spec.focus(owner, index)
            if owner is self.panel:
                return self.panel_key(result, origin)
            if owner is self.dashboard:
                return self.dashboard_key(result, browser)
            if owner is self and result == '\t':
                self.set_line(self.actions[index][0] + ' ')
                return
            return self.dispatch(result)
        if key == curses.KEY_LEFT:
            return self.dispatch('\x1b')
        if key in (curses.KEY_HOME, curses.KEY_END) and spec.rows:
            i = 0 if key == curses.KEY_HOME else len(spec.rows)-1
            spec.focus(owner, i)
            return
        if key == curses.KEY_RIGHT and spec.index >= 0:
            browser = lists.Browser(spec)
            browser.key(key)
            if browser.stack:
                self.browser = browser
                self.sweep.trigger()
            return
        if owner is self and key == '/':
            self.set_line('/')
            return
        if owner is self and key in lists.ENTER and self.actions:
            command = lists.action_command(self.actions[self.selected][0])
            if command:
                return self.choose_command(command)
        if owner is self.dashboard and key in ('/', '@'):
            return self.dispatch(key)
        filter_key = key == '\x06' and owner is self.dashboard and not owner.monitor
        if filter_key or (isinstance(key, str) and key.isprintable() and key not in spec.shortcuts):
            self.browser = lists.Browser(spec)
            if key != '/' and not filter_key:
                self.browser.filter(key)
            self.sweep.trigger()
            return
        return self.dispatch(key)

    def key(self, key):
        if self.masked and self.sensitive():
            if isinstance(self.panel, PRIVATE_PANELS + DEV_PANELS) and key in ('\x1b', '\x03'):
                if getattr(self.panel, 'running', False):
                    self.panel.key(self, key)
                else:
                    self.stop()
            elif key in ('\x1b', '\x03') and getattr(self.planner, 'private', False):
                self.planner.key(self, key)
            elif key in ('\x1b', '\x03') and self.chat:
                self.chat = None
                self.set_line('')
            return
        if not isinstance(key, str) or not key.isprintable():
            self.edits.typing = None
        if getattr(self, 'compact', False) and key not in ('\x1b', '\x03', '\x04', curses.KEY_RESIZE):
            return
        if self.in_demo:
            if self.panel.key(self, key) == 'back':
                self.panel.close()
                self.panel = None
                self.sweep.trigger()
                return self.demo_only
            return
        if self.quicklook:
            return self.preview_key(key)
        if isinstance(self.panel, Ambient) and not self.shortcuts:
            exit_after = getattr(self, 'ambient_only', False)
            self.panel_key(key)
            return exit_after and self.panel is None and key in ('q', '\x1b', '\x03')
        if self.sidebar.key(self, key):
            return
        if key == '\x07' and not self.chat and console_pins.pin_selected(self):
            return
        owner = self.list_owner()
        key = console_edit.normalize(key)
        if key in (console_edit.BACK, console_edit.FORWARD):
            if not (self.line or self.pending or self.record or self.live or self.shortcuts or self.chat
                    or self.browsing or self.search is not None or self.image_view or self.picker
                    or self.browser and (self.browser.stack or self.browser.marked)
                    or owner and owner is not self.panel and owner is not self.dashboard):
                return self.navigation.travel(self, key == console_edit.FORWARD, execute)
            return
        if self.picker and not self.browser and key != curses.KEY_RIGHT:
            return self.dispatch(key)
        if owner and (spec := owner.collection()) is not None:
            return self.list_key(owner, spec, key)
        self.browser = None
        return self.dispatch(key)

    def dispatch(self, key):
        if self.picker or (self.panel and not self.chat):
            return self.panel_key(key)
        if self.shortcuts:
            if self.shortcuts.key(key) == 'back':
                self.shortcuts = None
            return
        if self.image_view:
            if self.image_view.key(key) == 'back':
                self.image_view = None
            return
        if self.remotes:
            target = self.remotes.key(key)
            if target in ('back', 'add'):
                self.remotes.close()
                self.remotes = None
                self.set_line('/remote add ' if target == 'add' else '')
            elif target:
                self.external(target)
                self.status()
            return
        if self.results:
            if self.results.key(key) == 'back':
                self.results = None
                self.sweep.trigger()
            return
        if self.compare and not self.chat:
            phase, index = self.compare.phase, self.compare.index
            target = self.compare.key(key)
            if (phase, index) != (self.compare.phase, self.compare.index):
                self.sweep.trigger()
            if target == 'back':
                if self.compare.phase == 'choose':
                    self.set_line('/' + self.compare.kind + ' ' + self.compare.question)
                self.compare = None
                self.sweep.trigger()
            elif target:
                self.open_chat(target)
            return
        if self.planner:
            return self.planner.key(self, key)
        if self.dashboard:
            return self.dashboard_key(key)
        if self.preferences:
            panel = self.preferences
            before = (panel.menu, panel.row, panel.index)
            saved = panel.key(key)
            if panel.still:
                self.sweep.start = None
            elif saved is None and before != (panel.menu, panel.row, panel.index):
                self.sweep.trigger()
            if saved is not None:
                self.preferences = None
                if saved:
                    self.prefs = saved
                    self.palette = Palette(saved['theme'])
                    self.status()
                    if self.workspace:
                        for pane in self.workspace.views():
                            pane.prefs, pane.palette = self.prefs, self.palette
                            pane.sweep.enabled = pane.focus.enabled = self.sweep.enabled
                self.sweep.trigger()
            return
        if self.library and not self.chat:
            target = self.library.key(key)
            if target == 'back':
                self.library = None
                self.sweep.trigger()
            elif target:
                self.open_chat(target)
            return
        if key == '\x05' and self.output.toggle(self):
            return
        if key == '\x14' and not (self.chat or self.line or self.live or self.pending or self.record
                                  or self.browsing or self.search is not None):
            self.set_line('/transcript')
            return self.submit()
        if key in ('\x10', '\x0f') and not (self.live or self.pending or self.search is not None or self.browsing):
            if not self.chat or (key == '\x0f' and self.chat.path_draft is not None):
                self.picker = Picker(self, files=key == '\x0f')
                self.sweep.trigger()
                return
        if key == curses.KEY_F1:
            if not (self.live or self.pending or self.chat and (self.chat.review or self.chat.path_draft is not None)):
                self.shortcuts = Shortcuts(self)
            return
        if target := prefs.shortcut(self.prefs, key):
            if not (self.chat or self.line or self.live or self.pending or self.record or self.browsing
                    or self.diagnosis or self.search is not None):
                self.set_line(target)
                return self.submit()
            return
        if self.search is not None:
            if key in ('\x1b', '\x03'):
                line, pos = self.search
                self.set_line(line)
                self.pos = pos
            elif key in ('\n', '\r', '\t', curses.KEY_ENTER):
                if self.options:
                    self.complete(self.selected)
            elif key in (curses.KEY_DOWN, curses.KEY_UP, '\x12'):
                if self.options:
                    self.selected = (self.selected + (-1 if key == curses.KEY_UP else 1)) % len(self.options)
            elif key == curses.KEY_MOUSE:
                self.mouse()
            elif key != '\x0e':
                search = self.search
                self.edit(key)
                self.search = search
            return
        if self.diagnosis and key in ('\n', '\r', curses.KEY_ENTER) and not self.line:
            report = self.diagnosis
            self.propose(report['steps'], source='Local diagnosis')
            self.planner.verify = lambda: console_diagnose.verify(report, execute)
            self.diagnosis = None
            return
        if key not in (curses.KEY_PPAGE, curses.KEY_NPAGE, curses.KEY_RESIZE, curses.KEY_MOUSE):
            self.diagnosis = None
        if key == curses.KEY_MOUSE:
            self.mouse()
        elif key == curses.KEY_PPAGE:
            self.offset += max(1, self.screen.getmaxyx()[0]-9)
        elif key == curses.KEY_NPAGE:
            self.offset -= max(1, self.screen.getmaxyx()[0]-9)
        elif self.chat:
            return self.chat_key(key)
        elif key in ('\x1b', '\x03'):
            if self.pending:
                self.append(['Canceled'], 'muted')
            elif (self.options or self.history_ghost) and key == '\x1b':
                self.corrections = []
                self.dismissed = True
                self.browsing = False
                return
            elif self.recall and key == '\x1b':
                return self.restore_draft()
            self.pending = None
            self.stop()
            self.set_line('')
        elif self.pending:
            if key == 'y':
                _, action = self.pending
                self.pending = None
                action()
                self.status()
        elif self.live:
            return
        elif key == '\x12':
            original = self.line, self.pos
            self.set_line('')
            self.search = original
        elif key == '\x04' and not self.line:
            if self.record:
                self.append(['Use /record stop to save or /record cancel to discard.'], 'error')
            return not self.record
        elif key in (curses.KEY_UP, curses.KEY_DOWN):
            delta = 1 if key == curses.KEY_DOWN else -1
            if self.options:
                self.navigated = True
                self.selected = (self.selected + delta) % len(self.options)
            else:
                if '\n' in self.line:
                    self.pos = composer.vertical(self.line, self.pos, delta)
                    return
                self.recall_command(delta)
        elif key in ('\t', '\n', '\r', curses.KEY_ENTER):
            if not self.line and key == '\t' and self.actions and not self.browsing:
                self.browsing = True
                self.selected = 0
            elif self.options and (self.corrections or key == '\t' or self.navigated or ' ' not in self.line):
                self.complete(self.selected)
            elif key != '\t':
                return self.submit()
        else:
            self.edit(key)

    def edit(self, key):
        if key == curses.KEY_RESIZE:
            return
        self.corrections = []
        prompt = self.command_prompt
        if prompt:
            change = self.edits.apply(key, self.line, self.pos, self.history)
            if change is not None:
                if change[0] != self.line:
                    self.selected = 0
                    self.navigated = self.dismissed = False
                    self.ghost = self.history_ghost = ''
                self.line, self.pos = change
                return
        if key in (curses.KEY_LEFT, '\x02'):
            self.pos = max(0, self.pos-1)
        elif key in (curses.KEY_RIGHT, '\x06'):
            if self.ghost and self.pos == len(self.line) and not self.planner:
                if self.history_ghost:
                    self.set_line(self.line + self.history_ghost, editing=True)
                    self.dismissed = True
                else:
                    self.complete(self.selected)
                return
            self.pos = min(len(self.line), self.pos+1)
        elif key in (curses.KEY_HOME, '\x01'):
            self.pos = 0
        elif key in (curses.KEY_END, '\x05'):
            self.pos = len(self.line)
        elif key == '\x0c':
            self.actions = []
            self.browsing = False
            if not self.chat:
                self.output.clear()
            self.sweep.trigger()
        else:
            before = self.line, self.pos
            self.selected = 0
            self.browsing = False
            self.navigated = False
            self.dismissed = False
            if key in (curses.KEY_BACKSPACE, '\x7f', '\b') and self.pos:
                self.line = self.line[:self.pos-1] + self.line[self.pos:]
                self.pos -= 1
            elif key == curses.KEY_DC:
                self.line = self.line[:self.pos]+self.line[self.pos+1:]
            elif key == '\x15':
                if prompt and self.line:
                    self.edits.killed = self.line
                self.set_line('', editing=prompt)
                return
            elif key == '\x0e' and not self.planner and len(self.line) < 4096:
                self.line = self.line[:self.pos] + '\n' + self.line[self.pos:]
                self.pos += 1
            elif isinstance(key, str) and key.isprintable() and len(self.line) < 4096:
                self.line = self.line[:self.pos]+key+self.line[self.pos:]
                self.pos += 1
            if prompt and self.line != before[0]:
                self.edits.remember(*before, typing=isinstance(key, str) and key.isprintable())

    def chat_key(self, key):
        chat = self.chat
        if chat.path_draft is not None:
            return self.file_key(key)
        if (key == 'i' and chat.review and chat.review[1][1] == 'send'
                and chat.attachment and chat.attachment['kind'] == 'image'):
            from console_image_view import ImageView
            self.image_view = ImageView(chat.attachment)
            return
        if key == '\x17' and not chat.review:
            self.results = console_results.Results(chat.state, rpc)
            self.sweep.trigger()
            return
        if key == '\x16' and not chat.review:
            return self.file_prompt()
        if key == '\x19' and not chat.review:
            if chat.attachment:
                raise ValueError('Send or remove the attachment before requesting a plan.')
            if self.line.strip():
                self.review_request()
            else:
                if not self.private_desktop():
                    raise ValueError('Check screen sharing and desktop access before importing.')
                self.propose(plans.suggestion(chat.state), source='Assistant proposal · ' + chat.state['name'],
                             private=True)
            self.offset = 0
            return
        if chat.menu.control(self, key, rpc) or chat.control(key):
            self.offset = 0
            return
        if self.options and not chat.review:
            if key == '\x1b':
                self.dismissed = True
                return
            if key in (curses.KEY_UP, curses.KEY_DOWN):
                self.selected = (self.selected + (1 if key == curses.KEY_DOWN else -1)) % len(self.options)
                self.navigated = True
                return
            if key == '\t' or self.navigated and key in ('\n', '\r', curses.KEY_ENTER):
                self.complete(self.selected)
                return
        if key in ('\x1b', '\x03'):
            self.offset = 0
            if chat.review:
                chat.review = None
            elif self.line:
                self.set_line('')
            elif chat.attachment:
                chat.attachment = None
            else:
                self.chat = None
                if self.panel:
                    self.panel.refresh()
                elif self.compare:
                    self.compare.refresh()
                elif self.library:
                    self.library.refresh()
                self.sweep.trigger()
            return
        if chat.review:
            if key == 'y':
                self.offset = 0
                if (self.sensitive() and chat.review[1][1] == 'send'
                        and not self.private_desktop()):
                    chat.review = None
                    raise ValueError('Check screen sharing and your desktop session before sending.')
                if chat.review[1][1] == 'send':
                    console_pins.validate_send(self)
                if chat.confirm():
                    chat.handoff = False
                    self.set_line('')
                chat.refresh()
            return
        if key == '\x04' and not self.line:
            return True
        if key == '\x0f':
            chat.open()
        elif key == '\x12':
            self.offset = 0
            chat.refresh()
        elif key in (curses.KEY_UP, curses.KEY_DOWN):
            if '\n' in self.line:
                self.pos = composer.vertical(self.line, self.pos, 1 if key == curses.KEY_DOWN else -1)
            else:
                self.offset += 1 if key == curses.KEY_UP else -1
        elif key in ('\n', '\r', curses.KEY_ENTER, '\x18'):
            self.offset = 0
            if chat.attachment and not self.line.strip() and key != '\x18':
                raise ValueError('Add a message about this attachment.')
            chat.preview(self.line, stop=key == '\x18')
        else:
            self.edit(key)

    def deadline(self):
        if self.quicklook:
            return self.preview_check
        if self.picker:
            return self.picker.next_tick
        if self.panel and not self.chat:
            return self.panel.next_tick
        if self.remotes:
            return self.remotes.next_tick
        if self.planner or self.preferences or self.results or self.image_view or self.shortcuts:
            return None
        if self.compare and not self.chat:
            return self.compare.next_tick
        if self.library and not self.chat:
            return self.library.next_tick
        if self.dashboard:
            return self.next_tick
        if not self.offset:
            if self.live and not self.stream:
                return self.next_tick
            if self.chat and not self.chat.review:
                return self.chat.next_tick

    def delay(self, *, visible=True):
        due = None if not visible and isinstance(self.panel, Ambient) else self.deadline()
        if self.sensitive() and (visible or self.background_privacy()):
            due = self.private_check if due is None else min(due, self.private_check)
        delay = max(1, round(1000 * (due-time.monotonic()))) if due is not None else -1
        if self.planner and self.planner.running:
            delay = 50
        if visible and (self.sweep.start is not None or self.focus.start is not None):
            delay = FRAME_MS if delay < 0 else min(delay, FRAME_MS)
        if visible and self.hourly:
            # The picture on the start screen follows the clock, one change an hour.
            due = 1000 * remaining()
            delay = due if delay < 0 else min(delay, due)
        if self.check_sharing and not self.hide_suggestions and self.needs_privacy_check():
            check = max(1, round(1000 * (self.check_at-time.monotonic())))
            delay = check if delay < 0 else min(delay, check)
        return delay

    def background_privacy(self):
        return bool(console_pins.hint(self) or isinstance(self.panel, PERSONAL_PANELS + (Find, console_followup.Review)))

    def needs_privacy_check(self):
        return (bool(console_pins.hint(self) or self.summoned)
                or self.prompt_active and (self.history_ghost or self.options or self.recall or self.matches
                                           or getattr(self, 'find_recent', None)
                                           or self.file_context or self.navigation.past or self.navigation.future))

    def advance(self):
        if self.file_context and time.monotonic() >= self.file_context.expires:
            self.file_context = None
            if isinstance(self.panel, console_file_requests.FileRequest):
                self.panel.close()
                self.panel = None
                self.append(['Selection expired. Find the screenshots again.'], 'muted')
        if self.matches and time.monotonic() >= self.matches.expires:
            self.matches = None
            if isinstance(self.panel, console_followup.Review):
                self.panel.close()
                self.panel = None
                self.append(['Search expired. Use /find to choose a result again.'], 'muted')
        if self.sensitive() and time.monotonic() >= self.private_check:
            self.masked = not self.private_desktop()
            self.private_check = time.monotonic() + .75
            if self.masked:
                self.sidebar.update({})
                self.forget_context()
            if self.masked and isinstance(self.panel, PERSONAL_PANELS + (Find, console_requests.Request, console_followup.Review,
                                                       console_file_requests.FileRequest)):
                self.panel.close()
                self.panel = None
                self.browser = self.quicklook = None
                self.masked = False
                self.private_check = 0
                self.append(['Request cleared. Check screen sharing and desktop access.'], 'muted')
            if self.masked and self.chat:
                self.chat.review = None
        if self.needs_privacy_check():
            self.refresh_completion_privacy()
        if self.planner:
            phase = self.planner.phase, self.planner.index
            self.planner.tick(self)
            if phase != (self.planner.phase, self.planner.index):
                self.sweep.trigger()
            return
        if self.stream and select.select([self.stream], [], [], 0)[0]:
            self.refresh()
        due = self.deadline()
        if due is None or time.monotonic() < due:
            return
        if self.quicklook:
            self.preview_allowed()
        elif self.picker:
            self.picker.refresh()
        elif self.panel and not self.chat:
            self.panel.refresh()
        elif self.remotes:
            self.remotes.refresh()
        elif self.dashboard:
            self.refresh_dashboard()
        elif self.chat:
            self.chat.refresh()
        elif self.compare:
            self.compare.refresh()
        elif self.library:
            self.library.refresh()
        else:
            self.refresh()

    def error(self, exc):
        if self.in_demo:
            # A failed sample must never uncover a personal pane.
            self.panel = console_demo.Demo(self, [])
            return
        if self.chat:
            self.chat.note = str(exc)
        elif self.library:
            self.library.note = str(exc)
        else:
            self.stop()
            self.append([str(exc)], 'error')

    def loop(self):
        if self.workspace is None:
            self.workspace = console_tabs.Workspace(self)
        return self.workspace.loop()

    def read_paste(self):
        # Bracketed paste is data. Never submit lines or confirm a pending action.
        screen = self.screen
        screen.timeout(35)
        sequence = ''
        while sequence != '[200~':
            try:
                char = screen.get_wch()
            except curses.error:
                return False
            if char == '\x1b' or (not sequence and char == '\t'):
                curses.unget_wch(char)
                return False
            if not isinstance(char, str):
                curses.ungetch(char)
                return False
            sequence += char
            if sequence in console_edit.ESCAPES:
                self.key(console_edit.ESCAPES[sequence])
                return True
            if not any(marker.startswith(sequence) for marker in ('[200~', *console_edit.ESCAPES)):
                return False
        screen.timeout(-1)
        tail, chars = '', []
        while True:
            char = screen.get_wch()
            if not isinstance(char, str):
                continue
            tail += char
            if tail.endswith('\x1b[201~'):
                break
            if len(tail) > 6:
                if len(chars) < 4096:
                    chars.append(tail[0])
                tail = tail[1:]
        raw = ''.join(chars) + tail[:-6]
        text = clean(raw)
        if self.in_demo or self.sidebar.focus or self.quicklook or (self.masked and self.sensitive()):
            return True
        if self.browser:
            if not self.browser.stack:
                self.browser.filter(self.browser.query + text)
            return True
        if self.picker or (self.panel and not self.chat):
            panel = self.picker or self.panel
            if hasattr(panel, 'paste'):
                panel.paste(text)
            return True
        if self.image_view or self.shortcuts or self.remotes:
            return True
        if self.results:
            self.results.paste(text)
            return True
        if self.compare and not self.chat:
            self.compare.paste(text)
            return True
        if self.preferences or self.dashboard or self.planner and not self.planner.editing:
            return True
        if self.library and not self.chat:
            self.library.paste(text)
            return True
        if not self.live and not self.pending and not (self.chat and self.chat.review):
            if (self.chat and not self.planner and self.chat.path_draft is None
                    and (path := console_attachments.dropped_path(raw))):
                if self.chat.attachment:
                    raise ValueError('Remove the current attachment with Ctrl+V before choosing another.')
                self.file_prompt(path)
                return True
            search = self.search
            text = text[:4096-len(self.line)]
            pos = self.pos + len(text) if self.command_prompt else None
            self.set_line(self.line[:self.pos]+text+self.line[self.pos:], editing=True)
            if pos is not None:
                self.pos = pos
            self.search = search
            self.diagnosis = None
        return True


def paste(enabled):
    sys.stdout.write('\033[>4;1m' if enabled else '\033[>4;m')
    sys.stdout.write('\033[?2004' + ('h' if enabled else 'l'))
    sys.stdout.flush()


def run(thread=None, *, request=None, sample=None, ambient=None, worktrees=None):
    def start(screen):
        curses.set_escdelay(45)
        curses.mousemask(curses.ALL_MOUSE_EVENTS)
        paste(True)
        screen = Glass(screen)
        try:
            view = Console(screen, sample=sample) if sample else Console(screen)
            if ambient is not None:
                view.panel = Ambient(view, ambient)
                view.ambient_only = True
            if thread is not None:
                view.open_chat(thread)
            if request is not None:
                view.set_line('/plan ' + request)
                if request:
                    console_requests.plan(view, request)
            try:
                if worktrees is not None:
                    view.project_root = worktrees
                    view.panel = console_git.Git(view, ['worktrees'])
                return view.loop()
            finally:
                (view.workspace or view).stop()
        finally:
            paste(False)
    try:
        return curses.wrapper(start)
    except curses.error as exc:
        raise RuntimeError('Terminal unavailable. Try lumen help or lumen status.') from exc
