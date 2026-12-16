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
from gi.repository import Gtk, GtkLayerShell as Layer, Gdk, GLib
from art import icon, wallpaper
import backgrounds
from concurrent.futures import ThreadPoolExecutor
from menus import GlobalMenu
from settings import Settings, NM, SEAT
from capture import Capture
from preferences import Preferences
from switcher import WindowSwitcher
from tray import Tray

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
    'Mail': ('GNUMail', ['bash', 'gnumail/start']),
    'TextEdit': ('TextEdit', ['build/editor/TextEdit.app/TextEdit', '-GSTheme', THEME,
        '-GSSuppressAppIcon','YES','-NSInterfaceStyleDefault','NSWindows95InterfaceStyle',
        '-GSFilePath','/tmp/FieldNotes.rtf']),
    'Controls': ('Gallery', ['build/Gallery.app/Gallery', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle']),
}
if PERSONAL:
    del APPS['TextEdit'][1][-2:]
EXTRAS = {
    'FeatherPad': ('featherpad', ['env','-u','DISPLAY','QT_QPA_PLATFORM=wayland','QT_QPA_PLATFORMTHEME=gtk3','featherpad']),
    'Mousepad': ('mousepad', ['env','-u','DISPLAY','GDK_BACKEND=wayland','mousepad']),
}
NATIVE = 'LUMEN_NATIVE' in os.environ
NATIVE_APPS = {
    **{name: APPS[name] for name in ('Files', 'Calendar', 'Contacts', 'Mail')},
    'TextEdit': ('TextEdit', [*APPS['TextEdit'][1], '-GSBackend', 'libgnustep-wayland']),
    'Controls': ('Gallery', ['build/Gallery.app/Gallery', '-GSBackend', 'libgnustep-wayland',
        '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle']),
    **EXTRAS,
    "Store": ("LumenStore", ["env", "LUMEN_STORE_OFFLINE=0" if PERSONAL else "LUMEN_STORE_OFFLINE=1", * ([] if INSTALLED else ["LUMEN_STORE_PREVIEW=1"]),
        "bash", "store/start", "-GSBackend", "libgnustep-wayland"]),
}
# Additional applications live in the menu without widening the default dock.
MENU_APPS = (ROOT / 'desktop/applications').read_text().splitlines()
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
        if name in EXTRAS:
            return shutil.which(command[-1]) is not None
        if 'bash' in command:
            return os.path.isfile(command[command.index('bash') + 1])
        return os.access(command[0], os.X_OK)
    NATIVE_APPS = {name: app for name, app in NATIVE_APPS.items() if installed(name, app[1])}
PROGRAMS = NATIVE_APPS if NATIVE else {**APPS, **EXTRAS}
DOCK = [name for name in NATIVE_APPS if name not in MENU_APPS] if NATIVE else APPS
TEST = 'LUMEN_SESSION_TEST' in os.environ

css = Gtk.CssProvider()
css.load_from_data(b"""
window {background: transparent;}
#bar {background: rgba(17,28,64,.82);padding: 0 14px;}
#bar button > label, #bar > label {color: white; font: 13px Inter;}
#bar #logo > label {font-weight: bold; font-size: 15px;}
#bar button, #dock button {border: none; box-shadow: none; background: transparent;
   padding: 0 10px; min-height: 0; min-width: 0; border-radius: 7px; text-shadow:none;}
#bar button:hover, #dock button:hover {background: rgba(255,255,255,.19);}
#dock {background: rgba(225,237,255,.29); border: 1px solid rgba(255,255,255,.45);
   border-radius: 23px; padding: 6px 8px 3px;}
#dock button {padding: 4px 6px 0; border-radius: 15px;}
#bar menubar {background:transparent; border:none; box-shadow:none; padding:0;}
#bar menubar > menuitem {padding:0 10px; border-radius:6px;}
#bar menubar > menuitem:hover {background:rgba(255,255,255,.18);}
#bar menubar > menuitem > label, #bar #active-app {color:white; font:13px Inter;}
#bar menubar > #active-app > label, #bar #active-app {font-weight:bold;}
menu {background: #fafbff; border: 1px solid #c7cbd8; border-radius: 9px; padding: 5px;}
menuitem {color: #232a3a; padding: 6px 16px; font: 14px Inter; border-radius: 6px;}
menuitem label {color: #232a3a;}
menu menuitem:disabled label {color:#858b99;}
menu menuitem accelerator {color:#697489; font:12px Inter;}
menu menuitem:hover label, menu menuitem:hover accelerator {color: white;}
menuitem:hover {background: #166ce4; color:white;}
""")
Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, 800)


def surface(name, layer, edges):
    win = Gtk.Window()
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


class Desktop:
    def __init__(self):
        self.apps = {}
        self.buttons = {}
        self.gallery = backgrounds.Gallery(PERSONAL)
        self.background = self.gallery.current
        self.wall_pool = ThreadPoolExecutor(max_workers=1)
        self.requested_bg = None
        self.bg = None
        self.menu = None
        edge = Layer.Edge
        self.wall = surface('background', Layer.Layer.BACKGROUND,
                            [edge.TOP, edge.BOTTOM, edge.LEFT, edge.RIGHT])
        Layer.set_exclusive_zone(self.wall,-1)
        self.wall.connect('draw', self.paint)
        self.wall.show_all()
        self.panel = surface('panel', Layer.Layer.TOP, [edge.LEFT,edge.TOP,edge.RIGHT])
        Layer.auto_exclusive_zone_enable(self.panel)
        bar = Gtk.Box(spacing=1)
        bar.set_name('bar')
        bar.set_size_request(-1, 36)
        self.panel.add(bar)
        # Long app menus still need to leave room for indicators and time.
        compact = Gtk.CssProvider()
        compact.load_from_data(b"""
            #bar.compact {padding:0 5px;}
            #bar.compact menubar > menuitem {padding:0 5px; min-width:0;}
            #bar.compact button {padding:0 5px;}
        """)
        Gtk.StyleContext.add_provider_for_screen(bar.get_screen(), compact, 830)

        def fit_panel(widget, rect):
            context = widget.get_style_context()
            if rect.width <= 1152:
                context.add_class('compact')
            else:
                context.remove_class('compact')
            self.update_clock(rect.width)

        system = [(None, self.toggle_scheme),
                  ('Log out' if SEAT else 'End nested session', self.logout),
                  ('System Settings…', lambda: self.settings.show())]
        self.accounts = None
        self.accounts_panel = ROOT / 'opt/LumenAccounts.app/LumenAccounts'
        if INSTALLED:
            from drives import Drives
            self.drives = Drives()
        if INSTALLED and self.accounts_panel.is_file():
            system.append(('Online Accounts…', self.online_accounts))
        if SEAT:
            system.append(('Lock Screen     Super+L', lambda: self.settings.lock()))
        button = Gtk.Button(label='✦  LumenStep')
        button.set_name('logo')
        button.connect('clicked', self.show_menu, system)
        bar.pack_start(button, False, False, 0)
        self.commands = Gtk.Box()
        bar.pack_start(self.commands,True,True,3)
        self.global_menu = GlobalMenu(self.commands, {**{v[0]:k for k,v in PROGRAMS.items()}, 'LumenSettings':'System Settings', 'LumenAccounts':'Online Accounts', 'LumenCapture':'Screenshot & Recording'})
        self.clock = Gtk.Label()
        bar.connect('size-allocate', fit_panel)
        bar.pack_end(self.clock,False,False,7)
        self.preferences = Preferences(self, PERSONAL, PROGRAMS)
        self.settings = Settings(bar, self, ROOT, THEME)
        self.capture = Capture(bar, self, ROOT, THEME)
        self.switcher = WindowSwitcher(self, surface)
        self.tray = Tray(bar, self.settings)
        self.panel.show_all()
        if NM and shutil.which('nm-applet'):
            GLib.timeout_add(800, self.start_applet)
        self.dock = surface('dock',Layer.Layer.TOP,[edge.BOTTOM])
        Layer.set_margin(self.dock,edge.BOTTOM,13)
        self.can_dodge = NATIVE
        self.configure_dock()
        dock = Gtk.Box(spacing=2)
        dock.set_name('dock')
        self.dock.add(dock)
        if INSTALLED:
            from launcher import Launcher
            ids = {'Mousepad': 'org.xfce.mousepad.desktop', 'FeatherPad': 'featherpad.desktop'}
            defaults = [ids.get(name, f'org.lumenstep.{name.lower()}.desktop') for name in DOCK]
            native = {f'org.lumenstep.{name.split()[0].lower()}.desktop': name
                      for name in PROGRAMS if name not in EXTRAS}
            self.launcher = Launcher(self, surface, OUT, defaults, native)
        for name in ([] if INSTALLED else DOCK):
            button = Gtk.Button()
            button.set_tooltip_text(name)
            button.get_accessible().set_name(name)
            area = Gtk.DrawingArea()
            area.set_size_request(self.preferences.size, self.preferences.size + 10)
            area.connect('draw',self.draw_icon,name)
            button.add(area)
            button.connect('clicked',lambda _,n=name: self.open(n))
            self.buttons[name] = area
            dock.pack_start(button,False,False,0)
        if DOCK:
            self.dock.show_all()
        self.tick()
        (OUT / 'ready').touch()
        GLib.timeout_add_seconds(1,self.tick)
        if TEST:
            GLib.timeout_add(600,self.exercise)
        elif os.getenv('LUMEN_OPEN') in PROGRAMS:
            GLib.timeout_add(500, self.open, os.environ['LUMEN_OPEN'])
        elif PERSONAL and self.preferences.startup != 'Automatic':
            if self.preferences.startup in PROGRAMS:
                GLib.timeout_add(500,self.open,self.preferences.startup)
        elif PERSONAL and 'Files' in PROGRAMS and not (DOCUMENTS / 'Welcome.rtf').is_file():
            GLib.timeout_add(500,self.open,'Files')
        elif 'TextEdit' in PROGRAMS:
            GLib.timeout_add(500,self.open,'TextEdit' if NATIVE else 'Files')
        elif 'Files' in PROGRAMS:
            GLib.timeout_add(500,self.open,'Files')

    def start_applet(self):
        subprocess.Popen(['nm-applet', '--indicator'])
        return False

    def paint(self, win, ctx):
        w,h=win.get_allocated_width(),win.get_allocated_height()
        request = self.background, w, h
        if self.requested_bg != request:
            self.requested_bg = request
            if self.background in backgrounds.BUILTINS:
                self.bg = backgrounds.render(*request)
            else:
                if not self.bg or (w,h) != (self.bg.get_width(),self.bg.get_height()):
                    self.bg = wallpaper(w,h,False)
                def ready(task):
                    if request == self.requested_bg:
                        if task.exception():
                            self.bg = wallpaper(w,h,False)
                            self.background = 'Dusk'
                        else:
                            self.bg = task.result()
                        self.wall.queue_draw()
                job = self.wall_pool.submit(backgrounds.render, *request)
                job.add_done_callback(lambda job: GLib.idle_add(ready, job))
        ctx.set_source_surface(self.bg,0,0)
        ctx.paint()
        return True

    def toggle_scheme(self):
        appearance = self.settings.appearance
        appearance.set_mode('light' if appearance.effective_scheme() == 'dark' else 'dark')
        self.settings.publish()

    def online_accounts(self):
        if self.accounts and self.accounts.poll() is None:
            control('focus', 'app_id:LumenAccounts')
            return
        self.accounts = subprocess.Popen(
            [str(self.accounts_panel), '-GSBackend', 'libgnustep-wayland', '-GSTheme', THEME,
             '-GSSuppressAppIcon', 'YES'],
            env=dict(os.environ, GNUSTEP_CONFIG_FILE=str(ROOT / 'runtime.conf')))
        GLib.timeout_add(500, self.check_accounts, self.accounts)

    def check_accounts(self, process):
        if process.poll() is None:
            return True
        if process.returncode > 0:
            subprocess.Popen(['zenity', '--error', '--title=Online Accounts',
                              '--text=Could not open the Online Accounts panel.'])
        return False

    def logout(self):
        if PERSONAL and subprocess.check_output(['wlrctl', 'toplevel', 'list']).strip():
            dialog = Gtk.MessageDialog(modal=True, message_type=Gtk.MessageType.WARNING,
                                       text='End this session?')
            dialog.format_secondary_text('Open apps will close. Save your changes before logging out.')
            dialog.add_button('_Cancel', Gtk.ResponseType.CANCEL)
            dialog.set_title('Log out of LumenStep')
            dialog.add_button('Log _out', Gtk.ResponseType.ACCEPT).set_use_underline(True)
            dialog.set_default_response(Gtk.ResponseType.CANCEL)
            answer = dialog.run()
            dialog.destroy()
            if answer != Gtk.ResponseType.ACCEPT:
                return
        if self.accounts and self.accounts.poll() is None:
            self.accounts.terminate()
        self.capture.shutdown()
        self.switcher.shutdown()
        Gtk.main_quit()

    def show_menu(self, button, choices):
        self.menu=Gtk.Menu()
        self.menu.attach_to_widget(button,None)
        self.menu.connect("deactivate", lambda menu: menu.detach())
        self.menu.connect("deactivate", lambda menu: button.unset_state_flags(Gtk.StateFlags.PRELIGHT))
        for label, fn in choices:
            if label is None:
                dark = self.settings.appearance.effective_scheme() == 'dark'
                label = 'Switch to Light Mode' if dark else 'Switch to Dark Mode'
            item = Gtk.MenuItem(label=label)
            item.connect('activate',lambda _,action=fn: action())
            self.menu.append(item)
        if not INSTALLED:
            # Preview and nested sessions have no installed-app launcher.
            apps = Gtk.Menu()
            for name in PROGRAMS:
                item = Gtk.MenuItem(label=name)
                item.connect('activate', lambda _, app=name: self.open(app))
                apps.append(item)
            settings = Gtk.MenuItem(label='System Settings')
            settings.connect('activate', lambda _: self.settings.show())
            apps.append(settings)
            group = Gtk.MenuItem(label='All Apps')
            group.set_submenu(apps)
            self.menu.append(group)
        self.menu.show_all()
        self.menu.popup_at_widget(button,Gdk.Gravity.SOUTH_WEST,Gdk.Gravity.NORTH_WEST,None)

    def configure_dock(self):
        # In overlay mode labwc reveals the dock at the edge, including
        # above fullscreen clients. Never resize windows when revealing.
        if self.can_dodge and self.preferences.dodge:
            Layer.set_exclusive_zone(self.dock, -1)
            Layer.set_layer(self.dock, Layer.Layer.OVERLAY)
        else:
            Layer.set_layer(self.dock, Layer.Layer.TOP)
            Layer.auto_exclusive_zone_enable(self.dock)

    def resize_dock(self, size):
        if INSTALLED:
            return self.launcher.dock()
        for area in self.buttons.values():
            area.set_size_request(size, size + 10)
            area.queue_draw()
        self.dock.resize(1, 1)

    def draw_icon(self, area, ctx, name):
        scale = self.preferences.size / 52
        ctx.scale(scale, scale)
        if name in EXTRAS:
            key = 'org.xfce.mousepad' if name == 'Mousepad' else 'featherpad'
            pixbuf = Gtk.IconTheme.get_default().load_icon(key, 48, Gtk.IconLookupFlags.FORCE_SIZE)
            Gdk.cairo_set_source_pixbuf(ctx, pixbuf, 2, 2)
            ctx.paint()
        else:
            icon(ctx,name)
        if name in self.apps:
            ctx.set_source_rgb(1,1,1)
            ctx.arc(26,57,2.4,0,6.29)
            ctx.fill()

    def update_clock(self, width):
        narrow = 1 < width <= 1152
        self.clock.set_text(datetime.now().strftime('%-I:%M %p' if narrow else '%a  %b %-d     %-I:%M %p'))

    def tick(self):
        self.update_clock(self.panel.get_allocated_width())
        for name,proc in list(self.apps.items()):
            if proc.poll() is not None:
                del self.apps[name]
                if name in self.buttons: self.buttons[name].queue_draw()
        return True

    def open(self, name):
        ident,argv=PROGRAMS[name]
        if NATIVE and TEST and name == 'Calendar':
            argv = ['env', 'LUMEN_CALENDAR_TEST_DATE=1', *argv]
        if NATIVE and TEST and name == "Store":
            argv = ["env", "LUMEN_STORE_TEST=1", *argv]
        if NATIVE and TEST and name == "Files":
            argv = ["env", "LUMEN_FILES_TEST=1", *argv]
        if NATIVE and TEST and name == 'Controls':
            argv = ['env', 'LUMEN_TEST=1', *argv]
        if NATIVE and name in EXTRAS and not PERSONAL:
            argv = [*argv, '/tmp/Fieldwork.txt']
        if name in self.apps and self.apps[name].poll() is None:
            control('focus','app_id:'+ident)
        else:
            with (OUT / (name + '.log')).open('w') as log:
                cwd = None
                if INSTALLED and name not in EXTRAS:
                    argv = list(argv)
                    index = argv.index('bash') + 1 if 'bash' in argv else 0
                    argv[index] = os.path.abspath(argv[index])
                    cwd = Path.home()
                if PERSONAL and name in ('TextEdit', 'FeatherPad', 'Mousepad'):
                    cwd = DOCUMENTS if DOCUMENTS.is_dir() else Path.home()
                    if name == 'TextEdit':
                        argv = [os.path.abspath(argv[0]), *argv[1:]]
                        if (DOCUMENTS / 'Welcome.rtf').is_file():
                            argv.extend(['-GSFilePath', str(DOCUMENTS / 'Welcome.rtf')])
                env = None
                if INSTALLED and name not in EXTRAS:
                    env = dict(os.environ, GNUSTEP_CONFIG_FILE=str(ROOT / 'runtime.conf'))
                    if name in ('Mail', 'Contacts', 'Calendar'):
                        shared = Path(os.environ['LUMEN_RUN']) / 'online-accounts'
                        if (shared / 'accounts.sock').is_socket():
                            env.update(LUMEN_GOOGLE='1', LUMEN_GOOGLE_DIR=str(shared.resolve()))
                self.apps[name] = subprocess.Popen(argv, cwd=cwd, env=env, stdout=log, stderr=subprocess.STDOUT)
            if name in self.buttons: self.buttons[name].queue_draw()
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
                if name in MENU_APPS:
                    self.open(name)
        if self.runner.poll() is None:
            return True
        Gtk.main_quit()
        return False


desktop = Desktop()
Gtk.main()
if TEST:
    raise SystemExit(desktop.runner.wait())
