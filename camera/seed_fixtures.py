#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Generate realistic DCIM photographic JPEG fixtures with real libexif-readable EXIF metadata.

Creates a realistic removable SD card structure (DCIM/100LUMEN/IMG_0412.JPG..IMG_0417.JPG)
with rich procedural scenic photographs (1200x800) and standards-compliant TIFF/EXIF APP1
segments so libexif parses Make, Model, DateTimeOriginal, ExposureTime, FNumber, ISO,
FocalLength, LensModel, and ImageDescription accurately.
"""

import io
import math
import os
import struct
import sys
from pathlib import Path
from PIL import Image, ImageDraw


def build_exif_app1(meta: dict) -> bytes:
    """Build a valid little-endian TIFF/EXIF payload suitable for PIL save(exif=...)."""
    # Tag IDs:
    # IFD0:
    #   0x010E ImageDescription (ASCII)
    #   0x010F Make (ASCII)
    #   0x0110 Model (ASCII)
    #   0x0112 Orientation (SHORT = 1)
    #   0x0131 Software (ASCII)
    #   0x0132 DateTime (ASCII)
    #   0x8769 ExifIFDPointer (LONG)
    # ExifIFD:
    #   0x829A ExposureTime (RATIONAL)
    #   0x829D FNumber (RATIONAL)
    #   0x8827 ISOSpeedRatings (SHORT)
    #   0x9000 ExifVersion (UNDEFINED 4: b"0232")
    #   0x9003 DateTimeOriginal (ASCII)
    #   0x920A FocalLength (RATIONAL)
    #   0xA434 LensModel (ASCII)

    def ascii_bytes(s: str) -> bytes:
        return s.encode("ascii", "replace") + b"\x00"

    ifd0_specs = [
        (0x010E, 2, ascii_bytes(meta["caption"])),
        (0x010F, 2, ascii_bytes(meta["make"])),
        (0x0110, 2, ascii_bytes(meta["model"])),
        (0x0112, 3, struct.pack("<H", 1)),
        (0x0131, 2, ascii_bytes("LumenStep Camera Fixtures")),
        (0x0132, 2, ascii_bytes(meta["datetime"])),
        (0x8769, 4, None),  # placeholder for ExifIFD offset
    ]

    exp_num, exp_den = meta["exposure"]
    fnum_num, fnum_den = meta["fnumber"]
    fl_num, fl_den = meta["focal"]

    exif_specs = [
        (0x829A, 5, struct.pack("<II", exp_num, exp_den)),
        (0x829D, 5, struct.pack("<II", fnum_num, fnum_den)),
        (0x8827, 3, struct.pack("<H", int(meta["iso"]))),
        (0x9000, 7, b"0232"),
        (0x9003, 2, ascii_bytes(meta["datetime"])),
        (0x920A, 5, struct.pack("<II", fl_num, fl_den)),
        (0xA434, 2, ascii_bytes(meta["lens"])),
    ]

    # Layout inside TIFF stream (offsets relative to TIFF header byte 0):
    # [0..8) TIFF header: b"II" + 42 + offset_to_ifd0 (8)
    # [8 .. 8 + 2 + 12*len(ifd0) + 4) IFD0 table
    # then IFD0 overflow data
    # then ExifIFD table
    # then ExifIFD overflow data
    ifd0_offset = 8
    ifd0_table_size = 2 + 12 * len(ifd0_specs) + 4
    data_cursor = ifd0_offset + ifd0_table_size

    ifd0_entries = []
    ifd0_overflow = bytearray()
    exif_ptr_index = None

    for idx, (tag, typ, raw) in enumerate(ifd0_specs):
        if tag == 0x8769:
            exif_ptr_index = idx
            ifd0_entries.append((tag, typ, 1, b"\x00\x00\x00\x00"))
            continue
        if typ == 2:
            count = len(raw)
        elif typ == 3:
            count = 1
        elif typ == 5:
            count = 1
        else:
            count = len(raw)
        if len(raw) <= 4:
            val_field = raw.ljust(4, b"\x00")
        else:
            val_field = struct.pack("<I", data_cursor)
            ifd0_overflow.extend(raw)
            data_cursor += len(raw)
            if data_cursor % 2:
                ifd0_overflow.append(0)
                data_cursor += 1
        ifd0_entries.append((tag, typ, count, val_field))

    exif_ifd_offset = data_cursor
    # Patch ExifIFDPointer
    t, ty, c, _ = ifd0_entries[exif_ptr_index]
    ifd0_entries[exif_ptr_index] = (t, ty, c, struct.pack("<I", exif_ifd_offset))

    exif_table_size = 2 + 12 * len(exif_specs) + 4
    exif_data_cursor = exif_ifd_offset + exif_table_size
    exif_entries = []
    exif_overflow = bytearray()

    for tag, typ, raw in exif_specs:
        if typ == 2 or typ == 7:
            count = len(raw)
        elif typ == 3 or typ == 5:
            count = 1
        else:
            count = len(raw)
        if len(raw) <= 4:
            val_field = raw.ljust(4, b"\x00")
        else:
            val_field = struct.pack("<I", exif_data_cursor)
            exif_overflow.extend(raw)
            exif_data_cursor += len(raw)
            if exif_data_cursor % 2:
                exif_overflow.append(0)
                exif_data_cursor += 1
        exif_entries.append((tag, typ, count, val_field))

    tiff = bytearray()
    tiff.extend(b"II")
    tiff.extend(struct.pack("<HI", 42, ifd0_offset))
    tiff.extend(struct.pack("<H", len(ifd0_entries)))
    for tag, typ, count, val_field in ifd0_entries:
        tiff.extend(struct.pack("<HHI", tag, typ, count) + val_field)
    tiff.extend(struct.pack("<I", 0))  # next IFD = 0
    tiff.extend(ifd0_overflow)

    assert len(tiff) == exif_ifd_offset
    tiff.extend(struct.pack("<H", len(exif_entries)))
    for tag, typ, count, val_field in exif_entries:
        tiff.extend(struct.pack("<HHI", tag, typ, count) + val_field)
    tiff.extend(struct.pack("<I", 0))
    tiff.extend(exif_overflow)

    return b"Exif\x00\x00" + bytes(tiff)


def lerp_color(c1, c2, t):
    return tuple(int(c1[i] + (c2[i] - c1[i]) * t) for i in range(3))


def render_scene(scene_kind: str, width=1200, height=800) -> Image.Image:
    img = Image.new("RGB", (width, height))
    draw = ImageDraw.Draw(img)

    palettes = {
        "alpine_dawn":   ((22, 42, 92), (96, 134, 198), (242, 184, 136), (26, 38, 66), (48, 64, 102)),
        "coastal_mist":  ((34, 68, 92), (112, 166, 182), (218, 232, 234), (24, 54, 68), (52, 92, 106)),
        "golden_ridge":  ((44, 54, 96), (176, 118, 108), (250, 206, 134), (42, 32, 46), (86, 54, 62)),
        "nordic_fjord":  ((14, 30, 56), (34, 86, 116), (138, 214, 192), (16, 28, 44), (26, 52, 72)),
        "studio_glass":  ((232, 238, 248), (196, 212, 238), (244, 246, 252), (46, 78, 146), (92, 132, 208)),
        "cedar_dusk":    ((24, 28, 62), (88, 64, 118), (222, 142, 128), (22, 34, 44), (36, 58, 62)),
    }
    sky_top, sky_mid, sky_hor, fg1, fg2 = palettes[scene_kind]

    # Sky gradient
    horizon = int(height * 0.60)
    for y in range(height):
        if y < horizon:
            t = y / max(1, horizon)
            if t < 0.55:
                c = lerp_color(sky_top, sky_mid, t / 0.55)
            else:
                c = lerp_color(sky_mid, sky_hor, (t - 0.55) / 0.45)
        else:
            t = (y - horizon) / max(1, height - horizon)
            c = lerp_color(lerp_color(sky_hor, fg2, 0.45), fg1, t)
        draw.line([(0, y), (width, y)], fill=c)

    if scene_kind == "studio_glass":
        # Architectural light study with clean geometric sunlit volumes
        draw.ellipse([width * 0.56, height * 0.14, width * 0.84, height * 0.56], fill=(255, 252, 244))
        draw.polygon([(120, height), (340, 240), (620, 290), (620, height)], fill=(54, 88, 158))
        draw.polygon([(340, 240), (620, 290), (540, height), (340, height)], fill=(80, 120, 198))
        draw.polygon([(620, 340), (960, 260), (1080, height), (620, height)], fill=(38, 64, 122))
        draw.rectangle([210, 440, 490, 620], fill=(220, 232, 248))
        draw.rectangle([680, 410, 910, 580], fill=(166, 194, 234))
        return img

    # Sun or moon glow
    sun_x = int(width * (0.72 if scene_kind in ("alpine_dawn", "golden_ridge") else 0.28))
    sun_y = int(horizon * (0.68 if scene_kind != "nordic_fjord" else 0.42))
    for r in range(130, 18, -12):
        alpha = (130 - r) / 130.0
        col = lerp_color(sky_hor, (255, 248, 226), min(1.0, alpha * 0.85))
        draw.ellipse([sun_x - r, sun_y - r, sun_x + r, sun_y + r], fill=col)

    # Distant mountain ridge
    seed_offset = sum(ord(ch) for ch in scene_kind) * 0.13
    pts_far = [(0, horizon + 40)]
    for x in range(0, width + 20, 20):
        nx = x / width
        h = (
            math.sin(nx * 5.2 + seed_offset) * 78
            + math.cos(nx * 11.4 + seed_offset * 1.7) * 32
            + math.sin(nx * 2.3) * 44
        )
        pts_far.append((x, int(horizon - 45 - h)))
    pts_far.append((width, horizon + 40))
    draw.polygon(pts_far, fill=lerp_color(fg2, sky_mid, 0.35))

    # Near ridge / headland
    pts_near = [(0, horizon + 120)]
    for x in range(0, width + 20, 20):
        nx = x / width
        h = (
            math.cos(nx * 4.1 + seed_offset * 2.1) * 58
            + math.sin(nx * 9.3 + seed_offset) * 24
        )
        pts_near.append((x, int(horizon + 10 - h)))
    pts_near.append((width, horizon + 120))
    draw.polygon(pts_near, fill=fg2)

    # Water reflection ripples below horizon
    for row in range(horizon + 20, height, 7):
        t = (row - horizon) / max(1, height - horizon)
        span = int(65 + 160 * t)
        shift = int(math.sin(row * 0.25) * 18)
        col = lerp_color(sky_hor, fg1, min(1.0, t * 0.72))
        draw.line([(sun_x - span + shift, row), (sun_x + span + shift, row)], fill=col, width=2)

    # Foreground pine/rock silhouettes on left & right edges
    pts_fg = [(0, height)]
    for x in range(0, width + 16, 16):
        nx = x / width
        edge = (abs(nx - 0.5) * 2.0) ** 2.2
        h = edge * 145 + math.sin(nx * 31.0 + seed_offset) * (18 * edge + 6)
        pts_fg.append((x, int(height - 32 - h)))
    pts_fg.append((width, height))
    draw.polygon(pts_fg, fill=fg1)

    return img


FIXTURES = [
    {
        "rel": "DCIM/100LUMEN/IMG_0412.JPG",
        "scene": "alpine_dawn",
        "make": "Fujifilm",
        "model": "X-T5",
        "lens": "XF 23mm f/1.4 R LM WR",
        "datetime": "2026:12:12 07:18:42",
        "exposure": (1, 500),
        "fnumber": (28, 10),
        "iso": 125,
        "focal": (230, 10),
        "caption": "First light over the northern ridge",
    },
    {
        "rel": "DCIM/100LUMEN/IMG_0413.JPG",
        "scene": "coastal_mist",
        "make": "Fujifilm",
        "model": "X-T5",
        "lens": "XF 35mm f/1.4 R",
        "datetime": "2026:12:12 08:45:10",
        "exposure": (1, 320),
        "fnumber": (40, 10),
        "iso": 200,
        "focal": (350, 10),
        "caption": "Morning fog along the harbor headland",
    },
    {
        "rel": "DCIM/100LUMEN/IMG_0414.JPG",
        "scene": "studio_glass",
        "make": "Sony",
        "model": "ILCE-7M4",
        "lens": "FE 50mm f/1.8",
        "datetime": "2026:12:13 11:22:05",
        "exposure": (1, 160),
        "fnumber": (56, 10),
        "iso": 100,
        "focal": (500, 10),
        "caption": "Atrium skylight geometry study",
    },
    {
        "rel": "DCIM/100LUMEN/IMG_0415.JPG",
        "scene": "golden_ridge",
        "make": "Canon",
        "model": "EOS R6 Mark II",
        "lens": "RF 24-70mm f/2.8L IS USM",
        "datetime": "2026:12:13 16:51:33",
        "exposure": (1, 800),
        "fnumber": (28, 10),
        "iso": 160,
        "focal": (700, 10),
        "caption": "Warm dusk light across the overlook",
    },
    {
        "rel": "DCIM/100LUMEN/IMG_0416.JPG",
        "scene": "nordic_fjord",
        "make": "OM System",
        "model": "OM-1",
        "lens": "M.Zuiko 12-40mm f/2.8 PRO",
        "datetime": "2026:12:14 19:04:19",
        "exposure": (1, 15),
        "fnumber": (28, 10),
        "iso": 800,
        "focal": (180, 10),
        "caption": "Aurora glow reflected in calm water",
    },
    {
        "rel": "DCIM/100LUMEN/IMG_0417.JPG",
        "scene": "cedar_dusk",
        "make": "Fujifilm",
        "model": "X-T5",
        "lens": "XF 56mm f/1.2 R WR",
        "datetime": "2026:12:14 17:36:54",
        "exposure": (1, 250),
        "fnumber": (20, 10),
        "iso": 400,
        "focal": (560, 10),
        "caption": "Cedar shoreline at twilight",
    },
]


def main():
    if len(sys.argv) < 2:
        print("Usage: seed_fixtures.py <removable-card-root>", file=sys.stderr)
        sys.exit(2)
    root = Path(sys.argv[1])
    root.mkdir(parents=True, exist_ok=True)
    for spec in FIXTURES:
        out = root / spec["rel"]
        out.parent.mkdir(parents=True, exist_ok=True)
        if out.exists() and out.stat().st_size > 10000:
            continue
        img = render_scene(spec["scene"])
        exif_bytes = build_exif_app1(spec)
        img.save(out, format="JPEG", quality=92, exif=exif_bytes)
    print(f"Seeded {len(FIXTURES)} EXIF-tagged DCIM photos in {root}")


if __name__ == "__main__":
    main()
