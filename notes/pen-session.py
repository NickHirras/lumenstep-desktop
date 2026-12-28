# SPDX-License-Identifier: GPL-2.0-or-later
"""Use only via notes/pen-test in its disposable headless desktop."""
from io import BytesIO
import json
import math
import os
from pathlib import Path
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


def send(kind, x, y, value=0):
    device.send(f"{kind} {value} {x/1600} {y/1000}".encode())
    time.sleep(.006 if kind == "axis" else .025)


def stroke(points, palm=False):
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
stroke([(795 + i*3, 452 + 35*math.sin(i*math.pi/15), 7 + i//2) for i in range(181)], palm=True)
pen, = saved(1)
pressure = [sample[2] for sample in pen["points"]]
assert len(pressure) > 100 and min(pressure) < .15 and max(pressure) > .9
stroke([(887, 886, 45)])
stroke([(795 + i*3, 665 + 35*math.sin(i*math.pi/15),
         int(52 + 45*math.cos(i*math.pi/15))) for i in range(181)])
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
time.sleep(.15)
subprocess.run(["grim", "/out/pressure.png"], check=True)
# Equal-length periods, at opposite ends of the same stroke. Check the
# pixels too, so constant-width rendering cannot pass on saved data alone.
image = cairo.ImageSurface.create_from_png("/out/pressure.png")
pixels = image.get_data()
stride = image.get_stride()


def coverage(x):
    return sum(255 - pixels[y*stride + column*4 + 2]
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
assert sorted(saved(2), key=lambda o: o["id"]) == sorted(both, key=lambda o: o["id"])
print("Notes tablet pressure, palm rejection, marker, undo, redo and sidebar drag and tap passed")
