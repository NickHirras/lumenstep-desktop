# SPDX-License-Identifier: GPL-2.0-or-later
"""Searchable desktop requests. Browsing only reads this catalog."""
from dataclasses import dataclass

from console_art import glow
from console_cli import clean
from console_lists import Browser, Collection, Item
from console_rich import clip, resize_split, width, wrap


@dataclass(frozen=True)
class Example:
    topic: str
    title: str
    request: str
    tip: str
    keywords: str = ''


_EXAMPLES = (
    Example('Diagnostics', 'Memory use', "What's using all my memory?",
            'See how much RAM is in use and which of your processes use the most.', 'hogging'),
    Example('Diagnostics', 'Battery drain', 'Why is my battery draining so quickly?',
            'Check power use, brightness and Keep Awake.', 'energy'),
    Example('Diagnostics', 'Headphones', 'My headphones stopped working',
            'Check the audio output and Bluetooth connection before trying a fix.', 'sound headset'),
    Example('Diagnostics', 'Wi-Fi', 'Why is my Wi-Fi offline?',
            'Check the network connection and wireless settings.', 'wifi internet'),
    Example('Diagnostics', 'Slow laptop', 'Why is my laptop running slowly?',
            'Check CPU use, temperature and other system readings.', 'performance hot'),
    Example('Diagnostics', 'Printer', "Why isn't my printer working?",
            'Check the local printing service.', 'printing'),
    Example('Files', 'Recent PDF', 'Find the PDF I downloaded yesterday',
            'Search Downloads for PDFs modified yesterday. Select a match to reveal it in Files.'),
    Example('Files', 'Today’s PDFs', 'Show me PDFs in Downloads today',
            'Search by modification date. This can differ from the download date.'),
    Example('Files', 'Text document', 'Open "Field Notes.md"',
            'Replace the name with a Markdown or text file of your own.', 'txt'),
    Example('Apps', 'Launch two apps', 'Open Mail and Calendar',
            'Replace either app name. Put quotes around names containing “and”.'),
    Example('Windows', 'Side by side', 'Put Terminal on the right and Editor on the left',
            'Both windows need to be open on the same workspace and display.', 'tile arrange split'),
    Example('Windows', 'Half screen', 'Snap Files to the left',
            'Choose an open window and a side. Use /layout to restore it.', 'tile arrange'),
    Example('Windows', 'Switch desks', 'Switch to desk 2',
            'Use the number or name of an existing workspace.'),
    Example('Notifications', 'Until a time', 'Silence notifications until 4pm',
            'Check the date in the plan. A time that has passed means tomorrow.', 'quiet dnd'),
    Example('Notifications', 'Quiet break', 'Pause notifications for half an hour',
            'Change the duration to any number of minutes or hours up to one day.', 'silence dnd'),
    Example('Notifications', 'Resume alerts', 'Resume notifications',
            'Turn off Do Not Disturb, including a running timer.', 'quiet dnd'),
    Example('Audio', 'Volume', 'Set the volume to 30%',
            'Choose a level from 0 to 100 for the current output.', 'sound speakers'),
    Example('Audio', 'Reconnect', 'Reconnect my headphones',
            'Use a paired Bluetooth device name if several headphones match.', 'headset'),
    Example('Settings', 'Dark mode', 'Switch to dark mode',
            'Try light or automatic appearance too.', 'theme'),
    Example('Settings', 'Brightness', 'Dim my screen to 40%',
            'Choose a brightness from 1 to 100 on a supported display.', 'power'),
    Example('Power', 'Battery saver', 'Enable battery saver',
            'Review the power settings that will change on this computer.'),
    Example('Power', 'Keep awake', 'Keep my laptop awake while my agents are running',
            'Prevent automatic suspend during agent work. The screen can still lock.'),
    Example('Routines', 'Presentation', 'Mute alerts for an hour and keep my laptop awake for 1h',
            'Review Do Not Disturb and Keep Awake together before presenting.', 'plan notifications'),
    Example('Routines', 'Evening', 'Switch to dark mode, set the volume to 30% and open Editor',
            'Edit, remove or reorder the three steps before approving the plan.', 'settings audio'),
    Example('Routines', 'Saved scene', 'Restore my Writing layout',
            'Replace Writing with a scene name from /scene.'),
    Example('Routines', 'Saved workflow', 'Run my Morning workflow',
            'Replace Morning with a name from /workflow list. Review its steps before running.'),
)


def _browser(args):
    rows = [Item(e, e.title, e.topic, ' '.join((e.request, e.tip, e.keywords))) for e in _EXAMPLES]
    browser = Browser(Collection('Examples', rows, 0, lambda i: [('Fill prompt', 'fill')]), root=True)
    browser.filter(clean(' '.join(args)))
    return browser


def listing(args):
    items = [row.id for row in _browser(args).visible]
    return dict(lines=[f'{e.topic}  ·  {e.request}' for e in items] or ['No matching examples. Try lumen examples.'],
                examples=[dict(topic=e.topic, request=e.request, tip=e.tip) for e in items])


class Examples:
    next_tick = None

    def __init__(self, view, args):
        self.browser = _browser(args)
        self.edge = self.adjust = 0

    def collection(self):
        # Own the filter and the action menu, including when opened with a query.
        return None

    def refresh(self):
        pass

    def close(self):
        pass

    def paste(self, text):
        b = self.browser
        if not b.stack:
            b.filter(b.query + clean(text))

    def key(self, view, key):
        b = self.browser
        if not b.stack and (adjust := resize_split(self.adjust, key)) is not None:
            self.adjust = adjust
            return
        before = b.selected, b.query, len(b.stack)
        result = b.key('\n' if key == '\t' else key, edge=self.edge+1)
        if result == 'fill':
            return 'draft', b.selected.request
        if before != (b.selected, b.query, len(b.stack)):
            view.sweep.trigger()
        return result

    def draw(self, view, put, h, w, age=None):
        b, palette = self.browser, view.palette
        if b.stack:
            return b.draw(view, put, h, w, age)
        count = f'{b.index+1} / {len(b.visible)}'
        put(0, 2, 'lumen  /  Examples' if w >= 40 else 'Examples', 'title')
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        query = b.query
        while width(query) > w-7:
            query = query[1:]
        put(2, 2, '❯', 'accent')
        prompt = 'Search by topic or request' if w >= 32 else 'Search examples'
        put(2, 4, query or prompt, 'text' if query else 'muted')

        split = w >= 78 and h >= 16 and b.selected is not None
        self.edge = max(36, min(w-36, w//2 + self.adjust)) if split else w-2
        # Reserve a stable preview below the list when both panes won't fit.
        preview = 0 if split else (3 if w < 60 else 2)
        first = b.viewport(put, palette, h-preview, self.edge, b.index, len(b.visible))
        b.cells.clear()
        for i, item in enumerate(b.visible[first:first+b.page], first):
            y = 4+i-first
            b.cells[y] = i
            active = i == b.index
            style = palette.selection(glow(age, .3)) if active else 'text'
            if active:
                put(y, 1, '▌', palette.ink(.3, glow(age, .2)))
                put(y, 2, ' '*(self.edge-3), style)
            topic = item.detail if self.edge >= 36 else ''
            put(y, 2, ('› ' if active else '  ') + clip(item.label, self.edge-7-len(topic)), style)
            if topic:
                put(y, self.edge-3-len(topic), topic, style if active else palette.ink(i/len(b.visible)))

        if not b.selected:
            put(4, 2, 'No matches', 'muted')
        elif split:
            if not b.track:
                for y in range(4, h-3):
                    put(y, self.edge, '│', 'rule')
            y = 4
            for line, style in [('Example request', 'accent'), (b.selected.request, 'title'),
                                ('', 'text'), (b.selected.tip, 'text')]:
                for part in wrap(line, w-self.edge-5):
                    put(y, self.edge+2, part, style)
                    y += 1
        else:
            for y, part in enumerate(wrap(b.selected.request, w-4), h-3-preview):
                put(y, 2, part, 'title')
        palette.rail(put, h-3, w, age)

        if b.selected:
            detail = 'Fills the prompt for editing.' if w >= 34 else 'Fills prompt only.'
            if split:
                detail += '   Ctrl+B/F Resize'
            hint = '↑↓ Move   Enter/Tab Edit   → Actions   Esc Back' if w >= 52 else '↑↓  Enter Edit  Esc'
        else:
            detail, hint = 'Try “audio” or “PDF”', 'Ctrl+U Clear   Esc'
        put(h-2, 2, detail, 'muted')
        put(h-1, 2, hint, 'accent')
        view.screen.move(2, 4+width(query))
        view.screen.refresh()
