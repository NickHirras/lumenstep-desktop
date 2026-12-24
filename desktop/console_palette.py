# SPDX-License-Identifier: GPL-2.0-or-later
"""Ctrl+P. Filter a bounded desktop snapshot locally and recheck each selection."""
import curses
import os
from pathlib import Path
import shlex
import time

import console_cli as cli
import console_composer as composer
import console_find as find
import console_lists as lists
from console_art import glow
from console_rich import clip, resize_split, width, wrap
from terminal_mcp import redact_terminal_scrollback


_EXAMPLES = {
    'theme': '/theme dark', 'doctor': '/doctor audio', 'explain': '/explain storage',
    'settings': '/settings set appearance.mode dark', 'audio': '/audio volume 40',
    'workspace': '/workspace create Studio', 'watch': '/watch jobs', 'help': '/help windows',
    'windows': '/windows list', 'open': '/open Editor', 'files': '/files ~/Documents',
    'layout': '/layout', 'tabs': '/tabs save Studio', 'split': '/split status', 'bg': '/bg doctor storage',
    'find': '/find Editor', 'transcript': '/transcript storage',
    'health': '/health save Morning', 'home': '/home customize',
    'diagnose': '/diagnose Why is my laptop running hot?',
    'board': '/board Trails', 'project': '/project ~/Studio',
    'git': '/git branches', 'test': '/test kit-test', 'remote': '/remote doctor studio storage',
    'team': '/team What should we pack for a morning hike?',
    'schedule': '/schedule daily 09:00 Focus', 'plan': '/plan Switch to dark mode',
    'quiet': '/quiet 30m', 'edit': '/edit Focus', 'recipe': '/recipe list',
}
# Match the resolved app name, never words from a window title.
_CONTEXT = {
    'terminal': ('project', 'git', 'dev'), 'projectcenter': ('project', 'build', 'test'),
    'editor': ('files', 'find', 'project'), 'files': ('find', 'project', 'files'),
    'music': ('audio', 'bluetooth'), 'tv': ('audio', 'displays'),
    'recorder': ('audio', 'privacy'), 'camera': ('privacy', 'capture'),
    'assistant': ('chats', 'agents', 'team'), 'system settings': ('settings', 'theme'),
}
_SOURCE = {'open': 'App', 'files': 'File', 'windows': 'Window'}


class CommandPalette:
    folder = None  # The prompt tracks picker navigation by index, folder and query.

    def __init__(self, view):
        self.view = view
        self.can_open = not view.line
        self.adjust = 0
        self.close()
        self.refresh(reset=True)

    def collection(self):
        # As in Find, the menu must be revoked along with its source rows.
        return None

    @property
    def index(self):
        return self.browser.index

    def close(self):
        self.next_tick = None
        self.query = self.active = self.note = ''
        self.context = ()
        self.catalog = cli.HELP | cli.INTERACTIVE
        self.rows, self.file_rows, self.identities = [], [], {}
        self.browser = lists.Browser(lists.Collection('Commands', [], -1, self.actions))

    def _hide(self, reason, reset):
        self.close()
        self.note = reason + ' · Built-ins only'
        if self.view.check_sharing:
            self.view.completion_privacy({})
        self._filter(reset=reset)

    def _file_changed(self):
        # A full walk of 2048 entries every second stalls keyboard input.
        # Keep the filename snapshot until reopen or a selected target changes.
        target = self.browser.selected
        if target not in self.identities:
            return False
        path = Path(target[1])
        try:
            with find._folder(path.parent) as fd:
                info = os.stat(path.name, dir_fd=fd, follow_symlinks=False)
                return find._identity(info) != self.identities[target]
        except OSError:
            return True

    def refresh(self, reset=False):
        if reason := find._status(self):
            return self._hide(reason, reset)
        rows = []
        active = ''
        try:
            for verb in ('windows', 'open'):
                topic, field = find._SOURCES[verb]
                data = cli.rpc([topic])
                if find._private(data) or data.get('error'):
                    return self._hide(find._UNAVAILABLE, reset)
                records = data[field]
                rows.extend(find._items(verb, records))
                if verb == 'windows':
                    active = next((find._text(win.get('app')) or find._text(win.get('app_id'))
                                   for win in records[:512] if isinstance(win, dict)
                                   and win.get('focused') is True), '')
            if reset or self._file_changed():
                self.browser.selected = None
                self.browser.cells.clear()
                self.identities = {}
                self.file_rows = list(find._files(self.view.project_root, self.identities))
            rows.extend(self.file_rows)
            catalog = cli.candidates([], interactive=True)
        except find._ERRORS:
            return self._hide(find._UNAVAILABLE, reset)
        if reason := find._status(self):
            return self._hide(reason, reset)
        self.rows, self.catalog = rows, catalog
        self.active = active
        app = active.casefold().removeprefix('lumen')
        self.context = _CONTEXT.get(app, ('layout', 'windows')) if active else ()
        self.next_tick = time.monotonic() + 1
        self._filter(reset=reset)

    def _arguments(self, text, history):
        prefix, part = composer.split(text)
        words = shlex.split(prefix)
        if not words:
            return
        words[0] = words[0].casefold()
        for word, _ in composer.argument_choices(words, part, history):
            argv = (*words, word)
            yield lists.Item(('argument', *argv), '/' + shlex.join(argv), self.catalog[words[0]][1])
        count = 2 if words[0] == 'windows' else 1
        head = words[:count]
        if head not in (['open'], ['files'], ['windows', 'focus'], ['windows', 'tile'], ['windows', 'move']):
            return
        # Match the displayed name but complete the exact ID or quoted path.
        terms = ' '.join([*words[count:], part]).casefold().lstrip('@').split()
        matches = []
        for row in self.rows:
            if row.id[0] == head[0] and (score := find._score(row, terms)) is not None:
                matches.append((score, lists.Item((*head, row.id[-1]), row.label, row.detail)))
        for _, row in sorted(matches, key=lambda pair: pair[0]):
            yield row

    def _results(self):
        text = self.query.lstrip('/')
        history = self.view.history if self.next_tick is not None else ()
        # Even a partial argument with no completions must never turn a
        # matching description into an executable command.
        self.arguments = ' ' in text and text.partition(' ')[0].casefold() in self.catalog
        if self.arguments:
            try:
                arguments = list(self._arguments(text, history))
            except ValueError:  # Incomplete quotes can still be ordinary search terms.
                arguments = []
            if arguments:
                return arguments
        query, kind = find._query(text)
        words = query.casefold().split()
        counts = composer.frequencies(history, [])
        ranked = []
        if kind in ('', 'command'):
            for word, (_, desc) in self.catalog.items():
                row = lists.Item(('command', word), word, desc)
                if (score := find._score(row, words)) is not None:
                    priority = self.context.index(word) if word in self.context else len(self.context)
                    rank = (word != query.casefold(), score, 0, -counts[word], priority)
                    ranked.append((rank, lists.Item(row.id, '/' + word, desc)))
        if not self.query.startswith('/'):
            for row in self.rows:
                if find._matches_type(row, kind) and (score := find._score(row, words)) is not None:
                    rank = (row.label.casefold() != query.casefold(), score, 1, 0, row.label != self.active)
                    ranked.append((rank, row))
        return [row for _, row in sorted(ranked, key=lambda pair: pair[0])]

    def _filter(self, reset=True):
        b = self.browser
        rows = self._results()
        # Also reject a recycled ID with a changed label or app.
        if not reset and b.index >= 0 and b.visible[b.index] not in rows:
            b.selected = None
        b.update(lists.Collection('Commands', rows, -1, self.actions), reset=reset)

    def paste(self, text):
        if not self.browser.stack:
            self.query = cli.clean(redact_terminal_scrollback((self.query + text)[:128]))[:128]
            self._filter()

    def actions(self, i):
        target = self.browser.visible[i].id
        kind = target[0]
        if kind == 'command':
            word = target[1]
            command = lists.action_command('/' + word) if self.can_open and not self.arguments else None
            choices = [('Open', command)] if command else []
            choices.append(('Fill prompt', lists.Command((word,), draft=True)))
            if word in _EXAMPLES:
                choices.append(('Use example', 'example'))
            return choices
        if kind == 'argument':
            return [('Fill prompt', lists.Command(target[1:], draft=True))]
        if self.can_open and kind != 'files' and not self.arguments:
            return find._actions(target)
        choices = [('Fill prompt', lists.Command(target, draft=True))]
        if kind == 'files':
            choices.append(('Quick Look', 'preview'))
        return choices

    def key(self, view, key):
        b = self.browser
        if not b.stack:
            if key in lists.BACK:
                return 'back'
            if key in ('\x15', '\b', '\x7f', curses.KEY_BACKSPACE):
                self.query = '' if key == '\x15' else self.query[:-1]
                self._filter()
                return
            if isinstance(key, str) and key.isprintable():
                self.paste(key)
                return
            if (adjust := resize_split(self.adjust, key)) is not None:
                self.adjust = adjust
                return
            if key == curses.KEY_MOUSE:
                _, x, y, _, event = curses.getmouse()
                if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                    if y not in b.cells or x >= self.edge:
                        return
                    b.move(b.cells[y])
                    if not event & curses.BUTTON1_DOUBLE_CLICKED:
                        return
                    key = '\n'
                elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                    key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
                else:
                    return
        if (not b.stack and key == '\x05' and b.selected
                and b.selected[0] == 'command' and b.selected[1] in _EXAMPLES):
            result = 'example'
        elif not b.stack and key == '\x0f' and b.selected and b.selected[0] == 'files':
            result = 'preview'
        else:
            result = b.key(key)
        if not result and key != curses.KEY_RIGHT:
            return
        if result == 'back':
            return
        target = b.selected
        if not target:
            return
        if self.next_tick is not None:
            self.refresh()
            if self.browser.selected != target:
                return
        if result == 'example':
            return 'draft', _EXAMPLES[target[1]]
        if result == 'preview':
            b.stack.clear()
            return 'quicklook', target[1]
        if isinstance(result, lists.Command):
            if result.draft:
                return 'draft', result.line + ' '
            return 'run', result

    def _details(self, row):
        kind, word = row.id[:2]
        if kind == 'command':
            syntax, _ = self.catalog[word]
            yield (row.label + ' ' + syntax).rstrip(), 'accent'
            yield row.detail, 'text'
            if word in _EXAMPLES:
                yield 'Ctrl+E  Use example', 'muted'
                yield _EXAMPLES[word], 'title'
            if choices := cli.CHOICES.get(word):
                yield 'Arguments', 'muted'
                yield ' · '.join(choices[:6]), 'text'
        else:
            yield row.label, 'title'
            yield row.detail, 'muted'
            if kind != 'argument':
                yield lists.Command(row.id).line, 'accent'
        yield 'Tab fills the prompt for editing.', 'muted'

    def draw(self, view, put, h, w, age=None):
        b, palette = self.browser, view.palette
        if b.stack:
            return b.draw(view, put, h, w, age)
        count = f'{b.index+1} / {len(b.visible)}'
        title = 'lumen   /   Command palette' if w >= 44 else 'Command palette'
        put(0, 2, title, 'title')
        if w >= 36:
            put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        row = b.visible[b.index] if b.index >= 0 else None
        prompt = self.query
        while width(prompt) > w-7:
            prompt = prompt[1:]
        put(2, 2, '❯', 'accent')
        placeholder = ('Search commands, apps, windows and files' if self.next_tick is not None
                       else 'Search commands and descriptions')
        put(2, 4, prompt or clip(placeholder, w-6), 'text' if prompt else 'muted')
        x = 4+width(prompt)
        if row and row.id[0] == 'argument':
            full = row.label if self.query.startswith('/') else row.label[1:]
            if full.startswith(self.query):
                put(2, x, clip(full[len(self.query):], w-x-2), 'muted')
        if self.note:
            put(3, 2, clip(self.note, w-4), 'warning')
        elif self.active:
            put(3, 2, clip('Active · ' + self.active, w-4), 'muted')

        split = w >= 72 and h >= 14 and row is not None
        self.edge = max(24, min(w-32, w//2 + self.adjust)) if split else w-1
        b.page = h-7
        first = max(0, min(len(b.visible)-b.page, b.index-b.page//2))
        b.cells.clear()
        for i, item in enumerate(b.visible[first:first+b.page], first):
            y = 4+i-first
            b.cells[y] = i
            active = i == b.index
            kind, word = item.id[:2]
            label = item.label
            if kind in _SOURCE:
                label = _SOURCE[kind] + ' · ' + label
            elif kind == 'argument' and width(label) > self.edge-6:
                label = '…' + clip(label[::-1], self.edge-7)[::-1]
            elif kind == 'command' and word in self.context:
                label += '  ·  ' + self.active
            line = clip(('› ' if active else '  ') + label, self.edge-4)
            if active:
                put(y, 1, '▌', palette.ink(.3, glow(age, .2)))
                line += ' ' * (self.edge-4-width(line))
            put(y, 2, line, palette.selection(glow(age, .35)) if active else 'text')
        if not b.visible:
            put(4, 2, 'No matches', 'muted')
        if split:
            for y in range(4, h-3):
                put(y, self.edge, '│', 'rule')
            y = 4
            for text, style in self._details(row):
                for line in wrap(text, w-self.edge-6):
                    if y >= h-3:
                        break
                    put(y, self.edge+3, line, style)
                    y += 1
        elif row:
            put(h-3, 2, clip(row.detail, w-4), 'muted')
        hint = '↑↓ Select   Esc Back' if b.visible else 'Ctrl+U Clear   Esc'
        detail = ''
        if row:
            verb = b.actions()[0][0].removesuffix(' prompt')
            hint = f'↑↓ Move   Enter {verb}   Tab Edit   → Actions   Esc Back'
            if width(hint) > w-4:
                hint = f'Enter {verb}  →  Esc'
            kind, word = row.id[:2]
            if kind == 'command' and word in _EXAMPLES:
                detail = 'Ctrl+E Example'
            elif kind == 'files':
                detail = 'Ctrl+O Quick Look'
            if split:
                detail += '   Ctrl+B/F Resize'
            elif not detail:
                detail = '↑↓ Move   Tab Edit'
        put(h-2, 2, clip(detail.strip(), w-4), 'muted')
        put(h-1, 2, clip(hint, w-4), 'accent')
        view.screen.move(2, x)
        view.screen.refresh()
