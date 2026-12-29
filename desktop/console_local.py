# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only console tools that also work from a TTY without a shell process."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess

import console_services as services

COMMANDS = ('doctor', 'logs', 'recover', 'packages', 'dev')
TOPICS = ('session', 'storage', 'packages', 'audio', 'network', 'bluetooth', 'displays',
          'graphics', 'power', 'printing', 'accounts', 'performance', 'updates')
DEV_TASKS = {
    'build': 'Build the theme and example',
    'test': 'Run the theme tests',
    'kit-test': 'Check LumenKit and design tokens',
    'desktop': 'Open a disposable desktop',
    'desktop-native-test': 'Test the native desktop',
    'terminal-test': 'Test Terminal',
    'console-test': 'Test the Lumen console',
    'apps-test': 'Test native apps',
    'session-test': 'Build packages and test login in a disposable VM',
    'packages': 'Build Debian packages',
    'local-packages': 'Build timestamped packages and preview the upgrade',
    'local-install': 'Preview the APT command for local packages',
    'upgrade-local': 'Review and install local packages through sudo apt',
}
SUPERVISOR = b'lumenstep-shell-supervisor: '
ABNORMAL_EXIT = SUPERVISOR + b'shell exited abnormally'
LOG_LIMIT = 128 * 1024
CHECKPOINT_LIMIT = 4 * 1024 * 1024  # session_restore.MAX_BYTES


def _developer(task, root=None):
    # Never run Git, project Python or the launcher while listing tasks.
    root = Path(root or os.getenv('LUMEN_SOURCE') or '.').expanduser().resolve()
    launcher = root / 'lumen'
    ready = (str(root).isprintable() and not launcher.is_symlink() and launcher.is_file()
             and os.access(launcher, os.X_OK) and (root / 'desktop/shell.py').is_file()
             and (root / 'login/local_install.py').is_file())
    hint = 'Run from the LumenStep source root or set LUMEN_SOURCE to a trusted checkout.'
    if task == 'list':
        lines = [f'Developer tools · {root}' if ready else hint]
        lines.extend(f'{name:<20} {label}' for name, label in DEV_TASKS.items())
        return dict(lines=lines, checkout=str(root) if ready else None, tasks=DEV_TASKS)
    if task not in DEV_TASKS:
        raise ValueError('Unknown developer task. Use lumen dev list.')
    if not ready:
        raise ValueError(hint)
    args = ['local-install', '--apply'] if task == 'upgrade-local' else [task]
    return dict(lines=[DEV_TASKS[task], f'Run code from {root}', './lumen ' + ' '.join(args)],
                checkout=str(root), task=task, exec=[str(launcher), *args])


def _packages(query=''):
    try:
        proc = subprocess.run(
            ['/usr/bin/dpkg-query', '-W', '-f=${Package}\t${Version}\t${db:Status-Status}\n',
             'lumenstep-*'], capture_output=True, text=True, timeout=5, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ValueError('Cannot read the Debian package database.') from error
    # dpkg-query exits 1 for an unmatched package pattern.
    if proc.returncode not in (0, 1):
        raise ValueError('Cannot read the Debian package database.')
    packages = []
    for line in proc.stdout.splitlines():
        name, version, state = line.split('\t')
        if state in ('config-files', 'not-installed') or query.casefold() not in name.casefold():
            continue
        packages.append(dict(name=name, version=version, state=state))
    lines = [f"{p['name']}  {p['version']}  {p['state']}" for p in packages]
    return dict(lines=lines or ['No matching LumenStep packages.'], packages=packages)


def _package_counts():
    packages = _packages()['packages']
    installed = sum(p['state'] == 'installed' for p in packages)
    return installed, len(packages) - installed


def _cached_upgrades():
    # An empty cache doesn't mean the computer is up to date. Never refresh
    # sources, write APT's binary caches or forward repository URLs.
    try:
        if not any(Path('/var/lib/apt/lists').glob('*_Packages*')):
            return None
        result = subprocess.run(
            ['/usr/bin/apt', '-o', 'Dir::Cache::pkgcache=', '-o', 'Dir::Cache::srcpkgcache=',
             'list', '--upgradable'], stdin=subprocess.DEVNULL, capture_output=True, timeout=5,
            env={'LC_ALL': 'C', 'PATH': '/usr/bin:/bin'}, check=True)
    except (OSError, subprocess.SubprocessError):
        return None
    # apt's human-readable output may change. Reject unfamiliar formats.
    lines = result.stdout.splitlines()
    if not lines or lines[0] != b'Listing...' or any(
            not re.match(rb'[a-z0-9][a-z0-9+.-]*/', row) for row in lines[1:]):
        return None
    return len(lines) - 1


def _updates():
    try:
        installed, incomplete = _package_counts()
    except (OSError, ValueError):
        installed = incomplete = None
        lines = ['LumenStep package status unavailable.']
    else:
        lines = [f'LumenStep packages · {installed} installed · {incomplete} incomplete']
    upgrades = _cached_upgrades()
    lines.append('Cached update count unavailable.' if upgrades is None else
                 f'Cached APT indexes · {upgrades} possible updates across all packages')
    if incomplete:
        lines.append('Check incomplete installations with lumen packages before updating.')
    else:
        lines.append('Review updates in Store. Local indexes may be out of date.')
    return dict(lines=lines, installed=installed, incomplete=incomplete, cached_upgrades=upgrades)


def _state():
    return Path(os.getenv('XDG_STATE_HOME') or Path.home() / '.local/state') / 'lumenstep'


def _read(path, limit, *, tail=False):
    # Only inspect regular files. An app log could be replaced with a symlink or FIFO.
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise ValueError('Expected a regular file.')
        if info.st_size > limit:
            if not tail:
                raise ValueError('File exceeds the size limit.')
            f.seek(-limit, os.SEEK_END)
        return f.read(limit), info.st_size > limit


def _log_folder():
    base = (_state() / 'logs').resolve()
    folder = (base / 'latest').resolve()
    return folder if folder.is_dir() and folder.parent == base else None


def _log_files():
    folder = _log_folder()
    if folder is None:
        return {}
    return {p.name: p for p in sorted(folder.glob('*.log'))
            if p.name.isprintable() and not p.is_symlink() and p.is_file()}


def _logs(args):
    usage = 'Use lumen logs [list|NAME] [--lines 1…200] [--find TEXT].'
    name, count, query = 'session.log', 30, ''
    if args and not args[0].startswith('--'):
        name, args = args[0], args[1:]
    if len(args) % 2:
        raise ValueError(usage)
    for flag, value in zip(args[::2], args[1::2]):
        if flag == '--lines' and value.isdecimal() and 1 <= int(value) <= 200:
            count = int(value)
        elif flag == '--find' and value:
            query = value.casefold()
        else:
            raise ValueError(usage)
    files = _log_files()
    if name == 'list':
        if args:
            raise ValueError(usage)
        return dict(lines=list(files) or ['No saved session logs.'], files=list(files))
    filename = name if name.endswith('.log') else f'{name}.log'
    if not files:
        raise ValueError('No saved session logs. Personal logins keep the latest five sessions.')
    if filename not in files:
        raise ValueError('No matching log. Use lumen logs list for available names.')
    data, clipped = _read(files[filename], LOG_LIMIT, tail=True)
    matches = [line for line in data.decode('utf-8', 'replace').splitlines() if query in line.casefold()]
    # Never relay terminal escape sequences, cursor controls or bidi overrides.
    entries = [''.join(c if c.isprintable() else ' ' for c in line) for line in matches[-count:]]
    scope = ' · last 128 KiB' if clipped else ''
    lines = [f'{filename}{scope} · Review private data before sharing.']
    return dict(lines=lines + (entries or ['No matching lines.']), name=filename, entries=entries,
                truncated=clipped or len(matches) > count)


def _inspect_layout():
    # session_restore.peek also discards corrupt state. Inspection must never do that.
    try:
        raw, _ = _read(_state() / 'session.json', CHECKPOINT_LIMIT)
        state = json.loads(raw)
        if not (isinstance(state, dict) and state.get('version') == 1
                and isinstance(state.get('windows'), list)):
            raise ValueError
        checkpoint = 'checkpoint' if state.get('checkpoint') else 'saved session'
        return checkpoint, len(state['windows'])
    except FileNotFoundError:
        return 'absent', None
    except (ValueError, RuntimeError, OSError):
        return 'unreadable', None


def _recover():
    lines = ['Session recovery · read only']
    checkpoint, windows = _inspect_layout()
    if checkpoint == 'absent':
        lines.append('No saved layout. A previous login may already have restored it.')
    elif checkpoint == 'unreadable':
        lines.append('Cannot read the saved layout. The file is unchanged.')
    else:
        lines.append(f'Found {checkpoint} · {windows} window entries')
    files = _log_files()
    events = None
    if 'session.log' in files:
        data, clipped = _read(files['session.log'], LOG_LIMIT, tail=True)
        events = data.count(ABNORMAL_EXIT)
        scope = 'Last 128 KiB' if clipped else 'Latest session log'
        lines.extend([f'{scope} · {events} abnormal shell exits',
                      'Use lumen logs --find supervisor or lumen logs list to inspect the logs.'])
    else:
        lines.append('No session log available.')
    lines.append('Review restore options in System Settings → Sign-In & Lock Screen.')
    return dict(lines=lines, layout=checkpoint, abnormal_exits=events, logs=list(files))


def _recovery_report():
    # Only emit locally defined labels, booleans and counts. Private commands
    # include filenames and exceptions, so never forward their output lines.
    layout, windows = _inspect_layout()
    report = dict(layout=layout, window_count=windows, session_log='unavailable',
                  abnormal_exits=None, launch_failures=None, crash_loop=None,
                  installed_packages=None, incomplete_packages=None, low_disk_space=None)
    lines = ['LumenStep recovery report · read only', f'Layout · {layout}']
    if windows is not None:
        lines.append(f'Window entries · {windows}')
    try:
        folder = _log_folder()
        if folder is None:
            raise FileNotFoundError
        data, clipped = _read(folder / 'session.log', LOG_LIMIT, tail=True)
    except (ValueError, RuntimeError, OSError):
        lines.append('Session log unavailable.')
    else:
        exits = data.count(ABNORMAL_EXIT)
        failed = data.count(SUPERVISOR + b'failed to launch shell')
        loop = any(ABNORMAL_EXIT in line and b'crash-loop limit reached' in line
                   for line in data.splitlines())
        report.update(session_log='tail' if clipped else 'full', abnormal_exits=exits,
                      launch_failures=failed, crash_loop=loop)
        lines.append('Session log · last 128 KiB' if clipped else 'Session log · full')
        lines.append(f'Abnormal shell exits · {exits}    Launch failures · {failed}')
        if loop:
            lines.append('Shell restart limit reached.')
    try:
        installed, incomplete = _package_counts()
        report.update(installed_packages=installed, incomplete_packages=incomplete)
        lines.append(f'LumenStep packages · {installed} installed · {incomplete} incomplete')
    except (ValueError, OSError):
        lines.append('Package counts unavailable.')
    try:
        low = shutil.disk_usage(Path.home()).free < 2**30
        report['low_disk_space'] = low
        lines.append('Home · less than 1 GiB free' if low else 'Home · at least 1 GiB free')
    except (ValueError, RuntimeError, OSError):
        lines.append('Home storage unavailable.')
    return dict(lines=lines, report=report)


def _advice(topic, data):
    if topic == 'audio':
        sink = next((s for s in data.get('outputs', ()) if s.get('selected')), None)
        if not sink or not sink.get('available', True):
            return 'Choose an available output in Sound & Media.'
        if sink.get('mute'):
            return 'Output is muted. Use lumen audio unmute.'
        if sink.get('volume') == 0:
            return 'Volume is zero. Use lumen audio volume 30.'
        return 'For silent playback, use Test speakers in Sound & Media.'
    if topic == 'network':
        if not data.get('manager'):
            return 'NetworkManager is unavailable. Other network services may be in use.'
        if data.get('internet') != 'Full':
            return 'Check Network Settings for a disconnected link or a sign-in page.'
    if topic == 'bluetooth' and not data.get('powered'):
        return ('Turn on Bluetooth in Settings.' if data.get('present') else
                'No adapter reported. Check the adapter or hardware radio switch.')
    if topic == 'displays' and not any(o.get('enabled') for o in data.get('outputs', ())):
        return 'No enabled output reported. Check the cable and Display Settings.'


def _power_advice(data):
    if not data.get('available'):
        return
    if manual := services.AWAKE_MODES.get(data.get('stayAwakeMode')):
        yield f'{manual} prevents automatic suspend. Use lumen power awake off.'
    if reasons := data.get('autoAwakeReasons'):
        yield 'Automatically kept awake by ' + ', '.join(reasons) + '. Review this in Settings → Power.'
    if services.draining(data):
        yield 'Performance mode uses more battery power. ' + (
            'Use lumen power profile balanced.' if data.get('profileEditable') else 'Review it in Settings → Power.')
    if services.charge_limited(data):
        yield f"Limited to {data['chargeLimit']}%. Change the charge limit in Settings → Power."


def _probe(topic, rpc):
    if topic == 'performance':
        import console_health
        try:
            data = console_health._prepare([], rpc)
        except (RuntimeError, ValueError, OSError):
            return dict(lines=['Performance readings need a private, unlocked desktop.'], unavailable=True)
        return dict(lines=data['lines'], snapshot=data['snapshot'])
    if topic == 'updates':
        return _updates()
    if topic == 'storage':
        free = shutil.disk_usage(Path.home())
        lines = [f'Home · {free.free / 2**30:.1f} GiB free of {free.total / 2**30:.1f} GiB']
        if free.free < 2**30:
            lines.append('Less than 1 GiB free. Review large files before installing updates.')
        return dict(lines=lines, free_bytes=free.free, total_bytes=free.total)
    if topic == 'packages':
        packages = _packages()['packages']
        pending = [p['name'] for p in packages if p['state'] != 'installed']
        lines = [f'LumenStep packages · {len(packages) - len(pending)} installed']
        if pending:
            lines.append('Check incomplete installs with lumen packages · ' + ', '.join(pending))
        return dict(lines=lines, count=len(packages), incomplete=pending)
    if topic == 'graphics':
        nodes = sorted(Path('/dev/dri').glob('renderD*'))
        access = {n.name: os.access(n, os.R_OK | os.W_OK) for n in nodes}
        lines = [f"{n} · {'accessible' if ok else 'access denied'}" for n, ok in access.items()]
        return dict(lines=lines or ['No GPU render nodes visible.'], render_nodes=access)
    if topic == 'printing':
        socket = Path('/run/cups/cups.sock').is_socket()
        lines = ['Local CUPS socket found.' if socket else 'No local CUPS socket found.',
                 'Review the print queue and printer status in Settings → Printers.']
        return dict(lines=lines, cups_socket=socket)
    if topic == 'accounts':
        installed = Path('/usr/lib/lumenstep/google/hub.py').is_file()
        # Terminal intentionally strips LUMEN_RUN. Ask the shell about its own
        # socket instead of searching the runtime directory for another login.
        try:
            status = rpc(['status'])
        except (RuntimeError, ValueError, OSError):
            status = {}
        socket = status.get('account_socket') if status.get('installed') and status.get('personal') else None
        lines = ['Online Accounts installed.' if installed else 'Online Accounts is not installed.']
        if socket is None:
            lines.append('Live account status needs an installed, unlocked personal session.')
        else:
            lines.append('Account socket found.' if socket else 'No account socket in this session.')
        if installed:
            lines.append('Review sign-in status in Settings → Online Accounts.')
        return dict(lines=lines, installed=installed, account_socket=socket)

    try:
        data = rpc(['status' if topic == 'session' else topic])
    except (RuntimeError, OSError, ValueError) as error:
        lines = [f'{topic.capitalize()} · {error}']
        result = dict(lines=lines, unavailable=True)
        if topic == 'session':
            runtime, name = os.getenv('XDG_RUNTIME_DIR'), os.getenv('WAYLAND_DISPLAY')
            if name and runtime:
                result['wayland_socket'] = (Path(runtime) / name).is_socket()
                lines.append('Wayland socket found.' if result['wayland_socket'] else
                             'Missing Wayland socket. Try a fresh terminal in the current session.')
            else:
                lines.append('No Wayland session selected in this terminal.')
            lines.append('Use lumen recover to inspect saved sessions without a running desktop.')
        return result
    advice = _power_advice(data) if topic == 'power' else filter(None, [_advice(topic, data)])
    return {**data, 'lines': [*data['lines'], *advice]}


def _doctor(topic, rpc):
    if topic and topic not in TOPICS:
        raise ValueError('Choose a diagnostic topic · ' + ', '.join(TOPICS))
    checks = {}
    lines = []
    for name in ([topic] if topic else ['session', 'storage', 'packages']):
        try:
            result = _probe(name, rpc)
        except (OSError, ValueError) as error:
            result = dict(lines=[f'{name.capitalize()} · {error}'], unavailable=True)
        lines.extend(result.pop('lines'))
        checks[name] = result
    return dict(lines=lines, checks=checks)


def handle(argv: list[str], rpc) -> dict:
    try:
        if argv[0] == 'logs':
            return _logs(argv[1:])
        if argv == ['recover']:
            return _recover()
        if argv == ['recover', 'report']:
            return _recovery_report()
        if len(argv) <= 2:
            arg = argv[1] if len(argv) == 2 else ''
            if argv[0] == 'doctor':
                return _doctor(arg, rpc)
            if argv[0] == 'packages':
                return _packages(arg)
            if argv[0] == 'dev':
                return _developer(arg or 'list')
    except (OSError, RuntimeError) as error:
        raise ValueError(f'Cannot inspect local data. {error}') from error
    raise ValueError(f'Unexpected arguments. Use lumen help {argv[0]}.')
