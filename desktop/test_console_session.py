# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable desktop test, called from console-test inside Podman."""
import json
import os
from pathlib import Path
import subprocess
import time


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


def main():
    assert os.environ['WLR_BACKENDS'] == 'headless' and Path('/run/.containerenv').exists()
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    wait_for(lambda: list(runtime.glob('lumen-console-*.sock')))
    wait_for(lambda: call('windows')['windows'])
    assert call('status')['reduced_motion'] == (os.environ['LUMEN_REDUCED_MOTION'] == 'YES')
    for arg in ('apps', 'workspace', 'doctor', 'privacy', 'audio', 'network',
                'bluetooth', 'power', 'displays', 'jobs', 'settings', 'notifications'):
        call(arg)
    call('capture', 'status')
    call('notify', 'Build complete')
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
    lock.touch(exist_ok=False)
    try:
        call('windows', ok=False)
        call('theme', 'dark', ok=False)
    finally:
        lock.unlink()
    if os.environ['LUMEN_SHELL_UI'] == 'appkit':
        call('theme', 'dark')
    call('open', 'Terminal')
    wait_for(lambda: any(w['app_id'] == 'LumenTerminal' for w in call('windows')['windows']))

    def type_in(text='', *keys):
        command = ['wtype', '-s', '160']
        if text:
            command += ['-d', '20', text]
        for key in keys:
            command += ['-k', key]
        subprocess.run(command, check=True)
        time.sleep(.45)

    def shot(name):
        subprocess.run(['grim', f'/out/{name}.png'], check=True)

    time.sleep(.6)
    type_in(' lumen && touch /tmp/console-exited', 'Return')
    shot('home')
    type_in('/')
    shot('commands')
    type_in('windows', 'Return')
    type_in('', 'Tab', 'Down')
    shot('actions')
    type_in('', 'Escape')
    type_in('/scene apply Writing', 'Return')
    shot('review')
    type_in('y')
    shot('applied')
    def placement():
        return next(w['placement'] for w in call('windows')['windows'] if w['app_id'] == 'LumenEditor')

    wait_for(lambda: placement() == 'left')
    type_in('/undo', 'Return')
    wait_for(lambda: placement() == 'floating')
    type_in('/record Focus', 'Return')
    type_in('/quiet 30m', 'Return')
    type_in('/record stop', 'Return')
    assert call('run', 'Focus', '--dry-run')['steps'] == [['quiet', '30m']]
    call('quiet', 'off')
    type_in('/run Focus', 'Return')
    assert not call('quiet')['dnd']
    type_in('y')
    assert call('quiet')['dnd']
    shot('workflow')
    type_in('/clear', 'Return')
    type_in('/dev', 'Return')
    type_in('', 'Tab', 'Down')
    shot('developer')
    type_in('', 'Escape')
    type_in('/workflow rename Focus Study', 'Return')
    assert call('workflow', 'show', 'Study')['steps'] == [['quiet', '30m']]
    type_in('/workflow remove Study', 'Return')
    shot('workflow-remove')
    type_in('', 'Escape')
    assert call('workflow')['workflows'] == ['Study']
    type_in('/workflow remove Study', 'Return')
    type_in('y')
    assert not call('workflow')['workflows']
    type_in('/clear', 'Return')
    type_in('/recover report', 'Return')
    shot('recovery')
    assert 'report' in call('recover', 'report')
    fixture = runtime / 'lumen-assistant-test.json'
    fixture.write_text(json.dumps({'reply': 'Save your layout with /scene save Writing. To restore it, use /scene Writing and review the changes. You can reverse that restore with /undo.', 'delay_ms': 95}))
    type_in('/chat new', 'Return')
    tid = call('assistant', 'list')['threads'][0]['id']
    type_in('How do I save my writing layout?', 'Return')
    shot('chat-review')
    type_in('', 'Escape')
    assert not call('assistant', 'read', tid)['messages']
    type_in('', 'Return')
    type_in('y')
    wait_for(lambda: len(call('assistant', 'read', tid)['messages']) == 2)
    wait_for(lambda: not call('assistant', 'read', tid)['running'])
    time.sleep(.35)
    shot('chat')
    type_in('', 'Escape')
    type_in('/chat ' + tid, 'Return')
    fixture.write_text(json.dumps({'request_permission': {'title': 'Run the example?', 'detail': 'Test only'}}))
    type_in('Show a sample.', 'Return')
    type_in('y')
    assert call('assistant', 'read', tid)['running']
    shot('chat-permission')
    subprocess.run(['wtype', '-M', 'ctrl', '-k', 'o', '-m', 'ctrl'], check=True)
    wait_for(lambda: any(w['app_id'] == 'LumenAssistant' and w['focused'] for w in call('windows')['windows']))
    assert call('assistant', 'read', tid)['running']
    call('windows', 'focus', '@Terminal')
    wait_for(lambda: any(w['app_id'] == 'LumenTerminal' and w['focused'] for w in call('windows')['windows']))
    subprocess.run(['wtype', '-M', 'ctrl', '-k', 'x', '-m', 'ctrl'], check=True)
    time.sleep(.3)
    type_in('y')
    wait_for(lambda: not call('assistant', 'read', tid)['running'])
    assert len(call('assistant', 'read', tid)['messages']) == 4
    type_in('', 'Escape')
    type_in('/quit', 'Return')
    shot('exit')
    wait_for(lambda: Path('/tmp/console-exited').exists())
    call('workspace', 'create', 'Studio')
    wait_for(lambda: len(call('workspace')['workspaces']) == 2)
    call('workspace', 'switch', '1')
    wait_for(lambda: call('workspace')['active'] == 1)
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



if __name__ == '__main__':
    main()
