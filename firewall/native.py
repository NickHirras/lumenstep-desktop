# SPDX-License-Identifier: GPL-2.0-or-later
"""Per-account offline launches of ordinary Wayland desktop entries."""

import os
from pathlib import Path
import re
import select
import shutil
import stat
import subprocess


BWRAP = '/usr/bin/bwrap'
DBUS_RUN_SESSION = '/usr/bin/dbus-run-session'
DESKTOP_ID = re.compile(r'[A-Za-z0-9_][A-Za-z0-9_.+-]{0,246}\.desktop')
RUNTIME = '/run/lumen-offline'
DESKTOP_GROUP = 'Desktop Entry'
SESSION_APPS = frozenset({
    'org.lumenstep.app-builder.desktop', 'org.lumenstep.assistant.desktop',
    'org.lumenstep.installer.desktop', 'org.lumenstep.restore.desktop',
    'org.lumenstep.settings.desktop', 'org.lumenstep.store.desktop',
    'org.lumenstep.welcome.desktop', 'org.lumenstep.widgets.desktop',
})
UNSUPPORTED = 'This app needs a different way to open.'
UNAVAILABLE = 'Offline launches are unavailable on this computer.'
NO_DISPLAY = 'Open this app from a Wayland desktop session.'
NOT_STARTED = 'Could not open the app offline. Check that offline launches are available, then try again.'
UNREADABLE = 'Could not read this app’s saved network choice. Check your settings folder and try again.'
SAVED = 'Applies the next time All Apps or the Dock starts this app.'


class AppError(Exception):
    """An error that can be displayed in Settings."""


def valid_id(value):
    return isinstance(value, str) and DESKTOP_ID.fullmatch(value) is not None


def preference(identifier):
    from gi.repository import GLib

    if not valid_id(identifier):
        raise AppError('Choose an installed desktop app and try again.')
    return Path(GLib.get_user_config_dir()) / 'lumenstep' / 'offline-apps' / identifier


def blocked(identifier):
    if not valid_id(identifier):
        return False
    try:
        info = preference(identifier).lstat()
    except FileNotFoundError:
        return False
    except OSError:
        raise AppError(UNREADABLE) from None
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size:
        raise AppError(UNREADABLE)
    return True


def change(identifier, allowed):
    path = preference(identifier)
    if allowed:
        path.unlink(missing_ok=True)
        return
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except FileExistsError:
        if not blocked(identifier):
            raise AppError('This app’s saved network choice changed. Try again.') from None
    else:
        os.close(descriptor)


def package_launcher(argv):
    for value in argv:
        name = Path(value).name
        if (name in ('flatpak', 'snap') or
                value.startswith(('/snap/', '/var/lib/snapd/', '/var/lib/flatpak/'))):
            return True
    return False


def argv_for(app, action=None, arguments=()):
    """Expand desktop Exec fields without invoking a shell."""
    from gi.repository import GLib

    identifier = app.get_id()
    filename = app.get_filename()
    if not valid_id(identifier) or not filename or identifier in SESSION_APPS:
        raise AppError(UNSUPPORTED)
    entry = GLib.KeyFile()
    try:
        entry.load_from_file(filename, GLib.KeyFileFlags.NONE)
        group = DESKTOP_GROUP if action is None else 'Desktop Action ' + action
        command = entry.get_string(group, 'Exec')
        _ok, tokens = GLib.shell_parse_argv(command)
    except GLib.Error:
        raise AppError(UNSUPPORTED) from None
    if (not tokens or not tokens[0] or '%' in tokens[0] or package_launcher(tokens)
            or app.has_key('X-Flatpak') or app.has_key('X-Flatpak-RenamedFrom')
            or app.has_key('X-SnapInstanceName') or '/flatpak/exports/' in filename
            or filename.startswith(('/var/lib/snapd/', '/snap/'))):
        raise AppError(UNSUPPORTED)
    if app.get_boolean('Terminal') or app.get_boolean('DBusActivatable'):
        raise AppError(UNSUPPORTED)
    executable = shutil.which(tokens[0])
    if not executable or package_launcher([os.path.realpath(executable)]):
        raise AppError(UNSUPPORTED)
    args = [os.path.abspath(executable)]
    for value in tokens[1:]:
        if value in ('%f', '%F', '%u', '%U'):
            if len(arguments) == 1 and os.path.isabs(arguments[0]):
                path = Path(arguments[0])
                args.append(path.as_uri() if value in ('%u', '%U') else str(path))
                arguments = ()
            continue
        if value in ('%d', '%D', '%n', '%N', '%v', '%m'):
            continue
        if value == '%i':
            if icon := app.get_string('Icon'):
                args.extend(['--icon', icon])
            continue

        def replace(match):
            return {'%%': '%', '%c': app.get_display_name(), '%k': filename}[match.group()]

        try:
            args.append(re.sub(r'%(.|$)', replace, value))
        except KeyError:
            raise AppError(UNSUPPORTED) from None
    return [*args, *arguments]


def display_socket():
    display = os.getenv('WAYLAND_DISPLAY', '')
    if display:
        runtime = os.getenv('XDG_RUNTIME_DIR', '')
        path = Path(runtime) / display
        if path.is_absolute() and path.is_socket():
            return path
    raise AppError(NO_DISPLAY)


def require_tools():
    if not all(os.access(path, os.X_OK) for path in (BWRAP, DBUS_RUN_SESSION)):
        raise AppError(UNAVAILABLE)


def support(app, action=None):
    require_tools()
    return argv_for(app, action)


def sandbox_command(argv, display, receipt, cwd):
    return [
        BWRAP, '--unshare-user', '--unshare-net', '--unshare-pid', '--unshare-ipc', '--new-session',
        '--bind', '/', '/', '--proc', '/proc', '--dev', '/dev',
        '--tmpfs', '/tmp', '--tmpfs', '/var/tmp', '--tmpfs', '/run',
        '--perms', '0700', '--dir', RUNTIME,
        '--ro-bind', str(display), RUNTIME + '/wayland-0',
        '--setenv', 'WAYLAND_DISPLAY', 'wayland-0', '--setenv', 'XDG_RUNTIME_DIR', RUNTIME,
        '--setenv', 'LUMEN_RUN', RUNTIME, '--setenv', 'LUMEN_NO_FORWARD', '1',
        '--setenv', 'GDK_BACKEND', 'wayland',
        '--setenv', 'QT_QPA_PLATFORM', 'wayland',
        '--unsetenv', 'DISPLAY', '--unsetenv', 'WAYLAND_SOCKET',
        '--unsetenv', 'DBUS_SESSION_BUS_ADDRESS', '--unsetenv', 'DBUS_STARTER_ADDRESS',
        '--setenv', 'DBUS_SYSTEM_BUS_ADDRESS', 'unix:path=' + RUNTIME + '/no-system-bus',
        '--info-fd', str(receipt), '--chdir', cwd, '--', DBUS_RUN_SESSION, '--', *argv,
    ]


def launch(app, *, action=None, args=(), token='', restore_env=None):
    require_tools()
    argv = argv_for(app, action, args)
    display = display_socket()
    cwd = app.get_string('Path') or str(Path.home())
    env = dict(os.environ)
    env.update(restore_env or {})
    if token:
        env['XDG_ACTIVATION_TOKEN'] = token
    read_fd, write_fd = os.pipe()
    try:
        try:
            proc = subprocess.Popen(sandbox_command(argv, display, write_fd, cwd),
                                    env=env, start_new_session=True, pass_fds=(write_fd,),
                                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL)
        finally:
            os.close(write_fd)
        ready, _, _ = select.select((read_fd,), (), (), 3)
        if ready and os.read(read_fd, 4096) and proc.poll() in (None, 0):
            return proc
        if proc.poll() is None:
            proc.kill()
        proc.wait()
    except OSError:
        pass
    finally:
        os.close(read_fd)
    raise AppError(NOT_STARTED)


def installed_apps():
    from gi.repository import Gio

    # GIO applies XDG desktop ID precedence. Hidden entries and synthetic
    # session apps have no native launch to which this policy can apply.
    return {app.get_id(): app for app in Gio.AppInfo.get_all()
            if isinstance(app, Gio.DesktopAppInfo) and valid_id(app.get_id()) and app.should_show()}


def app_rows(names):
    rows = []
    for identifier, app in names.items():
        name = ''.join(char for char in app.get_display_name() if char.isprintable()).strip()[:120]
        allowed, support_ready, reason = False, False, ''
        try:
            allowed = not blocked(identifier)
        except AppError as error:
            reason = str(error)
        try:
            argv_for(app)
        except AppError:
            if allowed:
                continue
            reason = reason or UNSUPPORTED
        else:
            try:
                require_tools()
                support_ready = True
            except AppError as error:
                reason = reason or str(error)
        # Always let the account restore normal launches, even if the entry
        # changed or its isolation tools are no longer installed.
        editable = support_ready or not allowed
        status = 'default' if allowed and support_ready else 'blocked' if not allowed else 'unavailable'
        rows.append(dict(id=identifier, name=name or identifier, kind='native', allowed=allowed,
                         editable=editable, default=editable and allowed, status=status,
                         reason=reason, detail=SAVED, canRunOffline=support_ready))
    return sorted(rows, key=lambda row: (row['name'].casefold(), row['id']))


def request(message):
    op = message.get('op') if isinstance(message, dict) else None
    if op not in ('apps', 'app', 'run-offline'):
        return dict(apps=[], error='Unknown app network action.')
    identifier = message.get('id')
    allowed = message.get('allowed')
    if op != 'apps' and (not valid_id(identifier) or op == 'app' and type(allowed) is not bool):
        return dict(apps=[], error='Choose an installed desktop app and try again.')
    if not os.getuid() or os.getuid() != os.geteuid():
        return dict(apps=[], error='Open app network settings as the account that uses these apps.')
    try:
        apps = installed_apps()
    except (ImportError, ValueError):
        return dict(apps=[], error='Could not read which desktop apps are installed. Try again.')
    error = ''
    if op != 'apps':
        app = apps.get(identifier)
        try:
            if op == 'app' and allowed:
                change(identifier, True)
            elif app is None:
                raise AppError('This desktop app is no longer installed.')
            elif op == 'app':
                support(app)
                change(identifier, False)
            else:
                launch(app)
        except AppError as failure:
            error = str(failure)
        except OSError:
            error = 'Could not change this app’s saved network choice. Try again.'
    return dict(apps=app_rows(apps), error=error)
