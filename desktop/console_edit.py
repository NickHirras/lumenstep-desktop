# SPDX-License-Identifier: GPL-2.0-or-later
"""In-memory editing for one command draft. No dispatch or persistent storage."""
from collections import deque
import curses
import shlex


# get_wch can return either an extended terminfo key or a raw escape sequence.
LEFT, RIGHT, LAST = '\x1b[1;5D', '\x1b[1;5C', '\x1b.'
BACK, FORWARD = '\x1b[1;3D', '\x1b[1;3C'
ESCAPES = {BACK[1:]: BACK, FORWARD[1:]: FORWARD,
           LEFT[1:]: LEFT, RIGHT[1:]: RIGHT, '.': LAST,
           '[46;3u': LAST, '[27;3;46~': LAST,
           '[95;5u': '\x1f', '[27;5;95~': '\x1f', '[95;6u': '\x1f', '[27;6;95~': '\x1f',
           '[13;2u': '\x0e', '[27;2;13~': '\x0e'}


def normalize(key):
    if isinstance(key, int) and key > curses.KEY_MAX:
        return {b'kLFT3': BACK, b'kRIT3': FORWARD, b'kLFT5': LEFT, b'kRIT5': RIGHT}.get(curses.keyname(key), key)
    return key


def previous_word(line, pos):
    while pos and line[pos-1].isspace():
        pos -= 1
    while pos and not line[pos-1].isspace():
        pos -= 1
    return pos


def next_word(line, pos):
    while pos < len(line) and line[pos].isspace():
        pos += 1
    while pos < len(line) and not line[pos].isspace():
        pos += 1
    return pos


def last_argument(history):
    # The current session's prompt recall already excludes private commands.
    for command in reversed(history):
        try:
            words = shlex.split(command)
        except ValueError:
            continue
        if len(words) > 1 and words[-1].isprintable():
            return shlex.quote(words[-1])
    return ''


class PromptEdits:
    def __init__(self):
        self.undo = deque(maxlen=64)
        self.killed = ''
        self.typing = None

    def remember(self, line, pos, *, typing=False):
        if not typing or self.typing != pos:
            self.undo.append((line, pos))
        self.typing = pos+1 if typing else None

    def apply(self, key, line, pos, history):
        """Return the new draft and caret, or None for a shared editing key."""
        if key == LEFT:
            return line, previous_word(line, pos)
        if key == RIGHT:
            return line, next_word(line, pos)
        if key == '\x1f':
            return self.undo.pop() if self.undo else (line, pos)
        if key in ('\x17', '\x0b'):
            start = end = pos
            if key == '\x17':
                start = previous_word(line, pos)
            else:
                end = line.find('\n', pos)
                if end < 0:
                    end = len(line)
                elif end == pos:
                    end += 1  # At the line break, join the next line.
            if start != end:
                self.remember(line, pos)
                self.killed = line[start:end]
            return line[:start] + line[end:], start
        if key in ('\x19', LAST):
            text = self.killed if key == '\x19' else last_argument(history)
            if not text:
                return line, pos
            if key == LAST:
                if pos and not line[pos-1].isspace():
                    text = ' ' + text
                if pos < len(line) and not line[pos].isspace():
                    text += ' '
            if len(line) + len(text) > 4096:
                raise ValueError('Shorten the draft before inserting this item.')
            self.remember(line, pos)
            return line[:pos] + text + line[pos:], pos + len(text)
