# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable desktop test, called from console-test inside Podman."""
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import select
import socket
import subprocess
import time
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__')

TEMPLATE = 'up-next-calendar'


def call(*args, ok=True, text=None):
    proc = subprocess.run(['lumen', *args, '--json'], input=text, text=True,
                          capture_output=True, timeout=10)
    assert (proc.returncode == 0) == ok, (args, proc)
    data = json.loads(proc.stdout)
    print(args, str(data)[:250], flush=True)
    return data


def wait_for(predicate):
    end = time.monotonic() + 9
    while time.monotonic() < end:
        if predicate():
            return
        time.sleep(.15)
    raise AssertionError('Timed out waiting for desktop')


def event(proc, topic):
    assert select.select([proc.stdout], [], [], 6)[0], f'Missing {topic} event'
    data = json.loads(proc.stdout.readline())
    assert data.get('topic') == topic, data
    return data


def stream(topic):
    return subprocess.Popen(['lumen', 'events', topic, '--json'], stdout=subprocess.PIPE, bufsize=0)


def place_widget(runtime):
    # The console drafts and previews. Placing a widget is a choice made in Studio.
    with socket.socket(socket.AF_UNIX) as peer:
        peer.connect(str(runtime/'lumen-widgets.sock'))
        peer.sendall(json.dumps(dict(op='place_template', template_id=TEMPLATE)).encode() + b'\n')
        wait_for(lambda: call('widgets')['widgets'])


def check_widgets():
    widget, = call('widgets')['widgets']
    wid = widget['id']
    assert call('widgets', 'show', wid)['widget']['name'] == widget['name']
    assert not call('widgets', 'disable')['enabled']
    assert call('widgets')['widgets'][0]['state'] == 'hidden'
    assert call('widgets', 'enable')['enabled']
    assert call('widgets', 'peek')['quick_peek']
    assert not call('widgets', 'peek')['quick_peek']
    call('widgets', 'scene', wid, 'Writing')
    assert call('scene', 'show', 'Writing')['widgets'] == [dict(id=wid, name=widget['name'])]
    call('widgets', 'scene', wid, 'Missing', ok=False)
    call('widgets', 'remove', wid)
    assert not call('widgets')['widgets']
    assert call('widgets', 'undo')['restored'] == wid
    assert call('widgets')['widgets'][0]['scene'] == 'Writing'
    draft = call('widgets', 'create', 'A countdown to the field trip')
    assert draft['validation']['valid'] and draft['validation']['cells_passed'] == draft['validation']['cell_count'] == 16
    wait_for(lambda: any(w['app_id'] == 'LumenWidgets' for w in call('windows')['windows']))
    path = Path('/tmp/Shared.lumenwidget')
    path.write_text(json.dumps(dict(format='lumenwidget/1', bundle=draft['draft'], source_py=None)))
    assert call('widgets', 'validate', str(path))['valid']
    assert call('widgets', 'import', str(path))['name'] == draft['draft']['name']
    path.write_text(json.dumps(dict(format='lumenwidget/1', bundle=dict(draft['draft'], empty=''))))
    assert not call('widgets', 'validate', str(path), ok=False)['valid']
    assert len(call('widgets')['widgets']) == 1


def main():
    assert os.environ['WLR_BACKENDS'] == 'headless' and Path('/run/.containerenv').exists()
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    wait_for(lambda: list(runtime.glob('lumen-console-*.sock')))
    wait_for(lambda: call('windows')['windows'])
    from test_console_selection_context import check_session as check_selection
    check_selection()
    from test_console_summon import check_session
    check_session()
    assert call('status')['reduced_motion'] == (os.environ['LUMEN_REDUCED_MOTION'] == 'YES')
    for arg in ('apps', 'workspace', 'doctor', 'privacy', 'audio', 'network',
                'bluetooth', 'power', 'displays', 'jobs', 'settings', 'notifications'):
        call(arg)
    call('capture', 'status')
    for topic in ('jobs', 'windows', 'notifications'):
        with stream(topic) as proc:
            try:
                event(proc, topic)
                if topic == 'notifications':
                    call('notify', 'Build complete')
                    call('quiet', 'on')
                    assert event(proc, topic)['dnd']
                    call('quiet', 'off')
            finally:
                proc.terminate()
    call('quiet', '30m')
    call('quiet', 'off')
    call('theme', 'dark')
    call('windows', 'tile', '@Editor', 'left')
    call('scene', 'save', 'Writing')
    call('windows', 'tile', '@Editor', 'restore')
    call('theme', 'light')
    assert call('scene', 'apply', 'Writing', '--dry-run')['changes']
    assert call('theme')['value'] == 'light'
    assert not call('scene', 'apply', 'Writing')['skipped']
    assert call('theme')['value'] == 'dark'
    call('undo')
    assert call('theme')['value'] == 'light'
    lock = runtime/'locked'
    with stream('workspace') as proc:
        assert event(proc, 'workspace')['active'] == 1
        lock.touch(exist_ok=False)
        try:
            call('windows', ok=False)
            call('theme', 'dark', ok=False)
            assert proc.wait(timeout=6) == 1
            assert 'error' in json.loads(proc.stdout.readline())
        finally:
            lock.unlink()
            proc.terminate()
    call('theme', 'dark')

    def type_in(text='', *keys):
        command = ['wtype', '-s', '160']
        if text:
            command += ['-d', '20', text]
        for key in keys:
            command += ['-k', key]
        subprocess.run(command, check=True)
        time.sleep(.45)

    def ctrl(key):
        subprocess.run(['wtype', '-M', 'ctrl', '-k', key, '-m', 'ctrl'], check=True)
        time.sleep(.5)

    def shot(name):
        subprocess.run(['grim', f'/out/{name}.png'], check=True)

    def terminal_open():
        return any(w['app_id'] == 'LumenTerminal' for w in call('windows')['windows'])

    def pane():
        return subprocess.check_output(['tmux', '-L', 'lumenstep-terminal', 'capture-pane', '-p'], text=True)

    def expect(label):
        try:
            wait_for(lambda: label in pane())
        except AssertionError:
            raise AssertionError((label, pane())) from None

    # Use All Apps in the offline catalog before trying the shell command.
    subprocess.run(['/usr/lib/lumenstep/show-apps'], check=True)
    time.sleep(.7)
    type_in('lumen')
    shot('lumen-search')
    type_in('', 'Return')
    wait_for(terminal_open)
    time.sleep(.6)
    shot('lumen-launch')

    def left():
        # A press before the console reads the keyboard is lost.
        if terminal_open():
            ctrl('d')
        return not terminal_open()
    wait_for(left)
    call('open', 'Terminal')
    wait_for(terminal_open)

    # Read the actual Terminal pane, including the confirmation boundaries.
    time.sleep(.6)
    type_in(' lumen && touch /tmp/console-exited', 'Return')
    # Let the light cross the wordmark first.
    time.sleep(1.5)
    shot('home')
    # Check the actual prompt. The transcript also contains the commands.
    def prompt():
        return pane().splitlines()[-3].strip().removeprefix('❯').strip()

    type_in('/examples', 'Return')
    expect('Examples')
    shot('examples')
    type_in('memory', 'Return')
    assert prompt() == "What's using all my memory?", pane()
    ctrl('u')
    type_in("What's hogging my RAM?", 'Return')
    expect('Memory use')
    shot('memory-request')
    type_in('', 'Escape')
    type_in('/help', 'Return')
    type_in('/help windows', 'Return')
    expect('lumen windows')
    type_in('', 'Up')
    assert prompt() == '/help windows', pane()
    shot('recall')
    type_in('', 'Up')
    assert prompt() == '/help', pane()
    type_in('', 'Down', 'Return')
    assert not prompt().startswith('/help'), pane()
    type_in('', 'Up', *(['BackSpace'] * len('windows')))
    type_in('apps', 'Return')
    expect('lumen apps')
    type_in('unfinished')
    type_in('', 'Up')
    assert prompt() == '/help apps', pane()
    type_in('', 'Down')
    assert prompt() == 'unfinished', pane()
    ctrl('u')
    # Search the desktop and previous output without executing a suggested command.
    ctrl('t')
    expect('Transcript')
    shot('transcript')
    type_in('applications', 'Return')
    expect('Collapse')
    type_in('c')
    expect('Copied output')
    copied = subprocess.check_output(['wl-paste'], stdin=subprocess.DEVNULL, text=True, timeout=3)
    assert 'lumen apps' in copied and '/help apps' not in copied, copied
    type_in('', 'Tab')
    assert prompt() == '/help apps', pane()
    ctrl('u')
    type_in('/windwos', 'Return')
    expect('Did you mean')
    shot('corrections')
    type_in('', 'Return')
    assert prompt() == '/windows', pane()
    ctrl('u')
    notes = Path.home()/'Documents'/'Editor Notes.md'
    notes.parent.mkdir(exist_ok=True)
    notes.write_text('# Editor notes\n\nMeet by the pier.')
    type_in('/find editor', 'Return')
    expect('APPLICATIONS')
    expect('Editor Notes.md')
    shot('find')
    type_in('', 'Tab')
    expect('/windows focus')
    ctrl('u')
    type_in('/files ~/Doc', 'Tab')
    expect('/files ~/Documents/')
    type_in('E')
    shot('paths')
    type_in('', 'Tab')
    expect("'~/Documents/Editor Notes.md'")
    ctrl('u')
    type_in('/help windows')
    ctrl('w')
    ctrl('y')
    assert prompt() == '/help windows', pane()
    ctrl('u')
    type_in('/help ap')
    expect('→ accept')
    type_in('', 'Right')
    assert prompt() == '/help apps', pane()
    ctrl('u')
    type_in('/find type:note editor', 'Return')
    expect('Editor Notes.md')
    ctrl('o')
    expect('Quick Look')
    expect('Meet by the pier')
    shot('quicklook')
    type_in('', 'Escape', 'Escape')
    type_in('/layout', 'Return')
    expect('Layout')
    expect('Terminal')
    shot('layout')
    type_in('', 'Escape')
    type_in('/split status', 'Return')
    expect('Pane 2/2')
    shot('split')
    type_in('', 'F12')
    type_in('/bg doctor storage', 'Return')
    type_in('', 'F8')
    expect('Completed')
    shot('background')
    type_in('', 'F12')
    ctrl('p')
    type_in('editor')
    expect('Editor Notes.md')
    shot('palette-desktop')
    type_in('', 'Escape')
    notes.unlink()
    # Use local calendar days, including across a daylight saving change.
    downloads = Path.home()/'Downloads'
    downloads.mkdir(exist_ok=True)
    older = downloads/'Survey.pdf'
    newer = downloads/'Today.pdf'
    import cairo
    with cairo.PDFSurface(str(older), 240, 320) as pdf:
        ctx = cairo.Context(pdf)
        for page in ('Survey', 'Findings'):
            ctx.move_to(30, 45)
            ctx.show_text(page)
            ctx.show_page()
    newer.touch()
    yesterday = (datetime.now() - timedelta(days=1)).replace(hour=12).timestamp()
    os.utime(older, (yesterday, yesterday))
    type_in('Find the PDF I downloaded yesterday', 'Return')
    expect(older.name)
    assert newer.name not in pane(), pane()
    shot('downloads')
    ctrl('o')
    expect('Page 1/2')
    type_in('', 'Page_Down')
    expect('Page 2/2')
    shot('pdf')
    type_in('', 'Escape', 'Escape')
    type_in('Show me the folder it is in', 'Return')
    expect('Reveal in Files')
    expect(older.name)
    shot('follow-up')
    type_in('', 'Escape')
    type_in('/files browse ~/Downloads', 'Return')
    expect(older.name)
    shot('explorer')
    type_in('/Survey', 'Return')
    type_in('n')
    ctrl('u')
    type_in('Results.pdf', 'Return')
    expect('Rename · 1 file')
    assert older.is_file()
    type_in('', 'Tab', 'space')
    expect('Rename complete')
    assert not older.exists()
    (downloads/'Results.pdf').unlink()
    newer.unlink()
    type_in('', 'Escape', 'Escape')
    type_in('/clear', 'Return')
    ctrl('p')
    expect('Command palette')
    type_in('hlth')
    expect('/health')
    ctrl('f')
    shot('palette')
    type_in('', 'Tab')
    expect('/health')
    ctrl('u')
    type_in('/home', 'Return')
    expect('Live')
    shot('activity-home')
    type_in('c')
    expect('Home sections')
    shot('custom-home')
    type_in('', 'Escape', 'Escape')
    type_in('/health', 'Return')
    expect('System health')
    shot('health')
    type_in('', 'Escape')
    type_in('/health save Morning', 'Return')
    expect('Save snapshot')
    type_in('', 'Page_Down')
    type_in('y')
    expect('Saved snapshot Morning')
    type_in('', 'Escape')
    type_in('/health compare Morning', 'Return')
    expect('Morning → Now')
    shot('health-compare')
    type_in('', 'Escape')
    # Verify the real launcher review with a disposable source tree.
    project = Path.home()/'Studio'
    for path in ('desktop/shell.py', 'login/local_install.py'):
        (project/path).parent.mkdir(parents=True, exist_ok=True)
        (project/path).touch()
    (project/'lumen').write_text('#!/bin/sh\necho "Sample build finished"\n')
    (project/'lumen').chmod(0o700)
    have_git = Path('/usr/bin/git').exists()
    if have_git:
        def git(*args):
            subprocess.run(['/usr/bin/git', '-c', 'user.name=Alex', '-c', 'user.email=alex@example.test',
                            *args], cwd=project, check=True)
        git('init', '-b', 'main')
        sample = project/'desktop'/'battery.py'
        sample.write_text('def percent(remaining, capacity):\n    return int(100 * remaining / capacity)\n')
        git('add', '.')
        git('commit', '-m', 'Show battery charge')
        sample.write_text('def percent(remaining, capacity):\n    if capacity <= 0:\n        return None\n'
                          '    return round(100 * remaining / capacity)\n')
    ctrl('o')
    expect('Choose a file')
    type_in('Studio', 'Return')
    expect('Home  ›  Studio')
    shot('file-picker')
    ctrl('o')
    expect('/project ')
    type_in('', 'Return')
    expect('Project')
    shot('project')
    type_in('b')
    expect('Review build')
    shot('build-review')
    type_in('y')
    expect('Sample build finished')
    shot('build-log')
    type_in('', 'Escape')
    type_in('/dev release', 'Return')
    expect('Release readiness')
    shot('release-readiness')
    type_in('', 'Escape')
    if have_git:
        type_in('/git', 'Return')
        expect('desktop/battery.py')
        type_in('', 'Return')
        expect('if capacity <= 0')
        shot('git-diff')
        type_in('m')
        expect('Review team draft')
        shot('git-review')
        type_in('', 'Escape', 'Escape', 'Escape')
        type_in('/release', 'Return')
        expect('CI not checked')
        shot('release')
        type_in('', 'Escape')
    type_in('/sta')
    shot('completion')
    type_in('', 'F1')
    expect('Keyboard shortcuts')
    shot('keyboard')
    type_in('', 'Escape')
    expect('/sta')
    ctrl('u')
    type_in('/')
    shot('commands')
    type_in('windows', 'Return')
    shot('windows')
    type_in('editor')
    expect('Enter Focus')
    shot('window-filter')
    type_in('', 'Right')
    expect('Tile left')
    shot('window-actions')
    type_in('', 'Left', 'Return')
    wait_for(lambda: any(w['app_id'] == 'LumenEditor' and w['focused'] for w in call('windows')['windows']))
    call('windows', 'focus', '@Terminal')
    wait_for(lambda: any(w['app_id'] == 'LumenTerminal' and w['focused'] for w in call('windows')['windows']))
    type_in('/apps', 'Return')
    expect('Type to filter')
    shot('apps-list')
    type_in('editor')
    expect('Enter Open')
    shot('apps-filter')
    type_in('', 'Return')
    expect('Opening Editor')
    call('windows', 'focus', '@Terminal')
    wait_for(lambda: any(w['app_id'] == 'LumenTerminal' and w['focused'] for w in call('windows')['windows']))
    type_in('/workspace', 'Return')
    expect('Enter Switch')
    shot('workspace-list')
    type_in('', 'Escape')
    type_in('/windows', 'Return')
    type_in('', 'Tab', 'Down')
    shot('actions')
    type_in('', 'Escape')
    type_in('@')
    shot('targets')
    type_in('', 'Tab')
    shot('references')
    type_in('', 'Escape', 'Escape')
    type_in('/scene edit Writing ')
    shot('edit-scene')
    type_in('launch on', 'Return')
    assert call('scene', 'show', 'Writing')['scene']['launch']
    type_in('/scene apply Writing', 'Return')
    shot('review')
    type_in('y')
    shot('applied')
    def placement():
        return next(w['placement'] for w in call('windows')['windows'] if w['app_id'] == 'LumenEditor')

    wait_for(lambda: placement() == 'left')
    type_in('/undo', 'Return')
    wait_for(lambda: placement() == 'floating')
    type_in('/clear', 'Return')
    wait_for(lambda: call('bluetooth')['devices'])
    # Plan from English, edit a step, check the approval boundary, then undo.
    notes = Path.home()/'Documents'/'Notes.md'
    notes.parent.mkdir(exist_ok=True)
    notes.write_text('# Writing session')
    request = ('Set up my writing environment, silence notifications for two hours, '
               'open my notes and connect my headphones.')

    def headphones():
        return next(d['connected'] for d in call('bluetooth')['devices'] if d['name'] == 'Studio Headphones')

    call('bluetooth', 'disconnect', 'Studio Headphones')
    wait_for(lambda: not headphones())
    type_in('/doctor audio', 'Return')
    expect('Connect Studio Headphones')
    type_in('i')
    expect('Evidence')
    shot('doctor-inspect')
    type_in('', 'Escape', 'Escape')
    assert not headphones()
    question = "Why aren't my headphones working?"
    diagnosis = call('diagnose', question)
    assert diagnosis['steps'] and diagnosis['steps'][0][:2] == ['bluetooth', 'connect'], diagnosis
    type_in(question, 'Return')
    shot('diagnosis')
    type_in('', 'Return', 'Return')
    shot('fix-review')
    assert not headphones()
    type_in('y')
    wait_for(headphones)
    time.sleep(.7)
    shot('verified')
    type_in('', 'Escape')
    call('bluetooth', 'disconnect', 'Studio Headphones')
    wait_for(lambda: not headphones())
    before = call('theme')['value']
    preview = call('plan', request)
    assert preview['ready'] and [s['argv'][0] for s in preview['steps']] == ['scene','quiet','notes','bluetooth']
    assert not headphones() and not call('quiet')['dnd']
    type_in(request, 'Return')
    shot('plan')
    type_in('', 'Down')
    type_in('e')
    ctrl('u')
    type_in('Silence notifications for one hour', 'Return')
    type_in('', 'Return')
    shot('plan-review')
    assert placement() == 'floating' and not call('quiet')['dnd'] and not headphones()
    type_in('y')
    wait_for(headphones)
    wait_for(lambda: any(notes.name in w['title'] for w in call('windows')['windows']))
    assert 3500 < call('quiet')['remaining_seconds'] <= 3600
    assert placement() == 'left'
    call('windows', 'focus', '@Terminal')
    time.sleep(.5)
    shot('plan-result')
    type_in('u')
    shot('plan-undo')
    type_in('y')
    wait_for(lambda: placement() == 'floating')
    assert call('theme')['value'] == before and not call('quiet')['dnd'] and headphones()
    time.sleep(.4)
    type_in('', 'Escape')
    type_in('Switch to dark mode and organize all my bookmarks', 'Return')
    type_in('', 'Return')
    shot('plan-blocked')
    type_in('', 'Escape')
    assert call('theme')['value'] == before
    type_in('/clear', 'Return')
    type_in('/bluetooth', 'Return')
    type_in('', 'Down')
    shot('devices')
    type_in('', 'Escape')
    type_in('/bluetooth connect "Lumen Keyboard"', 'Return')
    type_in('y')
    wait_for(lambda: any(d['connected'] and d['name'] == 'Lumen Keyboard' for d in call('bluetooth')['devices']))
    type_in('/network', 'Return')
    shot('network-dashboard')
    type_in('/network vpn connect "Home VPN"', 'Return')
    shot('network')
    type_in('', 'Escape')
    assert 'Home VPN' not in call('network')['vpns']
    type_in('/network vpn connect "Home VPN"', 'Return')
    type_in('y')
    wait_for(lambda: 'Home VPN' in call('network')['vpns'])
    type_in('/doctor network', 'Return')
    expect('Findings')
    type_in('i')
    expect('Evidence')
    shot('doctor-network')
    type_in('', 'Escape', 'Escape')
    assert not call('quiet')['dnd']
    type_in('/quiet 30m', 'Return')
    type_in('/activity quiet', 'Return')
    expect('Do Not Disturb')
    shot('activity')
    type_in('u')
    expect('Review undo')
    assert call('quiet')['dnd']
    type_in('y')
    expect('Undo results')
    assert not call('quiet')['dnd']
    type_in('', 'Escape')
    type_in('/record Focus', 'Return')
    type_in('/quiet 30m', 'Return')
    type_in('/record stop', 'Return')
    type_in('/session Studio', 'Return')
    type_in('/pin /run Focus', 'Return')
    type_in('/desk save Studio', 'Return')
    expect('Restore session and pins')
    type_in('', 'Return')
    type_in('y')
    expect('Saved desk')
    type_in('', 'Escape')
    type_in('/desk Studio', 'Return')
    shot('desk')
    type_in('', 'Return')
    expect('1 pinned')
    type_in('y')
    expect('Done · Restore session and pins')
    type_in('', 'Escape')
    type_in('/status', 'Return')
    shot('status')
    ctrl('f')
    shot('wide-status')
    ctrl('b')
    type_in('', 'Return')
    expect('All CPU cores')
    shot('graph')
    type_in('', 'Escape')
    type_in('p')
    expect('My processes')
    shot('processes')
    type_in('', 'Escape')
    type_in('d')
    expect('Home volume')
    shot('disk')
    type_in('', 'Escape')
    type_in('c')
    expect('Visible panels')
    type_in('', 'Escape')
    type_in('', 'Escape')
    type_in('/bookmark', 'Return')
    type_in('/jobs', 'Return')
    shot('jobs')
    type_in('/audio', 'Return')
    shot('audio')
    type_in('', 'Escape')
    # A nested desktop must never read or change the host's power settings.
    assert not call('power')['available']
    call('power', 'awake', '1h', ok=False)
    call('power', 'keep-unlocked', '1h', '--dry-run', ok=False)
    assert not call('plan', 'Keep awake for an hour', ok=False)['ready']
    type_in('/power', 'Return')
    shot('power')
    type_in('', 'Escape')
    ctrl('r')
    type_in('st')
    shot('history')
    type_in('', 'Escape')
    type_in('/session off', 'Return')
    type_in('/session Studio', 'Return')
    type_in('', 'Tab')
    shot('session')
    type_in('', 'Escape')
    type_in('/session off', 'Return')
    session = Path(os.getenv('XDG_STATE_HOME') or Path.home()/'.local/state')/'lumenstep/console-sessions/Studio.json'
    saved = json.loads(session.read_text())
    assert saved['pins'] == ['/run Focus'] and 'windows' in saved['bookmarks']['/status'], saved
    assert call('run', 'Focus', '--dry-run')['steps'] == [['quiet', '30m']]
    call('quiet', 'off')
    type_in('/run Focus', 'Return')
    assert not call('quiet')['dnd']
    type_in('y')
    assert call('quiet')['dnd']
    shot('workflow')
    type_in('/clear', 'Return')
    type_in('/center', 'Return')
    expect('Center')
    shot('center')
    type_in('', 'Escape')
    type_in('', 'F11')
    expect('Navigate')
    shot('sidebar')
    type_in('', 'Down', 'Return')
    expect('Outstanding tasks')
    shot('today')
    type_in('', 'Escape')
    for command, label in (('/inbox missed', 'Inbox · Missed'), ('/themes', 'Choose theme'),
                           ('/context', 'Pinned context'), ('/dev failures', 'Failures')):
        type_in(command, 'Return')
        expect(label)
        shot(command[1:].replace(' ', '-'))
        type_in('', 'Escape')
    type_in('/demo', 'Return')
    expect('Fictional desktop')
    shot('sample-desktop')
    type_in('', 'Escape')
    expect('Leave sample desktop?')
    type_in('y')
    type_in('/tour', 'Return')
    type_in('', 'Tab', 'Return', 'Return')
    expect('Unsent reply')
    shot('guided-tour')
    type_in('', 'Escape')
    type_in('', 'Escape')
    expect('Leave sample desktop?')
    type_in('y')
    type_in('/help apps', 'Return')
    type_in('/help windows', 'Return')
    ctrl('e')
    type_in('/help audio', 'Return')
    expect('▸ /help windows')
    shot('folded-results')
    type_in('/models', 'Return')
    expect('Models & AI')
    type_in('', 'Escape')
    type_in('Every weekday at 9am if on AC power silence notifications for 30 minutes', 'Return')
    expect('Weekdays at 09:00')
    type_in('d')
    expect('Nothing ran or changed')
    shot('automation-dry-run')
    type_in('', 'Escape')
    type_in('e')
    expect('Run this copy')
    type_in('y')
    expect('Disable automation')
    shot('automation')
    type_in('ey')
    expect('Disabled')
    type_in('', 'Escape')
    type_in('', 'Escape')
    samples = Path.home() / 'Documents'
    samples.mkdir(exist_ok=True)
    for suffix in ('A', 'B', 'C'):
        (samples / f'December release {suffix}.md').write_text(f'# Release {suffix}\n\nChanges for December')
    type_in('Find everything related to the December release', 'Return')
    expect('December release A.md')
    type_in('', 'Escape')
    type_in('Just show me the documents', 'Return')
    expect('From your search')
    shot('search-documents')
    type_in('', 'Escape')
    type_in('Open the two most recent ones side by side', 'Return')
    expect('y Open both')
    type_in('y')
    expect('Right · Quick Look')
    shot('search-pair')
    type_in('', 'Escape')
    type_in('/dev', 'Return')
    expect('Developer tools')
    type_in('', 'Down')
    shot('developer')
    type_in('', 'Return')
    expect('Build queue')
    type_in('', 'Escape')
    type_in('/back', 'Return')
    expect('Build queue')
    type_in('', 'Escape')
    type_in('/workflow rename Focus Study', 'Return')
    assert call('workflow', 'show', 'Study')['steps'] == [['quiet', '30m']]
    type_in('/workflow insert Study 2 quiet 1h', 'Return')
    shot('edit-workflow')
    type_in('y')
    assert len(call('workflow', 'show', 'Study')['steps']) == 2
    type_in('/workflow delete Study 2', 'Return')
    type_in('y')
    call('quiet', 'off')
    type_in('/trigger workspace Study', 'Return')
    type_in('y')
    assert not call('quiet')['dnd']
    with stream('workspace') as proc:
        try:
            assert event(proc, 'workspace')['active'] == 1
            call('workspace', 'create', 'Studio')
            assert len(event(proc, 'workspace')['workspaces']) == 2
        finally:
            proc.terminate()
    call('workspace', 'switch', '2')
    wait_for(lambda: call('quiet')['dnd'])
    call('workspace', 'switch', '1')
    wait_for(lambda: call('workspace')['active'] == 1)
    time.sleep(.5)
    shot('trigger')
    type_in('', 'Escape')
    call('quiet', 'off')
    call('workspace', 'switch', '2')
    wait_for(lambda: call('workspace')['active'] == 2)
    call('workspace', 'switch', '1')
    wait_for(lambda: call('workspace')['active'] == 1)
    time.sleep(.4)
    assert not call('quiet')['dnd']
    call('quiet', '30m')
    type_in('/workflow remove Study', 'Return')
    shot('workflow-remove')
    type_in('', 'Escape')
    assert call('workflow')['workflows'] == ['Study']
    type_in('/workflow remove Study', 'Return')
    type_in('y')
    assert not call('workflow')['workflows']
    # The workflow editor saves data only. A separately approved background
    # schedule must ignore its first sample and stop without deleting the source.
    call('quiet', 'off')
    type_in('/edit Evening', 'Return')
    type_in('a')
    type_in('/quiet 30m', 'Return')
    type_in('s')
    expect('Review workflow')
    shot('workflow-editor')
    type_in('y')
    assert call('workflow', 'show', 'Evening')['steps'] == [['quiet', '30m']]
    type_in('/schedule on workspace Evening', 'Return')
    expect('Arm schedule')
    shot('schedule')
    type_in('y')
    # The automation disabled earlier keeps its own copy of the steps, so it outlived the workflow it was made from.
    assert call('schedule')['schedules'] == ['Evening', 'Focus']
    time.sleep(3)
    assert not call('quiet')['dnd']
    call('workspace', 'switch', '2')
    wait_for(lambda: call('quiet')['dnd'])
    call('workspace', 'switch', '1')
    wait_for(lambda: call('workspace')['active'] == 1)
    call('windows', 'focus', '@Terminal')
    time.sleep(3)  # Allow the second workspace event to settle before review.
    type_in('/schedule stop Evening', 'Return')
    expect('Stop schedule')
    type_in('y')
    assert call('schedule')['schedules'] == ['Focus']
    assert call('workflow', 'show', 'Evening')['steps'] == [['quiet', '30m']]
    type_in('/remote add studio alex@studio.test', 'Return')
    type_in('y')
    type_in('/remote', 'Return')
    expect('alex@studio.test')
    shot('remotes')
    type_in('c')
    expect('Open Lumen on studio')
    type_in('', 'Escape')
    type_in('', 'Escape')
    type_in('/clear', 'Return')
    type_in('/recover report', 'Return')
    shot('recovery')
    assert 'report' in call('recover', 'report')
    fixture = runtime / 'lumen-assistant-test.json'
    fixture.write_text(json.dumps({'reply': '```lumen\n/quiet off\n/theme light\n```', 'delay_ms': 10}))
    type_in('I want my alerts back and a lighter desktop', 'Return')
    expect('No local match')
    shot('request-options')
    type_in('a')
    expect('Send plan request')
    shot('assistant-plan-review')
    agent = call('assistant', 'list')['threads'][0]['id']
    assert not call('assistant', 'read', agent)['messages']
    type_in('y')
    wait_for(lambda: len(call('assistant', 'read', agent)['messages']) == 2)
    wait_for(lambda: not call('assistant', 'read', agent)['running'])
    time.sleep(.5)
    ctrl('y')
    shot('plan-agent')
    type_in('', 'Return')
    assert call('quiet')['dnd']
    type_in('y')
    wait_for(lambda: not call('quiet')['dnd'])
    time.sleep(.5)
    type_in('u')
    type_in('y')
    wait_for(lambda: call('quiet')['dnd'])
    time.sleep(.5)
    type_in('', 'Escape')
    type_in('', 'Escape')
    type_in('/clear', 'Return')
    fixture.write_text(json.dumps({'reply': '## Save your writing layout\nArrange your windows, then run this in Lumen.\n```lumen\n/scene save Writing\n```\n| Command | Effect |\n| --- | --- |\n| /scene Writing | Review the layout |\n| /undo | Reverse the restore |', 'delay_ms': 95}))
    type_in('/chat new', 'Return')
    tid = call('assistant', 'list')['threads'][0]['id']
    ctrl('g')
    shot('agents')
    type_in('', 'Escape')
    type_in('Describe @')
    shot('mention')
    type_in('', 'Tab')
    shot('mention-windows')
    ctrl('u')
    type_in('How do I save my writing layout?')
    subprocess.run(['wtype', '-M', 'shift', '-k', 'Return', '-m', 'shift'], check=True)
    type_in('Show an example.')
    shot('multiline')
    type_in('', 'Return')
    shot('chat-review')
    type_in('', 'Escape')
    assert not call('assistant', 'read', tid)['messages']
    type_in('', 'Return')
    type_in('y')
    wait_for(lambda: len(call('assistant', 'read', tid)['messages']) == 2)
    assert '\nShow an example.' in call('assistant', 'read', tid)['messages'][0]['text']
    assert tid in {row['id'] for row in call('assistant', 'search', 'show an example')['threads']}
    wait_for(lambda: not call('assistant', 'read', tid)['running'])
    time.sleep(.35)
    shot('chat')
    type_in('', 'Escape')
    type_in('/chat ' + tid, 'Return')
    fixture.write_text(json.dumps({'request_permission': {'title': 'Count lines in FieldNotes.md?', 'detail': 'wc -l /tmp/FieldNotes.md'}}))
    type_in('Show a sample.', 'Return')
    type_in('y')
    assert call('assistant', 'read', tid)['running']
    ctrl('p')
    shot('chat-permission')
    type_in('n')
    wait_for(lambda: not call('assistant', 'read', tid)['running'])
    assert 'denied' in call('assistant', 'read', tid)['messages'][-1]['text']
    type_in('Show a second sample.', 'Return')
    type_in('y')
    wait_for(lambda: call('assistant', 'read', tid)['running'])
    subprocess.run(['wtype', '-M', 'ctrl', '-k', 'o', '-m', 'ctrl'], check=True)
    wait_for(lambda: any(w['app_id'] == 'LumenAssistant' and w['focused'] for w in call('windows')['windows']))
    assert call('assistant', 'read', tid)['running']
    call('windows', 'focus', '@Terminal')
    wait_for(lambda: any(w['app_id'] == 'LumenTerminal' and w['focused'] for w in call('windows')['windows']))
    subprocess.run(['wtype', '-M', 'ctrl', '-k', 'x', '-m', 'ctrl'], check=True)
    time.sleep(.3)
    type_in('y')
    wait_for(lambda: not call('assistant', 'read', tid)['running'])
    assert len(call('assistant', 'read', tid)['messages']) == 6
    type_in('', 'Escape')
    type_in('/recipe save Night Switch to dark mode and silence notifications for {duration}', 'Return')
    shot('recipe-save')
    type_in('y')
    assert call('recipe', 'show', 'Night')['parameters'] == ['duration']
    before = call('theme')['value'], call('quiet')['dnd']
    preview = call('recipe', 'run', 'Night', 'duration=30m')
    assert preview['ready'] and preview['preview'] and len(preview['steps']) == 2
    type_in('/recipe run Night duration=30m', 'Return')
    expect('Edit plan')
    shot('recipe')
    type_in('', 'Escape')
    assert before == (call('theme')['value'], call('quiet')['dnd'])
    fixture = runtime / 'lumen-assistant-test.json'
    fixture.write_text(json.dumps({'reply': 'Your desktop is ready for writing.'}))
    type_in('/chat new', 'Return')
    parent = call('assistant', 'list')['threads'][0]['id']
    expect('Ideas for this desktop')
    shot('starters')
    type_in('', 'F1')
    expect('Chat actions')
    shot('keyboard-chat')
    type_in('', 'F1')
    expect('Ideas for this desktop')
    type_in('', 'Tab', 'Return')
    ctrl('u')
    type_in('Explain @context:')
    shot('context')
    type_in('', 'Tab')
    expect('[Status')
    type_in('', 'Return')
    type_in('y')
    expect('Your desktop is ready')
    ctrl('k')
    type_in('', 'Down', 'Return')
    expect('Branch after')
    shot('branch-points')
    type_in('', 'Return')
    expect('Create branch')
    shot('branch-review')
    type_in('y')
    branch = call('assistant', 'list')['threads'][0]['id']
    assert branch != parent
    assert len(call('assistant', 'read', branch)['messages']) == 2
    shot('branch')
    ctrl('u')
    ctrl('k')
    type_in('', 'Down', 'Down', 'Return')
    expect('Your desktop is ready')
    type_in('', 'Escape')
    # Only enable tools in this disposable, network-disabled test session.
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
        peer.settimeout(4)
        peer.connect(str(runtime / 'lumen-assistant.sock'))
        with peer.makefile('rb') as reader:
            json.loads(reader.readline())
            peer.sendall(b'{"op":"enable_mcp"}\n')
            wait_for(lambda: json.loads(reader.readline())['mcp_enabled'])
    type_in('/chat new', 'Return')
    tid = call('assistant', 'list')['threads'][0]['id']
    note = Path.home() / 'LumenStep/Assistant' / tid / 'Brief.md'
    fixture.write_text(json.dumps({'mcp_calls': [
        {'name': 'ask_question', 'arguments': {'question': 'Choose a format for the notes',
                                               'options': ['Markdown', 'Plain text'], 'allow_custom': True}},
        {'name': 'files_write_text', 'arguments': {'path': str(note), 'content': '# Field notes\n'}},
    ], 'reply': 'Saved your notes.'}))
    type_in('Prepare my notes.', 'Return')
    type_in('y')
    expect('Needs an answer')
    shot('question')
    ctrl('p')
    type_in('', 'Return')
    expect('Send answer')
    shot('answer')
    type_in('y')
    expect('Permission requested')
    assert not note.exists()
    ctrl('p')
    type_in('y')
    expect('Saved your notes.')
    assert note.read_text() == '# Field notes\n'
    ctrl('t')
    shot('tools')
    ctrl('k')
    expect('Open a tool result')
    type_in('', 'Return', 'Return')
    expect('Open result')
    shot('outcome')
    type_in('', 'Escape', 'Escape')
    # Console preferences, file review, conversation library and concurrent turns.
    type_in('/preferences', 'Return')
    expect('Preferences')
    type_in('', 'Return', 'Down', 'Return')
    type_in('s')
    type_in('', 'F6')
    expect('Ocean')
    shot('preferences')
    type_in('', 'Escape')
    type_in('/clear', 'Return')
    shot('ocean')
    fixture = runtime / 'lumen-assistant-test.json'
    fixture.write_text(json.dumps({'reply': 'The trail opens on Saturday.', 'hold_ms': 15000}))
    type_in('', 'F4')
    expect('Start a conversation')
    first = call('assistant', 'list')['threads'][0]['id']
    type_in('Summarize the field report')
    report = Path.home() / 'Field Report.md'
    report.write_text('Trail update\nThe east trail opens on Saturday.\n')
    # Drag a single local URI from an independent GTK surface onto the
    # active Terminal pane. Only the path should enter the prompt.
    with subprocess.Popen(['python3', '/desktop/drag-peer.py', report.as_uri()]) as source:
        try:
            time.sleep(.8)
            with subprocess.Popen(['python3', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True) as pointer:
                for point in ('110 325', '111 325', 'down', '130 325', '160 325', '485 470', '500 470', 'up'):
                    print(point, file=pointer.stdin, flush=True)
                    time.sleep(.16)
                time.sleep(.5)
                shot('dropped')
        finally:
            source.terminate()
    expect('Attach a document')
    shot('attach')
    type_in('', 'Return')
    expect('Summarize the field report')
    type_in('', 'Return')
    expect('The east trail opens')
    shot('file-review')
    assert not call('assistant', 'read', first)['messages']
    type_in('y')
    wait_for(lambda: call('assistant', 'read', first)['running'])
    type_in('', 'Escape')
    type_in('/chats', 'Return')
    expect('Conversations')
    type_in('f')
    type_in('r')
    ctrl('u')
    type_in('Trail opening', 'Return')
    assert call('chats', 'Trail opening')['threads'][0]['favorite']
    shot('chats')
    type_in('n')
    fixture.write_text(json.dumps({'reply': 'Two short walks are available.', 'hold_ms': 5500}))
    type_in('Plan a morning walk', 'Return')
    type_in('y')
    expect('Leave running')
    shot('streaming')
    type_in('', 'Escape')
    type_in('', 'Tab')
    expect('2 running')
    live = call('agents')
    assert live['counts']['Running'] == 2
    # After Hours seats a camper for each of these.
    assert sum(agent['working'] for agent in live['roster']) == 2 and all(agent['name'] for agent in live['roster'])
    shot('agents-live')
    expect('1 running')
    expect('0 running')
    type_in('/')
    type_in('field report', 'Return')
    expect('Trail opening')
    shot('chat-search')
    type_in('', 'Escape', 'Escape')
    # Custom commands open an unsent draft. Only an explicit mode switch
    # shares pixels with the offline provider.
    import art
    fixture = runtime / 'lumen-assistant-test.json'
    fixture.write_text(json.dumps({'expect_image': True, 'reply': (
        '## Field notes\nThe picture shows mountain ridges under a clear sky.\n'
        '```python\nfrom pathlib import Path\n\ncard = Path("Dusk.png")\n'
        'print(card.name, card.stat().st_size)\n```\n'
        '| Item | Status |\n| --- | --- |\n| Sky | Clear |\n| Ridges | Visible |')}))
    type_in('/commands save recap Summarize {topic} in three points', 'Return')
    expect('Save command')
    shot('command-save')
    type_in('y')
    assert call('commands', 'show', 'recap')['parameters'] == ['topic']
    type_in('/recap topic="the mountain scene"', 'Return')
    expect('Summarize the mountain scene')
    tid = call('assistant', 'list')['threads'][0]['id']
    card = Path.home()/'Dusk.png'
    art.wallpaper(960, 540, False).write_to_png(str(card))
    ctrl('v')
    type_in(str(card), 'Tab')
    expect('Image mode')
    type_in('', 'Return', 'Return')
    expect('Send image to')
    shot('image-review')
    type_in('i')
    expect('Image preview')
    shot('image-fit')
    type_in('=', 'Right')
    expect('2×')
    shot('image-zoom')
    type_in('y')
    expect('Image preview')
    type_in('', 'Escape')
    expect('Send image to')
    assert not call('assistant', 'read', tid)['messages']
    type_in('y')
    expect('Ctrl+W')
    ctrl('w')
    expect('Reply results')
    type_in('', 'Tab')
    shot('reply-results')
    type_in('e')
    expect('Cancel')
    type_in('', 'Escape', 'Escape', 'Escape')
    fixture.write_text(json.dumps({
        'reply': 'Take the east trail for a short morning walk.\n\n'
                 'Allow 45 minutes for the loop, including a stop at the overlook.',
        'model_replies': {'claude-opus-5-5': 'I would take the lakeside path.\n\n'
                          'It stays in the shade through midmorning. Turn back at the bridge if time is short.'},
    }))
    type_in('/compare Which trail is best before lunch?', 'Return')
    expect('Choose models')
    type_in(' ', 'Down')
    type_in(' ', 'Return')
    expect('Review comparison')
    shot('compare-review')
    type_in('y')
    expect('Compare replies')
    expect('east trail')
    expect('minutes')
    shot('compare')
    type_in('', 'Return')
    expect('Safe Mode')
    type_in('', 'Escape')
    expect('Compare replies')
    type_in('', 'Escape')
    # Team replies stay separate until an explicit second review.
    fixture.write_text(json.dumps({
        'reply': 'Check the park noticeboard for trail closures and the time of the last return shuttle.',
        'model_replies': {
            'claude-opus-5-5': 'Start by the lake at 8 am.\n\nFollow the shaded path to the old bridge. '
                               'Stop for breakfast there and return along the same route.',
            'gpt-6.3-astra': 'The bridge can be busy on weekends.\n\n'
                             'If the path is crowded, take the east loop instead. Allow another 15 minutes.',
        },
    }))
    type_in('/board Trails', 'Return')
    expect('Trails')
    type_in('a')
    type_in('Choose a trail', 'Return')
    expect('Save task')
    type_in('y')
    expect('Choose a trail')
    type_in('t')
    expect('Choose a team')
    type_in(' ', 'Down')
    type_in(' ', 'Return')
    expect('Save team')
    type_in('y')
    shot('board')
    type_in('', 'Return')
    expect('Review team')
    type_in('y')
    expect('2/2 done')
    type_in('', 'Escape')
    type_in('h')
    type_in('List supplies', 'Return')
    expect('Save task')
    type_in('y')
    shot('handoff')
    type_in('', 'Return')
    expect('Review team')
    shot('handoff-review')
    type_in('', 'Escape', 'Escape')
    type_in('/team How should we plan a morning hike?', 'Return')
    expect('Choose a team')
    type_in(' ')
    type_in('e')
    ctrl('u')
    type_in('Find a shaded route with a view of the lake.')
    shot('assignment')
    type_in('', 'Return', 'Down')
    type_in(' ', 'Down')
    type_in(' ', 'Return')
    expect('Review team')
    shot('team-review')
    type_in('y')
    expect('Team replies')
    expect('3/3 done')
    shot('team')
    type_in('f')
    type_in('What should we pack?', 'Return')
    expect('Review follow-up')
    shot('followup')
    type_in('y')
    expect('3/3 done')
    type_in('[')
    expect('Team replies')
    type_in('s')
    expect('Bookmark name')
    type_in('Morning', 'Return')
    expect('y Save')
    assert not call('comparisons')['comparisons']
    type_in('y')
    assert call('comparisons')['comparisons'] == ['Morning']
    type_in('', 'Escape')
    before = len(call('assistant', 'list')['threads'])
    type_in('/comparisons open Morning', 'Return')
    expect('Team replies')
    expect('Morning')
    shot('team-restored')
    type_in('m')
    expect('Review synthesis')
    shot('synthesis')
    type_in('', 'Escape')
    assert len(call('assistant', 'list')['threads']) == before
    fixture.write_text(json.dumps({'reply': 'Choose the shaded lakeside path and turn back at the bridge.'}))
    type_in('m')
    type_in('y')
    expect('Choose the shaded')
    type_in('', 'Escape')
    expect('Team replies')
    type_in('', 'Escape')
    type_in('/comparisons remove Morning', 'Return')
    expect('Remove bookmark')
    type_in('y')
    assert not call('comparisons')['comparisons']
    place_widget(runtime)
    type_in('/widgets', 'Return')
    expect('Desktop widgets on')
    shot('widgets')
    type_in('/quit', 'Return')
    shot('exit')
    wait_for(lambda: Path('/tmp/console-exited').exists())
    path = Path(call('open', '--stdin', '--app', 'Editor', text='Sample text')['path'])
    assert path.read_text() == 'Sample text' and path.stat().st_mode & 0o777 == 0o600
    wait_for(lambda: any(path.name in w['title'] for w in call('windows')['windows']))

    def editor_ids():
        return [w['id'] for w in call('windows')['windows'] if w['app_id'] == 'LumenEditor']

    if len(editor_ids()) == 1:
        call('windows', 'focus', '@Editor')
        time.sleep(.3)
        subprocess.run(['wtype', '-M', 'ctrl', '-M', 'shift', '-k', 'n', '-m', 'shift', '-m', 'ctrl'], check=True)
    wait_for(lambda: len(editor_ids()) == 2)
    ids = editor_ids()
    assert call('scene', 'save', 'Editors')['scene']['session_count'] == 2
    call('windows', 'tile', f'@{ids[0]}', 'left')
    plan = call('scene', 'apply', 'Editors', '--dry-run')
    assert len(plan['changes']) == 1 and f'@{ids[0]} ' in plan['changes'][0]
    assert call('scene', 'apply', 'Editors')['skipped'] == ['Keeping timed Do Not Disturb']
    assert call('quiet')['dnd']
    assert not call('scene', 'apply', 'Editors', '--dry-run')['changes']
    call('ask', text='Prepare a draft for review.')
    wait_for(lambda: any(w['app_id'] == 'LumenAssistant' for w in call('windows')['windows']))
    thread = call('assistant', 'list')['threads'][0]
    assert not thread['running'] and not call('assistant', 'read', thread['id'])['messages']
    check_widgets()
    time.sleep(.6)
    shot('widgets-import')


if __name__ == '__main__':
    main()
