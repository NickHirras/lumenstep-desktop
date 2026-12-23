# SPDX-License-Identifier: GPL-2.0-or-later
"""One command vocabulary for the shell, terminal, scripting and completion."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

from capture_cli import endpoint, same_user, packet, LIMIT, REPLY_LIMIT
import console_local
import console_workflows as workflows
from console_services import COMMAND_HELP, KEYS

WATCH = ('status', 'jobs', 'windows', 'workspace', 'audio', 'network', 'power',
         'bluetooth', 'displays', 'privacy', 'notifications', 'logs')
HELP = {
    'status': COMMAND_HELP['status'],
    'apps': ('[SEARCH]', 'Find applications in All Apps'),
    'open': ('APP… | --stdin --app Editor', 'Open apps or send piped text to Editor'),
    'windows': ('[list|focus TARGET|move TARGET DESK|tile TARGET POSITION]', 'Find, move and tile windows'),
    'workspace': ('[list|switch DESK|create [NAME]|rename DESK NAME]', 'Manage desktops by name or number'),
    'scene': ('[NAME|list|save NAME|show NAME|apply NAME [--dry-run]|remove NAME]', 'Save and restore a desktop layout'),
    'undo': ('', 'Undo the last scene, preserving later changes'),
    'files': ('[PATH]', 'Open a folder or reveal a file in Files'),
    'clipboard': ('', 'Open private Clipboard History'),
    'capture': ('[screenshot|record|inspect|outputs|status|stop|pick-color] [OPTIONS]', 'Use Screenshot & Recording'),
    **COMMAND_HELP,
    'watch': ('TOPIC', 'Follow changes until Esc or Ctrl+C'),
    'events': ('[TOPIC]', 'Stream changed snapshots, one per line in JSON mode'),
    'assistant': ('[list|read ID|open ID]', 'Resume or inspect an Assistant conversation'),
    'chat': ('[new|ID]', 'Chat in a shared Assistant thread'),
    'ask': ('QUESTION', 'Prepare an unsent draft in Assistant'),
    'explain': ('TOPIC', 'Explain a diagnostic result on this device'),
    'doctor': ('[TOPIC]', 'Check the session, hardware and services'),
    'packages': ('[FILTER]', 'Inspect installed LumenStep packages'),
    'logs': ('[list|NAME] [--lines N] [--find TEXT]', 'Inspect the latest session logs'),
    'recover': ('[report]', 'Inspect the session or prepare a shareable report'),
    'dev': ('[list|TASK]', 'Run developer tools from a trusted checkout'),
    'workflow': ('[list|show NAME|rename NAME NEW|remove NAME [--dry-run]]', 'Manage recorded workflows'),
    'run': ('[NAME [--dry-run]]', 'Run a saved workflow'),
    'help': ('[COMMAND]', 'Explore commands and options'),
}
INTERACTIVE = {
    'history': ('[SEARCH]', 'Find commands from this session'),
    'record': ('NAME|stop|cancel', 'Record desktop actions as a workflow'),
    'clear': ('', 'Clear the transcript'),
    'quit': ('', 'Return to your shell'),
}
CHOICES = {
    'workflow': ('list', 'show', 'rename', 'remove'), 'recover': ('report',),
    'windows': ('list', 'focus', 'move', 'tile'),
    'workspace': ('list', 'switch', 'create', 'rename'),
    'scene': ('list', 'save', 'show', 'apply', 'remove'),
    'capture': ('screenshot', 'record', 'inspect', 'outputs', 'status', 'stop', 'pick-color'),
    'doctor': console_local.TOPICS, 'explain': console_local.TOPICS, 'dev': tuple(console_local.DEV_TASKS),
    'settings': ('get', 'set', 'open'), 'audio': ('volume', 'mute', 'unmute', 'use', 'input'),
    'power': ('profile', 'brightness'),
    'network': ('open',), 'bluetooth': ('open',), 'displays': ('open',),
    'jobs': ('show', 'cancel'), 'assistant': ('list', 'read', 'open'),
    'theme': ('light', 'dark', 'auto'), 'watch': WATCH, 'events': WATCH,
    'notifications': ('open',), 'help': tuple(HELP), 'logs': ('list',),
    'quiet': ('on', 'off', '30m', '1h', '2h'),
}


def clean(text):
    return ''.join(ch if ch.isprintable() else ' ' for ch in str(text))


def rpc(argv):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise RuntimeError('Use the authorized Desktop MCP tools in agent sessions.')
    data = json.dumps({'argv': argv}, ensure_ascii=False).encode()
    if len(data) > LIMIT:
        raise ValueError('Command too long.')
    with socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET) as peer:
        peer.settimeout(5)
        try:
            peer.connect(str(endpoint('console')))
            if not same_user(peer):
                raise ValueError('The desktop belongs to another user.')
            peer.send(data)
            reply = packet(peer, REPLY_LIMIT)
        except (FileNotFoundError, ConnectionRefusedError) as exc:
            raise RuntimeError('No LumenStep desktop on this display.') from exc
        except (EOFError, TimeoutError) as exc:
            raise RuntimeError('No reply. Check the desktop before retrying.') from exc
    if 'error' in reply:
        raise RuntimeError(reply['error'])
    return reply['result']


def candidates(words, fetch=rpc, interactive=False):
    if not words:
        return {**HELP, **INTERACTIVE} if interactive else HELP
    cmd, *args = words
    if cmd == 'dev' and not args:
        return {key: ('', label) for key, label in console_local.DEV_TASKS.items()}
    if cmd == 'chat' and not args:
        return {'new': ('', 'New Safe Mode conversation'),
                **{t['id']: ('', t['title']) for t in fetch(['assistant', 'list'])['threads']}}
    if cmd == 'workflow' and len(args) == 1 and args[0] in ('show', 'rename', 'remove'):
        return workflows.names()
    if cmd == 'run' and not args:
        return workflows.names()
    if cmd == 'open':
        return [row['name'] for row in fetch(['apps'])['apps']]
    if cmd == 'audio' and args == ['input']:
        return CHOICES['audio'][:-1]
    if cmd == 'audio' and args == ['input', 'use']:
        return {str(d['id']): ('', d['label']) for d in fetch(['audio'])['inputs']}
    if cmd == 'settings' and args == ['open']:
        return fetch(['settings'])['pages']
    if cmd == 'settings' and len(args) == 2 and args[0] == 'set':
        return {'appearance.mode': CHOICES['theme'], 'appearance.tint': ('on', 'off'),
                'dock.size': ('small', 'medium', 'large'), 'dock.dodge': ('on', 'off')}.get(args[1], ())
    if not args:
        return CHOICES.get(cmd, ())
    if len(args) == 1:
        if cmd == 'windows' and args[0] in ('tile', 'focus', 'move'):
            return {f"@{w['id']}": ('', w['title'] or w['app_id']) for w in fetch(['windows'])['windows']}
        if cmd == 'scene' and args[0] in ('apply', 'remove', 'show'):
            return fetch(['scene'])['scenes']
        if cmd == 'settings' and args[0] in ('get', 'set'):
            return KEYS.keys()
        if cmd == 'assistant' and args[0] in ('read', 'open'):
            return {t['id']: ('', t['title']) for t in fetch(['assistant', 'list'])['threads']}
        if cmd == 'audio' and args[0] == 'use':
            return {str(o['id']): ('', o['label']) for o in fetch(['audio'])['outputs']}
        if cmd == 'jobs' and args[0] in ('show', 'cancel'):
            return {str(j['id']): ('', j['label']) for j in fetch(['jobs'])['jobs']}
    if ((cmd == 'windows' and len(args) == 2 and args[0] == 'move') or
            (cmd == 'workspace' and args in (['switch'], ['rename']))):
        return [w['name'] for w in fetch(['workspace'])['workspaces']]
    if cmd == 'windows' and len(args) == 2 and args[0] == 'tile':
        return ('left', 'right', 'top', 'bottom', 'maximize', 'restore')
    if cmd == 'scene' and len(args) == 2 and args[0] == 'apply':
        return ('--dry-run',)
    return ()


def usage(args):
    if len(args) > 1 or args and args[0] not in HELP:
        raise ValueError('Unknown command. Use lumen help.')
    if args:
        cmd = args[0]
        syntax, purpose = HELP[cmd]
        lines = [f'lumen {cmd} {syntax}'.rstrip(), purpose]
        if cmd in ('doctor', 'explain', 'watch', 'events', 'dev'):
            lines.append(' · '.join(CHOICES[cmd]))
        if cmd == 'windows':
            lines.extend(['Choose a window ID or @app. Use desktop numbers starting at 1.',
                          'Positions · left, right, top, bottom, maximize, restore'])
        if cmd == 'settings':
            lines.append(' · '.join(KEYS))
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
    if not interactive and verb == 'scene' and len(args) == 1 and args[0] not in CHOICES['scene']:
        return execute(['scene', 'apply', args[0]], interactive=interactive)
    if verb == 'chat':
        raise ValueError('Use lumen chat [new|ID] in an interactive terminal.')
    if verb == 'workflow':
        if interactive and args[:1] == ['remove'] and len(args) != 2 and args[2:] != ['--dry-run']:
            raise ValueError('Use /workflow remove NAME [--dry-run].')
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
        return usage(args)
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
        if not args and not as_json and sys.stdin.isatty() and sys.stdout.isatty():
            from console_tui import run
            return run()
        if not args or args in (['-h'], ['--help']):
            args = ['help']
        elif args[0] == 'complete':
            prefix = args[-1] if len(args) > 1 else ''
            values = candidates(args[1:-1])
            for word in values:
                if word.isprintable() and word.casefold().startswith(prefix.casefold()):
                    print(word)
            return 0
        elif args[1:] in (['--help'], ['-h']):
            args = ['help', args[0]]
        if args[0] == 'chat' and not as_json and len(args) <= 2 and sys.stdin.isatty() and sys.stdout.isatty():
            from console_tui import run
            return run(args[1] if len(args) == 2 else '')
        topic = stream_topic(args)
        if topic:
            last = None
            while True:
                data = execute([topic])
                if last != data:
                    emit({'topic': topic, **data}, as_json)
                    last = data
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
        return int(bool(data.get('error')))
    except (ValueError, RuntimeError, OSError, EOFError) as exc:
        emit({'error': str(exc)}, as_json)
        return 2 if isinstance(exc, ValueError) else 1
    except KeyboardInterrupt:
        return 130
