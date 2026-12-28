# SPDX-License-Identifier: GPL-2.0-or-later
"""Input-transparent layer for window arrangement guides."""
import math
import os
from pathlib import Path
import time

import cairo
import gi
gi.require_version('PangoCairo', '1.0')
from gi.repository import Atk, Gtk, GtkLayerShell as Layer, Pango, PangoCairo


def _reduced_motion_flag():
    if os.getenv('LUMEN_REDUCED_MOTION', '').lower() in ('yes', '1', 'true'):
        return True
    rt = os.getenv('XDG_RUNTIME_DIR')
    if rt and (Path(rt) / 'lumen-reduced-motion').exists():
        return True
    return False


def group_icon(resolver, group, size, scale, *, palette=None):
    from switcher import rounded_rect, _rgb
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, size * scale, size * scale)
    surface.set_device_scale(scale, scale)
    ctx = cairo.Context(surface)
    radius = max(6.0, size * 0.22)
    accent = _rgb(palette.get('accent_outline') or palette.get('accent') or (66, 99, 235)) if palette else (0.26, 0.39, 0.92)
    ink = _rgb(palette.get('fg_primary') or (32, 43, 67)) if palette else (0.50, 0.55, 0.65)
    dark = bool(palette and palette.get('scheme') == 'dark')
    if palette is not None:
        card = _rgb(palette.get('card_bg') or ((36, 41, 53) if dark else (255, 255, 255)))
        border = _rgb(palette.get('card_border') or ((55, 63, 82) if dark else (203, 210, 224)))
        rounded_rect(ctx, 0.5, 0.5, size - 1.0, size - 1.0, radius)
        ctx.set_source_rgba(*card, 0.96 if dark else 0.98)
        ctx.fill_preserve()
        ctx.set_source_rgba(*border, 0.90)
        ctx.set_line_width(1.0)
        ctx.stroke()
    inset = 2.0 if palette is not None else 0.0
    inner = max(1.0, size - 2.0 * inset)
    cell_r = max(3.5, size / 10.0)
    for member in group:
        mx, my, mw, mh = member['cell']
        x = inset + mx * inner / 1000.0
        y = inset + my * inner / 1000.0
        w = mw * inner / 1000.0
        h = mh * inner / 1000.0
        pad = 1.5
        cw, ch = max(2.0, w - 2.0 * pad), max(2.0, h - 2.0 * pad)
        rounded_rect(ctx, x + pad, y + pad, cw, ch, cell_r)
        if palette is not None:
            ctx.set_source_rgba(*ink, 0.09 if dark else 0.06)
            ctx.fill_preserve()
            ctx.set_source_rgba(*accent, 0.34 if dark else 0.24)
            ctx.set_line_width(0.8)
            ctx.stroke()
        else:
            ctx.set_source_rgba(.5, .55, .65, .34)
            ctx.fill()
        side = max(1, int(min(cw, ch) - 4))
        app = member['app']
        icon = resolver.icon_surface(app, resolver.display_name(app, ''), side, scale)
        ctx.set_source_surface(icon, round(x + (w - side) / 2.0), round(y + (h - side) / 2.0))
        ctx.paint()
    # Accent split cue on shared internal boundaries so ratios like 60/40 read crisply.
    ctx.set_source_rgba(*accent, 0.78 if dark else 0.70)
    ctx.set_line_width(max(1.2, size / 28.0))
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    v_cuts = set()
    h_cuts = set()
    for member in group:
        mx, my, mw, mh = member['cell']
        if mx > 0:
            v_cuts.add(mx)
        if my > 0:
            h_cuts.add(my)
    for vx in v_cuts:
        px = round(inset + vx * inner / 1000.0)
        ctx.move_to(px, inset + 3.0)
        ctx.line_to(px, inset + inner - 3.0)
        ctx.stroke()
    for hy in h_cuts:
        py = round(inset + hy * inner / 1000.0)
        ctx.move_to(inset + 3.0, py)
        ctx.line_to(inset + inner - 3.0, py)
        ctx.stroke()
    return surface


def spring(position, velocity, target, seconds, rate):
    delta = position - target
    c = velocity + rate * delta
    decay = math.exp(-rate * seconds)
    return target + (delta + c * seconds) * decay, (velocity - rate*c*seconds) * decay


class PaletteAccessible(Gtk.WindowAccessible):
    def do_ref_state_set(self):
        states = Gtk.WindowAccessible.do_ref_state_set(self)
        if getattr(self.get_widget(), 'navigating', False):
            states.add_state(Atk.StateType.ACTIVE)
        return states


class PaletteWindow(Gtk.Window):
    navigating = False


PaletteWindow.set_accessible_type(PaletteAccessible)


class CellAccessible(Gtk.ButtonAccessible):
    def do_ref_state_set(self):
        states = Gtk.ButtonAccessible.do_ref_state_set(self)
        if getattr(self.get_widget(), 'selected', False):
            states.add_state(Atk.StateType.FOCUSED)
        return states


class CellButton(Gtk.Button):
    selected = False


CellButton.set_accessible_type(CellAccessible)


class Arrangements:
    def __init__(self, switcher, surface):
        self.switcher = switcher
        self.window = surface('arrange', Layer.Layer.OVERLAY,
                              [Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT])
        Layer.set_keyboard_mode(self.window, Layer.KeyboardMode.NONE)
        Layer.set_exclusive_zone(self.window, -1)
        self.window.set_app_paintable(True)
        self.window.set_title('Arrange Windows')
        # The layer surface is created on map. Set the GDK input region
        # then as well, otherwise the first commit can reset it to full.
        for signal in ('realize', 'map'):
            self.window.connect(signal, self.click_through)
        self.fixed = Gtk.Fixed()
        self.window.add(self.fixed)
        self.fixed.connect_after('draw', self.draw)
        self.buttons = []
        self.message = self.target = self.frame = None
        self.tick = self.closing = self.signature = self.settling = None
        self.status = Gtk.Label()
        self.status.get_accessible().set_role(Atk.Role.STATUSBAR)
        self.status.set_opacity(0)
        self.fixed.put(self.status, 0, 0)

    @staticmethod
    def click_through(window):
        empty = cairo.Region()
        window.input_shape_combine_region(empty)
        window.get_window().input_shape_combine_region(empty, 0, 0)

    def update(self, msg):
        now = time.monotonic()
        if not msg.get('output'):
            if self.message and self.animate:
                self.closing = now
                if msg.get('commit') and self.frame:
                    # Keep the last visible outline across a follow-up offer.
                    # The actual frame has already moved in the compositor.
                    self.settling = (now, self.frame, self.target)
                    self.frame = self.target = None
                self.start()
            else:
                self.hide()
            return
        monitor, _ = self.switcher._resolve_monitor(msg['output'])
        if not self.message or self.message['output'] != msg['output']:
            self.hide()
            if monitor:
                Layer.set_monitor(self.window, monitor)
            self.opened = now
        elif not self.message['panel'][2] and msg['panel'][2]:
            self.opened = now
        self.closing = None
        self.message = msg
        self.animate = (Gtk.Settings.get_default().get_property('gtk-enable-animations')
                        and not _reduced_motion_flag())
        choices, selected = msg['choices'], msg['selected']
        choice = choices[selected] if selected >= 0 else None
        self.status_text = msg['status'] or ('Choose a window for this space' if msg['offer'] else 'Arrange Windows')
        if choice and not msg['status']:
            self.status_text = self.name(choice)
        if msg['offer'] and any(not c['hit'][2] for c in choices):
            self.status_text += f"  {max(1, selected+1)} / {len(choices)}"
        self.status.get_accessible().set_name(self.status_text)
        self.status.get_accessible().emit('visible-data-changed')
        target = choice['frame'] if choice and not choice['error'] and not msg['offer'] else None
        if target or not self.animate:
            self.settling = None
        if target != self.target:
            if not self.frame or not target or not self.animate:
                self.frame = target
                self.velocity = [0.] * 4
            self.target = target
            self.updated = now
            self.end = now + msg['settle']/1000
        self.window.navigating = bool(msg['keyboard'])
        self.accessible_choices(choices, selected if self.window.navigating else -1)
        self.window.show_all()
        self.fixed.queue_draw()
        if self.animate:
            self.start()

    @staticmethod
    def name(choice):
        name = choice['name'] or choice.get('app') or 'Window'
        return f"{name}, unavailable, {choice['error']}" if choice['error'] else name

    def accessible_choices(self, choices, selected):
        # The seat stays with the owner. Expose virtual focus and actions
        # independently of the transparent layer's pointer input region.
        if self.signature != choices:
            for _, button in self.buttons:
                button.destroy()
            self.signature = choices
            self.buttons = []
            for i, choice in enumerate(choices):
                x, y, width, height = choice['hit']
                if not width:
                    continue
                button = CellButton()
                button.get_accessible().set_name(self.name(choice))
                button.set_sensitive(not choice['error'])
                button.set_size_request(width, height)
                button.set_opacity(0)
                button.connect('clicked', self.choose, i)
                self.fixed.put(button, x, y)
                self.buttons.append((i, button))
        for i, button in self.buttons:
            if getattr(button, 'selected', False) != (i == selected):
                button.selected = i == selected
                button.get_accessible().notify_state_change(Atk.StateType.FOCUSED, button.selected)

    def choose(self, button, index):
        if self.message and not self.closing:
            self.switcher.send_command(f"tile_choose {self.message['generation']} {index}")

    def hide(self):
        self.window.navigating = False
        self.window.hide()
        self.message = self.frame = self.target = self.closing = self.settling = None

    def start(self):
        if self.tick is None:
            self.tick = self.fixed.add_tick_callback(self.advance)

    def advance(self, widget, clock):
        now = time.monotonic()
        msg = self.message
        if self.settling and (now-self.settling[0])*1000 >= msg['reorder']:
            self.settling = None
        if not self.settling and msg and self.closing and (now - self.closing)*1000 >= msg['dismiss']:
            self.hide()
        if self.message and self.frame and self.frame != self.target:
            pairs = [spring(x, v, t, now-self.updated, msg['spring'])
                     for x, v, t in zip(self.frame, self.velocity, self.target)]
            self.frame, self.velocity = map(list, zip(*pairs))
            self.updated = now
            if now >= self.end:
                self.frame, self.velocity = self.target, [0.] * 4
        self.fixed.queue_draw()
        if self.message and (self.closing or self.settling or self.frame != self.target
                             or (now-self.opened)*1000 < msg['popover']):
            return True
        self.tick = None
        return False

    def draw(self, widget, ctx):
        from switcher import rounded_rect, _rgb
        msg = self.message
        if not msg:
            return
        pal, font = self.switcher._current_appearance()
        accent = _rgb(pal['accent'])
        ink = _rgb(pal['fg_primary'])
        dark = pal['scheme'] == 'dark'
        now = time.monotonic()
        opacity = max(0, 1-(now-self.closing)*1000/msg['dismiss']) if self.closing else 1
        outline, alpha = self.frame, opacity
        if self.settling:
            start, old, target = self.settling
            remaining = max(0, msg['reorder'] - (now-start)*1000)
            alpha = min(1, remaining/msg['dismiss'])
            outline = [b+(a-b)*(remaining/msg['reorder'])**3 for a, b in zip(old, target)]
        if outline:
            x, y, w, h = outline
            ctx.rectangle(x+1, y+1, w-2, h-2)
            ctx.set_source_rgba(*accent, msg['wash'][dark]*alpha)
            ctx.fill_preserve()
            ctx.set_line_width(2)
            ctx.set_source_rgba(*accent, alpha)
            ctx.stroke()
            drag_badge = msg.get('drag_badge')
            if drag_badge and w >= 120 and h >= 72:
                bl = PangoCairo.create_layout(ctx)
                bl.set_font_description(Pango.FontDescription(f'{font} SemiBold 13px'))
                bl.set_ellipsize(Pango.EllipsizeMode.END)
                bl.set_width(int(max(60, w - 56) * Pango.SCALE))
                bl.set_text(str(drag_badge), -1)
                _, bext = bl.get_pixel_extents()
                pw = min(w - 24, max(120, bext.width + 32))
                ph = max(34, bext.height + 16)
                px = x + (w - pw) / 2.0
                py = y + (h - ph) / 2.0
                for i in range(6, 0, -1):
                    rounded_rect(ctx, px - i, py - i + 3, pw + 2 * i, ph + 2 * i, 12 + i)
                    ctx.set_source_rgba(0, 0, 0, 0.03 * (1 - i / 7) * alpha)
                    ctx.fill()
                rounded_rect(ctx, px, py, pw, ph, 12)
                ctx.set_source_rgba(*_rgb(pal['card_bg']), 0.96 * alpha)
                ctx.fill_preserve()
                ctx.set_source_rgba(*accent, 0.88 * alpha)
                ctx.set_line_width(1.5)
                ctx.stroke()
                ctx.set_source_rgba(*ink, alpha)
                ctx.move_to(px + (pw - bext.width) / 2.0 - bext.x,
                            py + (ph - bext.height) / 2.0 - bext.y)
                PangoCairo.show_layout(ctx, bl)
        x, y, w, h = msg['panel']
        if not w:
            notice = msg.get('notice')
            if notice and not outline:
                alloc_w = max(360, widget.get_allocated_width())
                nl = PangoCairo.create_layout(ctx)
                nl.set_font_description(Pango.FontDescription(f'{font} SemiBold 13px'))
                nl.set_ellipsize(Pango.EllipsizeMode.END)
                nl.set_width(int(min(328, alloc_w - 64) * Pango.SCALE))
                nl.set_alignment(Pango.Alignment.CENTER)
                nl.set_text(str(notice), -1)
                _, next_ext = nl.get_pixel_extents()
                pw = min(360, max(160, next_ext.width + 36))
                ph = max(38, next_ext.height + 18)
                px = (alloc_w - pw) / 2.0
                py = 52.0
                for i in range(8, 0, -1):
                    rounded_rect(ctx, px - i, py - i + 3, pw + 2 * i, ph + 2 * i, 12 + i)
                    ctx.set_source_rgba(0, 0, 0, 0.025 * (1 - i / 9) * opacity)
                    ctx.fill()
                rounded_rect(ctx, px, py, pw, ph, 12)
                ctx.set_source_rgba(*_rgb(pal['card_bg']), 0.97 * opacity)
                ctx.fill_preserve()
                ctx.set_source_rgba(*ink, 0.18 * opacity)
                ctx.set_line_width(1)
                ctx.stroke()
                ctx.set_source_rgba(*ink, opacity)
                ctx.move_to(px + (pw - next_ext.width) / 2.0 - next_ext.x,
                            py + (ph - next_ext.height) / 2.0 - next_ext.y)
                PangoCairo.show_layout(ctx, nl)
            return
        radius = msg['radius']
        ctx.push_group()
        if self.animate:
            ctx.translate(0, -radius * max(0, 1-(now-self.opened)*1000/msg['popover'])**3)
        for i in range(14, 0, -1):
            rounded_rect(ctx, x-i, y-i+4, w+2*i, h+2*i, radius+i)
            ctx.set_source_rgba(0, 0, 0, .024 * (1-i/16))
            ctx.fill()
        rounded_rect(ctx, x, y, w, h, radius)
        ctx.set_source_rgba(*_rgb(pal['card_bg']), .99)
        ctx.fill_preserve()
        ctx.set_source_rgba(*ink, .16)
        ctx.set_line_width(1)
        ctx.stroke()
        for i, choice in enumerate(msg['choices']):
            a, b, cw, ch = choice['hit']
            if not cw:
                continue
            active = i == msg['selected'] and not choice['error']
            rounded_rect(ctx, a+1, b+1, cw-2, ch-2, radius/2)
            ctx.set_source_rgba(*(accent if active else ink), 1 if active else .05 if choice['error'] else .13)
            ctx.fill_preserve()
            ctx.set_source_rgba(*ink, .18)
            ctx.stroke()
            if active:
                rounded_rect(ctx, a-1, b-1, cw+2, ch+2, radius/2+2)
                ctx.set_line_width(2)
                ctx.set_source_rgb(*accent)
                ctx.stroke()
                ctx.set_line_width(1)
            cx, cy = a + cw/2, b + ch/2
            if msg['offer']:
                icon = self.switcher.resolver.icon_surface(choice['app'], self.name(choice), 44,
                                                          self.window.get_scale_factor())
                ctx.set_source_surface(icon, cx-22, cy-22)
                ctx.paint()
            elif active:
                ctx.arc(cx, cy, 4, 0, math.tau)
                ctx.set_source_rgb(1, 1, 1)
                ctx.fill()
            elif choice['error']:
                ctx.move_to(cx-4, cy+4)
                ctx.line_to(cx+4, cy-4)
                ctx.set_source_rgba(*ink, .4)
                ctx.stroke()
        text = PangoCairo.create_layout(ctx)
        text.set_font_description(Pango.FontDescription(f'{font} SemiBold 14px'))
        text.set_ellipsize(Pango.EllipsizeMode.END)
        text.set_width((w-24)*Pango.SCALE)
        text.set_alignment(Pango.Alignment.CENTER)
        text.set_text(self.status_text, -1)
        ctx.set_source_rgb(*ink)
        ctx.move_to(x+12, y+h-22-text.get_pixel_size()[1]/2)
        PangoCairo.show_layout(ctx, text)
        ctx.pop_group_to_source()
        ctx.paint_with_alpha(opacity)
