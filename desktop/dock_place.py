# SPDX-License-Identifier: GPL-2.0-or-later
"""Where the Dock sits on a display. The Dock, drags, tiles and widgets all ask here.

At the bottom the Dock floats and is as long as its slots. At a side it fills the edge from the
panel to the bottom of the display, with All Apps at its lower end.
"""
from __future__ import annotations

from dataclasses import dataclass

POSITIONS = ('bottom', 'left', 'right')
TABLET_MODES = ('automatic', 'always', 'desktop')
PANEL = 36      # LMSizePanel
INSET = 4       # LMSizeDockInset
MARGIN = 8      # LMSizeDockMargin, under and beside a Dock at the bottom
SLOT_PADDING = 16
DIVIDER = 12
ICON_MIN = 32   # LMSizeDockIconMin
SLOT_MIN = 44   # LMSizeDockSlotMin
FADE = 36       # LMSizeDockFade
CHEVRON = 24    # LMSizeDockChevron
ANCHOR_SEP = 8  # hairline separator beside fixed anchors when scrolling


@dataclass(frozen=True)
class DockFit:
    icon_size: int
    pitch: int
    bar_length: int
    overflows: bool


def fit(length: int, pref_size: int, item_count: int, has_divider: bool, *,
        fixed_slots: int = 3, place: str = 'bottom', compact: bool = False) -> DockFit:
    """Scale Dock slots smoothly down to the touch-friendly floor before enabling scrolling."""
    available = max(0, int(length) - (2 * MARGIN if place == 'bottom' else 0))
    pref_size = ICON_MIN if compact else int(pref_size)
    pref_pitch = SLOT_MIN if compact else pref_size + SLOT_PADDING
    min_icon = min(pref_size, ICON_MIN)
    min_pitch = min(pref_pitch, SLOT_MIN)
    total_slots = max(0, int(fixed_slots) + int(item_count))
    divider = DIVIDER if has_divider else 0
    needed_full = 2 * INSET + total_slots * pref_pitch + divider
    needed_min = 2 * INSET + total_slots * min_pitch + divider

    if total_slots == 0 or needed_full <= available:
        bar_length = needed_full if place == 'bottom' else available
        return DockFit(pref_size, pref_pitch, bar_length, False)

    if needed_min <= available:
        pitch = max(min_pitch, min(pref_pitch, (available - 2 * INSET - divider) // total_slots))
        if pref_pitch > min_pitch:
            t = (pitch - min_pitch) / (pref_pitch - min_pitch)
            icon_size = round(min_icon + t * (pref_size - min_icon))
        else:
            icon_size = min_icon
        bar_length = (2 * INSET + total_slots * pitch + divider) if place == 'bottom' else available
        return DockFit(icon_size, pitch, bar_length, False)

    seps = 2 * ANCHOR_SEP if place == 'bottom' else ANCHOR_SEP
    min_bar = 2 * INSET + int(fixed_slots) * min_pitch + seps
    bar_length = max(available, min_bar) if place == 'bottom' else available
    return DockFit(min_icon, min_pitch, bar_length, True)


def tablet_policy(desktop, output: str) -> str | None:
    osk = getattr(desktop, 'osk', None)
    # The headless session uses a synthetic connector for its built-in display.
    connector = output.lower() if isinstance(output, str) else ''
    internal = connector == 'headless-1' or connector.split('-', 1)[0] in ('edp', 'dsi', 'lvds', 'dpi')
    if internal and osk is not None and osk.as_tablet() is True:
        return getattr(getattr(desktop, 'preferences', None), 'tablet_dock', 'automatic')
    return None


def position(desktop, output: str = '') -> str:
    if tablet_policy(desktop, output) == 'automatic':
        return 'bottom'
    value = getattr(getattr(desktop, 'preferences', None), 'position', None)
    return value if value in POSITIONS else 'bottom'


def depth(size: int) -> int:
    """How far the Dock reaches from its edge, without the margin."""
    return size + SLOT_PADDING + 2 * INSET


def length(output: tuple[int, int], place: str) -> int:
    """The room for slots along the edge."""
    return output[0] if place == 'bottom' else output[1] - PANEL


def frame(output: tuple[int, int], place: str, across: float, along: float,
          keyboard: int = 0) -> tuple[float, float, float, float]:
    """`(x, y, width, height)` of a Dock that is `across` deep and `along` long, from the display's top left."""
    width, height = output
    if place == 'bottom':
        return (width - along) * 0.5, height - across - MARGIN - keyboard, along, across
    return (0 if place == 'left' else width - across), PANEL, across, along


def visibility(desktop, output: str = '') -> tuple[bool, bool]:
    """Return whether the Dock dodges and whether it uses the tablet handle."""
    prefs = getattr(desktop, 'preferences', None)
    dodge = bool(getattr(prefs, 'dodge', False))
    mode = tablet_policy(desktop, output)
    if mode in ('automatic', 'always'):
        return False, False
    return dodge, dodge and mode == 'desktop'


def keyboard_layout(desktop, output: str, height: int, keyboard: int) -> tuple[bool, bool]:
    """Compact the automatic Dock; keep just All Apps if a full row costs too much room."""
    compact = keyboard > 0 and tablet_policy(desktop, output) == 'automatic'
    remaining = height - PANEL - keyboard
    return compact, compact and remaining < 2 * (SLOT_MIN + 2 * INSET + MARGIN)


def side_room(desktop, output: str = '') -> tuple[int, int]:
    """What windows leave free at the left and the right."""
    place = position(desktop, output)
    prefs = getattr(desktop, 'preferences', None)
    if place == 'bottom' or visibility(desktop, output)[0]:
        return 0, 0
    room = depth(int(prefs.size))
    return (room, 0) if place == 'left' else (0, room)
