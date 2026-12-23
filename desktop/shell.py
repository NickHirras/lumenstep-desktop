# SPDX-License-Identifier: GPL-2.0-or-later
"""Panel, wallpaper and dock for a nested labwc session."""
from datetime import datetime
from contextlib import nullcontext
from pathlib import Path
import math
import os
import shutil
import subprocess
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gtk, GtkLayerShell as Layer, Gdk, Gio, GLib
from app_logs import open_log
from art import wallpaper
import backgrounds
import cairo
from concurrent.futures import ThreadPoolExecutor
from menus import GlobalMenu
from settings import Settings, NM, SEAT
from capture import Capture
from preferences import Preferences, ASK_RESTORE, ALWAYS_RESTORE, RESTORE_MODES
import session_restore
from session_exit import SessionExit
from switcher import WindowSwitcher
from arrangements import PaletteWindow
from tray import Tray
from notification_ui import Notifications, SPATIAL_FAST, Spring, reduced_motion
from clipboard import Clipboard
from file_manager import FileManagerBridge
from unresponsive import UnresponsiveOverlay
from media_keys import MediaKeys
from clock_calendar import CalendarPopover
from workspaces import WorkspaceController
from privacy import PrivacyController, SystemProbeBackend
from activities import ActivitiesController
from focus_session import FocusSessionController
import printers
from continuity import ContinuityService
from dictation import DictationController
from captions import CaptionsController
from lumen_mcp import MCPController
from assistant_broker import AssistantBroker
from widgets import WidgetBroker
from console_server import ConsoleServer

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

def application_package(title):
    # Listen keeps Music's package and desktop ID across upgrades.
    if title == 'Listen':
        return 'music'
    if title == 'Watch':
        return 'tv'
    if title == 'Interface Builder':
        return 'interface-builder'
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
#bar {background: rgba(17,28,64,.82);padding: 0 14px;}
#bar button > label, #bar button > box > label, #bar > label {color: white; font: 13px Inter;}
#bar button#notifications {padding:0;}
#bar button#clock {padding: 0 6px;}
#bar #logo > label, #bar #logo > box > label {font-weight: bold; font-size: 15px;}
#bar button, #dock button {border: none; box-shadow: none; background: transparent;
   padding: 0 10px; min-height: 0; min-width: 0; border-radius: 7px; text-shadow:none;}
#bar button:hover {background: rgba(255,255,255,.19);}
#dock {background: rgba(225,237,255,.96); border: 1px solid rgba(185,198,220,.72);
   box-shadow: inset 0 1px 0 rgba(255,255,255,.58); border-radius: 16px; padding: 3px;}
#dock button {padding: 0; border-radius: 13px;
   transition: background-color 90ms ease-out, border-radius 90ms ease-out, box-shadow 90ms ease-out;}
#dock button:hover {background: rgba(20,40,70,.09); border-radius: 13px;
   box-shadow: inset 0 1px 0 rgba(255,255,255,.32);}
#dock button:active {background: rgba(20,40,70,.16); border-radius: 9px; box-shadow: none;}
#dock .dock-sep {background: rgba(25,34,55,.24); min-width: 2px; margin: 0 5px;}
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


_STAR_SPRING = (24.0, 0.82)


class LogoButton(Gtk.Button):
    """Vector 4-point Lumen star button with 90-deg clockwise/counterclockwise turn."""
    def __init__(self, label='✦  LumenStep'):
        super().__init__()
        self._raw_label = ''
        self._star_spring = Spring(0.0, _STAR_SPRING, quantum=0.003)
        self._star_timer = 0
        box = Gtk.Box(spacing=0)
        self.star_area = Gtk.DrawingArea()
        self.star_area.set_size_request(18, 22)
        self.star_area.set_valign(Gtk.Align.CENTER)
        self.star_area.connect('draw', self._draw_star)
        self.text_label = Gtk.Label()
        self.text_label.set_no_show_all(True)
        box.pack_start(self.star_area, False, False, 0)
        box.pack_start(self.text_label, False, False, 0)
        box.show()
        self.star_area.show()
        self.add(box)
        self.connect('destroy', self._on_destroy)
        self.set_label(label)

    def _on_destroy(self, *_):
        if self._star_timer:
            GLib.source_remove(self._star_timer)
            self._star_timer = 0

    def set_label(self, text):
        self._raw_label = text or ''
        clean = self._raw_label
        if clean.startswith('✦'):
            clean = clean[1:].lstrip()
        self.text_label.set_text(clean)
        self.text_label.set_margin_start(6 if clean else 0)
        self.text_label.set_visible(bool(clean))

    def get_label(self):
        return self._raw_label

    def set_menu_open(self, open_state):
        dest = 1.0 if open_state else 0.0
        self._star_spring.target(dest, spec=_STAR_SPRING, reduced=reduced_motion())
        self.star_area.queue_draw()
        if self._star_spring.active and not self._star_timer:
            self._star_timer = GLib.timeout_add(16, self._tick_star)

    def _tick_star(self):
        if reduced_motion():
            self._star_spring.target(self._star_spring.destination, reduced=True)
            self._star_timer = 0
            self.star_area.queue_draw()
            return False
        now = GLib.get_monotonic_time() * 1e-6
        if self._star_spring.active and now - self._star_spring.updated > 1.0 / 30.0:
            self._star_spring.updated = now - 1.0 / 60.0
        moving = self._star_spring.advance(now)
        self.star_area.queue_draw()
        if not moving:
            self._star_timer = 0
            return False
        return True

    def _draw_star(self, area, ctx):
        w = area.get_allocated_width()
        h = area.get_allocated_height()
        style = self.text_label.get_style_context()
        rgba = style.get_color(style.get_state())
        progress = (self._star_spring.destination if reduced_motion()
                    else self._star_spring.value)
        ctx.save()
        ctx.translate(w * 0.5, h * 0.5)
        if abs(progress) > 1e-4:
            bloom = 1.0 + 0.14 * math.sin(max(0.0, min(1.0, progress)) * math.pi)
            ctx.rotate(progress * (math.pi * 0.5))
            ctx.scale(bloom, bloom)
        r = 7.6
        k1, k2 = r * 0.125, r * 0.25
        ctx.new_path()
        ctx.move_to(0, -r)
        ctx.curve_to(k1, -k2, k2, -k1, r, 0)
        ctx.curve_to(k2, k1, k1, k2, 0, r)
        ctx.curve_to(-k1, k2, -k2, k1, -r, 0)
        ctx.curve_to(-k2, -k1, -k1, -k2, 0, -r)
        ctx.close_path()
        ctx.set_source_rgba(rgba.red, rgba.green, rgba.blue, rgba.alpha)
        ctx.fill()
        ctx.restore()
        return False


class MonitorView:
    """One set of layer surfaces per live GDK output, including identical monitors."""
    def __init__(self, desktop, monitor):
        self.desktop, self.monitor = desktop, monitor
        self.buttons = {}
        self.requested_bg = None
        self.bg = self.badge = None
        self.panel = self.wall = self.dock = None
        self.geometry_handler = monitor.connect('notify::geometry', self.resize)
        if not desktop.layers:
            self.show_gtk()

    def show_gtk(self):
        desktop, monitor = self.desktop, self.monitor
        edge = Layer.Edge
        self.wall = surface('background', Layer.Layer.BACKGROUND,
                            [edge.TOP, edge.BOTTOM, edge.LEFT, edge.RIGHT])
        Layer.set_exclusive_zone(self.wall,-1)
        Layer.set_monitor(self.wall, monitor)
        self.wall.connect('draw', self.paint)
        self.wall.show_all()
        # Let labwc handle the background consistently with the native shell.
        self.wall.input_shape_combine_region(cairo.Region())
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
            if hasattr(desktop, 'privacy'):
                desktop.privacy.sync_view(self)
            if hasattr(desktop, 'activities'):
                desktop.activities.sync_view(self)
            if hasattr(desktop, 'workspaces'):
                desktop.workspaces.sync_view(self)

        button = LogoButton('✦  LumenStep')
        button.set_name('logo')
        button.get_accessible().set_name('LumenStep system menu')
        button.connect('clicked', lambda btn: desktop.show_menu(btn, desktop.build_system_menu()))
        bar.pack_start(button, False, False, 0)
        self.commands = Gtk.Box()
        self.commands.system_button = button
        bar.pack_start(self.commands,False,False,3)
        desktop.notifications.attach(self, bar)
        self.clock = Gtk.Button()
        self.clock.set_name('clock')
        self.clock.get_style_context().add_class('indicator')
        self.clock_label = Gtk.Label()
        self.clock.add(self.clock_label)
        self.clock.get_accessible().set_name('Date and time, open calendar')
        self.clock.set_tooltip_text('Open Calendar & Agenda (right-click to launch Calendar)')
        self.clock.connect('clicked', lambda btn: (
            desktop.settings.bluetooth_controls.hide(),
            desktop.settings.network_controls.hide(),
            desktop.clock_popover.toggle(self.monitor, btn),
        ))
        def clock_button_press(_widget, event):
            if event.button == 3:
                desktop.clock_popover.hide()
                desktop.open('Calendar')
                return True
            return False
        self.clock.connect('button-press-event', clock_button_press)
        bar.connect('size-allocate', fit_panel)
        bar.pack_end(self.clock, False, False, 4)
        desktop.global_menu.attach(self.commands)
        desktop.settings.attach(bar)
        desktop.capture.attach(bar)
        desktop.clipboard.attach(bar)
        desktop.tray.attach(bar)
        desktop.privacy.attach(self, bar)
        desktop.activities.attach(self, bar)
        desktop.workspaces.attach(self, bar)
        self.panel.show_all()
        self.dock = surface('dock',Layer.Layer.TOP,[edge.BOTTOM])
        Layer.set_margin(self.dock, edge.BOTTOM, 8)
        Layer.set_monitor(self.dock, monitor)
        self.configure_dock()
        dock = Gtk.Box()
        dock.set_name('dock')
        self.dock.add(dock)
        self.update_clock(self.panel.get_allocated_width())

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
        if hasattr(self.desktop, 'launcher'):
            self.desktop.launcher.build_dock(self)

    def destroy(self):
        self.hide_badge()
        self.monitor.disconnect(self.geometry_handler)
        self.requested_bg = None
        for window in (self.panel, self.wall, self.dock):
            if window is not None:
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
        if self.desktop.preferences.dodge:
            Layer.set_exclusive_zone(self.dock, -1)
            Layer.set_layer(self.dock, Layer.Layer.OVERLAY)
        else:
            Layer.set_layer(self.dock, Layer.Layer.TOP)
            Layer.auto_exclusive_zone_enable(self.dock)

    def update_clock(self, width):
        narrow = 1 < width <= 1152
        self.clock_label.set_text(datetime.now().strftime('%-I:%M %p' if narrow else '%a  %b %-d     %-I:%M %p'))


class Desktop:
    def __init__(self):
        _install_css()
        self.restart = is_restart()
        self.leaving = SessionExit(self, PERSONAL, SEAT, INSTALLED)
        os.environ.pop('LUMEN_SHELL_RESTART', None)
        self.apps = {}
        self.dock_names = list(DOCK)
        self.layers = None
        self.views = {}
        self.gallery = backgrounds.Gallery(PERSONAL)
        self.background = self.gallery.current
        self.wall_pool = ThreadPoolExecutor(max_workers=1)
        self.menu = None
        # Long app menus still need to leave room for indicators and time.
        compact = Gtk.CssProvider()
        compact.load_from_data(b"""
            #display-number {color:white; background:rgba(14,29,58,.91); border-radius:18px;
                             min-width:130px; padding:15px 24px 23px; font-size:15px;}
            #bar.compact {padding:0 5px;}
            #bar.compact menubar > menuitem {padding:0 5px; min-width:0;}
            #bar.compact button {padding:0 5px;}
        """)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), compact, 830)

        self.accounts_hub = ROOT / 'google/hub.py'
        if INSTALLED:
            from drives import Drives
            self.drives = Drives()
        self.global_menu = GlobalMenu({**{v[0]:k for k,v in PROGRAMS.items()}, 'LumenSettings':'System Settings', 'LumenCapture':'Screenshot & Recording', 'LumenWidgets':'Widgets'})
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
        self.clock_popover = CalendarPopover(self, surface)
        self.workspaces = WorkspaceController(self, surface)
        self.notifications = Notifications(self, OUT, PERSONAL)
        self.privacy = PrivacyController(self, surface, backend=SystemProbeBackend(pulse=self.settings.pulse))
        self.activities = ActivitiesController(self)
        self.focus_session = FocusSessionController(self)
        self.focus_session.add_listener(self.clock_popover.on_focus_changed)
        self.print_feedback = printers.PrintFeedback(
            self.settings.printer_service, activities=self.activities, notices=self.notifications,
            show=lambda: self.settings.show('printers'))
        self._was_locked = False
        self.mcp = MCPController(
            self,
            personal=PERSONAL,
            on_change=lambda: self.settings.publish() if self.settings.channel else None,
        )
        self.assistant = AssistantBroker(
            self,
            root=ROOT,
            out_dir=OUT,
            theme=THEME,
            personal=PERSONAL,
            on_change=lambda: self.settings.publish() if self.settings.channel else None,
        )
        self.widgets = WidgetBroker(
            self,
            root=ROOT,
            out_dir=OUT,
            theme=THEME,
            personal=PERSONAL,
        )
        self.dictation = DictationController(
            self,
            surface,
            out_dir=OUT,
            personal=PERSONAL,
            on_change=lambda: self.settings.publish() if self.settings.channel else None,
        )
        self.captions = CaptionsController(
            self,
            surface,
            out_dir=OUT,
            personal=PERSONAL,
            on_change=lambda: self.settings.publish() if self.settings.channel else None,
        )
        self.continuity = ContinuityService(
            desktop=self,
            personal=PERSONAL,
            seat=SEAT,
            on_change=self._on_continuity_changed,
            on_pairing=self._on_continuity_pairing,
        )
        self.settings.attach_continuity(self.continuity)
        self.clipboard = Clipboard(self, ROOT, OUT, THEME, PERSONAL)
        self.file_manager = FileManagerBridge(self, PROGRAMS)
        self.console = None
        try:
            self.console = ConsoleServer(self, PROGRAMS, GLib)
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
        if os.getenv('LUMEN_SHELL_UI') == 'appkit':
            from native_layers import NativeLayers
            try:
                self.layers = NativeLayers(self, THEME, ROOT, PROGRAMS)
            except OSError as error:
                print('Using GTK surfaces:', error, flush=True)
        if self.layers:
            # One shared tray supplies icon and action state to every native output.
            self.tray_bridge = self.tray.attach(self.indicators)
            self.notifications.changed()
        display = Gdk.Display.get_default()
        display.connect('monitor-added', self.monitor_added)
        display.connect('monitor-removed', self.monitor_removed)
        for i in range(display.get_n_monitors()):
            self.monitor_added(display, display.get_monitor(i))
        from launcher import Launcher
        from tile_pairs import TilePairsController
        defaults = [f'org.lumenstep.{name.lower()}.desktop' for name in DOCK]
        native = {f'org.lumenstep.{application_package(name)}.desktop': name for name in PROGRAMS}
        self.launcher = Launcher(self, surface, OUT, defaults, native, None if INSTALLED else PROGRAMS)
        self.tile_pairs = TilePairsController(self)
        self.launcher.dock()
        self.workspace = session_restore.Workspace(self, PROGRAMS)
        self.tick()
        (OUT / 'ready').touch()
        GLib.timeout_add_seconds(1,self.tick)
        if TEST:
            GLib.timeout_add(600, self.exercise)
        else:
            if PERSONAL:
                mode = self.preferences.startup
                if self.restart:
                    if mode in RESTORE_MODES:
                        self.workspace.start_checkpoints()
                    return
                if os.getenv('LUMEN_OPEN') not in PROGRAMS:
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
        self.settings.displays.connection_changed(hotplug=True)
        if hasattr(self, 'launcher'):
            self.launcher.build_dock(view)

    def monitor_removed(self, display, monitor):
        view = self.views.pop(monitor, None)
        if view:
            if (hasattr(self, 'launcher') and self.launcher.window is not None
                    and Layer.get_monitor(self.launcher.window) == monitor):
                self.launcher.window.hide()
            if hasattr(self, 'launcher') and self.launcher.menu and Layer.get_monitor(self.launcher.menu) == monitor:
                self.launcher.close_menu()
            if hasattr(self, 'launcher') and getattr(self.launcher, 'stack_popover', None) and Layer.get_monitor(self.launcher.stack_popover.window) == monitor:
                self.launcher.close_stack()
            if getattr(self, 'tile_pairs', None):
                self.tile_pairs.cancel_drag()
            if getattr(self, 'clock_popover', None) and self.clock_popover.window and Layer.get_monitor(self.clock_popover.window) == monitor:
                self.clock_popover.hide()
            if getattr(self, 'workspaces', None) and self.workspaces.window and Layer.get_monitor(self.workspaces.window) == monitor:
                self.workspaces.hide()
            if getattr(self, 'privacy', None) and self.privacy.window and Layer.get_monitor(self.privacy.window) == monitor:
                self.privacy.hide()
            if getattr(self, 'dictation', None):
                self.dictation.on_monitor_removed(monitor)
            if getattr(self, 'captions', None):
                self.captions.on_monitor_removed(monitor)
            if self.settings.bluetooth_controls.window and Layer.get_monitor(self.settings.bluetooth_controls.window) == monitor:
                self.settings.bluetooth_controls.hide()
            if self.settings.network_controls.window and Layer.get_monitor(self.settings.network_controls.window) == monitor:
                self.settings.network_controls.hide()
            self.notifications.gaps.pop(monitor, None)
            if self.notifications.panel_focus == view.panel:
                self.notifications.release_panel()
            view.destroy()
            self.settings.displays.connection_changed(hotplug=True)

    def restore_gtk(self):
        self.tray_bridge.destroy()
        for view in self.views.values():
            view.show_gtk()
            self.launcher.build_dock(view)

    def configure_dock(self):
        if self.layers:
            return self.layers.dock()
        for view in self.views.values():
            view.configure_dock()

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
        if getattr(self, 'activities', None):
            self.activities.sync_appearance()
        if hasattr(self, 'launcher'):
            self.launcher.sync_appearance()
        if getattr(self, 'tile_pairs', None):
            self.tile_pairs.sync_appearance()
        if getattr(self, 'widgets', None):
            self.widgets.sync_appearance()
        self.settings.bluetooth_controls.sync_appearance()
        self.settings.network_controls.sync_appearance()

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

    def _on_continuity_changed(self):
        self.settings.on_continuity_changed()
        if hasattr(self, 'launcher'):
            self.launcher._sync_windows(rebuild=False)
        if self.layers:
            self.layers.dock()

    def _on_continuity_pairing(self, req):
        self.settings.on_continuity_pairing(req)

    def end_session(self):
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
        if getattr(self, 'assistant', None):
            self.assistant.shutdown()
        if getattr(self, 'widgets', None):
            self.widgets.shutdown()
        if getattr(self, 'mcp', None):
            self.mcp.shutdown()
        if getattr(self, 'continuity', None):
            self.continuity.shutdown()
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
        self.clipboard.dismiss_quick_insert()
        self.clipboard.actions.dismiss()
        self.settings.bluetooth_service.shutdown()
        self.settings.printer_service.shutdown()
        self.clipboard.shutdown()
        self.capture.shutdown()
        self.switcher.shutdown()
        self.unresponsive.shutdown()
        self.media_keys.shutdown()
        Gtk.main_quit()

    def build_system_menu(self):
        self.leaving.refresh()
        choices = [('System Settings…', lambda: self.settings.show()),
                   ('Assistant…     Super+A', self.assistant.show),
                   ('Widgets…     Super+W', self.widgets.show_browser),
                   ('Actions…     Super+/', self.clipboard.actions.show),
                   ('Clipboard History…     Super+V', self.clipboard.show)]
        if INSTALLED and self.accounts_hub.is_file():
            choices.append(('Online Accounts…', self.online_accounts))
        if 'Activity Monitor' in PROGRAMS:
            choices.append(('Activity Monitor     Ctrl+Shift+Esc', self.open_activity))
        choices.append(('All Apps', self.launcher.toggle))
        choices.append(('New Workspace     Ctrl+Super+N', self.workspaces.create))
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
        return choices

    def system_menu_key(self, menu, event):
        key = event.keyval
        if key == Gdk.KEY_Escape:
            menu.cancel()
            return True
        rows = [row for row in menu.get_children() if row.get_sensitive()
                and row.get_visible() and not isinstance(row, Gtk.SeparatorMenuItem)]
        if not rows:
            return False
        current = menu.get_selected_item()
        if key in (Gdk.KEY_l, Gdk.KEY_L):
            for row in rows:
                if (row.get_label() or '').casefold().startswith(('log out', 'end nested session')):
                    menu.select_item(row)
                    return True
        if key in (Gdk.KEY_Up, Gdk.KEY_Down, Gdk.KEY_Home, Gdk.KEY_End):
            index = rows.index(current) if current in rows else -1
            if key == Gdk.KEY_Home:
                index = 0
            elif key == Gdk.KEY_End:
                index = -1
            elif key == Gdk.KEY_Up:
                index = index-1 if index >= 0 else -1
            else:
                index += 1
            menu.select_item(rows[index % len(rows)])
            return True
        if key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space) and current in rows:
            if not current.get_submenu():
                menu.activate_item(current, True)
                return True
        return False

    def show_menu(self, button, choices):
        if getattr(self, 'clock_popover', None):
            self.clock_popover.hide()
        if getattr(self, 'workspaces', None):
            self.workspaces.hide()
        if getattr(self, 'privacy', None):
            self.privacy.hide()
        if hasattr(self, 'launcher'):
            self.launcher.close_stack()
        self.settings.bluetooth_controls.hide()
        self.settings.network_controls.hide()
        self.clipboard.dismiss_quick_insert()
        self.clipboard.actions.dismiss()
        self.menu=Gtk.Menu()
        self.menu.attach_to_widget(button,None)
        if button.get_name() == 'logo':
            self.menu.connect('key-press-event', self.system_menu_key)
        if hasattr(button, 'set_menu_open'):
            button.set_menu_open(True)
            self.menu.connect('deactivate', lambda _menu: button.set_menu_open(False))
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
            if fn is None:
                item.set_sensitive(False)
            else:
                item.connect('activate', lambda _, action=fn: action())
            self.menu.append(item)
        self.menu.show_all()
        trigger = Gtk.get_current_event()
        if trigger is None and self.notifications.panel_focus:
            # Compositor shortcuts arrive through the request file, without a GDK event.
            trigger = Gdk.Event.new(Gdk.EventType.KEY_PRESS)
            trigger.window = button.get_window()
            trigger.keyval = Gdk.KEY_F10
            trigger.set_device(button.get_display().get_default_seat().get_keyboard())
        self.menu.popup_at_widget(button, Gdk.Gravity.SOUTH_WEST, Gdk.Gravity.NORTH_WEST, trigger)

    def resize_dock(self, size):
        self.launcher._sync_windows(rebuild=True)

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
        if self.layers:
            return self.layers.dock()
        for view in self.views.values():
            if name in view.buttons:
                view.buttons[name].queue_draw()

    def tick(self):
        self.clipboard.sync_appearance()
        if getattr(self, 'dictation', None):
            self.dictation.check_health()
        if getattr(self, 'captions', None):
            self.captions.check_health()
        if getattr(self, 'assistant', None):
            locked_now = self.assistant.lock_path.exists()
            prev_locked = getattr(self, '_was_locked', False)
            if locked_now and not prev_locked:
                self.assistant.on_lock()
            if locked_now != prev_locked and getattr(self, 'widgets', None):
                self.widgets.on_lock_changed(locked_now)
            if locked_now != prev_locked and getattr(self, 'focus_session', None):
                self.focus_session.on_lock_changed(locked_now)
            self._was_locked = locked_now
        if self.console:
            self.console.events.check_access()
        if self.layers:
            self.layers.tick()
        else:
            for view in self.views.values():
                view.update_clock(view.panel.get_allocated_width())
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
        if name == 'Assistant' and getattr(self, 'assistant', None) is not None:
            self.assistant.show()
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
            proc = subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                                    stdout=log, stderr=subprocess.STDOUT)
            if name not in self.apps or self.apps[name].poll() is not None:
                self.apps[name] = proc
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


def shell_renderer(env):
    override = env.get('LUMEN_SHELL_UI')
    if override in ('gtk', 'appkit'):
        return override
    if 'LUMEN_INSTALLED' in env:
        config = Path(env.get('XDG_CONFIG_HOME') or Path.home() / '.config')
        if (config / 'lumenstep' / 'gtk-shell').is_file():
            return 'gtk'
    return 'appkit'


def main():
    # Pass the effective renderer to the desktop walkthroughs too.
    os.environ['LUMEN_SHELL_UI'] = shell_renderer(os.environ)
    desktop = Desktop()
    try:
        Gtk.main()
    finally:
        if getattr(desktop, 'captions', None):
            desktop.captions.shutdown()
        if desktop.layers:
            desktop.layers.stop()
    if TEST:
        if os.getenv('LUMEN_SHELL_UI') == 'appkit' and not desktop.layers:
            (OUT / 'passed').unlink(missing_ok=True)
            raise SystemExit('AppKit layers did not survive the desktop test')
        raise SystemExit(desktop.runner.wait())


if __name__ == '__main__':
    main()
