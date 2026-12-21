# SPDX-License-Identifier: GPL-2.0-or-later
import sys
if sys.argv[1] == 'qt':
    from PyQt6.QtWidgets import QApplication, QWidget
    from PyQt6.QtCore import QTimer
    app = QApplication([])
    w = QWidget()
    def report():
        c = app.palette().window().color()
        w.setWindowTitle(f'Qt {app.styleHints().colorScheme().name} {c.name()}')
    timer = QTimer()
    timer.timeout.connect(report)
    timer.start(200)
    w.show()
    sys.exit(app.exec())
import gi
adw = sys.argv[1] == 'adw'
version = '3.0' if sys.argv[1] == 'gtk' else '4.0'
gi.require_version('Gtk', version)
from gi.repository import Gtk, GLib
if adw:
    gi.require_version('Adw','1')
    from gi.repository import Adw
    Adw.init()
    w = Adw.Window()
    tv = Adw.ToolbarView()
    hb = Adw.HeaderBar()
    tv.add_top_bar(hb)
    tv.set_content(Gtk.Label(label='Adw'))
    w.set_content(tv)
else:
    w = Gtk.Window()
if version == '3.0':
    import cairo
    widgets = (Gtk.TreeView(), Gtk.Button(label='Add'))
    hb = Gtk.HeaderBar(show_close_button=True)
    w.set_titlebar(hb)
    box = Gtk.Box()
    w.add(box)
    for widget in widgets:
        box.add(widget)
    w.show_all()
elif not adw:
    hb = Gtk.HeaderBar()
    w.set_titlebar(hb)


def background(widget):
    c = widget.get_style_context().get_background_color(Gtk.StateFlags.NORMAL)
    return '#%02x%02x%02x' % tuple(round(v*255) for v in (c.red, c.green, c.blue))


def gtk3_controls_info(container):
    buttons = {}
    def visit(child):
        ctx = child.get_style_context()
        if isinstance(child, Gtk.Button) and ctx.has_class('titlebutton'):
            for kind in ('close', 'minimize', 'maximize'):
                if ctx.has_class(kind):
                    buttons[kind] = child
        elif isinstance(child, Gtk.Container):
            child.forall(visit)
    container.forall(visit)
    close = buttons.get('close')
    if not close:
        return ''
    alloc = close.get_allocation()
    ctx = close.get_style_context()
    margin = ctx.get_margin(Gtk.StateFlags.NORMAL)
    bw = max(1, alloc.width - margin.left - margin.right)
    bh = max(1, alloc.height - margin.top - margin.bottom)
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, bw, bh)
    cr = cairo.Context(surface)
    ctx.save()
    ctx.set_state(Gtk.StateFlags.NORMAL)
    Gtk.render_background(ctx, cr, 0, 0, bw, bh)
    ctx.restore()
    surface.flush()
    data = surface.get_data()
    stride = surface.get_stride()
    cx, cy = bw // 2, bh // 2
    ci = cy * stride + cx * 4
    color = '#%02x%02x%02x' % (data[ci + 2], data[ci + 1], data[ci])
    minimize, maximize = buttons.get('minimize'), buttons.get('maximize')
    if not minimize or not maximize:
        return ''
    left, right = minimize.get_allocation(), maximize.get_allocation()
    if left.x + left.width <= right.x and right.x + right.width < alloc.x and min(bw, bh) >= 30:
        return f'{color} split'
    return 'overlap'


def gtk4_controls_info(header):
    buttons = {}
    def visit(widget):
        classes = widget.get_css_classes()
        if widget.get_css_name() == 'button':
            for kind in ('close', 'minimize', 'maximize'):
                if kind in classes:
                    buttons[kind] = widget
        child = widget.get_first_child()
        while child:
            visit(child)
            child = child.get_next_sibling()
    visit(header)
    close = buttons.get('close')
    minimize = buttons.get('minimize')
    if not close or not minimize:
        return ''
    img = close.get_first_child()
    ok1, r1 = close.compute_bounds(header)
    ok2, r2 = minimize.compute_bounds(header)
    if not (ok1 and ok2 and img and r1.get_width() > 0):
        return ''
    maximize = buttons.get('maximize')
    if not maximize:
        return ''
    ok3, r3 = maximize.compute_bounds(header)
    if (ok3 and r2.get_x()+r2.get_width() <= r3.get_x() and r3.get_x()+r3.get_width() < r1.get_x()
            and min(r1.get_width(), r1.get_height()) >= 30):
        return 'split'
    return 'overlap'


def adw_controls_info(window, header):
    icon_theme = Gtk.IconTheme.get_for_display(window.get_display())
    for kind in ('minimize', 'maximize', 'restore', 'close'):
        paintable = icon_theme.lookup_icon(
            f'window-{kind}-symbolic', None, 16, 1,
            Gtk.TextDirection.NONE, Gtk.IconLookupFlags.NONE,
        )
        gfile = paintable.get_file() if paintable else None
        uri = gfile.get_uri() if gfile else ''
        if f'/lumen-config/icons/LumenStep/symbolic/ui/window-{kind}-symbolic.svg' not in uri:
            return 'stock-icons'
    found = set()
    def visit(widget):
        if widget.get_css_name() == 'button':
            for kind in ('close', 'minimize', 'maximize'):
                if kind in widget.get_css_classes() and widget.get_width() > 0:
                    found.add(kind)
        child = widget.get_first_child()
        while child:
            visit(child)
            child = child.get_next_sibling()
    visit(header)
    return 'lumen-icons' if found == {'close', 'minimize', 'maximize'} else ''


def report():
    if adw:
        controls = adw_controls_info(w, hb)
        w.set_title(f'Adw {Adw.StyleManager.get_default().get_dark()} {controls}'.strip())
    else:
        settings = Gtk.Settings.get_default()
        theme = settings.get_property('gtk-theme-name')
        layout = settings.get_property('gtk-decoration-layout')
        colors = ' '.join(map(background, widgets)) if version == '3.0' else ''
        controls = gtk3_controls_info(hb) if version == '3.0' else gtk4_controls_info(hb)
        w.set_title(f'GTK{version[0]} {theme} {layout} {colors} {controls}'.strip())
    return True
GLib.timeout_add(250,report)
w.present()
GLib.MainLoop().run()
