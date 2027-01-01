# SPDX-License-Identifier: GPL-2.0-or-later
"""Panel, wallpaper and dock for a nested labwc session."""
from contextlib import nullcontext
from pathlib import Path
import os
import shutil
import subprocess
import sys
import threading
import resident
resident.configure()
import lazy
# Read when first used. Their files are most of the shell's code, and what they do is asked for now and then.
lazy.later(
    'assistant_drivers', 'lumen_mcp', 'notes_mcp', 'recall', 'reference_mcp', 'widget_weather',
    'personal_apps', 'app_author', 'app_builder_backend',
    'airplay_mirroring', 'airplay_playback', 'cast_streaming', 'casting_crypto', 'casting_protocols', 'casting_media',
    'local_models', 'local_runtime', 'local_backends', 'local_ryzen', 'local_metrics', 'system_info', 'hardware_report',
    'problem_report', 'crash_reports', 'usage_pulse', 'account_formats', 'region_formats', 'user_profile',
    'configparser', 'defusedxml.ElementTree', 'http.client', 'http.server', 'ipaddress', 'plistlib', 'sqlite3',
    'urllib.request', 'wave')
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gtk, GtkLayerShell as Layer, Gdk, Gio, GLib
from app_logs import open_log
import backgrounds
from ambient import Ambient
from concurrent.futures import ThreadPoolExecutor
from menus import GlobalMenu
from settings import Settings, NM, SEAT
from input_devices import desktop_keys, menu_label
from capture import Capture
from preferences import Preferences, ASK_RESTORE, ALWAYS_RESTORE, RESTORE_MODES
import first_sign_in
import session_restore
from session_exit import SessionExit
from switcher import WindowSwitcher
from arrangements import PaletteWindow
from tray import Tray
from notification_ui import Notifications
from clipboard import Clipboard
from file_manager import FileManagerBridge
from unresponsive import UnresponsiveOverlay
from force_quit import ForceQuitController
from media_keys import MediaKeys
from clock_calendar import CalendarPopover
from calendar_reminders import CalendarReminders
from workspaces import WorkspaceController
from privacy import PrivacyController, SystemProbeBackend
from activities import ActivitiesController
from focus_session import FocusSessionController
import printers
from update_notice import UpdateNotice
from continuity import ContinuityService
from casting import CastingService
from dictation import DictationController
from captions import CaptionsController
from osk import OSKService
from autorotate import AutoRotateController
import launch_origin
import doors
from doors import Behind, runtime_dir
import desktop_services
from console_server import ConsoleServer
from console_summon import Summon
import rest

PERSONAL = 'LUMEN_PERSONAL' in os.environ
INSTALLED = 'LUMEN_INSTALLED' in os.environ
ROOT = Path('/usr/lib/lumenstep') if INSTALLED else Path('/')
OUT = Path(os.getenv('LUMEN_OUT', '/out'))
DOCUMENTS = Path(os.getenv('LUMEN_DOCUMENTS', Path.home() / 'Documents'))
THEME = str(ROOT / 'work/build/Lumen.theme')
PROGRAMS = {
    'Files': ('LumenFiles', ['bash', 'files/start']),
    'Calendar': ('LumenCalendar', ['bash', 'calendar/start']),
    'Contacts': ('LumenContacts', ['bash', 'contacts/start']),
    'Mail': ('LumenMail', ['bash', 'mail/start']),
    'Editor': ('LumenEditor', ['bash', 'editor/start', '-GSBackend', 'libgnustep-wayland']),
    'Assistant': ('LumenAssistant', ['/usr/lib/lumenstep/show-notifications', 'assistant']),
    'Controls': ('Gallery', ['build/Gallery.app/Gallery', '-GSBackend', 'libgnustep-wayland',
        '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle']),
    'Store': ('LumenStore', ['env', 'LUMEN_STORE_OFFLINE=0' if PERSONAL else 'LUMEN_STORE_OFFLINE=1', *([] if INSTALLED else ['LUMEN_STORE_PREVIEW=1']),
        'bash', 'store/start', '-GSBackend', 'libgnustep-wayland']),
}

def watch_exit(proc, then):
    """An app that ends before it shows a window has no event of its own, and the Dock says it is opening."""
    try:
        ended = os.pidfd_open(proc.pid)
    except (OSError, TypeError):
        return

    def gone(*_):
        os.close(ended)
        rest.stir()
        then()
        return False
    GLib.io_add_watch(ended, GLib.PRIORITY_DEFAULT, GLib.IO_IN, gone)


def application_package(title):
    # Listen keeps Music's package and desktop ID across upgrades.
    if title == 'Listen':
        return 'music'
    if title == 'Watch':
        return 'tv'
    if title == 'Interface Builder':
        return 'interface-builder'
    if title == 'Install LumenStep':
        return 'installer'
    if title == 'Virtual Machines':
        return 'virtual-machines'
    if title == 'Restore LumenStep':
        return 'restore'
    return title.split()[0].lower()


# Additional applications live in the menu without widening the default dock.
_APPLICATIONS = ROOT / 'desktop/applications'
if not _APPLICATIONS.is_file():
    _APPLICATIONS = Path(__file__).resolve().parent / 'applications'
MENU_APPS = [name for name in _APPLICATIONS.read_text().splitlines()
             if name not in PROGRAMS]
for title in MENU_APPS:
    base = title.split()[0]
    command = ['bash', application_package(title) + '/start']
    if base in ('Preview', 'Fonts', 'Activity', 'Terminal'):
        command.extend(['-GSBackend', 'libgnustep-wayland'])
    if base == 'Preview' and not PERSONAL:
        command.append('/seed/Afterglow.png')
    PROGRAMS[title] = ('Lumen' + base, command)
PROGRAMS['ProjectCenter'] = ('ProjectCenter', ['bash', 'projectcenter/start'])
MENU_APPS.append('ProjectCenter')
PROGRAMS['Interface Builder'] = ('InterfaceBuilder', ['bash', 'gorm/start'])
MENU_APPS.append('Interface Builder')
# The installer exists on the live USB drive, whose session keeps it in the dock.
# The system it installs does not carry it. A preview opens it only on request.
if ((INSTALLED and (ROOT / 'work/installer/start').is_file())
        or os.getenv('LUMEN_OPEN') == 'Install LumenStep'):
    PROGRAMS['Install LumenStep'] = ('LumenInstaller', ['bash', 'installer/start'])
if INSTALLED and (ROOT / 'work/virtual-machines/start').is_file():
    PROGRAMS['Virtual Machines'] = ('LumenVirtualMachines', ['bash', 'virtual-machines/start'])
    MENU_APPS.append('Virtual Machines')
# Restore LumenStep is a package of its own, for systems that keep saved copies.
if ((INSTALLED and (ROOT / 'work/restore/start').is_file())
        or os.getenv('LUMEN_OPEN') == 'Restore LumenStep'):
    PROGRAMS['Restore LumenStep'] = ('LumenRestore', ['bash', 'restore/start'])
    MENU_APPS.append('Restore LumenStep')
# Welcome opens by itself once, at an account's first sign-in. After that it is
# in the menu like any app. It changes the real account, so only an installed
# session has it.
if INSTALLED and (ROOT / 'work/welcome/start').is_file():
    PROGRAMS['Welcome'] = ('LumenWelcome', ['bash', 'welcome/start'])
    MENU_APPS.append('Welcome')
if not INSTALLED:
    # The offline catalog only runs trusted fixture commands. Installed sessions
    # use the Terminal=true desktop entry and the user's chosen terminal.
    PROGRAMS['Lumen'] = ('LumenConsole', [*PROGRAMS['Terminal'][1], '-e', '/usr/bin/lumen'])
    MENU_APPS.append('Lumen')
if 'LUMEN_LOGIN' in os.environ:
    if INSTALLED:
        for _, command in PROGRAMS.values():
            if 'bash' in command:
                command[command.index('bash') + 1] += '-installed'
    def installed(name, command):
        if 'bash' in command:
            return os.path.isfile(command[command.index('bash') + 1])
        return os.access(command[0], os.X_OK)
    PROGRAMS = {name: app for name, app in PROGRAMS.items() if installed(name, app[1])}
DOCK = [name for name in PROGRAMS if name not in MENU_APPS]
TEST = 'LUMEN_SESSION_TEST' in os.environ

_STYLE_DATA = b"""
window {background: transparent;}
menu {background: #fafbff; border: 1px solid #c7cbd8; border-radius: 9px; padding: 5px;}
menuitem {color: #232a3a; padding: 6px 16px; font-size: 14px; border-radius: 6px;}
menuitem > label, menuitem > box > label, menu menu > menuitem > label, menu menu > menuitem > box > label {color: #232a3a;}
menu > menuitem:disabled > label, menu > menuitem:disabled > box > label {color:#858b99;}
menu > menuitem > accelerator, menu > menuitem > label > accelerator {color:#697489; font-size:12px;}
menu > menuitem:hover > label,
menu > menuitem:hover > box > label,
menu > menuitem:hover > accel-label,
menu > menuitem:hover > label > accelerator,
menu > menuitem:hover > box > label > accelerator, menu > menuitem:hover > accelerator {color: white;}
menuitem:hover {background: #166ce4; color:white;}
"""
_CSS_INSTALLED = False


def _install_css():
    global _CSS_INSTALLED
    if _CSS_INSTALLED:
        return
    screen = Gdk.Screen.get_default()
    if screen is None:
        return
    provider = Gtk.CssProvider()
    provider.load_from_data(_STYLE_DATA)
    Gtk.StyleContext.add_provider_for_screen(screen, provider, 800)
    _CSS_INSTALLED = True


def is_restart(env=None):
    environ = os.environ if env is None else env
    return bool(environ.get('LUMEN_SHELL_RESTART'))


def should_start_applet(nm_enabled, nm_applet_path, *, restart=False):
    return bool(nm_enabled and nm_applet_path and not restart)


def choose_startup_app(*, restart, test, lumen_open, personal, startup_pref,
                       programs, welcome_exists):
    if restart or test:
        return None
    if lumen_open in programs:
        return lumen_open
    if personal and startup_pref != 'Automatic':
        return startup_pref if startup_pref in programs else None
    if personal and 'Files' in programs and not welcome_exists:
        return 'Files'
    if 'Editor' in programs:
        return 'Editor'
    if 'Files' in programs:
        return 'Files'
    return None


def surface(name, layer, edges):
    win = PaletteWindow() if name == 'arrange' else Gtk.Window()
    Layer.init_for_window(win)
    Layer.set_namespace(win, 'lumenstep-' + name)
    Layer.set_layer(win, layer)
    for edge in edges:
        Layer.set_anchor(win, edge, True)
    win.set_visual(win.get_screen().get_rgba_visual())
    return win


def control(*args):
    # Keep GTK dispatching events while labwc waits for the window's resize.
    if TEST:
        print("Window command", *args)
    proc = subprocess.Popen(['wlrctl','toplevel', *args], stdin=subprocess.DEVNULL)
    GLib.child_watch_add(proc.pid, lambda pid,status: setattr(proc,'returncode',os.waitstatus_to_exitcode(status)))


def spawn_app(name, argv, args, restore_env, startup_id='', already_running=False):
    """Launch a native app with the same runtime, working directory and log policy."""
    log_ctx = nullcontext(subprocess.DEVNULL) if already_running else open_log(OUT, name)
    with log_ctx as log:
        cwd = None
        argv = list(argv)
        if INSTALLED:
            index = argv.index('bash') + 1 if 'bash' in argv else 0
            argv[index] = os.path.abspath(argv[index])
            cwd = Path.home()
        if name == 'Editor' and restore_env is None and not args:
            sample = DOCUMENTS / 'Welcome.md' if PERSONAL else Path('/tmp/FieldNotes.md')
            if sample.is_file():
                argv = [*argv, '-LumenWelcome', str(sample)]
        if args:
            argv = [*argv, *args]
        env = None
        if INSTALLED:
            env = dict(os.environ, GNUSTEP_CONFIG_FILE=str(ROOT / 'runtime.conf'))
        elif TEST and 'LUMEN_VIDEO' in os.environ and name in ('Mail', 'Calendar', 'Contacts'):
            # Each client has an isolated fixture socket in the offline video seat.
            env = dict(os.environ, LUMEN_PERSONAL='1', LUMEN_INSTALLED='1',
                       LUMEN_RUN=os.path.join(os.environ['XDG_RUNTIME_DIR'], name),
                       LUMEN_CALENDAR_TEST_DATE='1', TZ='America/Chicago')
        if restore_env:
            env = dict(env or os.environ, **restore_env)
        if startup_id:
            env = dict(env or os.environ, XDG_ACTIVATION_TOKEN=startup_id)
        return subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                                stdout=log, stderr=subprocess.STDOUT)


def launch_summon(args):
    if 'Terminal' not in PROGRAMS:
        raise FileNotFoundError('Terminal is not installed.')
    return spawn_app('Lumen', PROGRAMS['Terminal'][1], args, {'LUMEN_SUMMON_TERMINAL': '1'})


class MonitorView:
    """Map a live GDK output to display configuration and transient surfaces."""
    def __init__(self, desktop, monitor):
        self.desktop, self.monitor = desktop, monitor
        self.geometry_handler = monitor.connect('notify::geometry', self.resize)

    def resize(self, *_):
        self.desktop.settings.displays.connection_changed()

    def destroy(self):
        self.monitor.disconnect(self.geometry_handler)


def _crash_reports_configured():
    override = os.environ.get('LUMEN_CRASH_REPORTS_CONFIG', '')
    if override:
        path = Path(override)
    else:
        cfg = os.environ.get('XDG_CONFIG_HOME', '')
        base = Path(cfg) if cfg and os.path.isabs(cfg) else (Path.home() / '.config')
        path = base / 'lumenstep-crash-reports.json'
    return path.is_file() or bool(os.environ.get('LUMEN_SENTRY_SHELL_DSN'))


def _usage_pulse_configured():
    override = os.environ.get('LUMEN_USAGE_PULSE_CONFIG', '')
    if override:
        path = Path(override)
    else:
        cfg = os.environ.get('XDG_CONFIG_HOME', '')
        base = Path(cfg) if cfg and os.path.isabs(cfg) else (Path.home() / '.config')
        path = base / 'lumenstep-usage-pulse.json'
    return path.is_file()


class Desktop:
    mcp, assistant, widgets = Behind(), Behind(), Behind()
    personal = PERSONAL

    def __init__(self):
        _install_css()
        if _crash_reports_configured():
            import crash_reports
            crash_reports.configure()
        self.restart = is_restart()
        self.leaving = SessionExit(self, PERSONAL, SEAT, INSTALLED)
        os.environ.pop('LUMEN_SHELL_RESTART', None)
        self.apps = {}
        self.dock_names = list(DOCK)
        self.layers = None
        self.views = {}
        self.wallpaper_warmer = None
        self.gallery = backgrounds.Gallery(PERSONAL)
        self.background = self.gallery.current
        self.wall_pool = ThreadPoolExecutor(max_workers=1)
        self.accounts_hub = ROOT / 'google/hub.py'
        if INSTALLED:
            from drives import Drives
            self.drives = Drives()
        self.global_menu = GlobalMenu({**{v[0]:k for k,v in PROGRAMS.items()}, 'LumenSettings':'System Settings', 'LumenCapture':'Screenshots & Recording', 'LumenWidgets':'Widgets'})
        self.preferences = Preferences(self, PERSONAL, PROGRAMS)
        self.ambient = Ambient(PERSONAL, runtime_dir())
        self.settings = Settings(self, ROOT, THEME)
        self.capture = Capture(self, ROOT, THEME)
        self.switcher = WindowSwitcher(self, surface)
        self.global_menu.resolver = self.switcher.resolver
        self.unresponsive = UnresponsiveOverlay(self)
        self.force_quit = ForceQuitController(self, OUT, test_mode=TEST)
        self.media_keys = MediaKeys(self)
        self.tray = Tray(self.settings)
        self.clock_popover = CalendarPopover(self)
        self.workspaces = WorkspaceController(self)
        self.notifications = Notifications(self, OUT, PERSONAL)
        self.ambient.private = self.notifications.private
        self.privacy = PrivacyController(self, backend=SystemProbeBackend(pulse=self.settings.pulse))
        self.activities = ActivitiesController(self)
        self.focus_session = FocusSessionController(self)
        self.focus_session.add_listener(self.clock_popover.on_focus_changed)
        self.focus_session.add_listener(lambda *_: self.settings.quick_settings.on_external_change())
        self.print_feedback = printers.PrintFeedback(
            self.settings.printer_service, activities=self.activities, notices=self.notifications,
            show=lambda: self.settings.show('printers'))
        self.update_notice = None
        if self.leaving.installed and not TEST:
            self.watch_updates()
        self.lock_path = runtime_dir() / 'locked'
        self._was_locked = False
        self._was_private = False
        self.doors = desktop_services.doors(self, ROOT, OUT, THEME, PERSONAL)
        self.dictation = DictationController(
            self,
            out_dir=OUT,
            personal=PERSONAL,
            on_change=self._on_dictation_changed,
        )
        self.captions = CaptionsController(
            self,
            out_dir=OUT,
            personal=PERSONAL,
            on_change=lambda: self.settings.publish() if self.settings.channel else None,
        )
        self.osk = OSKService(
            self,
            personal=PERSONAL,
        )
        self.autorotate = AutoRotateController(
            self,
            runtime=runtime_dir(),
            personal=PERSONAL,
        )
        self.continuity = ContinuityService(
            desktop=self,
            personal=PERSONAL,
            seat=SEAT,
            on_change=self._on_continuity_changed,
            on_pairing=self._on_continuity_pairing,
        )
        self.settings.attach_continuity(self.continuity)
        self.continuity.set_sharing_privacy(self.notifications.private())
        self.casting = CastingService(
            enabled=PERSONAL,
            desktop=self,
            on_change=self._on_casting_changed,
            on_pairing=self._on_casting_pairing,
            on_open_settings=lambda: self.settings.show('casting'),
        )
        self.settings.attach_casting(self.casting)
        self.clipboard = Clipboard(self, ROOT, OUT, THEME, PERSONAL)
        self.calendar_reminders = None
        if PERSONAL and 'Calendar' in PROGRAMS:
            self.calendar_reminders = CalendarReminders(ROOT, OUT, PROGRAMS['Calendar'][1][-1], INSTALLED)
        self.file_manager = FileManagerBridge(self, PROGRAMS)
        self.summon = Summon(self, launch_summon)
        self.summon.watch(OUT / 'toggle-lumen')
        self.console = None
        try:
            self.console = ConsoleServer(self, PROGRAMS, GLib)
            GLib.timeout_add_seconds(20, self._today_tick)
        except (OSError, ValueError) as exc:
            print(f'Lumen console unavailable: {exc}')
        self.activity_trigger = OUT / 'show-activity'
        self.activity_monitor = None
        if 'Activity Monitor' in PROGRAMS:
            try:
                self.activity_monitor = Gio.File.new_for_path(str(self.activity_trigger)).monitor_file(
                    Gio.FileMonitorFlags.NONE, None
                )
                self.activity_monitor.connect('changed', self._check_activity_trigger)
            except GLib.Error:
                GLib.timeout_add(300, self._poll_activity_trigger)
            else:
                GLib.idle_add(self._check_activity_trigger)
        if should_start_applet(NM, shutil.which('nm-applet'), restart=self.restart):
            GLib.timeout_add(800, self.start_applet)
        from native_layers import NativeLayers
        self.layers = NativeLayers(self, THEME, ROOT, PROGRAMS)
        self.notifications.changed()
        display = Gdk.Display.get_default()
        display.connect('monitor-added', self.monitor_added)
        display.connect('monitor-removed', self.monitor_removed)
        for i in range(display.get_n_monitors()):
            self.monitor_added(display, display.get_monitor(i))
        from launcher import Launcher, default_pins
        from tile_pairs import TilePairsController
        browser = Gio.AppInfo.get_default_for_uri_scheme('https') if INSTALLED else None
        defaults = default_pins(DOCK, application_package, browser.get_id() if browser else None)
        native = {f'org.lumenstep.{application_package(name)}.desktop': name for name in PROGRAMS}
        self.launcher = Launcher(self, OUT, defaults, native, None if INSTALLED else PROGRAMS)
        self.tile_pairs = TilePairsController(self)
        self.launcher.dock()
        self.workspace = session_restore.Workspace(self, PROGRAMS)
        self.tick()
        (OUT / 'ready').touch()
        self.switcher.add_windows_listener(lambda *_: rest.stir())
        rest.allow()
        rest.every_second(self.tick, busy=lambda: bool(
            self.settings.channel or self.capture.state != 'idle' or self.dictation.state != 'idle' or self.captions.enabled))
        rest.every_second(lambda: self.layers.tick(), always=True)
        if TEST:
            GLib.timeout_add(600, self.exercise)
        else:
            if PERSONAL:
                mode = self.preferences.startup
                if self.restart:
                    if mode in RESTORE_MODES:
                        self.workspace.start_checkpoints()
                    return
                live = first_sign_in.is_live()
                if INSTALLED and not live:
                    GLib.timeout_add_seconds(15, self.warm_wallpapers)
                if not live and _usage_pulse_configured():
                    GLib.timeout_add_seconds(12, self._send_weekly_usage_pulse)
                if os.getenv('LUMEN_OPEN') not in PROGRAMS:
                    if first_sign_in.due(
                            Path.home(), available='Welcome' in PROGRAMS, installed=INSTALLED, personal=PERSONAL,
                            live=live, restart=self.restart, test=TEST,
                            current_logs=os.getenv('LUMEN_LOGS')):
                        # A first sign-in has no earlier session to bring back. Welcome is what opens.
                        if mode in RESTORE_MODES:
                            session_restore.discard(self.workspace.path)
                            self.workspace.start_checkpoints()
                        GLib.timeout_add(500, self.open, 'Welcome')
                        return
                    if mode == ALWAYS_RESTORE:
                        state = session_restore.consume(recover=True)
                        self.workspace.start_checkpoints()
                        if state is not None and state['windows']:
                            self.workspace.restore(state)
                        return
                    if mode == ASK_RESTORE:
                        state = session_restore.peek(recover=True)
                        if state is not None and self.workspace.offer_restore(state):
                            return
                        session_restore.discard(self.workspace.path)
                        self.workspace.start_checkpoints()
                        return
                elif mode in RESTORE_MODES:
                    session_restore.discard(self.workspace.path)
                    self.workspace.start_checkpoints()
            startup_app = choose_startup_app(
                restart=self.restart,
                test=TEST,
                lumen_open=os.getenv('LUMEN_OPEN'),
                personal=PERSONAL,
                startup_pref=self.preferences.startup,
                programs=PROGRAMS,
                welcome_exists=(DOCUMENTS / 'Welcome.md').is_file(),
            )
            if startup_app:
                GLib.timeout_add(500, self.open, startup_app)

    def start_applet(self):
        subprocess.Popen(['nm-applet', '--indicator'], stdin=subprocess.DEVNULL)
        return False

    def monitor_for_output(self, name):
        displays = self.settings.displays
        for output in displays._applied_outputs or displays.live_outputs:
            if output.name == name and output.enabled:
                for monitor in self.views:
                    rect = monitor.get_geometry()
                    if (rect.x, rect.y) == (output.x, output.y):
                        return monitor
        return None

    def identify(self, outputs):
        self.layers.send('identify', numbers={o.name: i for i, o in enumerate(outputs, 1) if o.enabled})

    def monitor_added(self, display, monitor):
        if monitor in self.views:
            return
        self.views[monitor] = MonitorView(self, monitor)
        self.settings.displays.connection_changed(hotplug=True)

    def monitor_removed(self, display, monitor):
        view = self.views.pop(monitor, None)
        if view:
            if getattr(self, 'tile_pairs', None):
                self.tile_pairs.cancel_drag()
            self.notifications.gaps.pop(monitor, None)
            view.destroy()
            self.settings.displays.connection_changed(hotplug=True)

    def configure_dock(self):
        self.layers.dock()

    def move_dock(self):
        self.configure_dock()
        doors.tell(self, 'widgets', 'dock_moved')

    def toggle_scheme(self):
        appearance = self.settings.appearance
        appearance.set_mode('light' if appearance.effective_scheme() == 'dark' else 'dark')
        self.settings.publish()
        if getattr(self, 'workspaces', None):
            self.workspaces.sync_appearance()
        if getattr(self, 'privacy', None):
            self.privacy.sync_appearance()
        if getattr(self, 'dictation', None):
            self.dictation.sync_appearance()
        if getattr(self, 'captions', None):
            self.captions.sync_appearance()
        if getattr(self, 'osk', None):
            self.osk.sync_appearance()
        if getattr(self, 'activities', None):
            self.activities.sync_appearance()
        if hasattr(self, 'launcher'):
            self.launcher.sync_appearance()
        if getattr(self, 'tile_pairs', None):
            self.tile_pairs.sync_appearance()
        self.doors['widgets'].tell('sync_appearance')
        self.settings.bluetooth_controls.sync_appearance()
        self.settings.network_controls.sync_appearance()
        if getattr(self.settings, 'casting_controls', None):
            self.settings.casting_controls.sync_appearance()
        if getattr(getattr(self.settings, 'quick_settings', None), '_is_quick_settings', False) is True:
            self.settings.quick_settings.sync_appearance()

    def _running_windows(self, ident):
        target = (ident or '').strip().casefold()
        if not target:
            return []
        switcher = getattr(self, 'switcher', None)
        live = getattr(switcher, 'live_windows', None) or ()
        return [
            win for win in live
            if (win.get('app_id') or '').strip().casefold() == target
        ]

    def _focus_existing(self, ident):
        existing = self._running_windows(ident)
        if not existing:
            return False
        target = self._pick_window(existing)
        if target is not None:
            self.focus_window(target)
        else:
            control('focus', 'app_id:' + ident)
        return True

    def online_accounts(self):
        self.settings.show(9)

    def _today_tick(self):
        import console_today_service
        return console_today_service.tick(self)

    def _check_activity_trigger(self, *_):
        if self.activity_trigger.exists():
            self.activity_trigger.unlink(missing_ok=True)
            self.open_activity()

    def _poll_activity_trigger(self):
        self._check_activity_trigger()
        return True

    def open_activity(self):
        if 'Activity Monitor' not in PROGRAMS:
            return
        ident = PROGRAMS['Activity Monitor'][0]
        live = [w for w in getattr(self.switcher, 'live_windows', ())
                if (w.get('app_id') or '').casefold() == ident.casefold()]
        if live:
            target = self._pick_window(live)
            if target is not None:
                self.focus_window(target)
                return
        self.open('Activity Monitor')

    def startup_changed(self):
        if PERSONAL and not TEST:
            if self.preferences.startup in RESTORE_MODES:
                self.workspace.start_checkpoints()
            else:
                self.workspace.forget()

    def logout(self):
        self.leaving.request(self.leaving.logout_action)

    def _desktop_tools_changed(self):
        """Settings and Assistant's window both show whether desktop tools are on."""
        if self.settings.channel:
            self.settings.publish()
        if hasattr(self, 'doors'):
            self.doors['assistant'].tell('_broadcast_state')

    def watch_updates(self, **files):
        """Say once when updates need a restart or a new login to finish.
        The notice's action is the star menu's own Restart… or Log Out…."""
        state = Path(os.getenv('XDG_STATE_HOME') or Path.home() / '.local/state')
        self.update_notice = UpdateNotice(
            self.notifications, lambda action: self.logout() if action == 'logout' else self.leaving.request(action),
            state=state / 'lumenstep/update-notice.json', started=os.getenv('LUMEN_SESSION_VERSION', ''),
            session=os.getenv('LUMEN_RUN', ''), **files)

    def _on_continuity_changed(self):
        self.settings.on_continuity_changed()

    def _on_continuity_pairing(self, req):
        self.settings.on_continuity_pairing(req)

    def ambient_changed(self):
        """Discard visible results and pending responses from a previous grant."""
        self.notifications.ambient_preferences_changed()
        self.doors['assistant'].tell('_broadcast_state')
        self.clipboard.actions.invalidate_ambient_actions()
        self.clipboard.actions.on_lock()
        launcher = self.layers.launcher
        launcher.recall.forget()
        launcher.targets.clear()
        if launcher.search is not None:
            launcher.toggle()

    def _on_casting_changed(self):
        self.settings.on_casting_changed()

    def _on_dictation_changed(self):
        if getattr(self, 'osk', None):
            self.osk.on_dictation_changed()
        if self.settings.channel:
            self.settings.publish()

    def _on_casting_pairing(self, req):
        self.settings.on_casting_pairing(req)

    def warm_wallpapers(self):
        # A separate process leaves the wallpaper worker free for Settings.
        try:
            proc = subprocess.Popen(['/usr/bin/python3', '-B', backgrounds.__file__, '--warm-system'],
                                    stdin=subprocess.DEVNULL)
        except OSError:
            return False
        self.wallpaper_warmer = proc
        GLib.child_watch_add(proc.pid, lambda pid, status: setattr(proc, 'returncode', os.waitstatus_to_exitcode(status)))
        return False

    def _usage_pulse_context(self):
        import motion
        outputs = [o for o in getattr(self.settings.displays, 'live_outputs', ()) if getattr(o, 'enabled', False)]
        scale_pct = f'{round(outputs[0].scale * 100)}%' if outputs else '100%'
        kinds = ['keyboard']
        inputs = getattr(self.settings, 'inputs', None)
        if inputs is not None:
            try:
                snap = inputs.snapshot()
                for flag, kind in (('hasMouse', 'mouse'), ('hasTouchpad', 'touchpad'),
                                   ('hasStick', 'pointing_stick'), ('hasTouch', 'touchscreen'),
                                   ('hasStylus', 'stylus')):
                    if snap.get(flag):
                        kinds.append(kind)
            except Exception:
                pass
        return {
            'display_scale': scale_pct,
            'display_count': len(outputs) or 1,
            'dark_mode': self.settings.appearance.effective_scheme() == 'dark',
            'reduce_motion': motion.reduced(),
            'xwayland_installed': bool(os.environ.get('DISPLAY') or os.access('/usr/bin/Xwayland', os.X_OK)),
            'input_kinds': kinds,
        }

    def _send_weekly_usage_pulse(self):
        if _usage_pulse_configured():
            import usage_pulse
            if usage_pulse.is_enabled() and usage_pulse.may_send():
                self.wall_pool.submit(usage_pulse.maybe_send_weekly, self._usage_pulse_context())
        return False

    def end_session(self):
        self.ambient.shutdown()
        self.capture.restore_privacy()
        if self.update_notice:
            self.update_notice.shutdown()
        if self.console:
            self.console.shutdown()
        if getattr(self, 'clock_popover', None):
            self.clock_popover.hide()
        if getattr(self, 'workspaces', None):
            self.workspaces.shutdown()
        if getattr(self, 'privacy', None):
            self.privacy.shutdown()
        if getattr(self, 'dictation', None):
            self.dictation.shutdown()
        if getattr(self, 'captions', None):
            self.captions.shutdown()
        if getattr(self, 'osk', None):
            self.osk.shutdown()
        if getattr(self, 'autorotate', None):
            self.autorotate.shutdown()
        if getattr(self, 'doors', None):
            self.doors['assistant'].shutdown()
        for name in ('local_models', 'local_runtime'):
            if lazy.was_read(name):
                sys.modules[name].shutdown()
        if getattr(self, 'doors', None):
            self.doors['widgets'].shutdown()
            self.doors['mcp'].shutdown()
        if getattr(self, 'continuity', None):
            self.continuity.shutdown()
        if getattr(self, 'casting', None):
            self.casting.shutdown()
        if hasattr(self.settings, 'shutdown_backups'):
            self.settings.shutdown_backups()
        if getattr(self, 'focus_session', None):
            self.focus_session.shutdown()
        if getattr(self, 'activities', None):
            self.activities.shutdown()
        if getattr(self, 'tile_pairs', None):
            self.tile_pairs.shutdown()
        if hasattr(self, 'launcher'):
            self.launcher.shutdown()
        self.settings.bluetooth_controls.hide()
        self.settings.network_controls.hide()
        if getattr(self.settings, 'casting_controls', None):
            self.settings.casting_controls.hide()
        if getattr(getattr(self.settings, 'quick_settings', None), '_is_quick_settings', False) is True:
            self.settings.quick_settings.hide()
        self.clipboard.dismiss_quick_insert()
        self.clipboard.actions.dismiss()
        if self.settings.adaptive_brightness is not None:
            self.settings.adaptive_brightness.shutdown()
        self.settings.bluetooth_service.shutdown()
        self.settings.printer_service.shutdown()
        self.clipboard.shutdown()
        if self.calendar_reminders:
            self.calendar_reminders.shutdown()
        self.capture.shutdown()
        self.switcher.shutdown()
        self.unresponsive.shutdown()
        self.force_quit.shutdown()
        self.media_keys.shutdown()
        Gtk.main_quit()

    def build_system_menu(self):
        self.leaving.refresh()
        keys = desktop_keys(self)
        choices = [('System Settings…', lambda: self.settings.show()),
                   (menu_label('Assistant…', keys['assistant']), lambda: self.open('Assistant')),
                   (menu_label('Widgets…', keys['widgets-peek']), lambda: self.doors['widgets'].soon(launch_origin.bind(lambda widgets: widgets.show_browser()))),
                   (menu_label('Actions…', keys['actions']), self.clipboard.actions.show),
                   (menu_label('Clipboard History…', keys['clipboard']), self.clipboard.show)]
        if 'Terminal' in PROGRAMS:
            choices.append((self.summon.menu_label(), self.summon.toggle))
        if INSTALLED and self.accounts_hub.is_file():
            choices.append(('Online Accounts…', self.online_accounts))
        if 'Activity Monitor' in PROGRAMS:
            choices.append((menu_label('Activity Monitor', keys['activity']), self.open_activity))
        choices.append(('Force Quit…     Super+Alt+Esc', self.force_quit.show_manual))
        choices.append(('All Apps', self.launcher.toggle))
        choices.append((menu_label('New Workspace', keys['workspace']), self.workspaces.create))
        choices.append((None, None))
        choices.append((None, self.toggle_scheme))
        choices.append((None, None))
        if SEAT:
            choices.append(('Lock Screen     Super+L', lambda: self.settings.lock()))
        if self.leaving.installed:
            choices.append(self.leaving.choice('suspend', 'Suspend'))
        choices.append(('Log Out…' if SEAT else 'End Nested Session…', self.logout))
        if self.leaving.installed:
            choices.extend([(None, None), self.leaving.choice('restart', 'Restart…'),
                            self.leaving.choice('shutdown', 'Shut Down…')])
        demo = self.capture.demo
        if demo.visible():
            choices.append(('Hide Private Content' if demo.shown_to else 'Restore Privacy', self.capture.restore_privacy))
        elif demo.can_show():
            choices.append(('Show Private Content', self.capture.show_private))
        return choices

    def resize_dock(self, size):
        self.launcher._sync_windows(rebuild=True)

    def tablet_gesture(self, action: str, output: str, serial=None) -> None:
        layers = self.layers
        if self.lock_path.exists() or layers is None or output not in layers.sizes:
            return
        launcher = layers.launcher
        switcher = self.switcher
        if (layers.panel.popup or layers.controls.output or layers.dialogs.visible
                or launcher.search is not None or launcher.context or launcher.stack
                or switcher.session_active or switcher.overview.is_open
                or switcher.arrangements.window.get_visible()):
            return
        if action == 'preview':
            if not switcher._windows_ready:
                return
            apps = not switcher.tablet_visible(output, self.workspaces.active)
            rows = [launcher.tile(key) for key in launcher.apps.catalog.search('', None)[:5]] if apps else []
            layers.send('tabletPull', output=output, serial=serial, apps=apps, rows=rows)
        elif action in ('previous', 'next'):
            switcher.tablet_cycle(1 if action == 'previous' else -1, self.workspaces.active)
        elif action == 'home':
            if switcher.tablet_home(output, self.workspaces.active):
                launcher.toggle(output)
        elif action == 'overview':
            switcher.reset_tablet_cycle()
            switcher.overview.send_cmd({'cmd': 'open'})

    def focus_window(self, win):
        wid = win.get('id') if isinstance(win, dict) else None
        if wid and self.switcher.focus_view(wid):
            return
        app_id = win.get('app_id') if isinstance(win, dict) else None
        if app_id:
            control('focus', 'app_id:' + app_id)

    def minimize_window(self, win):
        wid = win.get('id') if isinstance(win, dict) else None
        if wid and self.switcher.minimize_view(wid):
            return
        app_id = win.get('app_id') if isinstance(win, dict) else None
        if app_id:
            control('minimize', 'app_id:' + app_id)

    def close_window(self, win):
        wid = win.get('id') if isinstance(win, dict) else None
        if wid and self.switcher.close_view(wid):
            return
        app_id = win.get('app_id') if isinstance(win, dict) else None
        if app_id:
            control('close', 'app_id:' + app_id)

    def _pick_window(self, windows):
        if not windows:
            return None
        if len(windows) == 1:
            return windows[0]
        for i, win in enumerate(windows):
            if win.get('focused'):
                return windows[(i + 1) % len(windows)]
        for win in windows:
            if not win.get('minimized'):
                return win
        return windows[0]

    def redraw_app(self, name):
        self.layers.dock()

    def tick(self):
        if self.ambient.tick() and self.settings.channel:
            self.settings.publish()
        self.clipboard.sync_appearance()
        if getattr(self, 'dictation', None):
            self.dictation.check_health()
        if getattr(self, 'captions', None):
            self.captions.check_health()
        locked_now = self.lock_path.exists()
        if locked_now and not self._was_locked:
            self.doors['assistant'].tell('on_lock', remember=True)
            self.summon.forget()
            self.casting.on_screen_locked()
        private = locked_now or self.notifications.private()
        if private and not self._was_private:
            self.ambient_changed()
        self._was_private = private
        if locked_now != self._was_locked:
            self.doors['widgets'].tell('on_lock_changed', locked_now)
            self.focus_session.on_lock_changed(locked_now)
        self._was_locked = locked_now
        if self.console:
            self.console.events.check_access()
        self.layers.tick()
        self.layers.look()
        for name,proc in list(self.apps.items()):
            if proc.poll() is not None:
                del self.apps[name]
                self.redraw_app(name)
        return True

    def open(self, name, *, restore_env=None, args=None, startup_id=''):
        if restore_env is None:
            workspace = getattr(self, 'workspace', None)
            if workspace is not None:
                workspace.skip_prompt()
        if name == 'Assistant' and doors.there(self, 'assistant'):
            doors.soon(self, 'assistant', launch_origin.bind(lambda assistant: assistant.show()))
            return False
        ident,argv=PROGRAMS[name]
        if TEST and name == 'Calendar':
            argv = ['env', 'LUMEN_CALENDAR_TEST_DATE=1', *argv]
        if TEST and name == 'Store':
            argv = ['env', 'LUMEN_STORE_TEST=1', *argv]
        if TEST and name == 'Files':
            argv = ['env', 'LUMEN_FILES_TEST=1', *argv]
        if TEST and name == 'Controls':
            argv = ['env', 'LUMEN_TEST=1', *argv]
        already_running = (name in self.apps and self.apps[name].poll() is None) or bool(
            self._running_windows(ident)
        )
        if not args:
            if name in self.apps and self.apps[name].poll() is None:
                if not self._focus_existing(ident):
                    control('focus', 'app_id:' + ident)
                return False
            if self._focus_existing(ident):
                return False
        if restore_env is None:
            startup_id = launch_origin.begin(self, ident, token=startup_id)
        launcher = getattr(self, 'launcher', None)
        if _usage_pulse_configured():
            import usage_pulse
            usage_pulse.record_app_launch(name)
        if INSTALLED and launcher is not None and launcher.launch_offline(
                f'org.lumenstep.{application_package(name)}.desktop',
                args=args, token=startup_id, restore_env=restore_env):
            return False
        proc_ctx = nullcontext()
        if _crash_reports_configured():
            import crash_reports
            proc_ctx = crash_reports.trace('desktop.app.launch', name)
        with proc_ctx:
            proc = spawn_app(name, argv, args, restore_env, startup_id, already_running)
        if name not in self.apps or self.apps[name].poll() is not None:
            self.apps[name] = proc
            watch_exit(proc, lambda p=proc, app=name: self._on_app_exit(app, p))
        self.redraw_app(name)
        return False

    def _on_app_exit(self, name, proc):
        self.report_crash(name, proc.poll(), OUT / f'{name}.log')
        self.tick()

    def report_crash(self, name, returncode, log_path=None):
        if returncode is None or returncode == 0 or not _crash_reports_configured():
            return
        import crash_reports
        if not crash_reports.is_enabled():
            return
        self.wall_pool.submit(crash_reports.report_native_exit, name, returncode, log_path=log_path)

    def exercise(self):
        if 'LUMEN_VIDEO' in os.environ:
            import json
            catalog = {name: PROGRAMS[name][0] for name in MENU_APPS if name in PROGRAMS}
            Path('/out/video-apps.json').write_text(json.dumps(catalog))
        self.runner = subprocess.Popen(['bash','/desktop/test'])
        GLib.timeout_add(150,self.check_test)
        return False

    def check_test(self):
        if "LUMEN_FAMILY_TEST" in os.environ:
            request = Path("/out/launch")
            if request.exists():
                name = request.read_text().strip()
                request.unlink()
                if name in PROGRAMS:
                    self.open(name)
        if self.runner.poll() is None:
            return True
        Gtk.main_quit()
        return False


def main():
    desktop = Desktop()
    try:
        Gtk.main()
        if not TEST:
            # Python waits for every worker before it leaves. One that still waits for a server, a
            # player or an unlocked keyring must not hold up signing out. What takes a moment finishes.
            leave = threading.Timer(1, os._exit, (0,))
            leave.daemon = True
            leave.start()
    finally:
        if getattr(desktop, 'captions', None):
            desktop.captions.shutdown()
        if desktop.wallpaper_warmer is not None:
            desktop.wallpaper_warmer.terminate()
        desktop.layers.stop()
        if _crash_reports_configured() and 'crash_reports' in sys.modules:
            import crash_reports
            crash_reports.flush(timeout=0.8)
    if TEST:
        if desktop.layers.had_failure:
            (OUT / 'passed').unlink(missing_ok=True)
            raise SystemExit('AppKit layers did not survive the desktop test')
        raise SystemExit(desktop.runner.wait())


if __name__ == '__main__':
    main()
