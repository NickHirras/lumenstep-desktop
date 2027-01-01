# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the real Assistant for desktop/assistant-states-test. The broker here is a stand-in.

First use, a question that is longer than the window, a failed reply, a conversation the window
already has and a new one. Pictures of each in light and dark go to build/assistant-states/.
"""
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time

import testenv

testenv.isolate(integration=True)

import assistant_approvals

CLAUDE = {'id': 'claude', 'name': 'Claude Code', 'protocol': 'claude_stream', 'installed': True, 'authState': 'signed_in'}
ABSENT = CLAUDE | {'installed': False, 'authState': 'not_installed',
                   'installCommand': 'curl -fsSL https://claude.example.invalid/install.sh | bash', 'installHint': 'x'}
SIGNED_OUT = CLAUDE | {'authState': 'needs_login'}
TALK = [{'id': 'm1', 'role': 'user', 'text': 'Tidy the notes in my project'},
        {'id': 'm2', 'role': 'assistant', 'provider': 'claude', 'text': 'I will sort them by month first.'}]
FAILED = TALK[:1] + [{'id': 'm3', 'role': 'assistant', 'provider': 'claude', 'text': '', 'error': (
    'Claude Code stopped before it finished. It said: “You have used all the messages in your plan for now. '
    'More are available at 5 pm. You can also choose another model for this conversation.”')}]
SCRIPT = '\n'.join(f'mv "notes/{n:02}.md" "notes/2026/{n:02}.md"' for n in range(1, 60))


LOCAL = {'id': 'local', 'name': 'On This Device', 'protocol': 'inference', 'installed': False,
         'authState': 'unavailable', 'models': []}


def thread(**values) -> dict:
    return {'id': 't-1', 'numeric_id': 1, 'title': 'New Thread', 'provider': 'claude', 'mode': 'safe', 'messages': [],
            'starters': ['Summarize my open Editor notes', "Check today's Calendar and unread Mail"], **values}


def asking(tool: str, args: dict, **values) -> dict:
    return thread(title='Tidy the notes in my project', messages=TALK, running=True, pending_approval={
        'id': f'perm-{tool}-{len(str(args))}', **assistant_approvals.request(tool, args), **values})


def main(out: Path) -> None:
    from PIL import Image

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    server = socket.socket(socket.AF_UNIX)
    server.bind(str(runtime / 'lumen-assistant.sock'))
    server.listen()
    heard: list[dict] = []

    def appearance(mode: str) -> None:
        (runtime / 'lumen-appearance').write_text(f'{mode} 1766D8 0')

    appearance('light')
    app = subprocess.Popen(['/out/LumenAssistant.app/LumenAssistant', '-GSBackend', 'libgnustep-wayland',
                            '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES'],
                           env=os.environ | {'LUMEN_SESSION': '1'},  # loads the accessibility bridge
                           stderr=(out / 'app.log').open('w'))
    server.settimeout(15)
    broker, _ = server.accept()

    def listen() -> None:
        for line in broker.makefile('rb'):
            heard.append(json.loads(line))

    threading.Thread(target=listen, daemon=True).start()

    def show(active: dict, *others: dict, provider: dict = CLAUDE, also: list = [], pause: float = .5) -> None:
        state = {'op': 'state', 'threads': [*others, active], 'active_thread_id': active['id'], 'providers': [provider, *also],
                 'raise_window': False, 'mcp_enabled': True, 'auto_remove_worktrees': True}
        broker.sendall(json.dumps(state).encode() + b'\n')
        time.sleep(pause)

    def screen(name: str) -> Image.Image:
        png = subprocess.check_output(['grim', '-'])
        (out / f'{name}.png').write_bytes(png)
        return Image.open(io.BytesIO(png)).convert('RGB')

    def both(name: str) -> None:
        for mode in ('light', 'dark'):
            appearance(mode)
            time.sleep(.6)
            screen(f'{name}-{mode}')
        appearance('light')
        time.sleep(.3)

    def frame(name: str, wanted: bool = True) -> list | None:
        """Where a control is in the window, from the accessibility tree."""
        probe = subprocess.run([sys.executable, '-B', str(Path(__file__).with_name('test_assistant_drivers.py')),
                                'extents', 'Assistant', name], capture_output=True, text=True, timeout=20)
        assert (probe.returncode == 0) == wanted, f'{name}: {probe.stderr[-1500:]}'
        return json.loads(probe.stdout) if wanted else None

    pointer = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('pointer.py'))],
                               stdin=subprocess.PIPE, text=True)

    def point(command: str, pause: float = .05) -> None:
        print(command, file=pointer.stdin, flush=True)
        time.sleep(pause)

    def click(name: str, *, right=False) -> None:
        x, y, w, h = frame(name)
        # The window opens in the middle, 880 by 640 at 280,154 with its header.
        point(f'{round((280 + x + w / 2) * 1600 / 1440)} {round((154 + y + h / 2) * 1000 / 900)}', .2)
        point('rdown' if right else 'down')
        point('rup' if right else 'up', .4)

    def opened() -> bool:
        listed = subprocess.run(['wlrctl', 'toplevel', 'list'], capture_output=True, text=True, check=True).stdout
        return 'Assistant' in listed

    # The window waits for what it will show, but not for long, and then says so.
    time.sleep(.3)
    assert not opened(), 'The window opened before there was anything to show'
    time.sleep(1.7)
    assert opened(), 'The window did not open without news from the broker'
    frame('Waiting for Assistant to start…')
    screen('waiting-light')
    assert {'op': 'keeps_messages'} in heard, heard

    # First use: one thing to do, and nothing that cannot work yet.
    show(thread(), provider=ABSENT)
    both('first-use')
    frame('Summarize my open Editor notes', wanted=False)
    click('Install Claude Code')
    assert heard[-1] == {'op': 'install_provider', 'provider': 'claude'}, heard[-1]
    show(thread(), provider=SIGNED_OUT)
    both('signed-out')
    click('See every agent, and the models that run on this computer, in System Settings')
    assert heard[-1] == {'op': 'open_settings'}, heard[-1]
    show(thread())
    both('ready')

    # On This Device has no model yet: choosing it leads to where one is set up, and the agent stays.
    show(thread(), also=[LOCAL])
    click('Claude Code')
    both('local-set-up')
    for key in ('Down', 'Return'):
        subprocess.run(['wtype', '-k', key], check=True)
        time.sleep(.4)
    assert heard[-1] == {'op': 'open_settings', 'tab': 'models'}, heard[-1]
    assert not [op for op in heard if op.get('op') == 'set_provider'], heard
    screen('local-after')
    frame('Claude Code')

    # A question shows everything, and its buttons come after all of it.
    show(asking('Bash', {'command': 'git log --oneline -20', 'description': 'Look at recent changes'}))
    both('asks')
    frame('allow_once', wanted=False)  # a control is named in words, never by its command
    click('Allow in Thread')
    assert heard[-1]['decision'] == 'allow_thread', heard[-1]
    show(thread(title='Tidy the notes in my project', messages=TALK))
    show(asking('Bash', {'command': SCRIPT, 'description': 'Sort the notes'}))
    feed = (506, 246, 1160, 640)  # without the insertion point, which blinks
    top = screen('asks-long-light').crop(feed)
    seen = frame('Allow Once')
    assert seen[1] > 640, f'The buttons {seen} are in view before the end of the command'
    time.sleep(.3)
    show(asking('Bash', {'command': SCRIPT, 'description': 'Sort the notes'}))
    assert screen('asks-long-again').crop(feed).tobytes() == top.tobytes(), 'More news moved the question'
    click('Jump to latest message')
    screen('asks-long-end-light')
    click('Deny')
    assert heard[-1]['decision'] == 'deny', heard[-1]
    show(thread(title='Tidy the notes in my project', messages=TALK))
    # An answer that can count only once offers nothing else.
    show(asking('Bash', {'command': 'ls'}, tool_name=''))
    frame('Allow in Thread', wanted=False)

    # A failure is readable to its last word.
    show(thread(title='Tidy the notes in my project', messages=FAILED, draft_text='Tidy the notes in my project'))
    both('failed')

    # Messages the window has are left out, and stay on screen.
    show(thread(title='Tidy the notes in my project', messages=TALK))
    whole = screen('kept-before').crop((520, 230, 1140, 560)).tobytes()
    kept = thread(title='Tidy the notes in my project', messages_kept=True)
    kept.pop('messages')
    show(kept)
    assert screen('kept-after').crop((520, 230, 1140, 560)).tobytes() == whole, 'The conversation was lost'

    # News that was on its way when New Tab was pressed does not hide the new conversation.
    old = thread(title='Tidy the notes in my project', messages=TALK)
    show(old)
    frame('Summarize my open Editor notes', wanted=False)
    click('New Tab')
    assert heard[-1] == {'op': 'new_thread'}, heard[-1]
    show(old)
    show(thread(id='t-2', numeric_id=2), old)
    frame('Summarize my open Editor notes')
    # Archive and restore the inactive chat by identity, then review a coding turn.
    blank = thread(id='t-2', numeric_id=2)
    x, y, w, h = frame('Tidy the notes in my project')
    point(f'{round((280+x+w/2)*1600/1440)} {round((154+y+h/2)*1000/900)}', .3)
    click('Archive Tidy the notes in my project')
    assert heard[-1] == {'op': 'set_archived', 'thread_id': old['id'], 'archived': True}, heard[-1]
    show(blank, old | {'archived': True})
    click('Show Archived (1)')
    click('Restore Tidy the notes in my project')
    assert heard[-1] == {'op': 'set_archived', 'thread_id': old['id'], 'archived': False}, heard[-1]
    folder = '/home/lumen/Projects/Fieldnotes'
    actions = [{'label': label, 'state': state} for label, state in (
        ('Read project files', 'done'), ('Check references', 'done'),
        ('Run tests', 'error'), ('Run tests again', 'done'))]
    project = thread(title='Review project changes', model='sonnet', effort='high', attached_folders=[folder], messages=[
        {'id': 'q', 'role': 'user', 'text': 'What changed in the sidebar?'},
        {'id': 'r', 'role': 'assistant', 'provider': 'claude', 'model_label': 'Sonnet', 'effort': 'high',
         'tools': actions, 'text': 'The sidebar now keeps finished conversations under **Archived**.\n\n'
         'The first test failed on an empty list. I fixed the selection and reran the test successfully.'}])
    model = CLAUDE | {'models': [{'id': 'sonnet', 'label': 'Sonnet', 'efforts': ['low', 'medium', 'high']}]}
    saved = blank | {'archived': True, 'title': 'Calendar layout'}
    show(project, saved, provider=model)
    frame('Hide Archived (1)')
    both('project')
    # This reply is from before the steps of a turn were kept. test_assistant_worklog.py has one that is not.
    frame('4 actions: Read project files, Check references, Run tests, Run tests again · 1 failed')
    click('Git & Worktrees')
    query = heard[-1]
    assert query['op'] == 'git_status' and query['path'] == folder and query['thread_id'] == 't-1', query
    reply = dict(query, ok=True, branch='sidebar', changed=dict(staged=2, modified=3, untracked=1),
                 upstream=dict(ahead=1, behind=0), worktrees=[
                     dict(branch='main'), dict(branch='sidebar', current=True), dict(branch='calendar', locked=True)])
    broker.sendall(json.dumps(reply).encode() + b'\n')
    frame('Done')
    point('1300 740')
    both('git')
    click('Manage in Terminal')
    assert heard[-1] == dict(op='open_worktrees', thread_id='t-1', path=folder), heard[-1]
    frame('Git & Worktrees')  # Wait for the review to return keyboard focus.
    subprocess.run(['wtype', '-M', 'ctrl', '-M', 'shift', '-k', 'y', '-m', 'shift', '-m', 'ctrl'], check=True)
    time.sleep(.4)
    assert heard[-1] == dict(op='set_archived', thread_id='t-1', archived=True), heard[-1]

    # Drag chats onto another chat and then onto an existing group member.
    group_source = thread(id='t-3', numeric_id=3, title='Preview animation', attached_folders=[folder])
    group_target = thread(id='t-4', numeric_id=4, title='Idle timer', attached_folders=[folder])
    group_extra = thread(id='t-5', numeric_id=5, title='Test on battery')
    group_saved = thread(id='t-6', numeric_id=6, title='Screensaver archive', archived=True)
    project_chat = thread(id='t-7', numeric_id=7, title='Release notes', attached_folders=[folder])
    show(project_chat, group_source, group_target, group_extra, group_saved)

    def drag(source_name: str, target_name: str) -> None:
        sx, sy, sw, sh = frame(source_name)
        tx, ty, tw, th = frame(target_name)
        point(f'{round((280 + sx + sw / 2) * 1600 / 1440)} {round((154 + sy + sh / 2) * 1000 / 900)}')
        point('down')
        point(f'{round((280 + sx + sw / 2) * 1600 / 1440)} {round((164 + sy + sh / 2) * 1000 / 900)}', .2)
        point(f'{round((280 + tx + tw / 2) * 1600 / 1440)} {round((154 + ty + th / 2) * 1000 / 900)}', .25)
        point('up', .5)

    drag('Preview animation', 'Idle timer')
    assert heard[-1] == dict(op='group_with', thread_id='t-3', target='t-4'), heard[-1]
    grouped_source = group_source | {'group_id': 'fieldnotes', 'group_title': 'Screensaver'}
    grouped_target = group_target | {'group_id': 'fieldnotes', 'group_title': 'Screensaver'}
    show(project_chat, grouped_source, grouped_target, group_extra, group_saved)
    frame('Open Screensaver')
    drag('Test on battery', 'Open Screensaver')
    assert heard[-1] == dict(op='group_with', thread_id='t-5', target='t-3'), heard[-1]
    show(grouped_target, grouped_source, group_extra | {'group_id': 'fieldnotes', 'group_title': 'Screensaver'}, project_chat, group_saved)
    click('Open Screensaver')
    click('Idle timer')
    assert heard[-1] == dict(op='select_thread', thread_id='t-4'), heard[-1]
    message = dict(id='reply', role='assistant', provider='claude', model_label='Sonnet', effort='high',
                   text='The preview now waits for the idle timer. Moving the pointer resets the timer.',
                   usage=dict(input_tokens=428, output_tokens=149), checkpoint=dict(checkpoint_id='reply', files_changed=1, added_lines=1, removed_lines=1,
                   files=[dict(path=folder+'/timer.py', rel_path='timer.py', status='modified', added_lines=1, removed_lines=1)]))
    grouped_target.update(messages=[dict(id='ask', role='user', text='Reset the timer on pointer movement.'), message])
    show(grouped_target, grouped_source, group_extra | {'group_id': 'fieldnotes', 'group_title': 'Screensaver'},
         project_chat, group_saved)
    point('1300 740')
    both('groups')
    click('All chats')
    frame('Open Screensaver')
    click('Hide Archived (1)')
    frame('Preview animation', wanted=False)
    waiting = thread(id='t-8', numeric_id=8, title='Plan the train trip', running=True,
                     pending_question=dict(id='ask', question='When?', options=['Friday', 'Saturday']))
    family = [thread(id=f't-{i}', numeric_id=i, title=title, group_id='travel', group_title='Summer holiday')
              for i, title in [(9, 'Coastal walks'), (10, 'Packing list')]]
    show(grouped_target, grouped_source, group_extra | {'group_id': 'fieldnotes', 'group_title': 'Screensaver'},
         *family, waiting, project_chat, thread(title='Seattle weather'), group_saved,
         thread(id='t-11', numeric_id=11, title='Dinner ideas', running=True))
    point('1300 740')
    both('overview')
    click('Go to Idle timer')
    frame('All chats')
    frame('Plan the train trip')
    show(grouped_target, grouped_source, group_extra | {'group_id': 'fieldnotes', 'group_title': 'Screensaver'},
         project_chat, group_saved)
    subprocess.run(['wtype', '-M', 'ctrl', '-M', 'shift', '-k', 'j', '-m', 'shift', '-m', 'ctrl'], check=True)
    time.sleep(.5)
    screen('organize')
    click('Save')
    assert heard[-1]['op'] == 'organize' and heard[-1]['label'] == 'Screensaver', heard[-1]
    for key, name in [('m', 'agents'), ('r', 'review')]:
        subprocess.run(['wtype', '-M', 'ctrl', '-M', 'shift', '-k', key, '-m', 'shift', '-m', 'ctrl'], check=True)
        time.sleep(.5)
        if key == 'r':
            assert heard[-1]['op'] == 'get_checkpoint', heard[-1]
            broker.sendall(json.dumps(dict(heard[-1], result=dict(ok=True, diffs=['-start_timer()\n+reset_timer()']))).encode()+b'\n')
            time.sleep(.5)
        screen(name)
        frame('Open Thread' if key == 'm' else 'Ask about changes')
        if key == 'r':
            subprocess.run(['wtype', '-k', 'Tab', '-d', '20', 'What if the timer is stopped?'], check=True)
            click('Ask about changes')
            assert heard[-1]['op'] == 'save_draft' and 'timer.py' in heard[-1]['text'], heard[-1]
            assert 'What if the timer is stopped?' in heard[-1]['text'], heard[-1]
        else:
            subprocess.run(['wtype', '-k', 'Escape'], check=True)
        time.sleep(.4)
    click('All chats')
    click('Show Archived (1)')
    frame('Restore Screensaver archive')
    click('Hide Archived (1)')
    click('Open Screensaver')
    # A multi-model review stays unsent until the separate confirmation.
    subprocess.run(['wtype', '-M', 'ctrl', '-M', 'shift', '-k', 't', '-m', 'shift', '-m', 'ctrl'], check=True)
    time.sleep(.5)
    query = heard[-1]
    assert query.get('args') == ['team', 'choices'], query
    options = [dict(name='Codex', label='Small', location='Online', effort='low'),
               dict(name='Claude Code', label='Sonnet', location='Online', effort='high')]
    broker.sendall(json.dumps(dict(query, op='team_result', revision='catalog', options=options,
                                  roles=['Designer', 'Critic', 'Verifier'])).encode()+b'\n')
    time.sleep(.5)
    subprocess.run(['wtype', '-d', '20', 'Check the idle timer'], check=True)
    time.sleep(.3)
    screen('team')
    click('Review')
    query = heard[-1]
    assert query.get('args') == ['team', 'review', 'catalog', 'Check the idle timer', '0', '1'], query
    broker.sendall(json.dumps(dict(query, op='team_result', token='once',
                                  prompts=['Propose a test', 'Look for gaps'])).encode()+b'\n')
    time.sleep(.5)
    screen('team-review')
    subprocess.run(['wtype', '-k', 'Escape'], check=True)
    time.sleep(.4)
    assert heard[-1] == query
    # Saved images belong to the turn even if the live file has since changed.
    import base64
    message['id'] = 'preview'
    message['checkpoint'] = dict(checkpoint_id='preview', files_changed=1, files=[
        dict(path=folder+'/preview.png', rel_path='preview.png', status='modified', binary=True)])
    show(grouped_target, grouped_source, project_chat)
    click('1 file changed, 0 lines added, 0 removed')
    assert heard[-1]['op'] == 'get_checkpoint' and heard[-1]['message_id'] == 'preview', heard[-1]
    pair = [base64.b64encode((out / f'groups-{theme}.png').read_bytes()).decode() for theme in ('light', 'dark')]
    broker.sendall(json.dumps(dict(heard[-1], result=dict(ok=True, diffs=[''], previews={'0': pair}))).encode()+b'\n')
    time.sleep(.8)
    frame('Open preview.png in Preview')
    point('1300 740')
    screen('image-review')
    # Dropping into empty space removes only that chat from the group.
    sx, sy, sw, sh = frame('Preview animation')
    point(f'{round((280 + sx + sw / 2) * 1600 / 1440)} {round((154 + sy + sh / 2) * 1000 / 900)}')
    point('down')
    point('440 650', .25)
    point('up', .5)
    assert heard[-1] == dict(op='leave_group', thread_id='t-3', group='fieldnotes'), heard[-1]
    # A general-purpose chat has no Git UI, even when Home is the default folder.
    everyday = thread(id='t-12', numeric_id=12, title='Dinner ideas', attached_folders=[str(Path.home())],
                      messages=[dict(id='q', role='user', text='What can I make with chickpeas and a lemon?'),
                                dict(id='a', role='assistant', text='Try **lemony chickpea salad**. Mash half the chickpeas with lemon juice and olive oil. Fold in the rest with chopped cucumber and herbs. Serve on toast.')])
    show(everyday, waiting, *family, thread(title='Seattle weather'), group_saved)
    frame('Git & Worktrees', wanted=False)
    point('1120 710')
    both('everyday')
    click('Open Summer holiday')
    click('New Tab')
    assert heard[-1] == dict(op='new_thread', group='travel'), heard[-1]
    # Reviewed maintenance and parallel editing use the same native controls as real chats.
    def shortcut(key):
        subprocess.run(['wtype', '-M', 'ctrl', '-M', 'shift', '-k', key, '-m', 'shift', '-m', 'ctrl'], check=True)
        time.sleep(.5)

    def keys(*args):
        subprocess.run(['wtype', *args], check=True)
        time.sleep(.4)

    def respond(**kwargs):
        broker.sendall(json.dumps(dict(heard[-1], **kwargs)).encode()+b'\n')
        time.sleep(.6)

    folder = '/home/lumen/Projects/Fieldnotes'
    work = thread(id='t-20', numeric_id=20, title='Screensaver', provider='claude', model='sonnet',
                  model_label='Sonnet', effort='high', attached_folders=[folder], cwd=folder,
                  schedule=dict(text='Check for flaky timer tests and report any regressions.', interval=86400, mode='automatic'))
    show(work)
    shortcut('p')
    screen('schedule')
    click('Save Schedule')
    assert heard[-1]['op'] == 'schedule_review', heard[-1]
    respond(token='once', provider_name='Claude Code', model_label='Sonnet', effort='high', location='Online',
            folders=[folder], external_mcp=[], mcp=False)
    screen('schedule-confirm')
    click('Enable Automatic Prompts')
    assert heard[-1]['op'] == 'schedule' and heard[-1]['interval'] == 86400 and heard[-1]['review_token'] == 'once', heard[-1]

    shortcut('i')
    assert heard[-1].get('args') == ['coding', 'choices'], heard[-1]
    models = [dict(name='Codex', label='Small', location='Online', effort='low')]
    respond(op='team_result', revision='catalog', projects=[folder], options=models)
    keys('-d', '12', 'Screensaver', '-k', 'Tab', '-k', 'Tab', 'Implement the idle timer',
         '-k', 'Tab', '-k', 'Tab', 'Cover battery use')
    screen('assignments')
    click('Review Assignments')
    assert heard[-1].get('args') == ['coding', 'review', 'catalog', folder, 'Screensaver', '0',
                                    'Implement the idle timer', '0', 'Cover battery use'], heard[-1]
    respond(op='team_result', token='team-once', project=folder, start='main', head='e18a217',
            members=[dict(option=models[0], branch='assistant/idle', path=folder+'-idle', prompt='Implement the idle timer.'),
                     dict(option=models[0], branch='assistant/power', path=folder+'-power', prompt='Cover battery use.')])
    both('coding-review')
    click('Start Team')
    assert heard[-1].get('args') == ['coding', 'send', 'team-once'], heard[-1]
    respond(op='team_result', refs=[])
    changed = dict(id='timer', role='assistant', text='Reset the timer on input.', checkpoint=dict(
        checkpoint_id='timer', files_changed=1, added_lines=1, removed_lines=1,
        files=[dict(path=folder+'/timer.py', rel_path='timer.py', status='modified', added_lines=1, removed_lines=1)]))
    work.update(messages=[dict(id='edit', role='user', text='Fix idle detection.'), changed])
    show(work)
    shortcut('r')
    assert heard[-1]['op'] == 'get_checkpoint', heard[-1]
    respond(result=dict(ok=True, diffs=['@@ -32 +32 @@\n-start_timer()\n+reset_timer()']))
    screen('annotation-start')
    keys('-k', 'Tab', 'What if the timer is stopped?', '-k', 'Tab', '-k', 'Down', '-k', 'Down', '-k', 'Return')
    screen('annotation-ready')
    keys('-k', 'Tab', '-k', 'space')
    both('annotation')
    click('Ask about changes')
    assert heard[-1]['op'] == 'save_draft' and 'timer.py −32' in heard[-1]['text'], heard[-1]
    assert 'What if the timer is stopped?' in heard[-1]['text'] and 'changed line' in heard[-1]['text'], heard[-1]
    work.update(cwd=folder+'-idle', attached_folders=[folder+'-idle'], project_root=folder,
                worktree_origin_thread_id='t-1', worktree_branch='assistant/idle')
    show(work)
    for action, steps in [('merge', 3), ('cleanup', 4)]:
        shortcut('k')
        keys(*(['-k', 'Down'] * steps), '-k', 'Return')
        assert heard[-1]['op'] == 'worktree_action_review' and heard[-1]['action'] == action, heard[-1]
        respond(ok=True, project_root=folder, branch='assistant/idle', target_branch='main',
                head='913deef820', target_head='e18a217233' if action == 'merge' else '913deef820',
                kind='fast-forward' if action == 'merge' else action, review_id='approved')
        screen(action)
        if action == 'merge':
            click('Merge Worktree')
            assert heard[-1]['op'] == 'worktree_action_apply' and heard[-1]['expected_head'] == '913deef820', heard[-1]
            respond(op='worktree_action_applied', ok=True)
        else:
            keys('-k', 'Escape')
            assert heard[-1]['op'] == 'worktree_action_review', heard[-1]
    shortcut('k')
    keys(*(['-k', 'Down'] * 5), '-k', 'Return')
    assert heard[-1] == dict(op='set_auto_remove_worktrees', enabled=False, thread_id='t-20'), heard[-1]
    # A heading opens the group, its pencil renames it. The chat under the
    # pointer can be renamed without selecting it or changing its favorite.
    reading = thread(id='t-91', numeric_id=91, title='Reading list', library_revision='v1',
                     favorite=True, group_id='club', group_title='')
    notes = thread(id='t-92', numeric_id=92, title='Notes from our last book club meeting ' * 3 + 'in May',
                   group_id='club', group_title='', messages=TALK)
    # Both agents are still working on their first prompts when titles arrive.
    for chat, opener in ((notes, 'Summarize the main points from our May book club meeting.'),
                         (reading, 'Find books for our next meeting.')):
        chat.update(running=True, status='Working…', messages=[
            dict(id='ask-' + chat['id'], role='user', text=opener),
            dict(id='answer-' + chat['id'], role='assistant', provider='claude', text='')])
    show(notes, reading)
    click('Open ' + notes['title'])
    point('1100 730')
    both('long-group')
    # A late title updates the open heading without turning it into a manual label.
    reading.update(auto_group_title='Reading plans')
    notes.update(title='May meeting notes', auto_group_title='Reading plans')
    show(notes, reading)
    frame('Rename Group, Reading plans')
    frame('May meeting notes')
    both('automatic-titles')
    for chat in (notes, reading):
        chat.update(running=False, status='')
        chat['messages'][-1]['text'] = 'Done.'
    show(notes, reading)
    click('Rename Group')
    keys('-s', '300', '-d', '20', 'Book club', '-k', 'Return')
    assert heard[-1] == dict(op='label_group', thread_id='t-91', group='club',
                             label='Book club', expected_label=''), heard[-1]
    reading.update(group_title='Book club')
    notes.update(group_title='Book club')
    show(notes, reading)
    before = len(heard)
    click('★ Reading list', right=True)
    screen('rename-menu')
    keys('-k', 'Down', '-k', 'Return')
    keys('-s', '200', '-d', '15', 'a' * 65, '-k', 'Return')
    frame('Rename')
    assert len(heard) == before, heard[before:]
    keys('-s', '200', '-d', '20', '-M', 'ctrl', '-k', 'a', '-m', 'ctrl', 'Summer reading', '-k', 'Return')
    assert heard[before:] == [dict(op='organize', thread_id='t-91', title='Summer reading', favorite=True,
                                   action='keep', group='club', revision='v1')], heard[before:]
    reading.update(title='Summer reading')
    show(notes, reading)
    frame('★ Summer reading')
    click('All chats')
    frame('Open Reading plans', wanted=False)
    click('Open Book club', right=True)
    keys('-k', 'Down', '-k', 'Return')
    frame('Rename')
    keys('-k', 'Escape')
    frame('Open Book club')
    assert len(heard) == before + 1, heard[before:]
    assert app.poll() is None, 'Assistant quit'
    print('First use, questions, failures, tabs, renaming, scheduling, coding teams, annotations and worktree reviews')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
