# SPDX-License-Identifier: GPL-2.0-or-later
"""Terminal list selection and nested, locally filtered action menus."""
from dataclasses import dataclass


@dataclass(frozen=True)
class Review:
    """An explicit proposal for Console.propose. Never run a batch directly."""
    commands: list[list[str]]
    source: str


def _snapshot(actions):
    # Panels may rebuild a submenu in place between draw and dispatch.
    return [(name, _snapshot(op) if isinstance(op, list) else op) for name, op in actions]


class Menu:
    """Keep the complete action tree for refresh checks, even while filtered."""
    def __init__(self, caption, actions, target):
        self.target = target
        self.caption = caption
        self.actions = _snapshot(actions)
        self.visible = self.actions
        self.query = ''
        self.index = self.origin = 0 if actions else -1

    def filter(self, query):
        if not self.query:
            self.origin = self.index
        self.query = query[:128]
        if not self.query:
            self.visible, self.index = self.actions, self.origin
            return
        words = self.query.casefold().split()
        self.visible = [(name, op) for name, op in self.actions
                        if all(word in name.casefold() for word in words)]
        self.index = 0 if self.visible else -1


def highlights(text, query):
    """Yield original character spans. Case folding can expand a letter."""
    folded = text.casefold()
    offsets = [i for i, c in enumerate(text) for _ in c.casefold()]
    for word in query.casefold().split():
        start = folded.find(word)
        while start >= 0:
            end = start + len(word)
            yield offsets[start], offsets[end-1]+1
            start = folded.find(word, end)


class Selection:
    """An explicit mark set. Focus can move without changing the batch."""
    def __init__(self, anchor):
        self.anchor = anchor
        self.marked = set()

    def toggle(self, target):
        self.anchor = target
        self.marked.symmetric_difference_update((target,))

    def extend(self, rows, index, focus):
        positions = {row.id: i for i, row in enumerate(rows)}
        if self.anchor not in positions:
            self.anchor = focus if focus in positions else rows[index].id
        first, last = sorted((positions[self.anchor], index))
        self.marked.clear()
        self.marked.update(row.id for row in rows[first:last+1])

    def reset(self, target):
        self.anchor = target
        self.marked.clear()
