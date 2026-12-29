# SPDX-License-Identifier: GPL-2.0-or-later
"""Stage the website's Assistant pictures for docs/apps/capture-assistant, one scene for each session.

The shell, the broker, Assistant and the apps beside it are the real ones. The agent is the broker's scripted one
(LUMEN_ASSISTANT_TEST=1): it says what a scene tells it to, and the scene makes the changes to the files. Turns take
seconds here, so `date` spreads what they recorded over the minutes such a turn takes. All names are made up.
"""
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import time
from unittest.mock import patch

sys.path.insert(0, '/desktop')
import testenv

testenv.isolate(integration=True)

import test_notifications as harness

HOME = Path.home()
FOREVER = 3_600_000

# --- A small project, before and after the turn that the pictures tell of ---

TABLE = '''"""Tide tables, one CSV file for each station."""
import csv
from datetime import datetime
from pathlib import Path

from tides.stations import Station

DATA = Path(__file__).parent.parent / 'data'


def path_for(station: Station, year: int) -> Path:
    return DATA / str(year) / f'{station.slug}.csv'


def rows(station: Station, year: int):
    """Every line of a table, without its heading."""
    with path_for(station, year).open(newline='') as table:
        lines = csv.reader(table)
        next(lines)
        yield from lines


def read(row: list[str], station: Station) -> tuple[datetime, float]:
    """The time and the height of one tide."""
    when = datetime.fromisoformat(row[0])
    return when, float(row[1])


def high_tides(station: Station, day) -> list[datetime]:
    """The high tides of a day, earliest first."""
    tides = [read(row, station) for row in rows(station, day.year)]
    today = [tide for tide in tides if tide[0].date() == day]
    middle = sum(height for _, height in today) / len(today)
    return [when for when, height in today if height > middle]
'''
FIXED = TABLE.replace('''    when = datetime.fromisoformat(row[0])
    return''', '''    when = datetime.fromisoformat(row[0])
    if when.tzinfo is None:
        when = when.replace(tzinfo=station.zone)
    return''')
CHART = '''"""Draw a day of tides."""
from tides.table import high_tides


def labels(station, day) -> list[str]:
    return [when.strftime('%H:%M') for when in high_tides(station, day)]
'''
CHART_FIXED = CHART.replace("when.strftime('%H:%M')", "when.astimezone(station.zone).strftime('%H:%M')")
SUMMER = '''from datetime import date

from tides.stations import HARBOR
from tides.table import high_tides


def test_high_tide_in_summer():
    first, second = high_tides(HARBOR, date(2026, 7, 4))
    assert (first.hour, first.minute) == (12, 45)
    assert first.tzinfo is HARBOR.zone
'''
FAILURE = '''....F..F....
=================================== FAILURES ===================================
tests/test_chart.py:31: AssertionError: '11:45' != '12:45'
tests/test_chart.py:58: AssertionError: '23:58' != '00:58'
2 failed, 10 passed in 1.42s'''
TITLE = 'High tide is an hour early'
ASK = 'High tide shows an hour early in summer. Find out why and fix it.'
ANSWER = '''High tide is right in summer now.

- `tides/table.py` gives each time the zone of its station.
- `tides/chart.py` draws its labels in that zone.
- A new test covers 4 July at Harbor Point.

All 13 tests pass. I could not check the style, because `ruff` is not installed.'''


def tidewatch() -> Path:
    project = HOME / 'Projects/Tidewatch'
    for name, text in {'tides/table.py': TABLE, 'tides/chart.py': CHART, 'tides/stations.py': '# Stations\n',
                       'tests/test_table.py': '# Table\n', 'tests/test_chart.py': '# Chart\n', 'README.md': '# Tidewatch\n'}.items():
        path = project / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
    return project


def fix(project: Path) -> None:
    for name, text in {'tides/table.py': FIXED, 'tides/chart.py': CHART_FIXED, 'tests/test_summer_time.py': SUMMER}.items():
        (project / name).write_text(text, encoding='utf-8')


def say(text: str) -> dict:
    return {'text': text}


def act(tool: str, output: str = 'ok', state: str = 'done', ms: int = 60, **args) -> dict:
    more = {key: args.pop(key) for key in ('exit', 'changes') if key in args}
    return {'tool': tool, 'input': args, 'output': output, 'state': state, 'ms': ms, **more}


def read(path: str) -> dict:
    return act('Read', file_path=path, ms=20)


def run(command: str, output: str, exit: int = 0, **more) -> dict:
    return act('Bash', output, 'error' if exit else 'done', ms=400, exit=exit, command=command, **more)


def edit(path: str, old: str | None, new: str) -> dict:
    return act('Write' if old is None else 'Edit', ms=20, file_path=path, changes=[{'path': path, 'old': old, 'new': new}])


LOOKING = [
    say('I’ll start with how the tide table is read, then look at the tests that cover it.'),
    read('README.md'), read('tides/table.py'), read('tides/chart.py'), read('tides/stations.py'),
    act('Grep', 'tides/table.py:25', pattern='fromisoformat', path='tides'),
    say('Times are read without a time zone in `tides/table.py`. I’ll run the tests before I change anything.'),
    run('python3 -m pytest -q tests', FAILURE, 1), read('tests/test_chart.py'), read('tests/test_table.py'),
]
FIXING = [
    say('Two tests fail in the same way, an hour early. The table needs the zone of its station.'),
    edit('tides/table.py', TABLE, FIXED), edit('tides/chart.py', CHART, CHART_FIXED),
    edit('tests/test_summer_time.py', None, SUMMER),
    say('Now I’ll run every test and check the style.'),
    run('python3 -m pytest -q tests', '.............\n13 passed in 1.51s'),
    run('ruff check .', '/bin/sh: 1: ruff: not found', 127),
]


class Stage:
    def __init__(self, mode: str = 'light'):
        import shell
        with patch.object(shell, 'choose_startup_app', return_value=None):
            self.desktop = shell.Desktop()
        harness.wait(lambda: self.desktop.clipboard.available, timeout=10)
        self.broker = self.desktop.assistant
        self.broker.titles.request = lambda *_: None  # the scenes name their chats
        self.desktop.mcp.set_enabled(True)
        self.desktop.settings.appearance.set_mode(mode)
        self.run = self.broker.runtime_dir
        self.eyes = subprocess.Popen([sys.executable, '-B', '/desktop/test_assistant_worklog.py', 'eyes'],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.pointer = subprocess.Popen([sys.executable, '-B', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)
        harness.pump(1)

    # --- Windows ---

    def focused(self, app: str) -> bool:
        return any(w.get('app_id') == app and w.get('focused') for w in self.desktop.switcher.live_windows)

    def open(self, app: str, *args) -> None:
        self.desktop.open(app, args=[str(a) for a in args])
        harness.wait(lambda: self.focused('Lumen' + app), timeout=12)
        harness.pump(.8)

    def focus(self, app: str) -> None:
        subprocess.run(['wlrctl', 'toplevel', 'focus', f'app_id:{app}'], check=True)
        harness.wait(lambda: self.focused(app), timeout=6)
        harness.pump(.2)

    def assistant(self, thread: dict | None = None, **show) -> dict:
        """Assistant's window, on this chat or a new one. The empty chat that a session starts with goes."""
        with self.broker._lock:
            self.broker.threads[:] = [t for t in self.broker.threads if t['messages']]
        self.broker.show(**({'thread_id': thread['id']} if thread else {'new_thread': True}), **show)
        harness.wait(lambda: self.focused('LumenAssistant'), timeout=10)
        harness.wait(lambda: self.context().get('active_thread_id') == self.broker.active_thread_id, timeout=6)
        harness.pump(.6)
        return self.broker._find_thread_locked(self.broker.active_thread_id)

    def keys(self, *args: str) -> None:
        subprocess.run(['wtype', *args], check=True)
        harness.pump(.3)

    def tile(self, app: str, side: str) -> None:
        self.focus(app)
        self.keys('-M', 'logo', '-k', side, '-m', 'logo')
        harness.pump(.4)

    def taller(self, top: int = 54) -> None:
        """Pull the top edge of Assistant's window up, for more of the conversation."""
        self.move(720, 134)
        self.point('down')
        for y in range(134, top - 1, -8):
            self.move(720, y)
        self.point('up', .6)

    def context(self) -> dict:
        found = self.desktop.mcp._dbus_app_mcp_get_context('org.lumenstep.assistant')
        return found if isinstance(found, dict) else {}

    def perform(self, op: str, **args) -> None:
        done = self.desktop.mcp._dbus_app_mcp_perform('org.lumenstep.assistant', op, args)
        assert done and done.get('ok'), f'{op}: {done}'
        harness.pump(.3)

    # --- Pointer ---

    def point(self, what: str, pause: float = .08) -> None:
        print(what, file=self.pointer.stdin, flush=True)
        harness.pump(pause)

    def move(self, x: float, y: float) -> None:
        self.point(f'{round(x * 1600 / 1440)} {round(y * 1000 / 900)}')

    def away(self) -> None:
        self.move(720, 160)
        self.move(1300, 90)
        harness.pump(.5)

    def controls(self) -> list[dict]:
        print('look', file=self.eyes.stdin, flush=True)
        harness.wait(lambda: select.select([self.eyes.stdout], [], [], 0)[0], timeout=15)
        return json.loads(self.eyes.stdout.readline())

    def find(self, name: str) -> tuple[float, float, float, float]:
        """Where a control of Assistant is on the screen, by the start of its name."""
        for _ in range(12):
            seen = self.controls()
            for control in seen:
                if control['name'].startswith(name) and control['at'][1] > 0:
                    x, y, w, h = control['at']
                    windows = json.loads((self.run / 'lumen-windows').read_text(encoding='utf-8'))
                    window = next(w for w in windows if w['app_id'] == 'LumenAssistant')
                    return window['x'] + x, window['y'] + y, w, h
            harness.pump(.3)
        raise AssertionError(f'No control named {name!r} in {[c["name"] for c in seen]}')

    def click(self, name: str) -> None:
        x, y, w, h = self.find(name)
        self.move(x + min(w / 2, 160), y + h / 2)
        self.point('down')
        self.point('up', .6)

    def scroll(self, steps: int) -> None:
        x, y, w, _ = self.find('Message composer')
        self.move(x + w / 2, y - 120)
        for _ in range(abs(steps)):
            self.point('wheel-down' if steps > 0 else 'wheel-up', .05)
        harness.pump(.4)

    def shot(self) -> None:
        self.away()
        harness.pump(.6)
        subprocess.run(['grim', '/out/picture.png'], check=True)

    # --- Chats ---

    def chat(self, title: str, prompt: str, *, folder: Path | None = None, until: str = 'over', change=None, **script) -> dict:
        """A chat with one turn of the scripted agent. `until` is over, working, question or approval."""
        with self.broker._lock:
            thread = self.broker._create_thread_locked(title=title)
        if folder:
            thread.update(cwd=str(folder), attached_folders=[str(folder)])
        self.turn(thread, prompt, until=until, change=change, **script)
        thread['title'] = title
        thread.pop('title_pending', None)
        self.broker._broadcast_state()
        return thread

    def turn(self, thread: dict, prompt: str, *, until: str = 'over', change=None, **script) -> None:
        (self.run / 'lumen-assistant-test.json').write_text(json.dumps({'delay_ms': 5, **script}), encoding='utf-8')
        self.broker.send_prompt(thread['id'], prompt)
        steps = [s for s in script.get('steps') or () if 'tool' in s]
        reply = lambda: thread['messages'][-1]
        harness.wait(lambda: reply().get('steps') or not thread['running'] or thread.get('pending_approval'), timeout=15)
        if change:
            change()
        if until == 'over':
            harness.wait(lambda: not thread['running'], timeout=60)
        elif until == 'working':
            harness.wait(lambda: sum(s['kind'] == 'tool' for s in reply()['steps']) == len(steps), timeout=30)
        else:
            harness.wait(lambda: thread.get(f'pending_{until}'), timeout=30)

    def date(self, thread: dict, ago: float, took: float = 60, now_since: float = 0) -> None:
        """Say that the turn ended, or was heard of last, `ago` seconds back, and how long it took.

        For a turn at work `took` is how long it has been, and `now_since` how long its action has run."""
        now, reply = time.time(), thread['messages'][-1]
        end = now - ago
        start = end - took
        last = end - now_since
        times = [step[key] for step in reply.get('steps') or () for key in ('started', 'ended') if key in step]
        first, final = reply.get('started', start), max(times, default=0) or 1
        with self.broker._lock:
            for step in reply.get('steps') or ():
                if 'started' in step:
                    lasted = step.get('ended', step['started']) - step['started']
                    step['started'] = start + (step['started'] - first) / max(.01, final - first) * (last - start)
                    if 'ended' in step:  # a command of .4 seconds took 4, and a read next to nothing
                        step['ended'] = min(last, step['started'] + 10 * lasted)
            reply['started'] = start
            if 'ended' in reply:
                reply['ended'] = end
            thread['updated_at'] = start if thread['running'] else end
            thread['activity_at'] = end
            for request in (thread.get('pending_question'), thread.get('pending_approval')):
                if request:
                    request['asked_at'] = end
        self.broker._broadcast_state()
        harness.pump(.4)


def others(stage: Stage) -> None:
    """The chats beside the one on show, the last of them first."""
    stage.date(stage.chat('Print the August tide calendar', 'Make a printable tide calendar for August.',
                          reply='The calendar is in Documents.'), 2 * 86400)
    stage.broker.threads[0]['unread'] = ''
    stopped = stage.chat('Rename the export menu', 'Rename Export to Share.', until='working',
                         steps=[act('Bash', ms=FOREVER, state='running', command='grep -rn Export app')])
    stage.broker.stop_turn(stopped['id'])
    harness.wait(lambda: not stopped['running'])
    stage.date(stopped, 3 * 3600)
    stage.date(stage.chat('Fix the flaky timer test', 'The timer test fails now and then.', steps=[read('tests/test_timer.py')],
                          error='The agent stopped before it finished.'), 26 * 60)
    stage.date(stage.chat('Explain the buoy data format', 'What do the columns mean?', reply='Each row is one reading.'), 9 * 60)
    asks = stage.chat('Move the station list to a file', 'Keep the stations in a file of their own.', until='question',
                      mcp_calls=[{'name': 'ask_question', 'arguments': {
                          'question': 'Which format should the station list use?', 'options': ['CSV', 'JSON']}}])
    stage.date(asks, 4 * 60, 90)


def scene_work_log(stage: Stage) -> None:
    others(stage)
    work = stage.chat(TITLE, ASK, folder=tidewatch(), until='working', steps=[
        *LOOKING, act('Bash', ms=FOREVER, state='running', command='python3 -m tides harbor-point --date 2026-07-04')])
    stage.date(work, 0, 134, 42)
    stage.assistant(work)
    stage.taller()
    stage.shot()


def finished(stage: Stage, answer: str = ANSWER) -> dict:
    project = tidewatch()
    chat = stage.chat(TITLE, ASK, folder=project, steps=[*LOOKING, *FIXING, say(answer)], change=lambda: fix(project))
    stage.date(chat, 40, 407)
    return stage.assistant(chat)


def scene_finished(stage: Stage) -> None:
    others(stage)
    finished(stage)
    stage.shot()


def scene_action(stage: Stage) -> None:
    others(stage)
    finished(stage)
    stage.taller()
    stage.click('Worked for')
    stage.click('Edited 3 files')
    stage.click('Edit tides/table.py')
    stage.scroll(2)
    stage.shot()


def scene_links(stage: Stage) -> None:
    from PIL import Image, ImageDraw, ImageFont
    import math
    project = tidewatch()
    picture = Image.new('RGB', (1200, 360), '#f5f8fd')
    draw = ImageDraw.Draw(picture)
    font = ImageFont.truetype(subprocess.check_output(['fc-match', '-f', '%{file}', 'sans'], text=True), 26)
    level = lambda hour: 175 - 90 * math.cos((hour - 12.75) * 2 * math.pi / 12.4)
    x = lambda hour: 80 + hour * 1060 / 24
    for hour in range(0, 25, 6):
        draw.line((x(hour), 40, x(hour), 305), fill='#d5deec', width=2)
        draw.text((x(hour), 332), f'{hour:02}:00', fill='#42526b', font=font, anchor='mm')
    draw.line([(x(h / 10), level(h / 10)) for h in range(241)], fill='#1766d8', width=7)
    for hour, label in ((.35, '00:21'), (12.75, '12:45')):
        draw.ellipse((x(hour) - 11, level(hour) - 11, x(hour) + 11, level(hour) + 11), fill='#1766d8')
        draw.text((x(hour) + 22, level(hour) - 34), label, fill='#1b2333', font=font, anchor='lm')
    (project / 'charts').mkdir()
    picture.save(project / 'charts/july-4.png')
    line = FIXED.split('\n').index('    if when.tzinfo is None:') + 1
    finished(stage, f"""High tide is right in summer now.

- [table.py:{line}](tides/table.py:{line}) gives each time the zone of its station.
- [chart.py](tides/chart.py) draws its labels in that zone.
- The new test is in `tests/test_summer_time.py`.

![Harbor Point on 4 July](charts/july-4.png)""")
    stage.tile('LumenAssistant', 'Left')
    stage.click(f'table.py:{line}')
    harness.wait(lambda: stage.focused('LumenEditor'), timeout=12)
    harness.pump(1)
    stage.tile('LumenEditor', 'Right')
    stage.focus('LumenAssistant')
    stage.click('Message composer')  # puts away the note that says where the link leads
    stage.focus('LumenEditor')
    stage.shot()


BUOYS = """Each row is one reading from a buoy, oldest first.

| Column | What it holds | Example |
| --- | --- | --- |
| `time` | When it was read, in UTC | 2026-07-04T17:45Z |
| `buoy` | The number painted on the hull | 14 |
| `height` | Meters above the chart’s zero | 2.31 |
| `battery` | Volts. Below 11.8 it needs a visit | 12.6 |

A row with an empty `height` means that the buoy answered but its gauge did not."""


def scene_chats(stage: Stage) -> None:
    others(stage)
    approval = stage.chat('Publish the tide feed', 'Publish the feed to the test server.', until='approval',
                          request_permission={'title': 'Run this command?', 'detail': 'make publish', 'tool': 'Bash'})
    notes = stage.chat('Write the release notes', 'Draft the notes for 2.4.', reply='The draft is in Editor.')
    for chat, ago in ((approval, 60), (notes, 5 * 3600)):
        chat.update(group_id='release', group_title='Tidewatch 2.4')
        stage.date(chat, ago, 100)
    notes['unread'] = ''
    working = stage.chat(TITLE, ASK, folder=tidewatch(), until='working', steps=[
        *LOOKING, act('Bash', ms=FOREVER, state='running', command='python3 -m tides harbor-point')])
    stage.date(working, 0, 134, 42)
    old = next(t for t in stage.broker.threads if t['title'].startswith('Explain'))
    stage.broker.threads.remove(old)
    stage.date(stage.chat('Check the September table', 'Are there gaps in September?', reply='No gaps.'), 12 * 60)
    buoys = stage.chat('Explain the buoy data format', 'What do the columns in the buoy files mean?', reply=BUOYS)
    stage.date(buoys, 3 * 60)
    stage.assistant(buoys)
    stage.taller()
    stage.shot()


# --- The scenes that the site already had ---

NOTES = '# Tidewatch 2.4\n\nDrafting the release.\n\n- Tide times follow the zone of the station\n- The chart prints on one page\n'


def notes_in_editor(stage: Stage) -> Path:
    path = HOME / 'Documents/ReleaseNotes.md'
    path.parent.mkdir(exist_ok=True)
    path.write_text(NOTES, encoding='utf-8')
    stage.open('Editor', path)
    stage.tile('LumenEditor', 'Left')
    return path


def scene_starters(stage: Stage) -> None:
    notes_in_editor(stage)
    stage.assistant(attachment={'kind': 'terminal_error', 'title': 'Selected Error',
                                'text': 'AppController.m:42: error: undefined symbol LMChartDraw'})
    stage.shot()


def scene_mentions(stage: Stage) -> None:
    import test_assistant_mentions as samples
    path = notes_in_editor(stage)
    now = time.time()
    recent = [(path, now - 60)]
    for name, ago in (('tide-table.csv', 600), ('mooring.csv', 4000)):
        (path.parent / name).write_text('time,height\n', encoding='utf-8')
        recent.append((path.parent / name, now - ago))
    samples.write_history(HOME, recent)
    samples.write_recordings(HOME)
    samples.write_calendar(HOME, samples.soon())
    stage.broker.mentions.personal = True
    stage.assistant()
    stage.keys('Review @')
    harness.wait(lambda: len(stage.context().get('mention_suggestions', [])) > 4, timeout=8)
    stage.shot()


SCHEDULE = "MORNING = '07:30'\nEVENING = '17:30'\n\n\ndef departures():\n    return [MORNING, EVENING]\n"


def scene_checkpoints(stage: Stage) -> None:
    project = HOME / 'Projects/HarborProject'
    project.mkdir(parents=True)
    (project / 'harbor_schedule.py').write_text(SCHEDULE, encoding='utf-8')
    (project / 'legacy-pier.md').write_text('# Pier 1\n\nClosed since spring.\n', encoding='utf-8')
    timetable = '# Harbor Timetable\n\n- **08:00** — Morning Ferry (Pier 2)\n- **17:30** — Dusk Ferry (Pier 2)\n\nTimes follow the tide table.\n'

    def change() -> None:
        (project / 'harbor_schedule.py').write_text(SCHEDULE.replace('07:30', '08:00'), encoding='utf-8')
        (project / 'TIMETABLE.md').write_text(timetable, encoding='utf-8')
        (project / 'legacy-pier.md').unlink()

    chat = stage.chat('Move the morning ferry to 08:00',
                      'Move the morning ferry departure to 08:00, write TIMETABLE.md, and remove legacy-pier.md',
                      folder=project, change=change, steps=[
                          read('harbor_schedule.py'), edit('harbor_schedule.py', SCHEDULE, SCHEDULE.replace('07:30', '08:00')),
                          edit('TIMETABLE.md', None, timetable), run('rm legacy-pier.md', ''),
                          say('The morning ferry leaves at **08:00**. I added `TIMETABLE.md` and removed `legacy-pier.md`.')])
    stage.date(chat, 30, 48)
    stage.assistant(chat)
    stage.taller()
    stage.click('3 files changed')
    harness.pump(1)
    stage.shot()


def scene_question(stage: Stage) -> None:
    notes_in_editor(stage)
    chat = stage.chat('Summarize the architecture', 'Summarize the architecture of Tidewatch', folder=tidewatch(), until='question',
                      mcp_calls=[{'name': 'ask_question', 'arguments': {
                          'question': 'How should I organize the Tidewatch architecture notes?',
                          'options': ['(Recommended) Component & Signal Map', 'Release Readiness Checklist',
                                      'Minimal API Summary']}}])
    stage.assistant(chat)
    stage.taller(78)
    stage.perform('set_composer', text='Include performance budgets too')
    stage.scroll(-1)
    stage.shot()


def scene_on_device(stage: Stage) -> None:
    model = dict(id='qwen', label='Qwen 3 · 4B', efforts=[])
    local = dict(id='local', name='On This Device', protocol='inference', installed=True, authState='signed_in',
                 models=[model], vision_models=[], defaultModel='qwen', defaultModelLabel=model['label'])
    draft = {'title': 'Noon Ferry Checklist', 'content': '# Noon Ferry Checklist\n\n- Rain jacket and dry bag\n'
             '- Ticket and Harbor ID\n- Arrive at Pier 4 by 11:45'}
    replies = iter(['<tool_call>' + json.dumps({'name': 'editor_new_note_draft', 'arguments': draft}) + '</tool_call>',
                    'Pack a **rain jacket**, a dry bag and your ticket. Arrive at **Pier 4 by 11:45** for the noon ferry. '
                    'The checklist is open in Editor.'])

    def generate(_provider, _model, _messages, on_text, _cancelled):
        words = next(replies)
        on_text(words)
        return words

    guide = HOME / 'Documents/Harbor-Schedule.md'
    notes_in_editor(stage)
    sections = [f'## Pier {n} Operations\n' + 'Harbor tide table, mooring rules, and buoy maintenance log. ' * 24
                for n in range(1, 14)]
    sections[3] = ('## Pier 4 Noon Ferry & Weather Advisory\nPassengers boarding the 12:00 ferry in rainy weather should '
                   'pack a rain jacket, dry bag, and ticket, and arrive at Pier 4 by 11:45.\n')
    guide.write_text('# North Shore Harbor Guide\n\n' + '\n\n'.join(sections), encoding='utf-8')
    broker = stage.broker
    with patch.object(broker, 'personal', True), patch('local_models.providers', return_value=[local]), \
            patch('local_models.generate', generate):
        broker.refresh_inference()
        broker.set_default_provider('local')
        chat = stage.assistant()
        broker.stage_file_attachment(guide, thread_id=chat['id'])
        harness.pump(.3)
        stage.perform('set_composer', text='What should I bring for a rainy day on the noon ferry, and draft a checklist in Editor?')
        stage.perform('send')
        harness.wait(lambda: len(chat['messages']) == 2 and not chat['running'], timeout=20)
        chat['title'] = 'A rainy day on the noon ferry'
        chat.pop('title_pending', None)
        stage.date(chat, 20, 14)
        stage.focus('LumenAssistant')
        stage.shot()


# Each piece but the first starts a line of its own: how far down, and in what size.
PAGE_14 = 'Tide Gauges' + ''.join(f') Tj /F1 {size} Tf 0 -{down} Td ({text}' for down, size, text in (
    (34, 12, 'Read each gauge at slack water and note the time in UTC.'),
    (18, 12, 'Clean the float well in spring and again in autumn.'),
    (40, 15, 'Known offsets'),
    (26, 12, 'Gauge alpha-14 reads 0.12 m high in July. Subtract the offset.'),
    (18, 12, 'Gauge beta-3 has no offset.'),
    (40, 15, 'When a reading looks wrong'),
    (26, 12, 'Compare it with the table for the station first.'),
    (18, 12, 'Then look at the gauges on either side of it.')))


def scene_preview(stage: Stage) -> None:
    import io
    import plistlib
    from PIL import Image, ImageDraw
    from test_assistant_drivers import AssistantDriversUnitTests
    manual = HOME / 'Documents/FieldManual.pdf'
    manual.parent.mkdir(exist_ok=True)
    manual.write_bytes(AssistantDriversUnitTests._make_pdf(
        [PAGE_14 if n == 14 else f'Harbor Field Manual, page {n}' for n in range(1, 19)]))
    library = HOME / 'GNUstep/Library/LumenReader/Library.plist'
    library.parent.mkdir(parents=True)
    library.write_bytes(plistlib.dumps({'schemaVersion': 1, 'application': 'LumenReader', 'removed': [], 'feeds': [{
        'feedId': 'harbor', 'title': 'Harbor Notes', 'subtitle': '', 'feedURL': 'https://feeds.example.org/harbor.xml',
        'siteURL': 'https://feeds.example.org/', 'folderName': 'Harbor', 'articles': [{
            'articleId': 'gauges', 'feedId': 'harbor', 'title': 'Why Gauges Drift in Summer', 'author': 'Harbor Notes',
            'link': 'https://feeds.example.org/gauges', 'summary': '', 'publishedAt': 1782000000.0, 'read': False,
            'favorite': False, 'contentHTML': '<p>Warm water lifts the float of an older gauge.</p>'}]}]}))
    chart = Image.new('RGB', (480, 260), 'white')
    ImageDraw.Draw(chart).line([(n, 200 - n // 4) for n in range(20, 460)], fill='#1766d8', width=5)
    png = io.BytesIO()
    chart.save(png, 'PNG')
    with stage.broker._lock:
        chat = stage.broker._create_thread_locked()
    chat.update(cwd=str(manual.parent), attached_folders=[str(manual.parent)])
    stage.broker.stage_inspect_attachment(png_bytes=png.getvalue(), ocr_text='Gauge alpha-14, July', open_ui=False)
    stage.broker.show(thread_id=chat['id'])
    harness.wait(lambda: stage.focused('LumenAssistant'), timeout=10)
    stage.turn(chat, 'Cross-check this gauge chart against FieldManual.pdf and my Harbor Notes feed', mcp_calls=[
        {'name': 'preview_search_pdf', 'arguments': {'path': str(manual), 'query': 'alpha-14'}},
        {'name': 'reader_read_article', 'arguments': {'query': 'Gauges Drift'}},
        {'name': 'preview_open_page', 'arguments': {'path': str(manual), 'page': 14, 'find': 'alpha-14', 'open_beside': True}}],
        steps=[say('The chart agrees with both.\n\n- **Page 14** of the manual says that gauge `alpha-14` reads 0.12 m high in '
                   'July.\n- **Why Gauges Drift in Summer** gives the reason: warm water lifts the float.\n\n'
                   'The manual is open at that page.')])
    chat['title'] = 'Check the July gauge chart'
    chat.pop('title_pending', None)
    stage.date(chat, 20, 38)
    stage.assistant(chat)
    harness.wait(lambda: any(w['app_id'] == 'LumenPreview' for w in stage.desktop.switcher.live_windows), timeout=12)
    harness.pump(1)
    stage.tile('LumenAssistant', 'Left')
    stage.tile('LumenPreview', 'Right')
    stage.shot()


def scene_studio(stage: Stage) -> None:
    source = Path('/work/projectcenter/template/Application/AppController.m').read_text(encoding='utf-8')
    head, rest = source.split('    LMForm *form =')
    source = head.replace('PROJECTNAME', 'FieldConverter').replace('@"Reading"', '@"Convert"') + r"""    LMForm *form = [[[LMForm alloc] initWithFrame:frame title:@"Celsius to Fahrenheit"
        action:@"Convert" resultExample:@"-999.9 F (-999.9 C)" delegate:self] autorelease];
    NSTextField *degrees = [form addField:@"celsius" label:@"Temperature (C)" required:YES
        value:@"20" help:@"Enter ambient station reading in Celsius."
        remedy:@"Enter a number from -273 to 999."];
    [[menu insertItemWithTitle:@"Convert" action:@selector(submit:) keyEquivalent:@"r" atIndex:0]
        setTarget:form];
    [window setContentView:form];
    [window setInitialFirstResponder:degrees];
    [window center];
    [window makeKeyAndOrderFront:nil];
}

- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key
{
    NSScanner *scanner = [NSScanner scannerWithString:value];
    double degrees;
    return [scanner scanDouble:&degrees] && [scanner isAtEnd] && degrees >= -273 && degrees <= 999;
}

- (void)submitForm:(LMForm *)form
{
    double celsius = [[form stringForKey:@"celsius"] doubleValue];
    [form showResult:[NSString stringWithFormat:@"%.1f F (%.1f C)", celsius * 9 / 5 + 32, celsius]];
}

@end
"""
    projects = HOME / 'Documents/Projects'
    projects.mkdir(parents=True)
    path = str(projects / 'FieldConverter')
    chat = stage.broker._create_thread_locked()
    chat.update(mode='full_access', cwd=str(projects), attached_folders=[str(projects)])
    stage.broker.show(thread_id=chat['id'])
    harness.wait(lambda: stage.focused('LumenAssistant'), timeout=10)
    stage.turn(chat, 'Build a native Celsius-to-Fahrenheit converter and launch it', mcp_calls=[
        {'name': 'projectcenter_create_project', 'arguments': {'project_name': 'FieldConverter', 'template': 'form',
                                                               'directory': str(projects), 'app_controller_m': source}},
        {'name': 'projectcenter_build_project', 'arguments': {'path': path}},
        {'name': 'projectcenter_open_project', 'arguments': {'path': path, 'action': 'run_app', 'open_beside': True}}],
        steps=[say('**FieldConverter** is built and running. It is a single `LMForm` window that converts a reading when you '
                   'press Return, and the build had no warnings.')])
    chat['title'] = 'Build a unit converter'
    chat.pop('title_pending', None)
    stage.date(chat, 15, 52)
    stage.assistant(chat)
    app = lambda: next((w['app_id'] for w in stage.desktop.switcher.live_windows if 'FieldConverter' in w['app_id'] + w['title']), None)
    harness.wait(app, timeout=15)
    harness.pump(1)
    name = app()
    stage.tile('LumenAssistant', 'Right')
    stage.tile(name, 'Left')
    stage.keys('-k', 'Return')
    stage.shot()


SCENES = {name[6:].replace('_', '-'): scene for name, scene in list(globals().items()) if name.startswith('scene_')}
DARK = {'action', 'chats', 'question', 'preview'}

if __name__ == '__main__':
    name = sys.argv[1]
    stage = Stage('dark' if name in DARK else 'light')
    try:
        SCENES[name](stage)
    except BaseException:
        subprocess.run(['grim', '/out/failed.png'], check=False)
        raise
    finally:
        for child in (stage.eyes, stage.pointer):
            child.kill()
        stage.broker.shutdown()
        stage.desktop.mcp.shutdown()
        stage.desktop.clipboard.shutdown()
        if stage.desktop.layers:
            stage.desktop.layers.stop()
    os._exit(0)
