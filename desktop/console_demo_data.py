# SPDX-License-Identifier: GPL-2.0-or-later
"""The North Shore story. All copy, including drafts and replies, is fixed."""
from dataclasses import dataclass


@dataclass(frozen=True)
class Stop:
    name: str
    command: str
    tip: str
    action: str = ''
    undo: str = ''
    status: str = ''


ALERTS = Stop('Notifications', '/inbox', 'Open an alert and snooze it for 15 minutes.',
              'Snooze', 'Restore', 'Snoozed')
MAIL = Stop('Mail', '/find', 'Open a message and draft an unsent reply.',
            'Draft reply', 'Drop draft', 'Draft')
CALENDAR = Stop('Calendar', '/today', 'Pick a time and add a reminder.',
                'Remind me', 'Remove alert', 'Reminder')
SEARCH = Stop('Search', '/find', 'Try “pier” to find mail, notes and more.')
DOCS = Stop('Documents', '/files', 'Read the wall labels and pin a document.',
            'Pin', 'Unpin', 'Pinned')
CHATS = Stop('Conversations', '/chats', 'Open a chat and reveal a scripted follow-up.',
             'Continue', 'Rewind', 'Continued')
TASKS = Stop('Tasks', '/board', 'Finish a task, then explore on your own.',
             'Complete', 'Reopen', 'Done')
TOUR = (ALERTS, MAIL, CALENDAR, SEARCH, DOCS, CHATS, TASKS)


@dataclass(frozen=True)
class Sample:
    section: Stop
    title: str
    byline: str
    body: str
    outcome: str
    related: str


SAMPLES = {
    'proof': Sample(ALERTS, 'New label proof', '16:38  ·  Mail',
                    'Iris sent the final wall labels. One print still needs a year.',
                    'Snoozed until 16:55.', 'iris'),
    'walk': Sample(ALERTS, 'Walk-through in 20 min', '16:30  ·  Calendar',
                   'Meet the lighting crew at the west entrance. Bring the floor plan.',
                   'Snoozed until 16:55.', 'lights'),
    'prints': Sample(ALERTS, 'Contact sheet ready', '16:12  ·  Editor',
                     'All twelve North Shore photographs are ready for the gallery team.',
                     'Snoozed until 16:55.', 'sheet'),

    'iris': Sample(MAIL, 'Which year for Pier 6?', 'Iris Chen  ·  16:38',
                   'The proof says 2018, but the contact sheet says 2019. Which year should I print?\n'
                   'I can still catch the courier if I hear by five.\nIris',
                   'Unsent reply to Iris\nPlease use 2019 for Pier 6. Thanks for catching that!', 'labels'),
    'noor': Sample(MAIL, 'A spare projector', 'Noor Bell  ·  15:52',
                   'The side room is free. I can bring the little projector for the harbor loop. '
                   'Do we have enough space behind the bench?',
                   'Unsent reply to Noor\nYes, there’s room. I’ll bring an extension cord.', 'plan'),
    'luca': Sample(MAIL, 'Blue hour ferry', 'Luca Vale  ·  14:06',
                   'I’ll be on the last boat with two boxes of catalogues. Can someone meet me at the pier?',
                   'Unsent reply to Luca\nI’ll meet you by the ticket booth at 17:30.', 'boat'),

    'lights': Sample(CALENDAR, 'Lighting walk-through', '17:00 – 17:20  ·  West gallery',
                     'With Noor and the lighting crew\nCheck glare on Pier 6 from the entrance. '
                     'Leave a clear route to the side room.',
                     'Reminder set for 16:50.', 'plan'),
    'boat': Sample(CALENDAR, 'Collect catalogues', '17:30 – 17:45  ·  South pier',
                   'Meet Luca at the ticket booth. Take the cart for two boxes of catalogues.',
                   'Reminder set for 17:20.', 'luca'),
    'doors': Sample(CALENDAR, 'North Shore opens', '18:00 – 20:00  ·  Tide Hall',
                    'Free admission. Iris gives the first gallery talk at 18:30. '
                    'Visitors can join a second walk at 19:15.',
                    'Reminder set for 17:50.', 'intro'),

    'labels': Sample(DOCS, 'Wall labels.md', 'Proof 04  ·  Iris Chen',
                     '01   Low Water, 2017\nA line of kelp marks last night’s tide.\n'
                     '02   Pier 6, 2018\nCheck the year against the contact sheet before printing.\n'
                     '03   Last Crossing, 2021\nA wake cuts through the ferry lights.',
                     'Pinned to this sample desk.', 'sheet'),
    'sheet': Sample(DOCS, 'Contact sheet.pdf', 'Page 1 of 3  ·  North Shore',
                    'Roll 07   /   June 2019\nFrame 04   Mooring line\nFrame 05   Pier 6\n'
                    'Frame 06   Rain over the harbor\nPrint frame 05 at full width. Keep the date on the back.',
                    'Pinned to this sample desk.', 'iris'),
    'plan': Sample(DOCS, 'Floor plan.txt', 'Revision 2  ·  Tide Hall',
                   'West gallery   /   Prints 01–06\nEast gallery   /   Prints 07–12\n'
                   'Side room   /   Harbor loop on the back wall. Leave space for a projector behind the bench.',
                   'Pinned to this sample desk.', 'lights'),

    'intro': Sample(CHATS, 'Opening remarks', 'You and Assistant  ·  Scripted',
                    'You\nHow can I introduce North Shore in one sentence?\n'
                    'Assistant\n“Tonight we follow the ferry home, in twelve photographs taken from the water.”',
                    'You\nAnd a line for the kids?\nAssistant\n“Can you spot the same red boat in three pictures?”',
                    'doors'),
    'sequence': Sample(CHATS, 'Hang the harbor series', 'You and Assistant  ·  Scripted',
                       'You\nWhich print should face the door?\nAssistant\nTry Pier 6. The railing draws '
                       'the eye toward the rest of the room.',
                       'You\nWhat comes last?\nAssistant\nLast Crossing echoes the same line in the wake.',
                       'labels'),
    'loop': Sample(CHATS, 'A quieter screening', 'You and Assistant  ·  Scripted',
                   'You\nThe ferry horn carries into the main room. Ideas?\nAssistant\n'
                   'Run the harbor loop with captions and offer headphones at the bench.',
                   'You\nHow should we label the horn?\nAssistant\n[Two low blasts in the fog]', 'noor'),

    'year': Sample(TASKS, 'Verify the year', '16:50  ·  Print desk',
                   'Check Pier 6 against frame 05, roll 07. Give Iris the correct year before the courier leaves.',
                   'Done. The print desk has the date.', 'sheet'),
    'bench': Sample(TASKS, 'Set up headphones', '17:15  ·  Side room',
                    'Leave two pairs by the bench and turn on captions for the harbor loop.',
                    'Done. Both pairs are ready.', 'loop'),
    'books': Sample(TASKS, 'Stock the front desk', '17:55  ·  Entrance',
                    'Put out 40 catalogues and leave the rest behind the desk for the second talk.',
                    'Done. Forty copies are on display.', 'boat'),
}
