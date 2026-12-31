# SPDX-License-Identifier: GPL-2.0-or-later
"""Render the greeter's Dusk scene and star for GRUB and Plymouth."""
import json
import math
import re
import sys
from pathlib import Path

import cairo
from PIL import Image, ImageDraw, ImageFont

import art

tokens = json.loads(Path("docs/hig/tokens.json").read_text())
dark = tokens["palette"]["dark"]
grub, plymouth = map(Path, sys.argv[1:])
for directory in (grub, plymouth):
    directory.mkdir(parents=True, exist_ok=True)


def background():
    scene = art.wallpaper(1600, 1000, False)
    ctx = cairo.Context(scene)
    ctx.set_source_rgba(*art.color(dark["canvas"][1:], .56))
    ctx.paint()
    return Image.frombuffer("RGB", (1600, 1000), scene.get_data(), "raw", "BGRX")


def brand():
    # Same four cubic segments as drawGreeterStar in LumenGreeter.m.
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 128, 128)
    ctx = cairo.Context(surface)
    ctx.translate(64, 64)
    ctx.scale(64, 64)
    ctx.move_to(0, -1)
    for _ in range(4):
        ctx.curve_to(.125, -.25, .25, -.125, 1, 0)
        ctx.rotate(math.pi / 2)
    ctx.set_source_rgb(1, 1, 1)
    ctx.fill()
    star = Image.frombuffer("RGBA", (128, 128), surface.get_data(), "raw", "BGRA")
    image = Image.new("RGBA", (480, 248))
    image.paste(star, (176, 0))
    font = ImageFont.truetype("/usr/share/fonts/truetype/lumenstep/GoogleSansFlexDisplay-SemiBold.ttf", 80)
    ImageDraw.Draw(image).text((240, 192), "LumenStep", font=font, anchor="mm")
    return image


def key_guide():
    # GRUB draws PF2 glyphs with one bit per pixel. Smooth the fixed guide
    # like the wordmark, leaving entries and the countdown to GRUB.
    image = Image.new("RGBA", (880, 64))
    font = ImageFont.truetype("/usr/share/fonts/truetype/lumenstep/GoogleSansFlex-Medium.ttf", 38)
    draw = ImageDraw.Draw(image)
    # Google Sans Flex lacks arrow glyphs.
    for x, direction in ((22, 1), (52, -1)):
        tip = 32 - direction * 13
        base = tip + direction * 10
        draw.line((x, tip, x, 64 - tip), fill="white", width=4)
        draw.line((x - 10, base, x, tip, x + 10, base), fill="white", width=4, joint="curve")
    draw.text((473, 32), "Choose     Enter  Start     e  Edit     c  Console",
              font=font, fill="white", anchor="mm")
    return image


def box(name, radius, fill, outline=None):
    # GRUB stretches the middle pixel of each nine-slice box.
    size = radius * 2 + 1
    image = Image.new("RGBA", (size * 4, size * 4))
    ImageDraw.Draw(image).rounded_rectangle((0, 0, size * 4 - 1, size * 4 - 1),
                                           radius * 4, fill, outline, width=4)
    image = image.resize((size, size), Image.Resampling.LANCZOS)
    starts = [0, radius, radius + 1, size]
    for y, row in enumerate((("nw", "n", "ne"), ("w", "c", "e"), ("sw", "s", "se"))):
        for x, part in enumerate(row):
            image.crop((starts[x], starts[y], starts[x+1], starts[y+1])).save(grub / f"{name}_{part}.png")


scene = background()
logo = brand()
keys = key_guide()
for directory in (grub, plymouth):
    scene.save(directory / "dusk.png")
logo.crop((176, 0, 304, 128)).save(plymouth / "star.png")
logo.crop((0, 128, 480, 248)).save(plymouth / "name.png")

# GRUB accepts percentages for positioning, but fonts, row geometry and
# bitmaps use pixels. Expand only the marked pixel lengths in the template.
template = Path("login/boot/theme.txt.in").read_text()
# Double the type, but grow the surrounding artwork more slowly. Firmware
# may fall back to 800x600 even when Linux reports a much larger panel.
for scale, font, prefix in ((1, 20, ""), (1.5, 40, "2x-")):
    theme = re.sub(r"@(\d+)", lambda m: str(round(int(m[1]) * scale)), template)
    (grub / f"{prefix}theme.txt").write_text(theme.replace("@prefix", prefix).replace("@font", str(font)))
    logo.resize((int(240 * scale), int(124 * scale)), Image.Resampling.LANCZOS).save(grub / f"{prefix}brand.png")
    keys.resize((int(440 * scale), int(32 * scale)), Image.Resampling.LANCZOS).save(grub / f"{prefix}keys.png")
    box(prefix + "panel", int(scale * tokens["radius"]["overlay"]), dark["header"] + "e8", dark["outline"])
    # Both item states need the same insets or the label jumps on selection.
    radius = int(scale * tokens["radius"]["control"])
    box(prefix + "focus", radius, dark["accentText"])
    box(prefix + "idle", radius, "#00000000")
