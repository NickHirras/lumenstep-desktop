# SPDX-License-Identifier: GPL-2.0-or-later
"""Session-scoped org.freedesktop.FileManager1 and window activation bridge."""
from urllib.parse import urlparse
from gi.repository import Gio, GLib

import launch_origin

FILE_MANAGER_NAME = 'org.freedesktop.FileManager1'
FILE_MANAGER_PATH = '/org/freedesktop/FileManager1'
FILE_MANAGER_XML = """
<node>
  <interface name="org.freedesktop.FileManager1">
    <method name="ShowFolders">
      <arg type="as" name="URIs" direction="in"/>
      <arg type="s" name="StartupId" direction="in"/>
    </method>
    <method name="ShowItems">
      <arg type="as" name="URIs" direction="in"/>
      <arg type="s" name="StartupId" direction="in"/>
    </method>
    <method name="ShowItemProperties">
      <arg type="as" name="URIs" direction="in"/>
      <arg type="s" name="StartupId" direction="in"/>
    </method>
  </interface>
</node>
"""

SHELL_BUS_NAME = 'org.lumenstep.Shell'
SHELL_BUS_PATH = '/org/lumenstep/Shell'
SHELL_BUS_XML = """
<node>
  <interface name="org.lumenstep.Shell">
    <method name="FocusApp">
      <arg type="s" name="AppId" direction="in"/>
      <arg type="u" name="Pid" direction="in"/>
    </method>
  </interface>
</node>
"""

FILES_APP_ID = 'org.lumenstep.files'
FILES_OBJ_PATH = '/org/lumenstep/files'


def normalize_file_uris(items):
    """Accept local file:// URIs or absolute paths and return canonical file:// URIs."""
    result = []
    for raw in items or ():
        if not isinstance(raw, str):
            continue
        text = raw.strip()
        if not text:
            continue
        path = None
        if text.startswith('/'):
            path = text
        else:
            parsed = urlparse(text)
            if parsed.scheme.lower() != 'file':
                continue
            if parsed.netloc and parsed.netloc.lower() != 'localhost':
                continue
            try:
                local, host = GLib.filename_from_uri(text)
                if host and host.lower() != 'localhost':
                    continue
                path = local
            except GLib.Error:
                continue
        if not path or not path.startswith('/'):
            continue
        try:
            uri = GLib.filename_to_uri(path, None)
        except GLib.Error:
            continue
        if uri and uri not in result:
            result.append(uri)
    return result


def cli_args_for_file_manager(uris, action=None):
    """Build files/start arguments for a cold launch."""
    if action == 'select':
        return ['--select', *uris]
    if action == 'properties':
        return ['--properties', *uris]
    return list(uris)


class FileManagerBridge:
    """Hosts org.lumenstep.Shell and (when Files is installed) org.freedesktop.FileManager1."""

    def __init__(self, desktop, programs, *, bus=None):
        self.desktop = desktop
        self.programs = programs
        self.bus = bus
        self._shell_reg = 0
        self._shell_owner = 0
        self._fm_reg = 0
        self._fm_owner = 0
        if self.bus is not None:
            self._register(self.bus)
        else:
            try:
                Gio.bus_get(Gio.BusType.SESSION, None, self._on_bus)
            except GLib.Error:
                pass

    def _on_bus(self, _source, result):
        try:
            self.bus = Gio.bus_get_finish(result)
        except GLib.Error:
            return
        self._register(self.bus)

    def _register(self, bus):
        shell_node = Gio.DBusNodeInfo.new_for_xml(SHELL_BUS_XML)
        self._shell_reg = bus.register_object(
            SHELL_BUS_PATH, shell_node.interfaces[0], self._handle_shell_call, None, None
        )
        if self._shell_reg:
            self._shell_owner = Gio.bus_own_name_on_connection(
                bus, SHELL_BUS_NAME, Gio.BusNameOwnerFlags.DO_NOT_QUEUE, None, None
            )
        if 'Files' in self.programs:
            fm_node = Gio.DBusNodeInfo.new_for_xml(FILE_MANAGER_XML)
            self._fm_reg = bus.register_object(
                FILE_MANAGER_PATH, fm_node.interfaces[0], self._handle_fm_call, None, None
            )
            if self._fm_reg:
                self._fm_owner = Gio.bus_own_name_on_connection(
                    bus, FILE_MANAGER_NAME, Gio.BusNameOwnerFlags.DO_NOT_QUEUE, None, None
                )

    def _session_modal_blocking(self):
        leaving = getattr(self.desktop, 'leaving', None)
        return bool(leaving and getattr(leaving, 'dialog_window', None) is not None)

    def _matching_windows(self, app_id, pid):
        switcher = getattr(self.desktop, 'switcher', None)
        live = list(getattr(switcher, 'live_windows', None) or ())
        if not live:
            return []
        if pid and int(pid) > 0:
            by_pid = [w for w in live if int(w.get('pid') or 0) == int(pid)]
            if by_pid:
                return by_pid
        key = (app_id or '').strip()
        if not key:
            return []
        desktop_id = key if key.endswith('.desktop') else f'{key}.desktop'
        launcher = getattr(self.desktop, 'launcher', None)
        native_map = getattr(launcher, 'native', {}) if launcher else {}
        prog_name = native_map.get(desktop_id)
        if prog_name and prog_name in self.programs:
            ident = self.programs[prog_name][0].casefold()
            by_ident = [w for w in live if (w.get('app_id') or '').strip().casefold() == ident]
            if by_ident:
                return by_ident
        resolver = getattr(switcher, 'resolver', None)
        if resolver is not None:
            matched = []
            for w in live:
                resolved_key, _ = resolver.resolve_desktop_entry(
                    (w.get('app_id') or '').strip(), (w.get('instance') or '').strip()
                )
                if resolved_key == desktop_id:
                    matched.append(w)
            if matched:
                return matched
        raw = key.casefold()
        return [w for w in live if (w.get('app_id') or '').strip().casefold() == raw]

    def focus_app(self, app_id, pid=0, *, retries=4):
        if self._session_modal_blocking():
            return False
        matches = self._matching_windows(app_id, pid)
        if matches:
            # live_windows is already MRU-ordered; prefer non-minimized first unless all are minimized.
            target = next((w for w in matches if not w.get('minimized')), matches[0])
            self.desktop.focus_window(target)
            return True
        if retries > 0:
            GLib.timeout_add(60, self._retry_focus, app_id, pid, retries - 1)
        return False

    def _retry_focus(self, app_id, pid, remaining):
        self.focus_app(app_id, pid, retries=remaining)
        return False

    def _handle_shell_call(self, _conn, _sender, _path, _iface, method, params, invocation):
        if method == 'FocusApp':
            app_id, pid = params.unpack()
            self.focus_app(app_id, pid)
            invocation.return_value(None)
            return
        invocation.return_dbus_error('org.freedesktop.DBus.Error.UnknownMethod', method)

    def _handle_fm_call(self, _conn, _sender, _path, _iface, method, params, invocation):
        actions = {
            'ShowFolders': None,
            'ShowItems': 'select',
            'ShowItemProperties': 'properties',
        }
        if method not in actions:
            invocation.return_dbus_error('org.freedesktop.DBus.Error.UnknownMethod', method)
            return
        uris, startup_id = params.unpack()
        self.dispatch_files(uris, action=actions[method], startup_id=startup_id)
        invocation.return_value(None)

    def reveal_path(self, path, *, properties=False, startup_id=''):
        uri = normalize_file_uris([str(path)])
        if not uri:
            return False
        self.dispatch_files(uri, action='properties' if properties else 'select', startup_id=startup_id)
        return True

    def _files_has_bus_owner(self):
        if not self.bus:
            return False
        try:
            reply = self.bus.call_sync(
                'org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                'NameHasOwner', GLib.Variant('(s)', (FILES_APP_ID,)),
                GLib.VariantType.new('(b)'), Gio.DBusCallFlags.NONE, 500, None
            )
            return bool(reply.unpack()[0])
        except GLib.Error:
            return False

    def _files_starting_up(self):
        proc = getattr(self.desktop, 'apps', {}).get('Files')
        if proc is not None and proc.poll() is None:
            return True
        return bool(self.desktop._running_windows('LumenFiles') or self.desktop._running_windows('GWorkspace'))

    def dispatch_files(self, uris, *, action=None, startup_id='', retries=15):
        if 'Files' not in self.programs:
            return
        valid = normalize_file_uris(uris)
        if not valid:
            return
        if self._files_has_bus_owner():
            self._call_running_files(valid, action, startup_id)
            return
        if self._files_starting_up() and retries > 0:
            self.focus_app(FILES_APP_ID, 0, retries=0)
            GLib.timeout_add(
                100, self._retry_dispatch_files, valid, action, startup_id, retries - 1
            )
            return
        self.desktop.open(
            'Files', args=cli_args_for_file_manager(valid, action), startup_id=startup_id
        )

    def _retry_dispatch_files(self, valid, action, startup_id, remaining):
        self.dispatch_files(valid, action=action, startup_id=startup_id, retries=remaining)
        return False

    def _call_running_files(self, valid, action, startup_id):
        # Files shows a window of its own process, or opens one more.
        startup_id = launch_origin.begin(self.desktop, self.programs['Files'][0], token=startup_id)
        pdata = {'activation-token': GLib.Variant('s', startup_id)}
        if action:
            method = 'ActivateAction'
            payload = GLib.Variant(
                '(sava{sv})', (action, [GLib.Variant('as', valid)], pdata)
            )
        else:
            method = 'Open'
            payload = GLib.Variant('(asa{sv})', (valid, pdata))

        def done(conn, res):
            try:
                conn.call_finish(res)
                self.focus_app(FILES_APP_ID, 0)
            except GLib.Error:
                # Instance exited during the call; start a fresh Files process.
                self.desktop.open(
                    'Files', args=cli_args_for_file_manager(valid, action), startup_id=startup_id
                )

        self.bus.call(
            FILES_APP_ID, FILES_OBJ_PATH, 'org.freedesktop.Application',
            method, payload, None, Gio.DBusCallFlags.NO_AUTO_START, 2500, None, done
        )
