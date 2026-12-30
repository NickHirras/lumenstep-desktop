# SPDX-License-Identifier: GPL-2.0-or-later
"""One command vocabulary for the shell, terminal, scripting and completion."""
import json
import os
import shlex
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

from capture_cli import endpoint, same_user, packet, LIMIT, REPLY_LIMIT
import console_apps
import console_automation as automation
import console_diagnose
import console_events
import console_local
import console_refs
import console_services
import console_widgets
import vm_mcp
import notes_mcp
import console_workflows as workflows
from console_services import COMMAND_HELP, KEYS

WATCH = ('status', 'jobs', 'windows', 'workspace', 'audio', 'network', 'power',
         'bluetooth', 'displays', 'privacy', 'notifications', 'logs')
PROJECT_COMMANDS = {
    'project': ('[PATH]', 'Choose a project folder'),
    'git': ('[status|branches|diff FILE]', 'Inspect local Git changes'),
    'build': ('[build|packages|local-packages]', 'Review a LumenStep build'),
    'test': ('[TASK]', 'Review a LumenStep test run'),
    'review': ('[FILE]', 'Prepare a code review from local changes'),
    'release': ('', 'Check release readiness'),
}
HELP = {
    'status': COMMAND_HELP['status'],
    'firewall': ('[status|tui|--help]', 'Inspect or change the firewall on this computer'),
    'remote': ('[list|status NAME|doctor NAME [TOPIC]]', 'Check a saved LumenStep machine over SSH'),
    'schedule': ('[list|show NAME|daily HH:MM NAME|on TOPIC NAME|stop NAME]', 'Inspect schedules or preview changes'),
    'examples': ('[WORDS]', 'Browse example desktop requests'),
    'plan': ('REQUEST [--dry-run]', 'Turn a request into editable desktop steps'),
    'comparisons': ('[list]', 'List saved comparisons and teams'),
    'commands': ('[list|show NAME]', 'Inspect custom slash commands'),
    'recipe': ('[list|show NAME|run NAME [key=value…]|import FILE [NAME]|export NAME FILE]', 'Preview a reusable desktop plan'),
    'apps': ('[SEARCH | list|templates|create NAME [--template ID]|validate PATH|run NAME|export NAME DEST.lumenapp|import PATH.lumenapp]', 'Find apps or manage personal apps in ~/Apps/'),
    'open': ('APP… | --stdin --app Editor', 'Open apps or send piped text to Editor'),
    'windows': ('[list|focus TARGET|move TARGET DESK|tile TARGET POSITION]', 'Find, move and tile windows'),
    'workspace': ('[list|switch DESK|create [NAME]|rename DESK NAME]', 'Manage desktops by name or number'),
    'scene': ('[NAME|list|save NAME|show NAME|edit NAME FIELD VALUE|apply NAME [--dry-run]|remove NAME]', 'Save and restore a desktop layout'),
    'undo': ('', 'Undo the last scene, preserving later changes'),
    'files': ('[PATH]', 'Open a folder or reveal a file in Files'),
    'clipboard': ('', 'Open private Clipboard History'),
    'capture': ('[screenshot|record|inspect|outputs|status|stop|pick-color] [OPTIONS]', 'Use Screenshots & Recording'),
    **COMMAND_HELP,
    'watch': ('TOPIC', 'Follow changes until Esc or Ctrl+C'),
    'events': ('[TOPIC]', 'Stream changed snapshots, one per line in JSON mode'),
    'assistant': ('[list|search TEXT|read ID|open ID]', 'Find or resume an Assistant conversation'),
    'widgets': ('[list|show ID|enable|disable|peek|browse|create [PROMPT]|validate PATH|import PATH|move ID DISPLAY|scene ID SCENE|visibility ID desktop|lock_screen|both|remove ID|undo]',
                'Inspect, create and arrange Desktop Widgets'),
    'backups': ('[status|list [PATH]|save [LABEL]|open]',
                'Inspect File History, Backup Drives or save a milestone'),
    'chat': ('[new|ID]', 'Chat in a shared Assistant thread'),
    'chats': ('[SEARCH]', 'Search and organize conversations'),
    'agents': ('[SEARCH]', 'Monitor background conversations'),
    'ask': ('QUESTION', 'Prepare an unsent draft in Assistant'),
    'explain': ('TOPIC', 'Explain a diagnostic result on this device'),
    'doctor': ('[TOPIC]', 'Check the session, hardware and services'),
    'diagnose': ('QUESTION', 'Check a problem and suggest a fix'),
    'packages': ('[FILTER]', 'Inspect installed LumenStep packages'),
    'logs': ('[list|NAME] [--lines N] [--find TEXT]', 'Inspect the latest session logs'),
    'recover': ('[report]', 'Inspect the session or prepare a shareable report'),
    'dev': ('[list|debs|ci|release|TASK]', 'Inspect packages and CI or run trusted checkout tools'),
    'workflow': ('[list|show NAME|rename NAME NEW|insert NAME INDEX ACTION…|delete NAME INDEX|move NAME FROM TO|remove NAME] [--dry-run]', 'Manage recorded workflows'),
    'trigger': ('TOPIC NAME [--dry-run]', 'Review and arm a workflow until Esc or Ctrl+C'),
    'run': ('[NAME [--dry-run]]', 'Run a saved workflow'),
    **PROJECT_COMMANDS,
    'health': ('[list|save NAME|compare NAME [NEW]|remove NAME|export FILE]', 'Investigate heat and system load'),
    'board': ('[list|show NAME|NAME]', 'Organize tasks and agent teams'),
    'tour': ('', 'Learn Lumen with a guided sample desktop'),
    'demo': ('', 'Explore a fictional desktop without using personal data'),
    'help': ('[COMMAND]', 'Explore commands and options'),
}


def _optional_commands():
    # A terminal may be open while the user installs or removes the app.
    if notes_mcp.installed():
        HELP['notes'] = ('[list|search TEXT|collections|collection NAME|show ID|open ID|draft TITLE TEXT|diagram TITLE STEP STEP…]',
                         'Browse Notes and prepare changes for review')
    else:
        HELP.pop('notes', None)
    if vm_mcp.installed():
        HELP['vm'] = ('[list|show ID|catalog|create IMAGE --name NAME|download INSTALLER-ID --name NAME]',
                      'Inspect and create Virtual Machines')
    else:
        HELP.pop('vm', None)


_optional_commands()
INTERACTIVE = {
    'ambient': ('[hearth|campfire|railway|christmas|city|skyline|tux|lava]',
                'Watch After Hours, with live readings in four scenes'),
    'selection': ('', 'Review what the app behind Lumen can share'),
    'models': ('', 'Inspect local AI models, hardware and performance'),
    'ai': ('', 'Choose how Lumen uses AI and manage local models'),
    'automate': ('[NAME]', 'Build, test and manage automations'),
    'favorites': ('', 'Choose the commands on your F2–F6 bar'),
    'sidebar': ('[show|hide|auto]', 'Navigate views or change the sidebar for this pane'),
    'themes': ('', 'Preview and choose a terminal theme'),
    'today': ('[tomorrow|prep|tasks|reminders|mail|focus]', 'Check your day, mail and reminders'),
    'inbox': ('[missed] [SEARCH]', 'Read notifications or catch up after quiet time'),
    'context': ('[pin|compare|summarize|save|ask|clear]', 'Manage pinned items and document summaries'),
    'center': ('', 'Open the live command center'),
    'back': ('', 'Return to the previous view'),
    'forward': ('', 'Return to the next view'),
    'desk': ('[NAME|list|save NAME|remove NAME]', 'Save or restore a workspace'),
    'activity': ('[SEARCH]', 'Review recent activity and undo changes'),
    'tabs': ('[new [VIEW]|next|prev|N|zoom|close|save NAME|open NAME|list|remove NAME]', 'Manage tabs and saved layouts'),
    'split': ('[VIEW]', 'Open a pane beside this one or switch panes'),
    'bg': ('doctor [TOPIC]|packages', 'Run a check in a new background tab'),
    'layout': ('', 'Arrange windows on a live desktop map'),
    'home': ('[customize]', 'View activity and personalize your home'),
    'edit': ('NAME', 'Create or edit a workflow without running it'),
    'team': ('QUESTION', 'Assign roles and combine replies'),
    'compare': ('QUESTION', 'Compare replies from two or three models'),
    'preferences': ('', 'Choose colors, shortcuts and a model'),
    'session': ('[NAME|list|off|forget NAME]', 'Start or resume a named session'),
    'resume': ('', 'Return to the most recently saved session'),
    'pin': ('[/COMMAND|list|remove N]', 'Pin a command or workflow in this session'),
    'bookmark': ('[list|remove N]', 'Save the last query and available counts'),
    'find': ('[QUERY]', 'Search documents, apps, mail, contacts, calendars and conversations'),
    'transcript': ('[QUERY]', 'Browse, search and copy command output'),
    'history': ('[SEARCH]', 'Find commands from this session'),
    'record': ('NAME|stop|cancel', 'Record desktop actions as a workflow'),
    'clear': ('', 'Clear the transcript'),
    'quit': ('', 'Return to your shell'),
    'exit': ('', 'Return to your shell (alias for /quit)'),
}
CHOICES = {
    'ambient': ('hearth', 'campfire', 'railway', 'christmas', 'city', 'skyline', 'tux', 'lava'),
    'desk': ('list', 'save', 'remove'),
    'tabs': ('new', 'next', 'prev', 'zoom', 'close', 'save', 'open', 'list', 'remove'),
    'bg': ('doctor', 'packages'),
    'home': ('customize',), 'git': ('status', 'branches', 'diff'),
    'build': ('build', 'packages', 'local-packages'),
    'test': tuple(k for k in console_local.DEV_TASKS if k == 'test' or k.endswith('-test')),
    'health': ('list', 'save', 'compare', 'remove', 'export'), 'board': ('list', 'show'),
    'recipe': ('list', 'show', 'run', 'import', 'export'),
    'schedule': ('list', 'show', 'daily', 'on', 'stop'),
    'remote': ('list', 'status', 'doctor'),
    'trigger': automation.TOPICS,
    'workflow': ('list', 'show', 'rename', 'insert', 'delete', 'move', 'remove'), 'recover': ('report',),
    'windows': ('list', 'focus', 'move', 'tile'),
    'workspace': ('list', 'switch', 'create', 'rename'),
    'scene': ('list', 'save', 'show', 'edit', 'apply', 'remove'),
    'capture': ('screenshot', 'record', 'inspect', 'outputs', 'status', 'stop', 'pick-color'),
    'doctor': console_local.TOPICS, 'explain': console_local.TOPICS, 'dev': tuple(console_local.DEV_TASKS),
    'settings': ('get', 'set', 'open'), **console_services.DEVICE_CHOICES,
    'displays': ('open',),
    'jobs': ('show', 'cancel'), 'assistant': ('list', 'search', 'read', 'open'),
    'widgets': console_widgets.SUBCOMMANDS,
    'backups': ('status', 'list', 'save', 'open'),
    'theme': ('light', 'dark', 'auto'), 'watch': WATCH, 'events': WATCH,
    'notifications': ('open',), 'help': tuple(HELP), 'logs': ('list',),
    'quiet': ('on', 'off', '30m', '1h', '2h'),
}


def clean(text):
    return ''.join(ch if ch.isprintable() else ' ' for ch in str(text))


SCENE_FIELDS = {
    'launch': ('on', 'off'), 'document': ('off',), 'audio': ('current', 'off'),
    'theme': CHOICES['theme'], 'quiet': ('on', 'off', 'keep'), 'awake': ('on', 'off', 'keep'),
    'workspace': (),
}
WORKFLOW_EDITS = ('insert', 'delete', 'move', 'remove')


def _address():
    """SSH logins have no display variable. Reach this user's only desktop, never guess between several."""
    if os.getenv('WAYLAND_DISPLAY') or not os.getenv('SSH_CONNECTION'):
        return endpoint('console')
    runtime = Path(os.getenv('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}')
    found = []
    for path in runtime.glob('lumen-console-*.sock'):
        with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as probe:
            probe.settimeout(1)
            try:
                probe.connect(str(path))
                if same_user(probe):
                    found.append(path)
            except OSError:
                continue  # Left behind by an earlier session.
    if len(found) != 1:
        raise RuntimeError('Several desktops are running. Set WAYLAND_DISPLAY to choose one.' if found else
                           'No LumenStep desktop is running for this user.')
    return found[0]


def connect(argv, *, image=None):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise RuntimeError('Use the authorized Desktop MCP tools in agent sessions.')
    data = json.dumps({'argv': argv}, ensure_ascii=False).encode()
    if len(data) > LIMIT:
        raise ValueError('Command too long.')
    peer = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    try:
        peer.settimeout(5)
        peer.connect(str(_address()))
        if not same_user(peer):
            raise ValueError('The desktop belongs to another user.')
        if image is None:
            peer.send(data)
        else:
            import console_image
            console_image.send(peer, data, image)
        return peer
    except (FileNotFoundError, ConnectionRefusedError) as exc:
        peer.close()
        raise RuntimeError('No LumenStep desktop on this display.') from exc
    except BaseException:
        peer.close()
        raise


def receive(peer):
    try:
        reply = packet(peer, REPLY_LIMIT)
    except (EOFError, TimeoutError) as exc:
        raise RuntimeError('Connection lost. Check the desktop before retrying.') from exc
    if 'error' in reply:
        raise RuntimeError(reply['error'])
    return reply['result']


def rpc(argv, **options):
    with connect(argv, **options) as peer:
        return receive(peer)


def subscribe(topic):
    if topic not in console_events.TOPICS:
        raise ValueError('Unsupported event topic.')
    return connect(['_subscribe', topic])


def candidates(words, fetch=rpc, interactive=False, reference=False):
    import console_commands
    if not words or words[0] in ('vm', 'notes', 'help'):
        _optional_commands()
    custom = console_commands.candidates(words, interactive)
    if not words:
        return {**custom, **HELP, **INTERACTIVE} if interactive else HELP
    if custom is not None:
        return custom
    cmd, *args = words
    match words:
        case (['run', _] | ['scene', 'apply', _] | ['workflow', 'remove', _]
              | ['workflow', 'delete', _, _] | ['workflow', 'move', _, _, _]):
            return ('--dry-run',)
        case ['trigger', topic, _] if topic in automation.TOPICS:
            return ('--dry-run',)
    if interactive and (words == ['split'] or words == ['tabs', 'new']):
        from console_tabs import VIEWS
        return VIEWS
    if interactive and cmd == 'desk' and args in ([], ['remove']):
        from console_desk import names
        return names() if args else (*CHOICES[cmd], *names())
    if interactive and cmd == 'tabs' and args in (['open'], ['remove']):
        from console_tabs import names
        return names()
    if words == ['bg', 'doctor']:
        return CHOICES['doctor']
    if cmd == 'help' and not args:
        return tuple(HELP) + (tuple(INTERACTIVE) if interactive else ())
    if cmd == 'board' and (not args or args == ['show']):
        import console_board
        return (*(() if args else CHOICES[cmd]), *console_board.names())
    if cmd == 'health' and args and (args == ['remove'] or args[0] == 'compare' and len(args) <= 2):
        import console_health
        return console_health.names()
    if cmd == 'notes':
        if args or not notes_mcp.installed():
            return ()
        commands = ('list', 'collections', 'collection', 'search', 'show', 'open', 'draft', 'diagram')
        return commands if interactive else (*commands, 'canvas', 'propose', 'selection', 'inspect', 'render',
                                              'compare', 'wireframe', 'table', 'patch', 'annotate', 'review')
    if cmd == 'vm':
        if vm_mcp.installed():
            if not args:
                return ('list', 'show', 'catalog', 'create', 'download')
            if len(args) == 2 and args[0] in ('create', 'download'):
                return ('--name',)
        return ()
    if cmd == 'remote':
        import console_remote
        if not args:
            return (*CHOICES[cmd], 'add', 'remove', 'connect') if interactive else CHOICES[cmd]
        if len(args) == 1 and args[0] in ('status', 'doctor', 'connect', 'remove'):
            return tuple(console_remote.machines())
        return console_local.TOPICS if len(args) == 2 and args[0] == 'doctor' else ()
    if cmd == 'schedule':
        if args == ['on']:
            return automation.TOPICS
        if args in (['stop'], ['show']):
            return automation.names()
        if len(args) == 2 and args[0] in ('daily', 'on'):
            return workflows.names()
    if cmd == 'edit' and interactive and not args:
        return workflows.names()
    if cmd == 'comparisons':
        if not args:
            return ('list', 'open', 'remove') if interactive else ('list',)
        if interactive and args in (['open'], ['remove']):
            import console_comparisons
            return console_comparisons.names()
        return ()
    if cmd == 'recipe':
        import console_recipes as recipes
        if not args:
            return (*CHOICES[cmd], 'save', 'remove') if interactive else CHOICES[cmd]
        if len(args) == 1 and args[0] in ('show', 'run', 'remove', 'export'):
            return recipes.names()
        if len(args) >= 2 and args[0] == 'run':
            bound = {arg.partition('=')[0] for arg in args[2:]}
            return [name + '=' for name in recipes.parameters(args[1]) if name not in bound]
        return ()
    if interactive and cmd == 'session' and args in ([], ['forget']):
        from console_sessions import Sessions
        return ([] if args else ['list', 'off', 'forget']) + list(Sessions.names())
    if interactive and cmd in ('pin', 'bookmark') and not args:
        choices = ['list', 'remove']
        if cmd == 'pin':
            from console_sessions import safe_command
            choices.extend('/' + verb for verb in HELP if safe_command([verb]))
        return choices
    if interactive and cmd == 'pin' and args in (['/run'], ['run']):
        return workflows.names()
    if interactive and cmd == 'undo' and not args:
        return ('plan',)
    if cmd in console_services.DEVICE_CHOICES:
        return console_services.device_candidates(words, fetch)
    if cmd == 'trigger' and len(args) == 1 and args[0] in automation.TOPICS:
        return workflows.names()
    if cmd == 'files' and not args:
        if reference:
            return console_refs.paths()
        if interactive:
            return {'browse': ('[PATH]', 'Browse a folder in Lumen')}
    if cmd == 'scene' and args[:1] == ['edit']:
        if len(args) == 2:
            return tuple(SCENE_FIELDS)
        if len(args) == 3:
            if args[2] == 'workspace':
                return candidates(['workspace', 'switch'], fetch)
            if args[2] == 'document' and reference:
                return console_refs.paths(documents=True)
            return SCENE_FIELDS.get(args[2], ())
    if interactive and not args and cmd in ('sidebar', 'today', 'inbox', 'context'):
        return {'sidebar': ('show', 'hide', 'auto'),
                'today': ('tomorrow', 'prep', 'tasks', 'task', 'reminders', 'remind', 'mail', 'unread', 'focus'),
                'inbox': ('missed',),
                'context': ('pin', 'compare', 'summarize', 'save', 'ask', 'clear')}[cmd]
    if cmd == 'center' and interactive and not args:
        return ('compact', 'customize')
    if cmd == 'dev' and not args:
        tools = dict(console_local.DEV_TASKS, debs='Inspect Debian packages', ci='Review CI access',
                     release='Check release readiness')
        if interactive:
            tools.update(git='Browse changes and history', queue='Manage background builds and tests',
                         failures='Investigate failed builds and tests')
        return {key: ('', label) for key, label in tools.items()}
    if cmd == 'dev' and interactive:
        if args == ['git']:
            return ('status', 'log', 'branches', 'worktrees', 'diff', 'commit')
        if args == ['queue']:
            from console_queue import TASKS
            return TASKS
        if args == ['debs']:
            return ('review',)
    if cmd == 'chat' and not args:
        return {'new': ('', 'New Safe Mode conversation'),
                **{t['id']: ('', t['title']) for t in fetch(['assistant', 'list'])['threads']}}
    if cmd == 'workflow' and len(args) == 1 and args[0] in CHOICES['workflow'][1:]:
        return workflows.names()
    if cmd == 'workflow' and len(args) >= 2 and args[0] in ('insert', 'move', 'delete'):
        if len(args) == 2 or (args[0] == 'move' and len(args) == 3):
            steps = workflows.load(args[1])
            rows = {str(i): ('', shlex.join(step)) for i, step in enumerate(steps, 1)}
            if args[0] == 'insert':
                rows[str(len(steps)+1)] = ('', 'Append')
            return rows
        if args[0] == 'insert':
            allowed = ('open', 'workspace', 'theme', 'quiet', 'settings', 'audio', 'widgets')
            if len(args) == 3:
                return allowed
            if len(args) == 4 and args[3] in ('workspace', 'settings', 'audio', 'widgets'):
                return {'workspace': ('switch',), 'settings': ('open', 'set'),
                        'audio': ('volume', 'mute', 'unmute', 'use'),
                        'widgets': ('enable', 'disable', 'peek')}[args[3]]
            if args[3] in allowed:
                return candidates(args[3:], fetch, reference=reference)
    if cmd == 'run' and not args:
        return workflows.names()
    if cmd == 'open':
        apps = fetch(['apps'])['apps']
        if reference:
            return {'@' + row['id']: ('', row['name']) for row in apps}
        return [row['name'] for row in apps]
    if cmd == 'settings' and args == ['open']:
        return fetch(['settings'])['pages']
    if cmd == 'settings' and len(args) == 2 and args[0] == 'set':
        return {'appearance.mode': CHOICES['theme'], 'appearance.tint': ('on', 'off'),
                'dock.size': ('small', 'medium', 'large'), 'dock.position': ('bottom', 'left', 'right'),
                'dock.dodge': ('on', 'off'),
                'clock.format': ('auto', '12h', '24h')}.get(args[1], ())
    if not args:
        return CHOICES.get(cmd, ())
    if cmd == 'widgets':
        if args in (['show'], ['remove'], ['scene'], ['move'], ['visibility']):
            return {w['id']: ('', w['name']) for w in fetch(['widgets', 'list'])['widgets']}
        if len(args) == 2 and args[0] == 'scene':
            return ['all', *fetch(['scene'])['scenes']]
        if len(args) == 2 and args[0] == 'visibility':
            return list(console_widgets.VISIBILITY_SCOPES)
        if len(args) == 2 and args[0] == 'move':
            return {d['output']: ('', d['label']) for d in fetch(['widgets', 'list'])['displays']}
        if args in (['validate'], ['import']):
            return console_widgets.paths(archives=args == ['import'])
        return ()
    if len(args) == 1:
        if cmd == 'windows' and args[0] in ('tile', 'focus', 'move'):
            return {f"@{w['id']}": ('', w['title'] or w['app_id']) for w in fetch(['windows'])['windows']}
        if cmd == 'scene' and args[0] in ('apply', 'remove', 'show', 'edit'):
            return fetch(['scene'])['scenes']
        if cmd == 'settings' and args[0] in ('get', 'set'):
            return KEYS.keys()
        if cmd == 'assistant' and args[0] in ('read', 'open'):
            return {t['id']: ('', t['title']) for t in fetch(['assistant', 'list'])['threads']}
        if cmd == 'jobs' and args[0] in ('show', 'cancel'):
            return {str(j['id']): ('', j['label']) for j in fetch(['jobs'])['jobs']}
    if ((cmd == 'windows' and len(args) == 2 and args[0] == 'move') or
            (cmd == 'workspace' and args in (['switch'], ['rename']))):
        return [w['name'] for w in fetch(['workspace'])['workspaces']]
    if cmd == 'windows' and len(args) == 2 and args[0] == 'tile':
        return ('left', 'right', 'top', 'bottom', 'maximize', 'restore')
    return ()


def usage(args):
    _optional_commands()
    if args in (['demo'], ['tour']):
        return dict(lines=['lumen ' + args[0], HELP[args[0]][1], 'Requires an interactive terminal.'])
    if len(args) > 1 or args and args[0] not in HELP:
        raise ValueError('Unknown command. Use lumen help.')
    if args:
        cmd = args[0]
        syntax, purpose = HELP[cmd]
        lines = [f'lumen {cmd} {syntax}'.rstrip(), purpose]
        if cmd in ('doctor', 'explain', 'watch', 'events', 'dev'):
            lines.append(' · '.join(CHOICES[cmd]))
        if cmd == 'dev':
            lines.append('In Lumen, /dev opens developer tools. Try /dev git, /dev queue, /dev failures or /dev release.')
        if cmd == 'files':
            lines.append('In Lumen, /files opens the explorer. Use /files browse PATH to start in a folder.')
        if cmd in PROJECT_COMMANDS:
            lines.append('Open /project PATH inside Lumen for interactive tools. Shell output is read-only.')
        if cmd == 'board':
            lines.append('Open /board NAME inside Lumen to set up a team and assign tasks.')
        if cmd == 'health':
            lines.append('Use /health inside Lumen to review changes. Shell previews leave files untouched.')
        if cmd == 'notes':
            lines.extend(['In /notes, type to filter, press Enter to read, then Enter to open the note.',
                          'Pipe text to lumen notes draft TITLE --stdin to keep it out of shell history.',
                          'Try /notes diagram "Field work" "Check tides" "Launch" "Return" for a sequence.',
                          'Pipe JSON with nodes and edges to lumen notes diagram TITLE [ID REVISION] --stdin.',
                          'Pipe a JSON array to lumen notes canvas TITLE --stdin for a new canvas.',
                          'Pipe a JSON array to lumen notes propose ID REVISION --stdin to preview canvas additions.',
                          'Use lumen notes selection or lumen notes inspect ID for selected objects or a diagram.',
                          'Use lumen notes render ID REVISION --json for a PNG of the current selection.',
                          'Use lumen notes compare ID COMMIT to compare a full Git revision.',
                          'Pipe JSON to lumen notes wireframe TITLE --stdin (controls) or table TITLE --stdin (columns and rows).',
                          'Pipe JSON to lumen notes patch ID REVISION --stdin (updates or objects),',
                          'annotate ID REVISION --stdin (comments) or review ID REVISION --stdin (findings).',
                          'Use lumen notes show ID --json for the current revision. Review changes in Notes.'])
        if cmd == 'vm':
            lines.extend(['Open /vm and press → for power, installer and restore point actions.',
                          'Browse verified operating system installers with /vm catalog.',
                          'Create a sandbox with vm sandbox ID --name NAME [--point POINT].',
                          'Review keeping or discarding it with vm keep ID or vm discard ID.',
                          'Create from a local ISO, IMG, RAW or QCOW2 image with a terminal review.',
                          'Use lumen-vm --help for the full management CLI.'])
        if cmd == 'remote':
            lines.extend(['In Lumen use /remote add NAME [USER@]HOST or /remote remove NAME.',
                          'Open /remote to switch machines or /remote connect NAME to review an SSH session.',
                          'Use an existing, trusted SSH destination. Checks require noninteractive login.'])
        if cmd == 'schedule':
            lines.extend(['Use /edit NAME in Lumen to prepare a workflow with theme and quiet steps.',
                          'Review and confirm in Lumen. CLI previews never arm or stop a schedule.',
                          'Event topics · ' + ', '.join(automation.TOPICS)])
        if cmd == 'diagnose':
            lines.extend(["Try “Why aren't my headphones working?”",
                          'This report is read-only. Use /diagnose in Lumen to review a proposed fix.'])
        if cmd == 'comparisons':
            lines.extend(['In Lumen, use /compare QUESTION or /team QUESTION, then press s to save.',
                          'Use /comparisons open NAME to resume or /comparisons remove NAME to forget.'])
        if cmd == 'commands':
            lines.extend(['In Lumen, use /commands save recap Summarize {topic} and /recap topic=Notes.',
                          'Use /commands remove NAME to review removal. Custom commands fill an editable draft.'])
        if cmd == 'recipe':
            lines.extend(['In Lumen, use /recipe save NAME REQUEST or /recipe remove NAME.',
                          'Try /recipe save Focus Switch to dark mode and silence notifications for {duration}',
                          'Use /recipe run Focus duration=30m for an editable plan. Shell output is preview only.'])
        if cmd == 'examples':
            lines.extend(['Try lumen examples audio. In Lumen, /examples opens the searchable list.',
                          'Return or Tab copies the request to the prompt for editing.'])
        if cmd == 'plan':
            lines.extend(['Try “Switch to dark mode and silence notifications for one hour”.',
                          'Use --dry-run or --json for a local preview. A terminal opens the editor.',
                          'In Lumen, /plan assistant REQUEST reviews a Safe Mode message before sending.',
                          'Use /plan local REQUEST with a model downloaded in Settings → Actions & AI.',
                          'To override with your own CPU model, use a ChatML GGUF and llama.cpp.',
                          'In $XDG_DATA_HOME/lumenstep/console (normally ~/.local/share/lumenstep/console),',
                          'place model.gguf and the extracted llama.cpp/ folder containing llama-completion.',
                          'Enable automatic local suggestions in /preferences. Use /examples for ideas.',
                          'In Lumen, /undo plan reviews the last reversible steps.'])
        if cmd == 'scene':
            lines.extend(f'edit NAME {field} ' + ('PATH|off' if field == 'document' else '|'.join(values) or 'DESK')
                         for field, values in SCENE_FIELDS.items())
        if cmd == 'trigger':
            lines.extend(f'{topic} · {event}' for topic, event in automation.CONDITIONS.items())
        if cmd == 'windows':
            lines.extend(['Choose a window ID or @app. Use desktop numbers starting at 1.',
                          'Positions · left, right, top, bottom, maximize, restore'])
        if cmd == 'settings':
            lines.append(' · '.join(KEYS))
        if cmd == 'power':
            lines.extend(['TIME · 30m, 1h or 2h. Keep Awake prevents automatic suspend and still locks the screen.',
                          'Keep Unlocked also pauses the idle lock. Use --dry-run to review it first.',
                          'In Lumen, /power opens a live view. Use /undo plan to reverse planned changes.'])
        if cmd == 'widgets':
            lines.extend(['Use validate PATH anywhere, even without a desktop. PATH is a widget folder, a JSON manifest',
                          'or a .lumenwidget bundle. An invalid widget returns 1. Add --json for scripts.',
                          'import PATH opens a preview in Studio. Nothing is added or granted until you approve it.',
                          'disable hides every widget and keeps the layout. on and off also work.',
                          'move ID DISPLAY takes a connector such as DP-1 or part of a display name.',
                          'scene ID all shows a widget in every scene again.'])
        if cmd == 'backups':
            lines.extend(['status shows File History, Backup Drive and drive health status.',
                          'list [PATH] lists snapshots newest first, optionally filtered by folder or file.',
                          'save [LABEL] saves a manual File History milestone.',
                          'open opens System Settings → Backups & Restore.'])
        if cmd == 'capture':
            lines.append('See lumen-capture COMMAND --help for capture options.')
    else:
        lines = ['lumen [COMMAND] [--json]    No command opens the interactive console.', '']
        lines.extend(f'{key:16} {purpose}' for key, (_, purpose) in HELP.items())
        lines.append('Use lumen help COMMAND for syntax. Press / inside lumen to browse.')
    return dict(lines=lines)


def stream_topic(argv):
    if argv == ['jobs', 'watch']:
        return 'jobs'
    if argv[0] in ('watch', 'events'):
        if len(argv) == 1 and argv[0] == 'events':
            return 'status'
        if len(argv) != 2 or argv[1] not in WATCH:
            raise ValueError('Choose a topic · ' + ', '.join(WATCH))
        return argv[1]


def piped_text():
    if sys.stdin.isatty():
        raise ValueError('Pipe UTF-8 text into lumen open --stdin --app Editor.')
    data = sys.stdin.buffer.read(1024 * 1024 + 1)
    if not data or len(data) > 1024 * 1024 or b'\0' in data:
        raise ValueError('Expected nonempty text up to 1 MiB.')
    data.decode('utf-8')
    rpc(['status'])
    folder = Path(os.environ.get('XDG_STATE_HOME') or Path.home()/'.local/state')/'lumenstep'/'drafts'
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=folder, suffix='.txt', delete=False) as f:
        f.write(data)
    try:
        return rpc(['edit', f.name])
    except (ValueError, RuntimeError, OSError) as error:
        raise RuntimeError(f'{error} Text saved in {f.name}') from error


def execute(argv, *, interactive=False):
    verb, *args = argv
    if verb == 'dev' and args[:1] == ['release']:
        import console_readiness
        return console_readiness.handle(args[1:])
    if verb == 'dev' and args and args[0] in ('debs', 'ci'):
        import console_delivery
        return console_delivery.handle(['packages' if args[0] == 'debs' else 'ci', *args[1:]])
    if verb in PROJECT_COMMANDS:
        import console_project
        return console_project.handle(verb, args)
    if verb == 'health':
        import console_health
        return console_health.handle(args)
    if verb == 'board':
        import console_board
        return console_board.handle(args)
    if verb == 'notes':
        import console_notes
        return console_notes.handle(args, interactive=interactive)
    if verb == 'vm':
        import console_vm
        return console_vm.handle(args)
    if verb == 'remote':
        import console_remote
        return console_remote.handle(args)
    if verb == 'schedule':
        data = automation.schedule(args)
        data.pop('apply', None)
        return data
    if verb in ('chats', 'agents'):
        return rpc(['_chat', 'library', verb, ' '.join(args)])
    if verb == 'comparisons':
        import console_comparisons
        if args and args != ['list']:
            raise ValueError('Use /comparisons open or /comparisons remove inside Lumen.')
        names = console_comparisons.names()
        return dict(comparisons=names, lines=names or ['No saved comparisons. Use s in /compare or /team results.'],
                    actions=[('/comparisons open ' + shlex.quote(n), 'Resume comparison') for n in names])
    if verb == 'commands':
        import console_commands
        if args and args[0] not in ('list', 'show'):
            raise ValueError('Use /commands save or /commands remove inside Lumen to review the change.')
        return console_commands.handle(args)
    if verb == 'recipe':
        import console_recipes as recipes
        if args and args[0] not in CHOICES[verb]:
            raise ValueError('Use /recipe save or /recipe remove inside Lumen to review the change.')
        data = recipes.handle(args)
        data.pop('apply', None)
        if 'commands' in data:
            import console_plans as plans
            return plans.prepare(data['commands'], rpc).report()
        return data
    if verb == 'examples':
        from console_examples import listing
        return listing(args)
    if verb == 'diagnose':
        return console_diagnose.diagnose(' '.join(args), execute)
    if not interactive and verb == 'scene' and len(args) == 1 and args[0] not in CHOICES['scene']:
        return execute(['scene', 'apply', args[0]], interactive=interactive)
    if verb == 'plan':
        import console_plans as plans
        if args[-1:] == ['--dry-run']:
            args = args[:-1]
        return plans.prepare(plans.parse(' '.join(args)), rpc).report()
    if verb == 'chat':
        raise ValueError('Use lumen chat [new|ID] in an interactive terminal.')
    if verb == 'trigger':
        return automation.prepare(args[:-1] if args[-1:] == ['--dry-run'] else args)
    if verb == 'scene' and len(args) == 4 and args[0] == 'edit' and args[2] == 'document' and args[3] != 'off':
        argv = [*argv[:-1], str(Path(args[3]).expanduser().absolute())]
    if verb == 'workflow':
        if (interactive and args and args[0] in WORKFLOW_EDITS
                and (len(args) < 3 or args[-1] != '--dry-run')):
            raise ValueError('Review this workflow change first.')
        return workflows.handle(args)
    if verb == 'run':
        if not args:
            names = workflows.names()
            return dict(lines=names or ['Use /record NAME to start a workflow.'], workflows=names)
        if len(args) > 1 and args[1:] != ['--dry-run']:
            raise ValueError('Use run NAME [--dry-run].')
        steps = workflows.load(args[0])
        if interactive or len(args) > 1:
            return dict(lines=workflows.preview(steps), steps=steps)
        return workflows.apply(steps, execute)
    if verb == 'help':
        if interactive and len(args) == 1 and args[0] in INTERACTIVE:
            syntax, purpose = INTERACTIVE[args[0]]
            return dict(lines=[f'/{args[0]} {syntax}'.rstrip(), purpose])
        return usage(args)
    if verb in ('tour', 'demo'):
        raise ValueError(f'Use lumen {verb} without arguments in an interactive terminal.')
    if verb not in HELP:
        raise ValueError('Unknown command. Use /help to browse or /ask to draft a question.')
    if verb == 'explain':
        if len(args) != 1:
            raise ValueError('Choose a topic from lumen help explain.')
        return console_local.handle(['doctor', *args], rpc)
    if verb in console_local.COMMANDS:
        return console_local.handle(argv, rpc)
    if verb == 'open' and args and args[0] == '--stdin':
        if interactive or args not in (['--stdin'], ['--stdin', '--app', 'Editor']):
            raise ValueError('From your shell, pipe text to lumen open --stdin --app Editor.')
        return piped_text()
    if verb == 'apps' and console_apps.is_subcommand(args):
        return console_apps.run(args)
    if verb == 'widgets':
        return console_widgets.run(args, rpc)
    if verb == 'backups':
        import file_history
        sub = args[0] if args else 'status'
        if sub == 'open' and len(args) == 1:
            return rpc(['settings', 'open', 'backups'])
        if sub == 'status' and len(args) <= 1:
            info = file_history.status()
            lines = [file_history.format_history_summary(info),
                     file_history.format_backup_summary(info.get('backup_drive') or {})]
            health = file_history.format_health_summary(info.get('scrub') or {})
            if health:
                lines.append(health)
            return dict(lines=lines, status=info)
        if sub == 'list' and len(args) <= 2:
            rel = args[1] if len(args) == 2 else None
            snaps = file_history.list_snapshots(rel_path=rel)
            lines = [f'{file_history.format_when(s.get("date", ""))} · {file_history.format_milestone_label(s)}'
                     + (' · Backup Drive' if s.get('source') == 'drive' else '')
                     for s in snaps] or ['No File History snapshots found.']
            return dict(lines=lines, snapshots=snaps)
        if sub == 'save':
            label = ' '.join(args[1:]).strip() or 'Saved milestone'
            result = file_history.create_snapshot(kind='manual', label=label)
            snap = result.get('snapshot') or {}
            when = file_history.format_when(snap.get('date', ''))
            text = f'Saved milestone “{file_history.format_milestone_label(snap)}”'
            if when:
                text += f' ({when})'
            return dict(lines=[text], snapshot=snap)
        raise ValueError('Use lumen backups [status|list [PATH]|save [LABEL]|open].')
    if verb == 'files':
        if len(args) > 1:
            raise ValueError('Choose one file or folder.')
        path = Path(args[0] if args else '.').expanduser().resolve(strict=True)
        return rpc(['files', str(path)])
    if verb == 'capture' and args:
        # Keep capture's foreground lifetime and Ctrl+C stop protocol.
        cmd = Path(__file__).with_name('lumen-capture')
        return {'capture': [str(cmd if cmd.exists() else '/usr/bin/lumen-capture'), *args]}
    if argv == ['ask'] and not interactive and not sys.stdin.isatty():
        argv = ['ask', sys.stdin.read(LIMIT + 1)]
    if interactive:
        import console_activity
        return console_activity.execute(argv, rpc)
    return rpc(argv)


def emit(data, as_json):
    if as_json:
        print(json.dumps(data), flush=True)
    elif 'error' in data:
        print('lumen:', clean(data['error']), file=sys.stderr)
    else:
        for line in data['lines']:
            for part in str(line).splitlines() or ['']:
                print(clean(part))
        sys.stdout.flush()


def main(args):
    as_json = '--json' in args
    if as_json:
        args = args.copy()
        args.remove('--json')
    try:
        if len(args) == 4 and args[:3] == ['dev', 'git', 'worktrees'] and not as_json:
            if not (sys.stdin.isatty() and sys.stdout.isatty() and Path(args[3]).is_absolute()):
                raise ValueError('Open Worktrees in an interactive terminal with an absolute project path.')
            from console_tui import run
            return run(worktrees=Path(args[3]))
        if args[:1] == ['ambient'] and not as_json:
            if args[1:] in (['--help'], ['-h']):
                print('lumen ambient', *INTERACTIVE['ambient'], sep=' ')
                return 0
            if not (sys.stdin.isatty() and sys.stdout.isatty()):
                raise ValueError('After Hours needs an interactive terminal.')
            from console_tui import run
            return run(ambient=args[1:])
        if args in (['demo'], ['tour']) and not as_json:
            if not (sys.stdin.isatty() and sys.stdout.isatty()):
                raise ValueError('The sample desktop needs an interactive terminal.')
            from console_tui import run
            return run(sample=args[0])
        if not args and not as_json and sys.stdin.isatty() and sys.stdout.isatty():
            from console_tui import run
            return run()
        if not args or args in (['-h'], ['--help']):
            args = ['help']
        elif args[0] == 'complete':
            prefix = args[-1] if len(args) > 1 else ''
            ref = prefix.startswith('@')
            values = candidates(args[1:-1], reference=ref)
            query = prefix.removeprefix('@').casefold()
            for word in values:
                name = word.removeprefix('@') if ref else word
                label = values[word][1] if ref and isinstance(values, dict) else ''
                if word.isprintable() and (name.casefold().startswith(query) or query in label.casefold()):
                    print(word)
            return 0
        elif args[1:] in (['--help'], ['-h']):
            args = ['help', args[0]]
        if (args[0] == 'plan' and args[-1] != '--dry-run' and not as_json
                and sys.stdin.isatty() and sys.stdout.isatty()):
            from console_tui import run
            return run(request=' '.join(args[1:]))
        if args[0] == 'chat' and not as_json and len(args) <= 2 and sys.stdin.isatty() and sys.stdout.isatty():
            from console_tui import run
            return run(args[1] if len(args) == 2 else '')
        if len(args) > 1 and args[0] == 'vm' and args[1] in ('create', 'download', 'sandbox', 'keep', 'discard'):
            from console_vm import apply, command_review
            if as_json or not sys.stdin.isatty() or not sys.stdout.isatty():
                raise ValueError('Changing a virtual machine requires an interactive terminal review.')

            def check_desktop():
                if os.getenv('LUMEN_DESKTOP') or os.getenv('LUMEN_INSTALLED'):
                    status = execute(['status'])
                    if status.get('sharing') is not False or any(status.get(key) for key in (
                            'locked', 'redacted', 'offline', 'unavailable', 'error')):
                        raise PermissionError('Check screen sharing and desktop access.')

            check_desktop()
            operation = command_review(args[1:])
            emit({'lines': operation.review_lines()}, False)
            if input('Continue? [y/N] ').lower() not in ('y', 'yes'):
                return 1
            check_desktop()
            emit(apply(operation, check_access=check_desktop), False)
            return 0
        topic = stream_topic(args)
        if topic in console_events.TOPICS or args[0] == 'trigger':
            plan = None
            if not topic:
                plan = execute(args)
                emit(plan, as_json)
                if args[-1] == '--dry-run' or as_json:
                    return 0
                if not sys.stdin.isatty() or not sys.stdout.isatty():
                    raise ValueError('Arming requires an interactive terminal. Use --dry-run to preview.')
                if input('Arm until Ctrl+C? [y/N] ').lower() not in ('y', 'yes'):
                    return 1
                topic = plan['topic']
                trigger = automation.Trigger(plan)
            with subscribe(topic) as peer:
                data = receive(peer)
                peer.settimeout(None)
                if plan:
                    print('Armed · Ctrl+C to disarm', flush=True)
                while True:
                    if not plan:
                        emit({'topic': topic, **data}, as_json)
                    elif trigger.feed(data):
                        emit(workflows.apply(plan['steps'], execute), False)
                    data = receive(peer)
        if topic:
            last = None
            while True:
                data = execute([topic])
                # A running timer is not a change. Its label still updates each minute.
                state = {k: v for k, v in data.items() if k != 'stayAwakeRemaining'}
                if last != state:
                    emit({'topic': topic, **data}, as_json)
                    last = state
                time.sleep(1)
        data = execute(args)
        if 'capture' in data and args[0] == 'capture' and len(args) > 1:
            cmd = data['capture'] + (['--json'] if as_json else [])
            os.execv(cmd[0], cmd)
        if args[0] == 'dev' and 'exec' in data:
            if as_json:
                return emit(data, True)
            emit(data, False)
            if not sys.stdin.isatty() or input('Run this checkout? [y/N] ').lower() not in ('y', 'yes'):
                return 1
            return subprocess.call(data['exec'], cwd=data['checkout'])
        emit(data, as_json)
        return int(bool(data.get('error')) or (args[0] in ('plan', 'recipe') and data.get('ready') is False)
                   or (args[0] == 'widgets' and data.get('valid') is False))
    except (ValueError, RuntimeError, OSError, EOFError) as exc:
        emit({'error': str(exc)}, as_json)
        return 2 if isinstance(exc, ValueError) else 1
    except KeyboardInterrupt:
        return 130
