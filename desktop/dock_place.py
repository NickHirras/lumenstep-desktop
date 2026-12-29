# SPDX-License-Identifier: GPL-2.0-or-later
"""Where the Dock sits on a display. The Dock, drags, tiles and widgets all ask here.

At the bottom the Dock floats and is as long as its slots. At a side it fills the edge from the
panel to the bottom of the display, with All Apps at its lower end.
"""
from __future__ import annotations

POSITIONS = ('bottom', 'left', 'right')
PANEL = 36      # LMSizePanel
INSET = 4       # LMSizeDockInset
MARGIN = 8      # LMSizeDockMargin, under a Dock at the bottom
SLOT_PADDING = 16
DIVIDER = 12


def position(desktop) -> str:
    value = getattr(getattr(desktop, 'preferences', None), 'position', None)
    return value if value in POSITIONS else 'bottom'


def depth(size: int) -> int:
    """How far the Dock reaches from its edge, without the margin."""
    return size + SLOT_PADDING + 2 * INSET


def length(output: tuple[int, int], place: str) -> int:
    """The room for slots along the edge."""
    return output[0] if place == 'bottom' else output[1] - PANEL


def frame(output: tuple[int, int], place: str, across: float, along: float) -> tuple[float, float, float, float]:
    """`(x, y, width, height)` of a Dock that is `across` deep and `along` long, from the display's top left."""
    width, height = output
    if place == 'bottom':
        return (width - along) * 0.5, height - across - MARGIN, along, across
    return (0 if place == 'left' else width - across), PANEL, across, along


def side_room(desktop) -> tuple[int, int]:
    """What windows leave free at the left and the right."""
    place = position(desktop)
    prefs = getattr(desktop, 'preferences', None)
    if place == 'bottom' or getattr(prefs, 'dodge', False):
        return 0, 0
    room = depth(int(prefs.size))
    return (room, 0) if place == 'left' else (0, room)
