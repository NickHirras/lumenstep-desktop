# SPDX-License-Identifier: GPL-2.0-or-later
"""Use only via notes/pen-test in its disposable headless desktop."""
from io import BytesIO
import json
import math
import os
from pathlib import Path
import re
import socket
import sqlite3
import subprocess
import time

import cairo

if (os.environ.get("XDG_RUNTIME_DIR") != "/tmp/runtime" or
        os.environ.get("WLR_BACKENDS") != "headless" or os.environ.get("LUMEN_TEST_TABLET") != "1"):
    raise SystemExit("Run bash notes/pen-test instead")

device = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
device.connect("/tmp/runtime/test-touch")
log = Path("/tmp/notes.log")
database = Path("/tmp/data/lumenstep/notes/library.sqlite3")
axis_interval = .006
stroke_steps = 180


def send(kind, x, y, value=0):
    device.send(f"{kind} {value} {x/1600} {y/1000}".encode())
    time.sleep(axis_interval if kind == "axis" else .025)


def stroke(points, palm=False, hold=0):
    x, y, pressure = points[0]
    send("pen-in", x, y)
    send("axis", x, y, pressure)
    send("tip", x, y)
    if palm:
        send("down", 978, 764, 1)
        send("move", 1002, 770, 1)
    for x, y, pressure in points[1:]:
        send("axis", x, y, pressure)
    if palm:
        send("up", 1002, 770, 1)
    if hold:
        time.sleep(hold)
    send("lift", x, y)
    send("pen-out", x, y)


def saved(count):
    # Wait for the writer. Read only our disposable sample on disk, so the
    # test catches both repeated clicks and loss of pressure on serialization.
    for _ in range(100):
        if database.exists():
            with sqlite3.connect(f"file:{database}?mode=ro", uri=True) as db:
                rows = db.execute("SELECT data FROM objects").fetchall()
            if len(rows) == count:
                return [json.loads(row[0]) for row in rows]
        time.sleep(.05)
    raise AssertionError(f"Expected {count} ink objects")


def contacts(trace):
    # The fixture has one tool. Follow its target surface, never the cursor.
    event = re.compile(r"^\[\s*([\d.]+)\].*?\b((?:zwp_tablet_tool_v2|wl_surface)[#@]\d+)\.(\w+)\((.*)\)")
    groups = []
    tool = surface = None
    for line in trace:
        match = event.match(line)
        if not match:
            continue
        stamp, source, action, args = match.groups()
        if action == "proximity_in":
            tool, surface = source, args.split(",")[-1].strip()
            groups.append([])
        if source in (tool, surface):
            groups[-1].append((round(float(stamp) * 1000), source == tool, action, args))
    return groups


def ink_latency(name, events):
    # At 1x, motion and damage share surface coordinates. Ignore animations
    # outside the stroke bounds and commits that only request a callback.
    points = [tuple(map(float, args.split(","))) for _, tool, action, args in events
              if tool and action == "motion"]
    assert points, f"{name}: missing tablet motion"
    xs, ys = zip(*points)
    left, right, top, bottom = min(xs), max(xs), min(ys), max(ys)
    down = moved = pressure = attached = damaged = False
    pending, samples, frames = [], [], []
    start = lift = None
    for stamp, tool, action, args in events:
        if tool:
            if action == "down":
                down = True
            elif action == "up":
                down = False
                lift = stamp
            elif action == "motion":
                moved = True
            elif action == "pressure":
                pressure = True
            elif action == "frame":
                if down and moved and pressure:
                    if start is None:
                        start = stamp
                    pending.append(stamp)
                moved = pressure = False
        elif action == "attach":
            attached = args.startswith("wl_buffer")
        elif action in ("damage", "damage_buffer"):
            x, y, w, h = map(int, args.split(","))
            damaged |= w*h > 1 and x <= right and y <= bottom and x+w > left and y+h > top
        elif action == "commit":
            if attached and damaged and pending:
                if down:
                    frames.append(stamp)
                # libwayland's debug clock wraps at 2**32 microseconds.
                samples.extend((stamp-t) % 2**32 / 1000 for t in pending)
                pending.clear()
            attached = damaged = False

    assert start is not None and lift is not None, f"{name}: missing pressure motion or lift"
    assert frames, f"{name}: no canvas frames during motion before lift"
    assert not pending, f"{name}: {len(pending)} motions without a canvas commit"
    times = sorted(samples)
    gaps = [(b-a) % 2**32 / 1000 for a, b in zip([start] + frames, frames + [lift])]
    result = dict(count=len(samples), frames_before_lift=len(frames), samples_ms=samples,
                  p50_ms=times[math.ceil(.50*len(times))-1], p95_ms=times[math.ceil(.95*len(times))-1],
                  max_ms=times[-1], max_gap_ms=max(gaps))
    print(f"Notes {name} headless pressure motion to canvas commit: {len(samples)} samples, "
          f"{len(frames)} frames before lift, p50 {result['p50_ms']:.2f}, "
          f"p95 {result['p95_ms']:.2f}, max {times[-1]:.2f}, max frame gap {max(gaps):.2f} ms")
    # Allow batching, but never lose a quarter of the scripted stroke to
    # one stall, including time the client spent unable to dispatch input.
    limit = stroke_steps * axis_interval * 1000 / 4
    assert len(samples) > 100, f"{name}: too few pressure motions for the long stroke"
    assert max(max(gaps), times[-1]) < limit, f"{name}: canvas stalled for at least {limit:g} ms"
    return result


with log.open("w") as stream:
    app = subprocess.Popen(["/notes/start"], stderr=stream, env=dict(os.environ, WAYLAND_DEBUG="client"))
for _ in range(100):
    if ".attach(wl_buffer" in log.read_text():
        break
    assert app.poll() is None, log.read_text()[-1000:]
    time.sleep(.05)
else:
    raise AssertionError(log.read_text()[-1000:])
time.sleep(.45)

# Default 1600×1000 view. Rest a hand below a pen stroke, then select
# Highlighter, Undo and Redo using only the pen on ordinary toolbar controls.
stroke([(795 + i*3, 452 + 35*math.sin(i*math.pi/15), 7 + i//2) for i in range(stroke_steps+1)], palm=True)
pen, = saved(1)
pressure = [sample[2] for sample in pen["points"]]
assert len(pressure) > 100 and min(pressure) < .15 and max(pressure) > .9, (
    len(pressure), min(pressure), max(pressure), len(contacts(log.read_text())))
stroke([(887, 886, 45)])
stroke([(795 + i*3, 665 + 35*math.sin(i*math.pi/15),
         int(52 + 45*math.cos(i*math.pi/15))) for i in range(stroke_steps+1)])
both = saved(2)
assert sum(bool(o.get("marker")) for o in both) == 1
stroke([(1256, 886, 45)])
assert saved(1) == [pen]
stroke([(1294, 886, 45)])
assert sorted(saved(2), key=lambda o: o["id"]) == sorted(both, key=lambda o: o["id"])
trace = log.read_text().splitlines()
assert any("zwp_tablet_tool_v2" in line and ".pressure(" in line for line in trace)
assert any("wl_touch" in line and ".down(" in line for line in trace)
assert not any("wl_pointer" in line and ".button(" in line for line in trace)
pen_events, _, marker_events, *_ = contacts(trace)
report = dict(method="Headless WAYLAND_DEBUG client timestamps from each in-contact tablet frame "
              "with motion and pressure to the next buffer commit with multi-pixel damage "
              "intersecting the stroke bounds on the same surface. "
              "Batched samples share a commit, including a possible final commit after lift. "
              "Frame gaps run from first motion through lift. Nearest-rank percentiles. "
              "Excludes device, presentation and display latency.",
              pen=ink_latency("pen", pen_events), marker=ink_latency("highlighter", marker_events))
time.sleep(.15)
subprocess.run(["grim", "/out/pressure.png"], check=True)
# Equal-length periods, at opposite ends of the same stroke. Check the
# pixels too, so constant-width rendering cannot pass on saved data alone.
image = cairo.ImageSurface.create_from_png("/out/pressure.png")
pixels = image.get_data()
stride = image.get_stride()


def coverage(x):
    paper = pixels[400*stride + 760*4 + 2]
    return sum(abs(paper - pixels[y*stride + column*4 + 2])
               for y in range(400, 505) for column in range(x, x + 90))


assert coverage(1246) > coverage(796) * 1.5 > 0


# Pull the notes list closed with the pen, then tap the edge to open it.
# Check the same region of the collection list and the saved drawing. The
# drag crosses the paper boundary and must never be handed off to the pen tool.
def library_strip(surface):
    data = surface.get_data()
    pitch = surface.get_stride()
    return b''.join(data[y*pitch + 200*4:y*pitch + 370*4] for y in range(200, 420))


def capture_strip():
    time.sleep(.3)
    output = subprocess.check_output(["grim", "-"])
    return library_strip(cairo.ImageSurface.create_from_png(BytesIO(output)))


original = library_strip(image)
stroke([(714 - i*5, 524, 55) for i in range(41)])
folded = capture_strip()
assert sum(a != b for a, b in zip(original, folded)) > 1000
stroke([(176, 524, 55)])
restored = capture_strip()
assert sum(a != b for a, b in zip(original, restored)) < 100
# An ordinary tap on the expanded divider must do nothing. Both the
# touchscreen and tablet can start there without handing a drag to paper.
for kind in ("down", "up"):
    send(kind, 714, 524, 2)
assert sum(a != b for a, b in zip(original, capture_strip())) < 100
stroke([(714, 524, 55)])
assert sum(a != b for a, b in zip(original, capture_strip())) < 100
# A compositor cancellation while the pane is partly closed restores it.
send("down", 714, 524, 5)
send("move", 565, 524, 5)
time.sleep(.15)
subprocess.run(["grim", "/out/pane-touch.png"], check=True)
moving = library_strip(cairo.ImageSurface.create_from_png("/out/pane-touch.png"))
for end in (original, folded):
    assert sum(a != b for a, b in zip(end, moving)) > 1000
send("cancel", 565, 524, 5)
assert sum(a != b for a, b in zip(original, capture_strip())) < 100
send("down", 714, 524, 3)
for x in range(704, 513, -10):
    send("move", x, 524, 3)
send("up", 514, 524, 3)
assert sum(a != b for a, b in zip(original, capture_strip())) > 1000
for kind in ("down", "up"):
    send(kind, 176, 524, 4)
assert sum(a != b for a, b in zip(original, capture_strip())) < 100
assert sorted(saved(2), key=lambda o: o["id"]) == sorted(both, key=lambda o: o["id"])
# Choose Fountain Pen, Broad and Ocean on the actual ink sheet. Each
# contact with the palette must stay out of the stored pen samples.
for x, y in [(1216, 870), (985, 630), (1125, 700), (975, 750), (1252, 574)]:
    stroke([(x, y, 45)])
    time.sleep(.12)
t = [i * math.pi / 15 for i in range(stroke_steps + 1)]
stroke([(807 + i * 2.8 + 31 * math.sin(a), 554 + 36 * math.cos(a),
         int(57 + 39 * math.cos(a))) for i, a in enumerate(t)])
fountain, = [o for o in saved(3) if o.get("brush") == "fountain"]
assert fountain["width"] == 5 and fountain["color"] == "#2867D6", fountain.keys()
assert fountain["smoothing"] == 1 and len(fountain["points"][0]) == 5
report["fountain"] = ink_latency("fountain", contacts(log.read_text().splitlines())[-1])
Path("/out/latency.json").write_text(json.dumps(report, indent=2) + "\n")
# A closed stroke with an intentional pause should commit exactly one
# rectangle. Its unmodified pressure samples survive the disk write.
stroke([(837, 320, 40), (1290, 322, 60), (1288, 386, 80),
        (835, 385, 50), (837, 320, 35)], hold=.72)
rect, = [o for o in saved(4) if o["type"] == "rect"]
assert rect["sourceInk"]["brush"] == "fountain" and len(rect["sourceInk"]["points"]) >= 5
assert "sourceFrame" in rect
time.sleep(.2)
subprocess.run(["grim", "/out/fountain.png"], check=True)


def capture_tip(name):
    time.sleep(.15)
    # Include the compositor cursor so an arrow on top of the tip fails too.
    path = f"/out/{name}.png"
    subprocess.run(["grim", "-c", path], check=True)
    return cairo.ImageSurface.create_from_png(path)


def changed(surface, x, y, radius=30):
    data, reference = surface.get_data(), paper.get_data()
    pitch = surface.get_stride()
    return {(i-x, j-y) for j in range(y-radius, y+radius) for i in range(x-radius, x+radius)
            if data[(k := j*pitch + i*4):k+3] != reference[k:k+3]}


def hover(x, y, name):
    send("axis", x, y)
    return capture_tip(name)


# Use a real mouse cursor first, then cross the floating bar and return in
# a single tablet proximity. Measure against the same undisturbed artwork.
paper = cairo.ImageSurface.create_from_png("/out/fountain.png")
with subprocess.Popen(["python3", "-B", "/desktop/pointer.py"],
                      stdin=subprocess.PIPE, text=True) as pointer:
    print("1020 350", file=pointer.stdin, flush=True)
    mouse = capture_tip("mouse")
    send("pen-in", 1140, 350)
    nib = hover(1140, 350, "fountain-hover")
    toolbar = hover(887, 886, "toolbar-hover")
    returned = hover(1170, 350, "returned")
    send("pen-out", 1170, 350)
    print("1020 350", file=pointer.stdin, flush=True)
    departed = capture_tip("departed")

    arrow = changed(mouse, 1020, 350)
    assert len(arrow) > 50 and changed(departed, 1020, 350) == arrow
    assert not changed(nib, 1020, 350) and not changed(departed, 1170, 350)
    footprint = changed(nib, 1140, 350)
    assert footprint and max(max(abs(x), abs(y)) for x, y in footprint) <= 5
    assert not changed(toolbar, 1140, 350) and len(changed(toolbar, 887, 886)) > 50
    assert changed(returned, 1170, 350) == footprint
    # Only the transitions should change the tablet cursor, never every sample.
    requests = [args for _, tool, action, args in contacts(log.read_text().splitlines())[-1]
                if tool and action == "set_cursor"]
    assert ["wl_surface" in args for args in requests] == [False, True, False], requests

    # After the divider is reset the toolbar is centered at its new position.
    stroke([(904, 868, 45)])
    send("pen-in", 1140, 350)
    ring = changed(hover(1140, 350, "eraser-hover"), 1140, 350)
    send("pen-out", 1140, 350)
    assert ring and (0, 0) not in ring

    stroke([(856, 868, 45)])
    send("pen-in", 1140, 350)
    marker = changed(hover(1140, 350, "highlighter-hover"), 1140, 350)
    assert len(marker) > len(ring) > len(footprint) and (0, 0) in marker
    saved(4)

    # A light touch makes a smaller dot than the nominal width. No outer
    # ring should remain until lift. Leaving proximity reveals only the ink.
    send("axis", 1140, 350, 12)
    send("tip", 1140, 350)
    contact = changed(capture_tip("contact"), 1140, 350)
    send("lift", 1140, 350)
    lifted = changed(capture_tip("lifted"), 1140, 350)
    send("pen-out", 1140, 350)
    # The restored mouse can be at the pen's last position. Move it aside.
    print("1020 350", file=pointer.stdin, flush=True)
    ink = changed(capture_tip("ink"), 1140, 350)
assert (0, 0) in contact and contact == ink and contact < marker
assert lifted == marker
saved(5)
print("Notes tablet pressure, palm rejection, marker, undo, redo, sidebar, fountain, hold, "
      "hover footprints and cursor handoff passed")
