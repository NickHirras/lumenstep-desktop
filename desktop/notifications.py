# SPDX-License-Identifier: GPL-2.0-or-later
"""Private, per-login history. No DBus broadcast or sender-controlled actions."""
import json
import os
from pathlib import Path
import socket
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache


@lru_cache(maxsize=2)
def bell(marked):
    """Use the same silhouette and contrasting gap on both panels."""
    import cairo
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 40, 40)
    surface.set_device_scale(2, 2)
    cr = cairo.Context(surface)
    cr.set_line_width(1.6)
    cr.set_source_rgb(1, 1, 1)
    cr.move_to(3, 15)
    cr.curve_to(7, 12, 2, 3, 10, 3)
    cr.curve_to(18, 3, 13, 12, 17, 15)
    cr.close_path()
    if marked:
        cr.fill_preserve()
    cr.stroke()
    cr.arc(10, 16, 2, 0, 3.142)
    cr.fill()
    if marked:
        cr.arc(16, 4, 4.5, 0, 6.284)
        cr.set_operator(cairo.OPERATOR_CLEAR)
        cr.fill()
        cr.set_operator(cairo.OPERATOR_OVER)
        cr.arc(16, 4, 3, 0, 6.284)
        cr.set_source_rgb(.34, .78, 1)
        cr.fill()
    return surface


def inboxes(runtime):
    """Runs off the shell thread. Request only the newest page of enabled inboxes."""
    def read(**command):
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(45)
            client.connect(str(runtime / "library.sock"))
            client.sendall(json.dumps(dict(service="mail", **command)).encode() + b"\n")
            with client.makefile("rb") as stream:
                return json.loads(stream.readline(4 << 20))
    result = {}
    for item in read(op="sources")["sources"]:
        if item.get("kind") == "inbox":
            key = item["source"]
            try:
                rows = read(op="list", source=key, limit=50, offset=0, q="", refresh=True)["rows"]
            except (OSError, ValueError, KeyError):
                rows = None  # Keep the previous cursor on a transient failure.
            result[key] = (item["account"], rows)
    return result


class History:
    def __init__(self):
        self.entries = {}
        self.cursors = {}
        self.accounts = {}
        self.cooldown = {}
        self.next_cue = 0
        self.quiet = False

    def update(self, pages, now, suppress=False):
        arrivals = False
        for source, account in self.accounts.items():
            if source in pages and pages[source][0] == account:
                continue
            self.cursors.pop(source, None)
            self.entries = {k: v for k, v in self.entries.items() if k[0] != source}
        self.accounts = {source: page[0] for source, page in pages.items()}
        for source, (account, rows) in pages.items():
            if rows is None:
                continue
            ids = [r["id"] for r in rows]
            previous = self.cursors.get(source)
            self.cursors[source] = set(ids)
            if previous is None:
                continue  # Login, newly enabled account or shell restart.
            # Only take the prefix above a known message. Older rows can
            # surface after a delete. A new UID validity also needs a baseline.
            end = next((i for i, mid in enumerate(ids) if mid in previous), None)
            if end is None and previous:
                continue
            for row in reversed(rows[:end]):
                key = source, row["id"]
                if row.get("unread") and key not in self.entries:
                    self.entries[key] = dict(account=account, title=row["title"][:240],
                                             sender=row.get("subtitle", "")[:200], seen=False,
                                             when=time.strftime("%H:%M"), group=(source, row.get("thread")))
                    arrivals = True
        while len(self.entries) > 200:
            del self.entries[next((k for k, v in self.entries.items() if v["seen"]), next(iter(self.entries)))]
        if not arrivals:
            return False
        if self.cooldown.get("Mail", 0) > now:
            self.cooldown["Mail"] = now + 120
            return False
        if self.quiet or suppress or now < self.next_cue:
            return False
        self.cooldown["Mail"] = now + 120
        self.next_cue = now + 30
        return True

    def groups(self):
        grouped = {}
        for key, entry in reversed(self.entries.items()):
            grouped.setdefault(entry["group"], []).append(key)
        return sorted(grouped.values(), key=lambda keys: not self.new(keys))

    def new(self, keys):
        return any(not self.entries[k]["seen"] for k in keys if k in self.entries)

    def mark(self, keys, dismiss=False):
        for key in keys:
            if key in self.entries:
                if dismiss:
                    del self.entries[key]
                else:
                    self.entries[key]["seen"] = True


class Notifications:
    def __init__(self, desktop, runtime, enabled):
        self.desktop = desktop
        self.runtime = Path(runtime)
        self.enabled = enabled
        self.history = History()
        self.pending = self.window = None
        self.pool = ThreadPoolExecutor(max_workers=1)
        self.next_check = self.until = 0
        self.revision = None
        self.label = "Notifications"
        self.marked = False
        self.alpha = 0

    def attach(self, view, bar):
        from gi.repository import Gtk
        view.bell = Gtk.Button()
        view.bell.set_size_request(32, 32)
        view.bell.set_name("notifications")
        view.bell.connect("clicked", lambda *_: self.toggle(view.monitor))
        bar.pack_end(view.bell, False, False, 0)
        self.paint(view)
        view.commands.connect_after("draw", self.draw_cue, view)

    def paint(self, view):
        from gi.repository import Gtk
        view.bell.set_image(Gtk.Image.new_from_surface(bell(self.marked)))
        view.bell.set_tooltip_text(self.label)
        view.bell.get_accessible().set_name(self.label)
        view.commands.queue_draw()

    def draw_cue(self, box, cr, view):
        if not self.cue(view):
            return
        start = max((c.get_allocation().x - box.get_allocation().x + c.get_allocated_width() for c in box.get_children()), default=0)
        width = box.get_allocated_width()
        if width - start >= 160:
            cr.set_source_rgba(1, 1, 1, .12 * self.alpha)
            cr.rectangle(width-158, 5, 150, 26)
            cr.fill()
            cr.set_source_rgba(1, 1, 1, self.alpha)
            cr.set_font_size(13)
            cr.move_to(width - 149, 23)
            cr.show_text("Mail · New message")

    def fade(self):
        from gi.repository import Gtk, GLib
        left = self.until - time.monotonic()
        motion = (not os.getenv("LUMEN_REDUCED_MOTION") and
                  Gtk.Settings.get_default().get_property("gtk-enable-animations"))
        if left <= 0:
            self.alpha = 0
        elif motion and left > 6.12:
            self.alpha = 1 - min(1, (left-6.12)/.14)**3
        elif motion and left < .12:
            self.alpha = 1 - (1-left/.12)**2
        else:
            self.alpha = 1
        for view in self.desktop.views.values():
            view.commands.queue_draw()
        if self.desktop.layers:
            self.desktop.layers.panel.refresh()
        if left > 0:
            delay = left if not motion else left-.12 if .12 < left <= 6.12 else .016
            GLib.timeout_add(max(1, int(delay*1000)), self.fade)

    def cue(self, view=None):
        return (self.until > time.monotonic() and not self.window and
                (not view or view.monitor == self.output))

    def tick(self):
        from gi.repository import Gdk
        now = time.monotonic()
        d = self.desktop
        trigger = self.runtime / "out/show-notifications"
        if trigger.exists():
            trigger.unlink(missing_ok=True)
            self.toggle()
        if d.capture.state != 'idle':
            if self.window:
                self.window.destroy()
            if self.until:
                self.until = now
        repaint = False
        if self.until and self.until <= now:
            self.until = 0
            repaint = True
        if self.pending and self.pending.done():
            result, self.pending = self.pending, None
            if not result.exception():
                active = d.global_menu.current
                suppress = (self.window or d.capture.state != 'idle' or (active and active[1] == "Mail")
                            or (d.layers and d.layers.panel.popup) or (d.menu and d.menu.get_visible()))
                previous = self.history.accounts
                if self.history.update(result.result(), now, suppress):
                    self.output = Gdk.Display.get_default().get_monitor(0)
                    self.until = now + 6.26
                    self.fade()
                # A frozen view must not retain private text for a withdrawn account.
                if self.window and previous.items() - self.history.accounts.items():
                    self.window.destroy()
                repaint = True
        try:
            revision = (self.runtime / "library.changed").stat().st_mtime_ns
        except OSError:
            revision = None
        if self.enabled and not self.pending and (now >= self.next_check or
                                                  (revision != self.revision and now >= self.next_check-55)):
            self.revision = revision
            self.pending = self.pool.submit(inboxes, self.runtime)
            self.next_check = now + 60
        if repaint:
            self.refresh()

    def refresh(self):
        count = sum(self.history.new(keys) for keys in self.history.groups())
        self.marked = bool(count)
        self.label = f"Notifications, {count} new " + ("group" if count == 1 else "groups")
        for view in self.desktop.views.values():
            self.paint(view)

    def toggle(self, monitor=None):
        from gi.repository import Gtk, GtkLayerShell as Layer, Gdk
        if self.window:
            self.window.destroy()
            return
        if self.desktop.capture.state != 'idle':
            return
        self.until = 0
        self.refresh()
        win = self.window = Gtk.Window()
        win.set_title("Notifications")
        win.set_name("notifications-history")
        Layer.init_for_window(win)
        Layer.set_namespace(win, "lumenstep-notifications")
        Layer.set_layer(win, Layer.Layer.OVERLAY)
        Layer.set_keyboard_mode(win, Layer.KeyboardMode.EXCLUSIVE)
        monitor = monitor or Gdk.Display.get_default().get_monitor(0)
        Layer.set_monitor(win, monitor)
        for edge in (Layer.Edge.TOP, Layer.Edge.RIGHT):
            Layer.set_anchor(win, edge, True)
            Layer.set_margin(win, edge, 8)
        area = monitor.get_geometry()
        win.set_size_request(min(400, area.width - 16), min(480, area.height - 140))
        win.connect("destroy", lambda *_: setattr(self, "window", None))
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=12)
        win.add(box)
        top = Gtk.Box(spacing=6)
        box.pack_start(top, False, False, 0)
        quiet = Gtk.CheckButton(label="Do Not Disturb", active=self.history.quiet)
        quiet.connect("toggled", lambda b: setattr(self.history, "quiet", b.get_active()))
        top.pack_start(quiet, True, True, 0)
        def button(parent, title, fn):
            b = Gtk.Button(label=title)
            b.connect("clicked", lambda *_: fn())
            parent.pack_start(b, False, False, 0)
        button(top, "Show new activity", lambda: populate())
        button(top, "Close", win.destroy)
        search = Gtk.SearchEntry(placeholder_text="Search notifications")
        box.pack_start(search, False, False, 0)
        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        box.pack_start(scroll, True, True, 0)
        listing = Gtk.ListBox()
        scroll.add(listing)
        bottom = Gtk.Box(spacing=6)
        box.pack_start(bottom, False, False, 0)
        snapshot = []
        def section(row, before):
            if not before or before.fresh != row.fresh:
                row.set_header(Gtk.Label(label="New" if row.fresh else "Earlier", xalign=0, margin=6))
            else:
                row.set_header(None)
        listing.set_header_func(section)
        def mark(keys, dismiss=False):
            self.history.mark(keys, dismiss)
            self.refresh()
            populate()
        button(bottom, "Mark all seen", lambda: mark(snapshot))
        button(bottom, "Clear earlier", lambda: mark([k for k in snapshot if not self.history.new([k])], True))
        def populate(*_):
            for child in listing.get_children():
                child.destroy()
            snapshot.clear()
            for keys in self.history.groups():
                entry = self.history.entries[keys[0]]
                if not any(search.get_text().casefold() in " ".join(
                        self.history.entries[key][k] for k in ("account", "title", "sender")).casefold()
                           for key in keys):
                    continue
                snapshot.extend(keys)
                row = Gtk.ListBoxRow()
                row.keys = keys
                row.fresh = self.history.new(keys)
                label = entry["title"] if entry["group"][1] or len(keys) == 1 else "Mail"
                line = ("●  " if self.history.new(keys) else "") + label
                if len(keys) > 1:
                    line += f" · {len(keys)} messages"
                row.summary = f"{line}\nMail · {entry['account']} · {entry['when']}"
                row.details = "\n".join(self.history.entries[k]["sender"]+" · "+self.history.entries[k]["title"] for k in keys)
                row.add(Gtk.Label(label=row.summary, xalign=0, wrap=True, max_width_chars=36, margin=8))
                listing.add(row)
            listing.show_all()
        def activate(_, row):
            if row.keys[0] in self.history.entries:
                self.history.mark(row.keys)
                self.refresh()
                win.destroy()
                # Only opaque identities cross the private session boundary.
                # Opening a group leaves server read flags untouched.
                with tempfile.NamedTemporaryFile(dir=self.runtime, delete=False) as tmp:
                    tmp.write(json.dumps(row.keys[0]).encode())
                Path(tmp.name).replace(self.runtime / "mail.open")
                self.desktop.open("Mail")
        def key(_, event):
            row = listing.get_selected_row()
            if event.keyval == Gdk.KEY_Escape:
                win.destroy()
            elif event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter) and (listing.is_focus() or
                    search.has_focus() or isinstance(win.get_focus(), Gtk.ListBoxRow)):
                if row or listing.get_row_at_index(0):
                    activate(listing, row or listing.get_row_at_index(0))
            elif row and row.has_focus() and event.keyval == Gdk.KEY_Delete:
                mark(row.keys, True)
                listing.grab_focus()
            elif row and row.has_focus() and event.keyval in (Gdk.KEY_Left, Gdk.KEY_Right):
                expand = event.keyval == Gdk.KEY_Right
                row.get_child().set_text(row.summary + ("\n"+row.details if expand else ""))
                if expand:
                    self.history.mark(row.keys)
                    self.refresh()
            else:
                return False
            return True
        listing.connect("row-activated", activate)
        listing.set_placeholder(Gtk.Label(label="No notifications"))
        search.connect("search-changed", populate)
        win.connect("key-press-event", key)
        populate()
        win.show_all()
        first = listing.get_row_at_index(0)
        if first:
            listing.select_row(first)
        (first or search).grab_focus()
