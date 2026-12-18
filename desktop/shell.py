# SPDX-License-Identifier: GPL-2.0-or-later
"""Panel, wallpaper and dock for a nested labwc session."""
from datetime import datetime
from pathlib import Path
import os
import shutil
import subprocess
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gtk, GtkLayerShell as Layer, Gdk, Gio, GLib
from app_logs import open_log
from art import icon, wallpaper
import backgrounds
from concurrent.futures import ThreadPoolExecutor
from menus import GlobalMenu
from settings import Settings, NM, SEAT
from capture import Capture
from preferences import Preferences, RESTORE
import session_restore
from switcher import WindowSwitcher
from arrangements import PaletteWindow
from tray import Tray
from unresponsive import UnresponsiveOverlay
from media_keys import MediaKeys
from notifications import Notifications

PERSONAL = 'LUMEN_PERSONAL' in os.environ
INSTALLED = 'LUMEN_INSTALLED' in os.environ
ROOT = Path('/usr/lib/lumenstep') if INSTALLED else Path('/')
OUT = Path(os.getenv('LUMEN_OUT', '/out'))
DOCUMENTS = Path(os.getenv('LUMEN_DOCUMENTS', Path.home() / 'Documents'))
THEME = str(ROOT / 'work/build/Lumen.theme')
APPS = {
    'Files': ('GWorkspace', ['bash', 'files/start']),
    'Calendar': ('SimpleAgenda', ['bash', 'calendar/start']),
    'Contacts': ('AddressManager', ['bash', 'contacts/start']),
    'Mail': ('LumenMail' if INSTALLED or 'LUMEN_VIDEO' in os.environ else 'GNUMail', ['bash', 'mail/start']),
    'Editor': ('LumenEditor', ['bash', 'editor/start']),
    'Controls': ('Gallery', ['build/Gallery.app/Gallery', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle']),
}
NATIVE = 'LUMEN_NATIVE' in os.environ
NATIVE_APPS = {
    **{name: APPS[name] for name in ('Files', 'Calendar', 'Contacts', 'Mail')},
    'Editor': ('LumenEditor', ['bash', 'editor/start', '-GSBackend', 'libgnustep-wayland']),
    'Controls': ('Gallery', ['build/Gallery.app/Gallery', '-GSBackend', 'libgnustep-wayland',
        '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle']),
    "Store": ("LumenStore", ["env", "LUMEN_STORE_OFFLINE=0" if PERSONAL else "LUMEN_STORE_OFFLINE=1", * ([] if INSTALLED else ["LUMEN_STORE_PREVIEW=1"]),
        "bash", "store/start", "-GSBackend", "libgnustep-wayland"]),
}
# Additional applications live in the menu without widening the default dock.
_APPLICATIONS = ROOT / 'desktop/applications'
if not _APPLICATIONS.is_file():
    _APPLICATIONS = Path(__file__).resolve().parent / 'applications'
MENU_APPS = [name for name in _APPLICATIONS.read_text().splitlines()
             if name not in NATIVE_APPS]
for title in MENU_APPS:
    base = title.split()[0]
    command = ['bash', base.lower() + '/start']
    if base in ('Preview', 'Fonts', 'Activity', 'Terminal'):
        command.extend(['-GSBackend', 'libgnustep-wayland'])
    if base == 'Preview' and not PERSONAL:
        command.append('/seed/Afterglow.png')
    NATIVE_APPS[title] = ('Lumen' + base, command)
NATIVE_APPS["ProjectCenter"] = ("ProjectCenter", ["bash", "projectcenter/start"])
MENU_APPS.append("ProjectCenter")
NATIVE_APPS["Gorm"] = ("Gorm", ["bash", "gorm/start"])
MENU_APPS.append("Gorm")
if 'LUMEN_LOGIN' in os.environ:
    if INSTALLED:
        for _, command in NATIVE_APPS.values():
            if 'bash' in command:
                command[command.index('bash') + 1] += '-installed'
    def installed(name, command):
        if 'bash' in command:
            return os.path.isfile(command[command.index('bash') + 1])
        return os.access(command[0], os.X_OK)
    NATIVE_APPS = {name: app for name, app in NATIVE_APPS.items() if installed(name, app[1])}
PROGRAMS = NATIVE_APPS if NATIVE else APPS
DOCK = [name for name in NATIVE_APPS if name not in MENU_APPS] if NATIVE else APPS
TEST = 'LUMEN_SESSION_TEST' in os.environ

_STYLE_DATA = b"""
window {background: transparent;}
#bar {background: rgba(17,28,64,.82);padding: 0 14px;}
#bar button > label, #bar > label {color: white; font: 13px Inter;}
#bar #logo > label {font-weight: bold; font-size: 15px;}
#bar button, #dock button {border: none; box-shadow: none; background: transparent;
   padding: 0 10px; min-height: 0; min-width: 0; border-radius: 7px; text-shadow:none;}
#bar button:hover, #dock button:hover {background: rgba(255,255,255,.19);}
#dock {background: rgba(225,237,255,.29); border: 1px solid rgba(255,255,255,.45);
   border-radius: 23px; padding: 4px 8px;}
#restore {background:rgba(17,28,64,.95); padding:10px 14px; border-radius:14px;}
#restore label {color:white; font:14px Inter;}
#restore button {padding:6px 12px; border:0; border-radius:8px; background:#2769cb; box-shadow:none;}
#restore button:hover {background:#3582ed;}
#dock button {padding: 0 6px; border-radius: 15px;}
#dock .dock-sep {background: rgba(255,255,255,.34); min-width: 1px; margin: 0 5px;}
#bar menubar {background:transparent; border:none; box-shadow:none; padding:0;}
#bar menubar > menuitem {padding:0 10px; min-width:0; border-radius:6px;}
#bar menubar > menuitem > check, #bar menubar > menuitem > radio {min-width:0; min-height:0; margin:0; padding:0; border:none;}
#bar menubar > menuitem:hover {background:rgba(255,255,255,.18);}
#bar menubar > menuitem > label, #bar #active-app {color:white; font:13px Inter;}
#bar menubar > #active-app > label, #bar #active-app {font-weight:bold;}
menu {background: #fafbff; border: 1px solid #c7cbd8; border-radius: 9px; padding: 5px;}
menuitem {color: #232a3a; padding: 6px 16px; font: 14px Inter; border-radius: 6px;}
menuitem > label, menuitem > box > label, menu menu > menuitem > label, menu menu > menuitem > box > label {color: #232a3a;}
menu > menuitem:disabled > label, menu > menuitem:disabled > box > label {color:#858b99;}
menu > menuitem > accelerator, menu > menuitem > label > accelerator {color:#697489; font:12px Inter;}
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
                       programs, native, welcome_exists):
    if restart or test:
        return None
    if lumen_open in programs:
        return lumen_open
    if personal and startup_pref != 'Automatic':
        return startup_pref if startup_pref in programs else None
    if personal and 'Files' in programs and not welcome_exists:
        return 'Files'
    if 'Editor' in programs:
        return 'Editor' if native else 'Files'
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
    proc = subprocess.Popen(['wlrctl','toplevel', *args])
    GLib.child_watch_add(proc.pid, lambda pid,status: setattr(proc,'returncode',os.waitstatus_to_exitcode(status)))


class MonitorView:
    """One set of layer surfaces per live GDK output, including identical monitors."""
    def __init__(self, desktop, monitor):
        self.desktop, self.monitor = desktop, monitor
        self.buttons = {}
        self.requested_bg = None
        self.bg = None
        edge = Layer.Edge
        self.wall = surface('background', Layer.Layer.BACKGROUND,
                            [edge.TOP, edge.BOTTOM, edge.LEFT, edge.RIGHT])
        Layer.set_exclusive_zone(self.wall,-1)
        Layer.set_monitor(self.wall, monitor)
        self.wall.connect('draw', self.paint)
        if not desktop.layers:
            self.wall.show_all()
        self.panel = surface('panel', Layer.Layer.TOP, [edge.LEFT,edge.TOP,edge.RIGHT])
        Layer.set_monitor(self.panel, monitor)
        Layer.auto_exclusive_zone_enable(self.panel)
        bar = Gtk.Box(spacing=1)
        bar.set_name('bar')
        bar.set_size_request(-1, 36)
        self.panel.add(bar)
        def fit_panel(widget, rect):
            context = widget.get_style_context()
            if rect.width <= 1152:
                context.add_class('compact')
            else:
                context.remove_class('compact')
            self.update_clock(rect.width)

        button = Gtk.Button(label='✦  LumenStep')
        button.set_name('logo')
        button.connect('clicked', lambda btn: desktop.show_menu(btn, desktop.build_system_menu()))
        bar.pack_start(button, False, False, 0)
        self.commands = Gtk.Box()
        bar.pack_start(self.commands,True,True,3)
        self.clock = Gtk.Label()
        bar.connect('size-allocate', fit_panel)
        bar.pack_end(self.clock,False,False,7)
        desktop.notifications.attach(self, bar)
        if not desktop.layers:
            desktop.global_menu.attach(self.commands)
        desktop.settings.attach(bar)
        desktop.capture.attach(bar)
        desktop.tray.attach(bar)
        if not desktop.layers:
            self.panel.show_all()
        self.dock = surface('dock',Layer.Layer.TOP,[edge.BOTTOM])
        Layer.set_margin(self.dock,edge.BOTTOM,13)
        Layer.set_monitor(self.dock, monitor)
        self.configure_dock()
        dock = Gtk.Box(spacing=2)
        dock.set_name('dock')
        self.dock.add(dock)
        self.badge = None
        self.geometry_handler = monitor.connect('notify::geometry', self.resize)

    def identify(self, number, name):
        self.hide_badge()
        badge = self.badge = surface('identify', Layer.Layer.OVERLAY, [])
        Layer.set_monitor(badge, self.monitor)
        Layer.set_exclusive_zone(badge, -1)
        label = Gtk.Label()
        label.set_markup(f'<span size="42000" weight="bold">{number}</span>\n'
                         f'<b>{GLib.markup_escape_text(name)}</b>')
        label.set_justify(Gtk.Justification.CENTER)
        label.set_name('display-number')
        badge.add(label)
        badge.show_all()
        self.hide_timer = GLib.timeout_add(3000, self.hide_badge)

    def hide_badge(self):
        if self.badge:
            GLib.source_remove(self.hide_timer)
            self.badge.destroy()
            self.badge = None
        return False

    def resize(self, *_):
        self.desktop.settings.displays.connection_changed()
        if INSTALLED:
            if hasattr(self.desktop, 'launcher'):
                self.desktop.launcher.build_dock(self)
        else:
            self.desktop.build_dock(self)

    def destroy(self):
        self.hide_badge()
        self.monitor.disconnect(self.geometry_handler)
        self.requested_bg = None
        for window in (self.panel, self.wall, self.dock):
            window.destroy()

    def paint(self, win, ctx):
        w,h=win.get_allocated_width(),win.get_allocated_height()
        request = self.desktop.background, w, h
        if self.requested_bg != request:
            self.requested_bg = request
            if self.desktop.background in backgrounds.BUILTINS:
                self.bg = backgrounds.render(*request)
            else:
                if not self.bg or (w,h) != (self.bg.get_width(),self.bg.get_height()):
                    self.bg = wallpaper(w,h,False)
                def ready(task):
                    if request == self.requested_bg:
                        if task.exception():
                            self.bg = wallpaper(w,h,False)
                        else:
                            self.bg = task.result()
                        self.wall.queue_draw()
                job = self.desktop.wall_pool.submit(backgrounds.render, *request)
                job.add_done_callback(lambda job: GLib.idle_add(ready, job))
        ctx.set_source_surface(self.bg,0,0)
        ctx.paint()
        return True

    def configure_dock(self):
        # In overlay mode labwc reveals the dock at the edge, including
        # above fullscreen clients. Never resize windows when revealing.
        if self.desktop.can_dodge and self.desktop.preferences.dodge:
            Layer.set_exclusive_zone(self.dock, -1)
            Layer.set_layer(self.dock, Layer.Layer.OVERLAY)
        else:
            Layer.set_layer(self.dock, Layer.Layer.TOP)
            Layer.auto_exclusive_zone_enable(self.dock)

    def update_clock(self, width):
        narrow = 1 < width <= 1152
        self.clock.set_text(datetime.now().strftime('%-I:%M %p' if narrow else '%a  %b %-d     %-I:%M %p'))


class Desktop:
    def __init__(self):
        _install_css()
        self.restart = is_restart()
        os.environ.pop('LUMEN_SHELL_RESTART', None)
        self.apps = {}
        self.dock_names = list(DOCK)
        self.layers = None
        self.views = {}
        self._dock_windows = {}
        self._transient_windows = {}
        self._transient_order = []
        self._transient_meta = {}
        self._dock_signature = None
        self.gallery = backgrounds.Gallery(PERSONAL)
        self.background = self.gallery.current
        self.wall_pool = ThreadPoolExecutor(max_workers=1)
        self.menu = None
        # Long app menus still need to leave room for indicators and time.
        compact = Gtk.CssProvider()
        compact.load_from_data(b"""
            #display-number {color:white; background:rgba(14,29,58,.91); border-radius:18px;
                             min-width:130px; padding:15px 24px 23px; font-size:15px;}
            #notifications-history {background: @theme_bg_color; color: @theme_fg_color; border: 1px solid @borders;}
            #bar button#notifications {padding:0;min-width:32px;}
            #bar.compact {padding:0 5px;}
            #bar.compact menubar > menuitem {padding:0 5px; min-width:0;}
            #bar.compact button {padding:0 5px;}
        """)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), compact, 830)

        self.notifications = Notifications(self, os.getenv('LUMEN_RUN', os.environ['XDG_RUNTIME_DIR']), INSTALLED and PERSONAL)
        self.accounts_hub = ROOT / 'google/hub.py'
        if INSTALLED:
            from drives import Drives
            self.drives = Drives()
        self.global_menu = GlobalMenu({**{v[0]:k for k,v in PROGRAMS.items()}, 'LumenSettings':'System Settings', 'LumenCapture':'Screenshot & Recording'})
        self.preferences = Preferences(self, PERSONAL, PROGRAMS)
        # A stable source for indicator updates even during a zero-output modeset.
        self.indicators = Gtk.Box()
        self.settings = Settings(self.indicators, self, ROOT, THEME)
        self.indicators.show_all()
        self.capture = Capture(self, ROOT, THEME)
        self.switcher = WindowSwitcher(self, surface)
        self.global_menu.resolver = self.switcher.resolver
        self.unresponsive = UnresponsiveOverlay(self, surface)
        self.media_keys = MediaKeys(self, surface)
        self.tray = Tray(self.settings)
        self.activity_trigger = OUT / 'show-activity'
        self.activity_monitor = None
        if 'Activity Monitor' in PROGRAMS:
            try:
                self.activity_monitor = Gio.File.new_for_path(str(self.activity_trigger)).monitor_file(
                    Gio.FileMonitorFlags.NONE, None
                )
                self.activity_monitor.connect('changed', self._check_activity_trigger)
            except GLib.Error:
                pass
            GLib.timeout_add(300, self._poll_activity_trigger)
        if should_start_applet(NM, shutil.which('nm-applet'), restart=self.restart):
            GLib.timeout_add(800, self.start_applet)
        self.can_dodge = NATIVE
        if os.getenv('LUMEN_SHELL_UI') == 'appkit' and NATIVE:
            from native_layers import NativeLayers
            try:
                self.layers = NativeLayers(self, THEME, ROOT, PROGRAMS)
            except OSError as error:
                print('Using GTK surfaces:', error, flush=True)
        display = Gdk.Display.get_default()
        display.connect('monitor-added', self.monitor_added)
        display.connect('monitor-removed', self.monitor_removed)
        for i in range(display.get_n_monitors()):
            self.monitor_added(display, display.get_monitor(i))
        if INSTALLED:
            from launcher import Launcher
            defaults = [f'org.lumenstep.{name.lower()}.desktop' for name in DOCK]
            native = {f'org.lumenstep.{name.split()[0].lower()}.desktop': name
                      for name in PROGRAMS}
            self.launcher = Launcher(self, surface, OUT, defaults, native)
            self.launcher.dock()
        else:
            self.switcher.add_windows_listener(self.on_windows_changed)
            if self.layers:
                self.apps_trigger = OUT / 'show-apps'
                self.apps_monitor = Gio.File.new_for_path(str(self.apps_trigger)).monitor_file(
                    Gio.FileMonitorFlags.NONE, None)
                self.apps_monitor.connect('changed', self._check_apps_trigger)
        self.workspace = session_restore.Workspace(self, PROGRAMS)
        self.tick()
        (OUT / 'ready').touch()
        GLib.timeout_add_seconds(1,self.tick)
        if TEST:
            GLib.timeout_add(600, self.exercise)
        else:
            state = None
            if PERSONAL:
                recover = self.preferences.startup == RESTORE
                if not self.restart:
                    state = session_restore.consume(recover=recover)
                if recover:
                    self.workspace.start_checkpoints()
            if state is not None and os.getenv('LUMEN_OPEN') not in PROGRAMS:
                if state['windows']:
                    self.offer_restore(state)
                return
            startup_app = choose_startup_app(
                restart=self.restart,
                test=TEST,
                lumen_open=os.getenv('LUMEN_OPEN'),
                personal=PERSONAL,
                startup_pref=self.preferences.startup,
                programs=PROGRAMS,
                native=NATIVE,
                welcome_exists=(DOCUMENTS / 'Welcome.md').is_file(),
            )
            if startup_app:
                GLib.timeout_add(500, self.open, startup_app)

    def offer_restore(self, state):
        if self.layers:
            return self.layers.dialogs.offer_restore(state)
        prompt = surface('restore', Layer.Layer.OVERLAY, [Layer.Edge.TOP])
        Layer.set_margin(prompt, Layer.Edge.TOP, 20)
        Layer.set_keyboard_mode(prompt, Layer.KeyboardMode.EXCLUSIVE)
        row = Gtk.Box(spacing=18)
        row.set_name('restore')
        label = 'Recovering apps after an interrupted session…' if state.get('checkpoint') else 'Reopening your apps…'
        row.add(Gtk.Label(label=label))
        skip = Gtk.Button(label='Start fresh')
        row.add(skip)
        prompt.add(row)

        def resume():
            prompt.destroy()
            self.workspace.restore(state)
            return False

        def cancel(*_):
            GLib.source_remove(timer)
            prompt.destroy()
            return True

        timer = GLib.timeout_add(3000, resume)
        skip.connect('clicked', cancel)
        prompt.connect('key-press-event', lambda _, e: e.keyval == Gdk.KEY_Escape and cancel())
        prompt.show_all()

    def start_applet(self):
        subprocess.Popen(['nm-applet', '--indicator'])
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
        if self.layers:
            self.layers.send('identify', numbers={o.name: i for i, o in enumerate(outputs, 1) if o.enabled})
            return
        # Use live geometry, never draft order or the (often identical) EDID model.
        by_origin = {(o.x, o.y): (index, o.name) for index, o in enumerate(outputs, 1) if o.enabled}
        for view in self.views.values():
            rect = view.monitor.get_geometry()
            match = by_origin.get((rect.x, rect.y))
            if match:
                view.identify(*match)

    def monitor_added(self, display, monitor):
        if monitor in self.views:
            return
        view = self.views[monitor] = MonitorView(self, monitor)
        self.settings.displays.connection_changed()
        if hasattr(self, 'launcher'):
            self.launcher.build_dock(view)
        elif not INSTALLED:
            self.build_dock(view)

    def monitor_removed(self, display, monitor):
        view = self.views.pop(monitor, None)
        if view:
            if hasattr(self, 'launcher') and Layer.get_monitor(self.launcher.window) == monitor:
                self.launcher.window.hide()
            view.destroy()
            self.settings.displays.connection_changed()

    def configure_dock(self):
        if self.layers:
            self.layers.dock()
        for view in self.views.values():
            view.configure_dock()

    def toggle_scheme(self):
        appearance = self.settings.appearance
        appearance.set_mode('light' if appearance.effective_scheme() == 'dark' else 'dark')
        self.settings.publish()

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

    def _check_apps_trigger(self, *_):
        if self.apps_trigger.exists():
            self.apps_trigger.unlink(missing_ok=True)
            if self.layers:
                self.layers.launcher.toggle()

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
            if self.preferences.startup == RESTORE:
                self.workspace.start_checkpoints()
            else:
                self.workspace.forget()

    def logout(self):
        remember = False
        if PERSONAL and subprocess.check_output(['wlrctl', 'toplevel', 'list']).strip():
            if self.layers:
                return self.layers.dialogs.offer_logout(self.preferences.startup == RESTORE)
            dialog = Gtk.MessageDialog(modal=True, message_type=Gtk.MessageType.WARNING,
                                       text='End this session?')
            dialog.format_secondary_text('Open apps will close. Save your changes before logging out.')
            reopen = Gtk.CheckButton.new_with_mnemonic('_Reopen apps when I log back in')
            reopen.set_active(self.preferences.startup == RESTORE)
            dialog.get_message_area().add(reopen)
            reopen.show()
            dialog.add_button('_Cancel', Gtk.ResponseType.CANCEL)
            dialog.set_title('Log out of LumenStep')
            dialog.add_button('Log _out', Gtk.ResponseType.ACCEPT).set_use_underline(True)
            dialog.set_default_response(Gtk.ResponseType.CANCEL)
            answer = dialog.run()
            remember = reopen.get_active()
            dialog.destroy()
            if answer != Gtk.ResponseType.ACCEPT:
                return
        self.confirm_logout(remember)

    def confirm_logout(self, remember):
        if remember:
            self.workspace.stop_checkpoints()
            self.switcher.snapshot_session(self.save_and_logout)
            return
        if PERSONAL and not TEST:
            try:
                self.workspace.forget()
            except OSError as error:
                self.settings.error(f'Could not clear your session. {error}')
                if self.preferences.startup == RESTORE:
                    self.workspace.start_checkpoints()
                return
        self.end_session()

    def save_and_logout(self, windows):
        try:
            if windows is None:
                windows = self.switcher.live_windows
            session_restore.save(self.workspace.snapshot(windows))
        except (ValueError, OSError) as error:
            if self.preferences.startup == RESTORE:
                self.workspace.start_checkpoints()
            self.settings.error(f'Could not save your session. {error}')
            return
        self.end_session()

    def end_session(self):
        self.capture.shutdown()
        self.switcher.shutdown()
        self.unresponsive.shutdown()
        self.media_keys.shutdown()
        Gtk.main_quit()

    def build_apps_submenu(self):
        # Preview and nested sessions have no installed-app launcher.
        apps = Gtk.Menu()
        for name in sorted(PROGRAMS, key=str.casefold):
            item = Gtk.MenuItem(label=name)
            item.connect('activate', lambda _, app=name: self.open(app))
            apps.append(item)
        apps.append(Gtk.SeparatorMenuItem())
        settings = Gtk.MenuItem(label='System Settings')
        settings.connect('activate', lambda _: self.settings.show())
        apps.append(settings)
        return apps

    def build_system_menu(self):
        choices = [('System Settings…', lambda: self.settings.show())]
        if INSTALLED and self.accounts_hub.is_file():
            choices.append(('Online Accounts…', self.online_accounts))
        if 'Activity Monitor' in PROGRAMS:
            choices.append(('Activity Monitor     Ctrl+Shift+Esc', self.open_activity))
        if not INSTALLED:
            choices.append(('All Apps', self.build_apps_submenu))
        choices.append((None, None))
        choices.append((None, self.toggle_scheme))
        choices.append((None, None))
        if SEAT:
            choices.append(('Lock Screen     Super+L', lambda: self.settings.lock()))
        choices.append(('Log out' if SEAT else 'End nested session', self.logout))
        return choices

    def show_menu(self, button, choices):
        self.menu=Gtk.Menu()
        self.menu.attach_to_widget(button,None)
        self.menu.connect("deactivate", lambda menu: menu.detach())
        self.menu.connect("deactivate", lambda menu: button.unset_state_flags(Gtk.StateFlags.PRELIGHT))
        for label, fn in choices:
            if label is None and fn is None:
                self.menu.append(Gtk.SeparatorMenuItem())
                continue
            if label is None:
                dark = self.settings.appearance.effective_scheme() == 'dark'
                label = 'Switch to Light Mode' if dark else 'Switch to Dark Mode'
            item = Gtk.MenuItem(label=label)
            if fn is self.build_apps_submenu:
                item.set_submenu(fn())
            else:
                item.connect('activate', lambda _, action=fn: action())
            self.menu.append(item)
        self.menu.show_all()
        self.menu.popup_at_widget(button,Gdk.Gravity.SOUTH_WEST,Gdk.Gravity.NORTH_WEST,None)

    def resize_dock(self, size):
        if INSTALLED:
            return self.launcher._sync_windows(rebuild=True)
        self.rebuild_dock()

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

    def on_windows_changed(self, windows):
        dock_ident_to_name = {PROGRAMS[name][0].casefold(): name for name in self.dock_names}
        old_running = {k for k, ws in self._dock_windows.items() if ws}
        dock_windows = {}
        transient_windows = {}
        transient_meta = {}
        seen_order = []

        for win in windows:
            app_id = (win.get('app_id') or '').strip()
            instance = (win.get('instance') or '').strip()
            if 'lumencapture' in (app_id.casefold(), instance.casefold()):
                continue
            dock_name = dock_ident_to_name.get(app_id.casefold())
            if dock_name:
                dock_windows.setdefault(dock_name, []).append(win)
                continue
            raw = instance or app_id or f"window:{win.get('id', 0)}"
            gkey = f'app:{raw.casefold()}'
            if gkey not in transient_windows:
                transient_windows[gkey] = []
                seen_order.append(gkey)
                transient_meta[gkey] = {
                    'app_id': app_id,
                    'instance': instance,
                    'title': (win.get('title') or '').strip(),
                }
            transient_windows[gkey].append(win)

        transient_set = set(transient_windows)
        order = [k for k in self._transient_order if k in transient_set]
        existing = set(order)
        for k in seen_order:
            if k not in existing:
                order.append(k)
                existing.add(k)

        self._dock_windows = dock_windows
        self._transient_windows = transient_windows
        self._transient_meta = transient_meta
        self._transient_order = order
        new_running = {k for k, ws in dock_windows.items() if ws}

        sig = (tuple(order), self.preferences.size)
        if sig != self._dock_signature:
            self._dock_signature = sig
            self.rebuild_dock()
            return
        for name in old_running ^ new_running:
            self.redraw_app(name)

    def redraw_app(self, name):
        if self.layers:
            return self.layers.dock()
        for view in self.views.values():
            if name in view.buttons:
                view.buttons[name].queue_draw()

    def _activate_dock_app(self, name):
        windows = self._dock_windows.get(name)
        if windows:
            target = self._pick_window(windows)
            if target is not None:
                self.focus_window(target)
                return
        self.open(name)

    def _activate_transient_app(self, gkey):
        windows = self._transient_windows.get(gkey)
        if windows:
            target = self._pick_window(windows)
            if target is not None:
                self.focus_window(target)

    def _transient_context(self, button, event, gkey):
        if event.button != 3:
            return False
        windows = list(self._transient_windows.get(gkey) or ())
        if not windows:
            return False
        choices = []
        if len(windows) > 1:
            for win in windows[:8]:
                label = (win.get('title') or win.get('app_id') or 'Window').strip()
                if len(label) > 36:
                    label = label[:35].rstrip() + '…'
                choices.append((label, lambda w=win: self.focus_window(w)))
        else:
            win = windows[0]
            choices.append(('Show' if win.get('minimized') else 'Focus',
                            lambda w=win: self.focus_window(w)))
        close_label = 'Close All' if len(windows) > 1 else 'Close'
        choices.append((close_label, lambda ws=windows: [self.close_window(w) for w in ws]))
        self.show_menu(button, choices)
        return True

    def rebuild_dock(self):
        for view in self.views.values():
            self.build_dock(view)

    def build_dock(self, view):
        if self.layers:
            return self.layers.dock()
        dock = view.dock.get_child()
        for child in dock.get_children():
            child.destroy()
        view.buttons.clear()
        size = self.preferences.size
        total_slots = max(1, len(self.dock_names) + len(self._transient_order))
        sep_px = 12 if self._transient_order else 0
        width = view.monitor.get_geometry().width
        size = min(size, max(16, (width - 40 - sep_px) // total_slots - 14))

        for name in self.dock_names:
            button = Gtk.Button()
            button.set_tooltip_text(name)
            button.get_accessible().set_name(name)
            area = Gtk.DrawingArea()
            area.set_size_request(size, size + 16)
            area.connect('draw', self.draw_icon, name)
            button.add(area)
            button.connect('clicked', lambda _, n=name: self._activate_dock_app(n))
            view.buttons[name] = area
            dock.pack_start(button, False, False, 0)

        if self._transient_order:
            sep = Gtk.Box()
            sep.get_style_context().add_class('dock-sep')
            sep.set_valign(Gtk.Align.CENTER)
            sep.set_size_request(1, max(12, size - 6))
            dock.pack_start(sep, False, False, 0)
            for gkey in self._transient_order:
                meta = self._transient_meta.get(gkey) or {}
                title = self.switcher.resolver.display_name(
                    meta.get('app_id', ''), meta.get('title', ''), meta.get('instance', ''))
                button = Gtk.Button()
                button.set_tooltip_text(title)
                button.get_accessible().set_name(title)
                area = Gtk.DrawingArea()
                area.set_size_request(size, size + 16)
                area.connect('draw', self.draw_transient_icon, gkey)
                button.add(area)
                button.connect('clicked', lambda _, k=gkey: self._activate_transient_app(k))
                button.connect('button-press-event', self._transient_context, gkey)
                dock.pack_start(button, False, False, 0)

        if self.dock_names or self._transient_order:
            view.dock.show_all()
            view.dock.resize(1, 1)

    @staticmethod
    def _draw_running_dot(ctx, w, h):
        cx = w / 2.0
        cy = h - 3.0
        ctx.new_sub_path()
        ctx.set_source_rgba(0, 0, 0, 0.28)
        ctx.arc(cx, cy, 3.0, 0, 6.29)
        ctx.fill()
        ctx.new_sub_path()
        ctx.set_source_rgb(1, 1, 1)
        ctx.arc(cx, cy, 2.4, 0, 6.29)
        ctx.fill()

    def draw_icon(self, area, ctx, name):
        size = area.get_size_request()[0]
        w = area.get_allocated_width()
        h = area.get_allocated_height()
        scale = size / 52
        ctx.save()
        ctx.translate((w - size) / 2.0, (h - size) / 2.0)
        ctx.scale(scale, scale)
        if name in DOCK:
            icon(ctx, name)
        else:
            surface = self.switcher.resolver.icon_surface(name, name, 52)
            ctx.set_source_surface(surface, 0, 0)
            ctx.paint()
        ctx.restore()
        if name in self.apps or self._dock_windows.get(name):
            self._draw_running_dot(ctx, w, h)

    def draw_transient_icon(self, area, ctx, gkey):
        size = area.get_size_request()[0]
        meta = self._transient_meta.get(gkey) or {}
        app_id = meta.get('app_id', '')
        instance = meta.get('instance', '')
        title = meta.get('title', '')
        name = self.switcher.resolver.display_name(app_id, title, instance)
        scale = area.get_scale_factor() or 1
        surf = self.switcher.resolver.icon_surface(app_id, name, size, scale, instance)
        w = area.get_allocated_width()
        h = area.get_allocated_height()
        ctx.set_source_surface(surf, (w - size) / 2.0, (h - size) / 2.0)
        ctx.paint()
        if self._transient_windows.get(gkey):
            self._draw_running_dot(ctx, w, h)

    def tick(self):
        self.notifications.tick()
        if self.layers:
            self.layers.tick()
        for view in self.views.values():
            view.update_clock(view.panel.get_allocated_width())
        for name,proc in list(self.apps.items()):
            if proc.poll() is not None:
                del self.apps[name]
                self.redraw_app(name)
        return True

    def open(self, name, *, restore_env=None):
        ident,argv=PROGRAMS[name]
        if NATIVE and TEST and name == 'Calendar':
            argv = ['env', 'LUMEN_CALENDAR_TEST_DATE=1', *argv]
        if NATIVE and TEST and name == "Store":
            argv = ["env", "LUMEN_STORE_TEST=1", *argv]
        if NATIVE and TEST and name == "Files":
            argv = ["env", "LUMEN_FILES_TEST=1", *argv]
        if NATIVE and TEST and name == 'Controls':
            argv = ['env', 'LUMEN_TEST=1', *argv]
        if name in self.apps and self.apps[name].poll() is None:
            control('focus', 'app_id:' + ident)
        elif self._focus_existing(ident):
            return False
        else:
            with open_log(OUT, name) as log:
                cwd = None
                if INSTALLED:
                    argv = list(argv)
                    index = argv.index('bash') + 1 if 'bash' in argv else 0
                    argv[index] = os.path.abspath(argv[index])
                    cwd = Path.home()
                if name == 'Editor' and restore_env is None:
                    sample = DOCUMENTS / 'Welcome.md' if PERSONAL else Path('/tmp/FieldNotes.md')
                    if sample.is_file():
                        argv = [*argv, '-LumenWelcome', str(sample)]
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
                self.apps[name] = subprocess.Popen(argv, cwd=cwd, env=env, stdout=log, stderr=subprocess.STDOUT)
            self.redraw_app(name)
        return False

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
    finally:
        if desktop.layers:
            desktop.layers.stop()
    if TEST:
        if os.getenv('LUMEN_SHELL_UI') == 'appkit' and not desktop.layers:
            (OUT / 'passed').unlink(missing_ok=True)
            raise SystemExit('AppKit layers did not survive the desktop test')
        raise SystemExit(desktop.runner.wait())


if __name__ == '__main__':
    main()
