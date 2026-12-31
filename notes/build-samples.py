#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Generate showcase editable notebook bundles (.lumenbook) for Notes.

Run inside the LumenStep build container (which provides pycairo):
    python3 notes/build-samples.py
"""
import base64
import io
import json
import math
from pathlib import Path
import random

import cairo

OUT = Path(__file__).resolve().parent / 'samples'

# Official Notes palette pigments (notes/LNWorkspace.m)
NAVY = '#25324A'
BLUE = '#2867D6'
TEAL = '#007F83'
GREEN = '#42844D'
AMBER = '#D58C19'
CORAL = '#D54350'
PLUM = '#8951C3'

# Notebook page geometry (notes/LNPages.h)
PAGE_W = 612.0
PAGE_H = 792.0
PAGE_MARGIN = 36.0
PAGE_STRIDE = PAGE_H + 24.0  # LMSpace6 = 24


def page_y(page_num):
    return (page_num - 1) * PAGE_STRIDE


# ---------------------------------------------------------------------------
# Smooth cubic-Bezier / Catmull-Rom handwriting & organic sketching engine
# ---------------------------------------------------------------------------

def _eval_cubic(p0, p1, p2, p3, steps=10):
    pts = []
    for i in range(steps + 1):
        t = i / steps
        mt = 1.0 - t
        x = mt**3 * p0[0] + 3 * mt**2 * t * p1[0] + 3 * mt * t**2 * p2[0] + t**3 * p3[0]
        y = mt**3 * p0[1] + 3 * mt**2 * t * p1[1] + 3 * mt * t**2 * p2[1] + t**3 * p3[1]
        pts.append((x, y))
    return pts


def _catmull_rom(ctrl, samples_per_seg=8):
    if len(ctrl) < 2:
        return list(ctrl)
    if len(ctrl) == 2:
        (x0, y0), (x1, y1) = ctrl
        return [(x0 + (x1 - x0) * i / samples_per_seg,
                 y0 + (y1 - y0) * i / samples_per_seg)
                for i in range(samples_per_seg + 1)]
    padded = [ctrl[0]] + list(ctrl) + [ctrl[-1]]
    out = []
    for i in range(1, len(padded) - 2):
        p0, p1, p2, p3 = padded[i - 1], padded[i], padded[i + 1], padded[i + 2]
        for s in range(samples_per_seg):
            t = s / samples_per_seg
            t2, t3 = t * t, t * t * t
            x = 0.5 * ((2 * p1[0]) + (-p0[0] + p2[0]) * t +
                       (2 * p0[0] - 5 * p1[0] + 4 * p2[0] - p3[0]) * t2 +
                       (-p0[0] + 3 * p1[0] - 3 * p2[0] + p3[0]) * t3)
            y = 0.5 * ((2 * p1[1]) + (-p0[1] + p2[1]) * t +
                       (2 * p0[1] - 5 * p1[1] + 4 * p2[1] - p3[1]) * t2 +
                       (-p0[1] + 3 * p1[1] - 3 * p2[1] + p3[1]) * t3)
            out.append((x, y))
    out.append(ctrl[-1])
    return out


# Glyph definitions in normalized [0..1] x [0..1] box (y=0 top cap, y=0.36 x-height, y=1.0 baseline, y=1.28 descender)
# Each glyph is (advance_width, list_of_strokes), each stroke is a list of (x, y) control points.
GLYPHS = {
    ' ': (0.42, []),
    'A': (0.76, [[(0.05, 1.0), (0.24, 0.48), (0.39, 0.04)], [(0.39, 0.04), (0.54, 0.52), (0.70, 1.0)], [(0.16, 0.66), (0.38, 0.63), (0.60, 0.64)]]),
    'B': (0.72, [[(0.10, 0.05), (0.09, 0.52), (0.08, 1.0)], [(0.10, 0.06), (0.46, 0.04), (0.62, 0.22), (0.52, 0.45), (0.12, 0.49), (0.54, 0.52), (0.66, 0.76), (0.50, 0.98), (0.09, 0.99)]]),
    'C': (0.70, [[(0.64, 0.22), (0.46, 0.04), (0.20, 0.14), (0.08, 0.52), (0.20, 0.90), (0.46, 0.99), (0.66, 0.84)]]),
    'D': (0.74, [[(0.10, 0.05), (0.09, 0.52), (0.09, 1.0)], [(0.10, 0.06), (0.44, 0.06), (0.66, 0.30), (0.66, 0.72), (0.44, 0.98), (0.09, 0.99)]]),
    'E': (0.66, [[(0.58, 0.06), (0.32, 0.06), (0.10, 0.07), (0.09, 0.52), (0.10, 0.98), (0.36, 0.98), (0.60, 0.96)], [(0.11, 0.50), (0.34, 0.49), (0.50, 0.49)]]),
    'F': (0.62, [[(0.56, 0.06), (0.30, 0.06), (0.10, 0.07), (0.09, 0.54), (0.09, 1.0)], [(0.11, 0.50), (0.34, 0.49), (0.48, 0.49)]]),
    'G': (0.74, [[(0.64, 0.20), (0.44, 0.04), (0.18, 0.16), (0.08, 0.54), (0.20, 0.92), (0.48, 0.99), (0.66, 0.82), (0.66, 0.56), (0.44, 0.56)]]),
    'H': (0.74, [[(0.10, 0.05), (0.09, 0.52), (0.09, 1.0)], [(0.64, 0.05), (0.63, 0.52), (0.63, 1.0)], [(0.10, 0.51), (0.37, 0.50), (0.63, 0.50)]]),
    'I': (0.40, [[(0.20, 0.06), (0.19, 0.52), (0.19, 0.99)], [(0.08, 0.06), (0.32, 0.06)], [(0.08, 0.99), (0.32, 0.99)]]),
    'J': (0.56, [[(0.46, 0.06), (0.45, 0.62), (0.38, 0.94), (0.20, 1.0), (0.06, 0.86)]]),
    'K': (0.72, [[(0.10, 0.04), (0.09, 0.52), (0.09, 1.0)], [(0.64, 0.06), (0.36, 0.34), (0.11, 0.54)], [(0.24, 0.45), (0.44, 0.72), (0.66, 1.0)]]),
    'L': (0.62, [[(0.11, 0.05), (0.10, 0.54), (0.10, 0.98), (0.34, 0.99), (0.58, 0.96)]]),
    'M': (0.88, [[(0.08, 1.0), (0.10, 0.46), (0.13, 0.05), (0.44, 0.62), (0.74, 0.05), (0.77, 0.52), (0.80, 1.0)]]),
    'N': (0.74, [[(0.10, 1.0), (0.10, 0.48), (0.11, 0.06), (0.38, 0.54), (0.64, 0.98), (0.65, 0.50), (0.66, 0.05)]]),
    'O': (0.76, [[(0.40, 0.05), (0.16, 0.14), (0.07, 0.52), (0.18, 0.90), (0.42, 0.99), (0.64, 0.88), (0.70, 0.50), (0.60, 0.14), (0.38, 0.05)]]),
    'P': (0.68, [[(0.10, 0.05), (0.09, 0.52), (0.09, 1.0)], [(0.10, 0.06), (0.46, 0.05), (0.64, 0.24), (0.58, 0.48), (0.36, 0.56), (0.11, 0.55)]]),
    'R': (0.72, [[(0.10, 0.05), (0.09, 0.52), (0.09, 1.0)], [(0.10, 0.06), (0.46, 0.05), (0.62, 0.24), (0.54, 0.48), (0.11, 0.52)], [(0.34, 0.51), (0.50, 0.76), (0.66, 1.0)]]),
    'S': (0.66, [[(0.58, 0.16), (0.42, 0.04), (0.18, 0.10), (0.12, 0.30), (0.36, 0.48), (0.58, 0.64), (0.56, 0.88), (0.36, 0.99), (0.12, 0.92), (0.06, 0.82)]]),
    'T': (0.70, [[(0.04, 0.08), (0.35, 0.05), (0.66, 0.06)], [(0.35, 0.07), (0.34, 0.54), (0.33, 1.0)]]),
    'U': (0.74, [[(0.10, 0.06), (0.10, 0.66), (0.20, 0.94), (0.40, 0.99), (0.58, 0.92), (0.64, 0.64), (0.64, 0.06)]]),
    'V': (0.72, [[(0.06, 0.06), (0.22, 0.54), (0.36, 1.0), (0.50, 0.52), (0.66, 0.06)]]),
    'W': (0.94, [[(0.05, 0.06), (0.16, 0.56), (0.25, 1.0), (0.46, 0.42), (0.66, 1.0), (0.78, 0.54), (0.88, 0.06)]]),
    'X': (0.68, [[(0.08, 0.06), (0.34, 0.52), (0.60, 1.0)], [(0.60, 0.06), (0.34, 0.52), (0.08, 1.0)]]),
    'Y': (0.68, [[(0.06, 0.06), (0.20, 0.30), (0.34, 0.52)], [(0.62, 0.06), (0.48, 0.30), (0.34, 0.52), (0.34, 0.78), (0.33, 1.0)]]),
    'Z': (0.66, [[(0.08, 0.08), (0.58, 0.07), (0.32, 0.52), (0.08, 0.98), (0.60, 0.97)]]),
    'a': (0.58, [[(0.48, 0.44), (0.32, 0.34), (0.12, 0.48), (0.08, 0.76), (0.22, 0.98), (0.42, 0.90), (0.48, 0.58), (0.49, 0.94), (0.56, 0.98)]]),
    'b': (0.60, [[(0.10, 0.02), (0.09, 0.50), (0.09, 0.98)], [(0.10, 0.52), (0.30, 0.35), (0.52, 0.48), (0.52, 0.80), (0.32, 0.99), (0.10, 0.90)]]),
    'c': (0.52, [[(0.46, 0.46), (0.32, 0.35), (0.12, 0.48), (0.08, 0.74), (0.20, 0.97), (0.44, 0.95), (0.50, 0.88)]]),
    'd': (0.60, [[(0.48, 0.48), (0.30, 0.35), (0.10, 0.48), (0.08, 0.78), (0.24, 0.98), (0.46, 0.86), (0.49, 0.42), (0.50, 0.02), (0.49, 0.62), (0.50, 0.96), (0.56, 0.98)]]),
    'e': (0.54, [[(0.10, 0.66), (0.34, 0.64), (0.48, 0.54), (0.42, 0.38), (0.24, 0.36), (0.10, 0.52), (0.09, 0.80), (0.24, 0.98), (0.46, 0.94)]]),
    'f': (0.42, [[(0.38, 0.12), (0.28, 0.03), (0.18, 0.14), (0.16, 0.56), (0.16, 1.0)], [(0.04, 0.40), (0.20, 0.39), (0.36, 0.39)]]),
    'g': (0.58, [[(0.48, 0.46), (0.30, 0.35), (0.10, 0.48), (0.08, 0.76), (0.24, 0.95), (0.46, 0.84), (0.48, 0.44), (0.48, 1.02), (0.40, 1.24), (0.20, 1.28), (0.08, 1.18)]]),
    'h': (0.58, [[(0.10, 0.02), (0.09, 0.52), (0.09, 0.99)], [(0.10, 0.56), (0.24, 0.38), (0.42, 0.38), (0.48, 0.56), (0.49, 0.96), (0.54, 0.98)]]),
    'i': (0.28, [[(0.14, 0.40), (0.14, 0.72), (0.15, 0.98)], [(0.14, 0.18), (0.15, 0.21)]]),
    'j': (0.32, [[(0.20, 0.40), (0.20, 0.96), (0.14, 1.22), (0.04, 1.26)], [(0.20, 0.18), (0.21, 0.21)]]),
    'k': (0.56, [[(0.10, 0.02), (0.09, 0.52), (0.09, 0.99)], [(0.48, 0.38), (0.26, 0.58), (0.11, 0.68)], [(0.22, 0.62), (0.36, 0.80), (0.50, 0.99)]]),
    'l': (0.28, [[(0.14, 0.02), (0.14, 0.54), (0.15, 0.96), (0.22, 0.98)]]),
    'm': (0.82, [[(0.08, 0.40), (0.08, 0.98)], [(0.08, 0.54), (0.20, 0.38), (0.36, 0.40), (0.42, 0.58), (0.42, 0.98)], [(0.42, 0.54), (0.54, 0.38), (0.70, 0.40), (0.76, 0.58), (0.76, 0.96), (0.80, 0.98)]]),
    'n': (0.58, [[(0.10, 0.40), (0.09, 0.98)], [(0.10, 0.54), (0.24, 0.37), (0.42, 0.39), (0.48, 0.58), (0.49, 0.96), (0.54, 0.98)]]),
    'o': (0.58, [[(0.32, 0.36), (0.12, 0.44), (0.07, 0.70), (0.18, 0.95), (0.38, 0.98), (0.52, 0.82), (0.52, 0.52), (0.36, 0.36)]]),
    'p': (0.60, [[(0.10, 0.38), (0.09, 0.86), (0.09, 1.28)], [(0.10, 0.50), (0.28, 0.36), (0.50, 0.48), (0.52, 0.78), (0.32, 0.98), (0.10, 0.90)]]),
    'q': (0.60, [[(0.48, 0.48), (0.30, 0.36), (0.10, 0.48), (0.08, 0.78), (0.26, 0.96), (0.48, 0.86)], [(0.48, 0.38), (0.48, 0.92), (0.48, 1.28)]]),
    'r': (0.42, [[(0.10, 0.40), (0.10, 0.98)], [(0.10, 0.58), (0.20, 0.40), (0.36, 0.37), (0.40, 0.42)]]),
    's': (0.50, [[(0.44, 0.46), (0.32, 0.36), (0.14, 0.42), (0.12, 0.56), (0.34, 0.68), (0.46, 0.82), (0.34, 0.98), (0.12, 0.96), (0.06, 0.90)]]),
    't': (0.40, [[(0.18, 0.14), (0.17, 0.68), (0.20, 0.94), (0.32, 0.98)], [(0.05, 0.40), (0.20, 0.39), (0.35, 0.39)]]),
    'u': (0.58, [[(0.10, 0.40), (0.10, 0.80), (0.22, 0.98), (0.40, 0.92), (0.48, 0.66), (0.48, 0.40), (0.49, 0.94), (0.54, 0.98)]]),
    'v': (0.54, [[(0.06, 0.40), (0.18, 0.72), (0.28, 0.98), (0.38, 0.70), (0.50, 0.40)]]),
    'w': (0.78, [[(0.05, 0.40), (0.14, 0.74), (0.22, 0.98), (0.38, 0.58), (0.54, 0.98), (0.64, 0.72), (0.74, 0.40)]]),
    'x': (0.54, [[(0.08, 0.40), (0.28, 0.70), (0.48, 0.98)], [(0.48, 0.40), (0.28, 0.70), (0.08, 0.98)]]),
    'y': (0.54, [[(0.08, 0.40), (0.18, 0.72), (0.28, 0.95)], [(0.48, 0.40), (0.34, 0.78), (0.20, 1.16), (0.08, 1.28)]]),
    'z': (0.52, [[(0.08, 0.41), (0.46, 0.40), (0.26, 0.69), (0.08, 0.97), (0.48, 0.97)]]),
    '0': (0.62, [[(0.32, 0.06), (0.12, 0.22), (0.08, 0.54), (0.16, 0.88), (0.34, 0.99), (0.52, 0.84), (0.54, 0.48), (0.46, 0.16), (0.30, 0.06)]]),
    '1': (0.42, [[(0.10, 0.22), (0.24, 0.06), (0.24, 0.54), (0.24, 0.99)], [(0.10, 0.99), (0.36, 0.99)]]),
    '2': (0.60, [[(0.10, 0.24), (0.26, 0.06), (0.48, 0.12), (0.52, 0.34), (0.32, 0.66), (0.08, 0.98), (0.54, 0.98)]]),
    '3': (0.58, [[(0.10, 0.18), (0.30, 0.05), (0.50, 0.18), (0.44, 0.42), (0.24, 0.49), (0.48, 0.58), (0.52, 0.84), (0.32, 0.99), (0.08, 0.92)]]),
    '4': (0.62, [[(0.42, 0.99), (0.42, 0.06), (0.08, 0.66), (0.56, 0.66)]]),
    '5': (0.58, [[(0.50, 0.07), (0.16, 0.07), (0.12, 0.46), (0.34, 0.42), (0.52, 0.58), (0.48, 0.88), (0.28, 0.99), (0.08, 0.92)]]),
    '6': (0.60, [[(0.46, 0.10), (0.26, 0.08), (0.10, 0.38), (0.08, 0.78), (0.24, 0.99), (0.48, 0.90), (0.50, 0.64), (0.32, 0.50), (0.10, 0.62)]]),
    '7': (0.56, [[(0.08, 0.08), (0.52, 0.07), (0.36, 0.52), (0.22, 0.99)]]),
    '8': (0.60, [[(0.32, 0.48), (0.14, 0.36), (0.14, 0.14), (0.32, 0.05), (0.48, 0.16), (0.46, 0.38), (0.28, 0.50), (0.10, 0.68), (0.12, 0.92), (0.32, 0.99), (0.50, 0.88), (0.50, 0.64), (0.30, 0.48)]]),
    '9': (0.60, [[(0.50, 0.36), (0.36, 0.52), (0.16, 0.48), (0.10, 0.26), (0.24, 0.06), (0.46, 0.14), (0.50, 0.44), (0.44, 0.84), (0.26, 0.99), (0.12, 0.96)]]),
    '.': (0.24, [[(0.11, 0.94), (0.13, 0.98)]]),
    ',': (0.26, [[(0.14, 0.92), (0.12, 1.06), (0.08, 1.14)]]),
    '-': (0.42, [[(0.08, 0.56), (0.22, 0.55), (0.36, 0.56)]]),
    '—': (0.68, [[(0.06, 0.54), (0.34, 0.53), (0.62, 0.54)]]),
    '/': (0.46, [[(0.40, 0.08), (0.22, 0.54), (0.06, 0.98)]]),
    ':': (0.26, [[(0.12, 0.44), (0.13, 0.47)], [(0.12, 0.92), (0.13, 0.96)]]),
    "'": (0.22, [[(0.12, 0.08), (0.10, 0.26)]]),
    '"': (0.36, [[(0.10, 0.08), (0.09, 0.26)], [(0.24, 0.08), (0.23, 0.26)]]),
    '$': (0.62, [[(0.50, 0.22), (0.34, 0.12), (0.14, 0.20), (0.12, 0.38), (0.34, 0.50), (0.52, 0.64), (0.48, 0.86), (0.28, 0.94), (0.10, 0.86)], [(0.31, 0.02), (0.31, 1.06)]]),
    '!': (0.28, [[(0.15, 0.06), (0.14, 0.46), (0.14, 0.76)], [(0.14, 0.93), (0.15, 0.97)]]),
    '?': (0.54, [[(0.10, 0.22), (0.24, 0.06), (0.44, 0.14), (0.46, 0.34), (0.26, 0.52), (0.26, 0.72)], [(0.26, 0.92), (0.27, 0.96)]]),
    '&': (0.74, [[(0.64, 0.98), (0.36, 0.64), (0.16, 0.34), (0.24, 0.10), (0.42, 0.12), (0.44, 0.34), (0.14, 0.62), (0.10, 0.88), (0.30, 0.99), (0.54, 0.84), (0.66, 0.58)]]),
    '#': (0.66, [[(0.24, 0.14), (0.18, 0.92)], [(0.48, 0.14), (0.42, 0.92)], [(0.08, 0.38), (0.58, 0.37)], [(0.06, 0.68), (0.56, 0.67)]]),
    '+': (0.54, [[(0.27, 0.26), (0.27, 0.80)], [(0.06, 0.53), (0.48, 0.53)]]),
    '%': (0.72, [[(0.60, 0.12), (0.36, 0.54), (0.12, 0.96)], [(0.18, 0.18), (0.10, 0.28), (0.18, 0.38), (0.28, 0.28), (0.18, 0.18)], [(0.54, 0.72), (0.46, 0.82), (0.54, 0.92), (0.64, 0.82), (0.54, 0.72)]]),
    '(': (0.36, [[(0.28, 0.06), (0.12, 0.34), (0.10, 0.68), (0.28, 0.98)]]),
    ')': (0.36, [[(0.08, 0.06), (0.24, 0.34), (0.26, 0.68), (0.08, 0.98)]]),
    '~': (0.58, [[(0.06, 0.58), (0.20, 0.44), (0.38, 0.64), (0.52, 0.50)]]),
}


class Builder:
    def __init__(self, seed=42):
        self.rng = random.Random(seed)
        self.counter = 0

    def next_id(self, prefix='o'):
        self.counter += 1
        return f'{prefix}-{self.counter}'

    def _ink_obj(self, raw_pts, width, color=None, brush=None, marker=False,
                 nib_angle=None, smoothing=2, tilt=None, layer=None, groups=None, oid=None):
        xs = [p[0] for p in raw_pts]
        ys = [p[1] for p in raw_pts]
        pad = width * (2.5 if brush == 'pencil' else 1.2)
        min_x, max_x = min(xs) - pad, max(xs) + pad
        min_y, max_y = min(ys) - pad, max(ys) + pad
        pts = []
        n = len(raw_pts)
        for i, p in enumerate(raw_pts):
            t = i / max(1, n - 1)
            # Natural pressure envelope: soft landing, firm body, tapered lift
            if len(p) >= 3:
                pr = p[2]
            else:
                env = math.sin(min(1.0, t * 4.0) * math.pi / 2) * math.sin(min(1.0, (1.0 - t) * 4.0) * math.pi / 2)
                pr = 0.52 + 0.42 * env
            if tilt is not None:
                pts.append([round(p[0], 2), round(p[1], 2), round(pr, 3), tilt[0], tilt[1]])
            else:
                pts.append([round(p[0], 2), round(p[1], 2), round(pr, 3)])
        obj = {
            'id': oid or self.next_id('ink'),
            'type': 'ink',
            'x': round(min_x, 2),
            'y': round(min_y, 2),
            'w': round(max(1.0, max_x - min_x), 2),
            'h': round(max(1.0, max_y - min_y), 2),
            'width': round(width, 2),
            'points': pts,
            'smoothing': smoothing,
        }
        if color:
            obj['color'] = color
        if brush:
            obj['brush'] = brush
        if marker:
            obj['marker'] = True
        if nib_angle is not None:
            obj['nibAngle'] = nib_angle
        if layer:
            obj['layer'] = layer
        if groups:
            obj['groups'] = list(groups)
        return obj

    def stroke(self, ctrl_pts, width=2.4, color=None, brush=None, marker=False,
               nib_angle=None, smoothing=2, tilt=None, layer=None, groups=None,
               samples_per_seg=8, jitter=0.0, oid=None):
        pts = _catmull_rom(ctrl_pts, samples_per_seg=samples_per_seg)
        if jitter > 0:
            pts = [(x + self.rng.uniform(-jitter, jitter),
                    y + self.rng.uniform(-jitter, jitter)) for x, y in pts]
        return self._ink_obj(pts, width, color=color, brush=brush, marker=marker,
                             nib_angle=nib_angle, smoothing=smoothing, tilt=tilt,
                             layer=layer, groups=groups, oid=oid)

    def handwrite(self, text, x, y, height=26.0, width=2.4, color=None,
                  brush='fountain', nib_angle=35, slant=0.14, tracking=0.10,
                  tilt=None, layer=None, groups=None):
        """Render natural handwritten strokes for a string."""
        objs = []
        cx = x
        for ch in text:
            adv, strokes = GLYPHS.get(ch, GLYPHS[' '])
            # Organic micro-variation per character
            dy_base = self.rng.uniform(-0.025, 0.025) * height
            scale_y = height * self.rng.uniform(0.97, 1.03)
            for s in strokes:
                world = []
                for gx, gy in s:
                    wx = cx + gx * height + (1.0 - gy) * slant * height
                    wy = y + gy * scale_y + dy_base
                    world.append((wx, wy))
                pts = _catmull_rom(world, samples_per_seg=5)
                # Downstroke pressure modulation
                rich = []
                n = len(pts)
                for i, (px, py) in enumerate(pts):
                    t = i / max(1, n - 1)
                    dy = pts[min(n - 1, i + 1)][1] - pts[max(0, i - 1)][1]
                    down = 1.0 if dy >= 0 else 0.58
                    taper = math.sin(min(1.0, t * 5.0) * math.pi / 2) * math.sin(min(1.0, (1.0 - t) * 5.0) * math.pi / 2)
                    pr = max(0.30, min(1.0, (0.55 + 0.40 * taper) * down))
                    rich.append((px, py, pr))
                objs.append(self._ink_obj(
                    rich, width=width, color=color, brush=brush,
                    nib_angle=nib_angle if brush == 'fountain' else None,
                    tilt=tilt, smoothing=2, layer=layer, groups=groups,
                ))
            cx += (adv + tracking) * height
        return objs, cx - x

    def highlighter_band(self, x, y, length, width=18.0, color=AMBER, layer=None, groups=None):
        pts = [
            (x, y + self.rng.uniform(-1.0, 1.0), 0.9),
            (x + length * 0.35, y + self.rng.uniform(-1.5, 1.0), 0.95),
            (x + length * 0.72, y + self.rng.uniform(-1.0, 1.5), 0.95),
            (x + length, y + self.rng.uniform(-1.0, 1.0), 0.9),
        ]
        curve = _catmull_rom([(p[0], p[1]) for p in pts], samples_per_seg=8)
        return self._ink_obj(curve, width=width, color=color, marker=True,
                             smoothing=2, layer=layer, groups=groups)

    def text(self, s, x, y, w, h=28, color=None, layer=None, groups=None, anchor=None, oid=None):
        obj = {
            'id': oid or self.next_id('txt'),
            'type': 'text',
            'x': round(x, 2), 'y': round(y, 2), 'w': round(w, 2), 'h': round(h, 2),
            'text': s,
        }
        if color:
            obj['color'] = color
        if layer:
            obj['layer'] = layer
        if groups:
            obj['groups'] = list(groups)
        if anchor:
            obj['anchor'] = anchor
        return obj

    def check(self, s, x, y, w, checked=False, color=None, layer=None, groups=None, anchor=None, oid=None):
        obj = {
            'id': oid or self.next_id('chk'),
            'type': 'check',
            'x': round(x, 2), 'y': round(y, 2), 'w': round(w, 2), 'h': 26,
            'text': s,
            'checked': bool(checked),
        }
        if color:
            obj['color'] = color
        if layer:
            obj['layer'] = layer
        if groups:
            obj['groups'] = list(groups)
        if anchor:
            obj['anchor'] = anchor
        return obj

    def shape(self, kind, x, y, w, h, text=None, width=2.0, color=None,
              layer=None, groups=None, oid=None):
        obj = {
            'id': oid or self.next_id(kind),
            'type': kind,
            'x': round(x, 2), 'y': round(y, 2), 'w': round(w, 2), 'h': round(h, 2),
            'width': round(width, 2),
        }
        if text:
            obj['text'] = text
        if color:
            obj['color'] = color
        if layer:
            obj['layer'] = layer
        if groups:
            obj['groups'] = list(groups)
        return obj

    def line(self, x1, y1, x2, y2, kind='line', width=2.0, color=None, text=None,
             route=None, track=None, from_shape=None, to_shape=None,
             layer=None, groups=None, oid=None):
        if from_shape is not None and to_shape is not None:
            ax, ay = self._anchor(from_shape, (to_shape['x'] + to_shape['w'] / 2, to_shape['y'] + to_shape['h'] / 2), route, True, track)
            bx, by = self._anchor(to_shape, (from_shape['x'] + from_shape['w'] / 2, from_shape['y'] + from_shape['h'] / 2), route, False, track)
            x1, y1, x2, y2 = ax, ay, bx, by
        obj = {
            'id': oid or self.next_id(kind),
            'type': kind,
            'x': round(x1, 2), 'y': round(y1, 2),
            'w': round(x2 - x1, 2), 'h': round(y2 - y1, 2),
            'width': round(width, 2),
        }
        if color:
            obj['color'] = color
        if text:
            obj['text'] = text
        if route:
            obj['route'] = route
        if track is not None:
            obj['track'] = round(track, 2)
        if from_shape is not None:
            obj['from'] = from_shape['id']
        if to_shape is not None:
            obj['to'] = to_shape['id']
        if layer:
            obj['layer'] = layer
        if groups:
            obj['groups'] = list(groups)
        return obj

    @staticmethod
    def _anchor(shape, other, route, is_from, track):
        cx = shape['x'] + shape['w'] / 2
        cy = shape['y'] + shape['h'] / 2
        if track is not None:
            side = -1.0 if track < 0 else 1.0
            if route == 'elbow':
                return (cx, cy + (shape['h'] / 2 if is_from else -shape['h'] / 2))
            return (cx + side * shape['w'] / 2, cy)
        dx, dy = other[0] - cx, other[1] - cy
        a = shape['w'] / 2
        b = shape['h'] / 2
        if route == 'elbow':
            if is_from:
                if abs(dx) >= a:
                    return (cx + math.copysign(a, dx), cy)
                return (other[0], cy + math.copysign(b, dy))
            if abs(dy) >= b:
                return (cx, cy + math.copysign(b, dy))
            return (cx + math.copysign(a, dx), other[1])
        kind = shape['type']
        nx, ny = dx / max(1e-6, a), dy / max(1e-6, b)
        if kind == 'ellipse':
            d = math.hypot(nx, ny)
        elif kind == 'diamond':
            d = abs(nx) + abs(ny)
        else:
            d = max(abs(nx), abs(ny))
        return (cx + dx / d, cy + dy / d) if d >= 1.0 else (cx, cy)

    def image(self, png_bytes, x, y, w, h, px_w, px_h, locked=False, page=None,
              layer=None, groups=None, oid=None):
        obj = {
            'id': oid or self.next_id('img'),
            'type': 'image',
            'x': round(x, 2), 'y': round(y, 2), 'w': round(w, 2), 'h': round(h, 2),
            'png': base64.b64encode(png_bytes).decode('ascii'),
            'pixelWidth': int(px_w),
            'pixelHeight': int(px_h),
        }
        if locked:
            obj['locked'] = True
        if page is not None:
            obj['page'] = int(page)
        if layer:
            obj['layer'] = layer
        if groups:
            obj['groups'] = list(groups)
        return obj

    def reference(self, target_note_id, obj_ids, x, y, w, h, layer=None, groups=None, oid=None):
        obj = {
            'id': oid or self.next_id('ref'),
            'type': 'reference',
            'x': round(x, 2), 'y': round(y, 2), 'w': round(w, 2), 'h': round(h, 2),
            'target': target_note_id,
            'ids': list(obj_ids),
        }
        if layer:
            obj['layer'] = layer
        if groups:
            obj['groups'] = list(groups)
        return obj

    def table(self, rows, x, y, col_widths, row_height=34.0, header_color=BLUE,
              layer=None, groups=None):
        objs = []
        cy = y
        for r_idx, row in enumerate(rows):
            cx = x
            is_hdr = r_idx == 0
            for c_idx, cell in enumerate(row):
                cw = col_widths[c_idx]
                objs.append(self.shape(
                    'rect', cx, cy, cw, row_height,
                    text=cell,
                    width=2.0 if is_hdr else 1.0,
                    color=header_color if is_hdr else None,
                    layer=layer, groups=groups,
                ))
                cx += cw
            cy += row_height
        return objs, cy - y


# ---------------------------------------------------------------------------
# High-craft Cairo PNG illustration renderers
# ---------------------------------------------------------------------------

def _rrect(ctx, x, y, w, h, r):
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    ctx.close_path()


def _surface_to_png(surf):
    buf = io.BytesIO()
    surf.write_to_png(buf)
    return buf.getvalue()


def render_kitchen_moodboard():
    """Render a crisp architectural material & color palette board (640x360)."""
    W, H = 640, 360
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, H)
    ctx = cairo.Context(surf)

    # Warm linen card backdrop
    _rrect(ctx, 2, 2, W - 4, H - 4, 16)
    ctx.set_source_rgb(0.975, 0.968, 0.952)
    ctx.fill_preserve()
    ctx.set_source_rgb(0.84, 0.81, 0.77)
    ctx.set_line_width(2)
    ctx.stroke()

    # Header bar
    ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    ctx.set_font_size(15)
    ctx.set_source_rgb(0.18, 0.21, 0.26)
    ctx.move_to(24, 34)
    ctx.show_text('MATERIAL PALETTE  ·  WARM MODERN OAK & SAGE')

    ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
    ctx.set_font_size(11.5)
    ctx.set_source_rgb(0.45, 0.44, 0.42)
    ctx.move_to(480, 34)
    ctx.show_text('CEDAR ST. SPEC')

    # Swatch 1: Rift-Cut White Oak (realistic wood grain)
    sx, sy, sw, sh = 24, 54, 138, 178
    ctx.save()
    _rrect(ctx, sx, sy, sw, sh, 10)
    ctx.clip()
    g = cairo.LinearGradient(sx, sy, sx + sw, sy + sh)
    g.add_color_stop_rgb(0, 0.82, 0.69, 0.51)
    g.add_color_stop_rgb(0.5, 0.76, 0.61, 0.43)
    g.add_color_stop_rgb(1, 0.71, 0.56, 0.38)
    ctx.set_source(g)
    ctx.paint()
    rng = random.Random(101)
    for i in range(28):
        gx = sx + i * 5.2 + rng.uniform(-1, 1)
        ctx.set_source_rgba(0.48, 0.34, 0.19, rng.uniform(0.10, 0.24))
        ctx.set_line_width(rng.uniform(0.8, 2.0))
        ctx.move_to(gx, sy)
        ctx.curve_to(gx + rng.uniform(-4, 4), sy + sh * 0.33,
                     gx + rng.uniform(-4, 4), sy + sh * 0.66,
                     gx + rng.uniform(-2, 2), sy + sh)
        ctx.stroke()
    ctx.restore()
    _rrect(ctx, sx, sy, sw, sh, 10)
    ctx.set_source_rgba(0.35, 0.25, 0.15, 0.25)
    ctx.set_line_width(1.2)
    ctx.stroke()

    # Swatch 2: Honed Carrara Quartz (marble veining)
    sx2 = 176
    ctx.save()
    _rrect(ctx, sx2, sy, sw, sh, 10)
    ctx.clip()
    g2 = cairo.LinearGradient(sx2, sy, sx2 + sw, sy + sh)
    g2.add_color_stop_rgb(0, 0.96, 0.96, 0.95)
    g2.add_color_stop_rgb(1, 0.90, 0.91, 0.90)
    ctx.set_source(g2)
    ctx.paint()
    veins = [
        [(sx2 - 10, sy + 42), (sx2 + 44, sy + 68), (sx2 + 95, sy + 115), (sx2 + 150, sy + 148)],
        [(sx2 + 18, sy - 5), (sx2 + 60, sy + 52), (sx2 + 108, sy + 88), (sx2 + 146, sy + 118)],
        [(sx2 - 8, sy + 128), (sx2 + 50, sy + 140), (sx2 + 105, sy + 162), (sx2 + 148, sy + 178)],
    ]
    for v in veins:
        ctx.set_source_rgba(0.56, 0.59, 0.63, 0.28)
        ctx.set_line_width(3.4)
        ctx.move_to(*v[0])
        ctx.curve_to(*v[1], *v[2], *v[3])
        ctx.stroke()
        ctx.set_source_rgba(0.45, 0.48, 0.52, 0.22)
        ctx.set_line_width(1.1)
        ctx.move_to(v[0][0], v[0][1] + 2)
        ctx.curve_to(v[1][0], v[1][1] + 2, v[2][0], v[2][1] + 1, v[3][0], v[3][1] + 2)
        ctx.stroke()
    ctx.restore()
    _rrect(ctx, sx2, sy, sw, sh, 10)
    ctx.set_source_rgba(0.4, 0.4, 0.4, 0.22)
    ctx.set_line_width(1.2)
    ctx.stroke()

    # Swatch 3: Hand-Glazed Sage Zellige Tile Grid
    sx3 = 328
    ctx.save()
    _rrect(ctx, sx3, sy, sw, sh, 10)
    ctx.clip()
    ctx.set_source_rgb(0.92, 0.91, 0.88)
    ctx.paint()
    shades = [
        (0.52, 0.64, 0.57), (0.48, 0.60, 0.54), (0.56, 0.67, 0.60),
        (0.46, 0.58, 0.52), (0.54, 0.65, 0.58), (0.50, 0.62, 0.55),
    ]
    tw, th = 42, 40
    for row in range(5):
        for col in range(4):
            tx = sx3 + 3 + col * (tw + 3) - (16 if row % 2 else 0)
            ty = sy + 3 + row * (th + 3)
            r, gr, b = shades[(row * 3 + col) % len(shades)]
            tg = cairo.LinearGradient(tx, ty, tx + tw, ty + th)
            tg.add_color_stop_rgb(0, min(1, r + 0.05), min(1, gr + 0.05), min(1, b + 0.04))
            tg.add_color_stop_rgb(1, r - 0.04, gr - 0.04, b - 0.03)
            ctx.set_source(tg)
            _rrect(ctx, tx, ty, tw, th, 3)
            ctx.fill()
            # Subtle glaze sheen
            ctx.set_source_rgba(1, 1, 1, 0.14)
            ctx.rectangle(tx + 3, ty + 3, tw - 6, 6)
            ctx.fill()
    ctx.restore()
    _rrect(ctx, sx3, sy, sw, sh, 10)
    ctx.set_source_rgba(0.28, 0.38, 0.32, 0.25)
    ctx.set_line_width(1.2)
    ctx.stroke()

    # Swatch 4: Brushed Unlacquered Brass + Warm Pendant Accent
    sx4 = 480
    ctx.save()
    _rrect(ctx, sx4, sy, sw, 112, 10)
    ctx.clip()
    bg = cairo.LinearGradient(sx4, sy, sx4 + sw, sy + 112)
    bg.add_color_stop_rgb(0, 0.85, 0.70, 0.39)
    bg.add_color_stop_rgb(0.45, 0.78, 0.61, 0.29)
    bg.add_color_stop_rgb(0.75, 0.89, 0.76, 0.48)
    bg.add_color_stop_rgb(1, 0.68, 0.52, 0.23)
    ctx.set_source(bg)
    ctx.paint()
    for i in range(44):
        ctx.set_source_rgba(1, 0.96, 0.82, 0.09)
        ctx.set_line_width(0.8)
        ctx.move_to(sx4, sy + i * 2.6)
        ctx.line_to(sx4 + sw, sy + i * 2.6)
        ctx.stroke()
    # Brass cabinet pull detail
    _rrect(ctx, sx4 + 28, sy + 49, 82, 12, 6)
    ctx.set_source_rgba(0.42, 0.30, 0.10, 0.35)
    ctx.fill()
    _rrect(ctx, sx4 + 26, sy + 46, 82, 12, 6)
    ctx.set_source_rgb(0.92, 0.80, 0.52)
    ctx.fill_preserve()
    ctx.set_source_rgba(0.50, 0.37, 0.14, 0.5)
    ctx.set_line_width(1)
    ctx.stroke()
    ctx.restore()
    _rrect(ctx, sx4, sy, sw, 112, 10)
    ctx.set_source_rgba(0.45, 0.34, 0.14, 0.28)
    ctx.set_line_width(1.2)
    ctx.stroke()

    # Swatch 4b: Deep Slate Island Paint
    _rrect(ctx, sx4, sy + 122, sw, 56, 10)
    ctx.set_source_rgb(0.15, 0.20, 0.29)
    ctx.fill()
    ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    ctx.set_font_size(11)
    ctx.set_source_rgb(0.93, 0.94, 0.96)
    ctx.move_to(sx4 + 14, sy + 148)
    ctx.show_text('Island Base')
    ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
    ctx.set_font_size(10)
    ctx.set_source_rgba(0.85, 0.88, 0.93, 0.85)
    ctx.move_to(sx4 + 14, sy + 164)
    ctx.show_text('Matte Slate  #25324A')

    # Captions below swatches
    labels = [
        (sx, 'Rift White Oak', 'Perimeter lowers'),
        (sx2, 'Honed Carrara', 'Counters & island'),
        (sx3, 'Sage Zellige 4×4', 'Full-height backsplash'),
        (sx4, 'Brushed Brass', 'Pulls & pendants'),
    ]
    for lx, title, sub in labels:
        ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
        ctx.set_font_size(12.5)
        ctx.set_source_rgb(0.18, 0.21, 0.26)
        ctx.move_to(lx + 2, sy + sh + 22)
        ctx.show_text(title)
        ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(10.5)
        ctx.set_source_rgb(0.45, 0.44, 0.42)
        ctx.move_to(lx + 2, sy + sh + 38)
        ctx.show_text(sub)

    # Bottom color harmony strip
    strip_y = 294
    ctx.set_source_rgb(0.86, 0.84, 0.80)
    ctx.set_line_width(1)
    ctx.move_to(24, strip_y)
    ctx.line_to(W - 24, strip_y)
    ctx.stroke()

    dots = [
        ((0.97, 0.96, 0.94), 'Alabaster Wall'),
        ((0.77, 0.63, 0.45), 'White Oak'),
        ((0.52, 0.63, 0.56), 'Sage Glaze'),
        ((0.83, 0.67, 0.36), 'Warm Brass'),
        ((0.15, 0.20, 0.29), 'Slate Island'),
    ]
    for idx, (rgb, name) in enumerate(dots):
        dx = 38 + idx * 118
        ctx.arc(dx, strip_y + 32, 13, 0, 2 * math.pi)
        ctx.set_source_rgb(*rgb)
        ctx.fill_preserve()
        ctx.set_source_rgba(0.2, 0.2, 0.2, 0.25)
        ctx.set_line_width(1)
        ctx.stroke()
        ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(10.5)
        ctx.set_source_rgb(0.30, 0.31, 0.33)
        ctx.move_to(dx + 20, strip_y + 36)
        ctx.show_text(name)

    return _surface_to_png(surf), W, H


def render_kitchen_elevation():
    """Render a crisp North Wall Kitchen Elevation drawing (680x360)."""
    W, H = 680, 360
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, H)
    ctx = cairo.Context(surf)

    # Architectural warm paper background
    ctx.set_source_rgb(0.985, 0.982, 0.972)
    ctx.paint()
    ctx.set_source_rgb(0.82, 0.80, 0.76)
    ctx.set_line_width(1.5)
    ctx.rectangle(6, 6, W - 12, H - 12)
    ctx.stroke()

    # Wall & floor baseline
    floor_y = 312
    wall_top = 42
    wall_l, wall_r = 44, 636

    # Subtle sage backsplash band
    ctx.set_source_rgba(0.54, 0.66, 0.59, 0.30)
    ctx.rectangle(wall_l, 152, wall_r - wall_l, 62)
    ctx.fill()
    # Tile grid lines inside backsplash
    ctx.set_source_rgba(0.36, 0.48, 0.41, 0.25)
    ctx.set_line_width(0.8)
    for tx in range(wall_l, wall_r, 18):
        ctx.move_to(tx, 152)
        ctx.line_to(tx, 214)
    for ty in range(152, 215, 15):
        ctx.move_to(wall_l, ty)
        ctx.line_to(wall_r, ty)
    ctx.stroke()

    # Left floating oak shelves
    for sy in (98, 134):
        ctx.set_source_rgb(0.78, 0.64, 0.46)
        ctx.rectangle(64, sy, 148, 10)
        ctx.fill_preserve()
        ctx.set_source_rgb(0.35, 0.27, 0.18)
        ctx.set_line_width(1.2)
        ctx.stroke()
    # Ceramic bowls / pitcher on shelf
    ctx.set_source_rgb(0.92, 0.91, 0.88)
    ctx.arc(100, 92, 11, math.pi, 2 * math.pi)
    ctx.close_path()
    ctx.fill_preserve()
    ctx.set_source_rgb(0.3, 0.32, 0.35)
    ctx.stroke()
    ctx.set_source_rgb(0.52, 0.63, 0.56)
    ctx.rectangle(132, 74, 16, 24)
    ctx.fill_preserve()
    ctx.set_source_rgb(0.25, 0.32, 0.28)
    ctx.stroke()

    # Sculpted plaster range hood (center-left)
    ctx.set_source_rgb(0.95, 0.94, 0.91)
    ctx.move_to(262, wall_top)
    ctx.line_to(326, wall_top)
    ctx.line_to(350, 146)
    ctx.line_to(238, 146)
    ctx.close_path()
    ctx.fill_preserve()
    ctx.set_source_rgb(0.22, 0.25, 0.30)
    ctx.set_line_width(1.8)
    ctx.stroke()
    # Brass trim bar at bottom of hood
    ctx.set_source_rgb(0.82, 0.66, 0.34)
    ctx.rectangle(238, 140, 112, 6)
    ctx.fill()

    # Garden Casement Window (right)
    wx, wy, ww, wh = 420, 62, 184, 128
    gsky = cairo.LinearGradient(wx, wy, wx, wy + wh)
    gsky.add_color_stop_rgb(0, 0.80, 0.90, 0.96)
    gsky.add_color_stop_rgb(0.65, 0.91, 0.95, 0.92)
    gsky.add_color_stop_rgb(1, 0.72, 0.82, 0.69)
    ctx.set_source(gsky)
    ctx.rectangle(wx, wy, ww, wh)
    ctx.fill()
    # Soft distant cedar silhouettes outside window
    ctx.set_source_rgba(0.32, 0.48, 0.35, 0.45)
    for tx, th in [(450, 56), (482, 74), (532, 64), (576, 52)]:
        ctx.move_to(tx, wy + wh)
        ctx.line_to(tx + 18, wy + wh - th)
        ctx.line_to(tx + 36, wy + wh)
        ctx.close_path()
        ctx.fill()
    # Window frame & mullions
    ctx.set_source_rgb(0.20, 0.24, 0.30)
    ctx.set_line_width(3)
    ctx.rectangle(wx, wy, ww, wh)
    ctx.stroke()
    ctx.set_line_width(1.8)
    ctx.move_to(wx + ww / 2, wy)
    ctx.line_to(wx + ww / 2, wy + wh)
    ctx.move_to(wx, wy + wh * 0.42)
    ctx.line_to(wx + ww, wy + wh * 0.42)
    ctx.stroke()

    # Honed Carrara Countertop slab
    ctx.set_source_rgb(0.94, 0.94, 0.93)
    ctx.rectangle(wall_l, 214, wall_r - wall_l, 10)
    ctx.fill_preserve()
    ctx.set_source_rgb(0.22, 0.25, 0.30)
    ctx.set_line_width(1.5)
    ctx.stroke()

    # Lower White Oak Cabinets + Range
    cab_y, cab_h = 224, 88
    sections = [
        (44, 96, 'oak'), (140, 96, 'oak'), (236, 116, 'range'),
        (352, 84, 'oak'), (436, 112, 'sink'), (548, 88, 'oak'),
    ]
    for cx, cw, kind in sections:
        if kind == 'range':
            ctx.set_source_rgb(0.86, 0.87, 0.89)
            ctx.rectangle(cx, cab_y - 4, cw, cab_h + 4)
            ctx.fill_preserve()
            ctx.set_source_rgb(0.20, 0.24, 0.30)
            ctx.set_line_width(1.6)
            ctx.stroke()
            # Oven window & brass knobs
            ctx.set_source_rgb(0.22, 0.25, 0.30)
            ctx.rectangle(cx + 16, cab_y + 24, cw - 32, 42)
            ctx.fill()
            for k in range(5):
                ctx.arc(cx + 18 + k * 20, cab_y + 8, 4, 0, 2 * math.pi)
                ctx.set_source_rgb(0.82, 0.66, 0.34)
                ctx.fill()
        else:
            ctx.set_source_rgb(0.80, 0.66, 0.48)
            ctx.rectangle(cx, cab_y, cw, cab_h)
            ctx.fill_preserve()
            ctx.set_source_rgb(0.28, 0.24, 0.20)
            ctx.set_line_width(1.4)
            ctx.stroke()
            # Drawer divider + brass pull
            if kind == 'sink':
                # Farmhouse apron sink front
                ctx.set_source_rgb(0.97, 0.97, 0.96)
                ctx.rectangle(cx + 8, cab_y - 2, cw - 16, 26)
                ctx.fill_preserve()
                ctx.set_source_rgb(0.28, 0.30, 0.34)
                ctx.stroke()
                # Gooseneck brass faucet
                ctx.set_source_rgb(0.80, 0.64, 0.32)
                ctx.set_line_width(2.6)
                ctx.move_to(cx + cw / 2, 214)
                ctx.line_to(cx + cw / 2, 186)
                ctx.arc(cx + cw / 2 + 10, 186, 10, math.pi, 0)
                ctx.stroke()
            else:
                ctx.set_source_rgb(0.45, 0.36, 0.25)
                ctx.set_line_width(1.0)
                ctx.move_to(cx, cab_y + 24)
                ctx.line_to(cx + cw, cab_y + 24)
                ctx.stroke()
                ctx.set_source_rgb(0.82, 0.66, 0.34)
                ctx.set_line_width(2.4)
                ctx.move_to(cx + cw * 0.34, cab_y + 12)
                ctx.line_to(cx + cw * 0.66, cab_y + 12)
                ctx.stroke()

    # Floor line & ceiling line
    ctx.set_source_rgb(0.18, 0.21, 0.26)
    ctx.set_line_width(2.2)
    ctx.move_to(26, floor_y)
    ctx.line_to(W - 26, floor_y)
    ctx.stroke()
    ctx.set_source_rgba(0.22, 0.25, 0.30, 0.45)
    ctx.set_line_width(1.0)
    ctx.move_to(26, wall_top)
    ctx.line_to(W - 26, wall_top)
    ctx.stroke()

    # Architectural title block
    ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    ctx.set_font_size(12)
    ctx.set_source_rgb(0.18, 0.21, 0.26)
    ctx.move_to(44, 338)
    ctx.show_text('NORTH WALL ELEVATION  ·  SCALE 1/2" = 1\'-0"')
    ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
    ctx.set_font_size(10.5)
    ctx.set_source_rgb(0.45, 0.44, 0.42)
    ctx.move_to(472, 338)
    ctx.show_text('9\'-0" CEILING  ·  36" COUNTER')

    return _surface_to_png(surf), W, H


def render_trailmap_topo():
    """Render a crisp topographic ridge trail card with elevation profile (620x380)."""
    W, H = 620, 380
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, H)
    ctx = cairo.Context(surf)

    # Outer rounded map card
    _rrect(ctx, 2, 2, W - 4, H - 4, 16)
    ctx.set_source_rgb(0.955, 0.968, 0.952)
    ctx.fill_preserve()
    ctx.set_source_rgb(0.75, 0.81, 0.76)
    ctx.set_line_width(2)
    ctx.stroke()

    # Clip map area
    ctx.save()
    _rrect(ctx, 14, 14, W - 28, 250, 12)
    ctx.clip()

    # Subtle hypsometric tint gradient
    mg = cairo.LinearGradient(14, 14, W - 14, 264)
    mg.add_color_stop_rgb(0, 0.87, 0.93, 0.88)
    mg.add_color_stop_rgb(0.55, 0.94, 0.96, 0.91)
    mg.add_color_stop_rgb(1, 0.96, 0.93, 0.86)
    ctx.set_source(mg)
    ctx.paint()

    # Topographic contour rings around two mountain peaks
    peaks = [(220, 118, 1.0), (452, 92, 0.88)]
    for px, py, scale in peaks:
        for ring in range(1, 9):
            rx = ring * 26 * scale
            ry = ring * 17 * scale
            ctx.new_path()
            for a_i in range(65):
                a = a_i * 2 * math.pi / 64
                wobble = 1.0 + 0.12 * math.sin(3 * a + ring * 0.5) + 0.06 * math.cos(5 * a - ring)
                x = px + math.cos(a) * rx * wobble
                y = py + math.sin(a) * ry * wobble
                if a_i == 0:
                    ctx.move_to(x, y)
                else:
                    ctx.line_to(x, y)
            ctx.close_path()
            is_index = (ring % 3 == 0)
            ctx.set_source_rgba(0.36, 0.47, 0.39, 0.42 if is_index else 0.22)
            ctx.set_line_width(1.4 if is_index else 0.8)
            ctx.stroke()

    # Alpine creek
    ctx.set_source_rgba(0.18, 0.52, 0.74, 0.55)
    ctx.set_line_width(2.4)
    ctx.move_to(48, 256)
    ctx.curve_to(130, 210, 260, 232, 355, 196)
    ctx.curve_to(430, 170, 520, 212, 600, 184)
    ctx.stroke()

    # Highlighted Ridge Trail path (Lumen Cobalt Blue)
    trail = [(68, 224), (132, 184), (188, 140), (222, 114), (296, 134), (376, 116), (452, 90), (540, 126)]
    # White halo
    ctx.set_source_rgba(1, 1, 1, 0.85)
    ctx.set_line_width(7.5)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    ctx.move_to(*trail[0])
    for pt in trail[1:]:
        ctx.line_to(*pt)
    ctx.stroke()
    # Blue dashed trail
    ctx.set_source_rgb(0.16, 0.40, 0.84)
    ctx.set_line_width(3.6)
    ctx.set_dash([10, 6])
    ctx.move_to(*trail[0])
    for pt in trail[1:]:
        ctx.line_to(*pt)
    ctx.stroke()
    ctx.set_dash([])

    # Waypoint pins
    waypoints = [
        (68, 224, (0.26, 0.52, 0.30), 'Trailhead · 4,120 ft'),
        (222, 114, (0.84, 0.26, 0.31), 'North Ridge · 6,480 ft'),
        (452, 90, (0.16, 0.40, 0.84), 'Granite Overlook · 6,910 ft'),
    ]
    for wx, wy, col, lbl in waypoints:
        ctx.arc(wx, wy, 7, 0, 2 * math.pi)
        ctx.set_source_rgb(1, 1, 1)
        ctx.fill()
        ctx.arc(wx, wy, 5, 0, 2 * math.pi)
        ctx.set_source_rgb(*col)
        ctx.fill()
        # Pill label
        ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
        ctx.set_font_size(10.5)
        ext = ctx.text_extents(lbl)
        px = min(W - 30 - ext.width - 14, wx + 10)
        py = wy - 18
        _rrect(ctx, px, py, ext.width + 14, 20, 6)
        ctx.set_source_rgba(1, 1, 1, 0.90)
        ctx.fill()
        ctx.set_source_rgb(0.16, 0.20, 0.26)
        ctx.move_to(px + 7, py + 14)
        ctx.show_text(lbl)

    # Top-left "OFFLINE CACHED · 18.4 MB" badge
    _rrect(ctx, 26, 26, 178, 26, 13)
    ctx.set_source_rgba(0.15, 0.20, 0.29, 0.88)
    ctx.fill()
    ctx.arc(40, 39, 4.5, 0, 2 * math.pi)
    ctx.set_source_rgb(0.32, 0.82, 0.48)
    ctx.fill()
    ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    ctx.set_font_size(10.5)
    ctx.set_source_rgb(1, 1, 1)
    ctx.move_to(52, 43)
    ctx.show_text('OFFLINE TILES · 18.4 MB')
    ctx.restore()

    # Elevation profile band below map
    ey, eh = 282, 74
    ctx.select_font_face('Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    ctx.set_font_size(11.5)
    ctx.set_source_rgb(0.18, 0.21, 0.26)
    ctx.move_to(22, ey + 10)
    ctx.show_text('ELEVATION PROFILE  ·  8.4 MI  ·  +2,790 FT GAIN')

    prof_x, prof_w = 22, W - 44
    prof_top, prof_bot = ey + 20, ey + eh
    elevs = [0.10, 0.24, 0.48, 0.72, 0.82, 0.64, 0.78, 0.96, 0.86, 0.68]
    pts = [(prof_x + i * prof_w / (len(elevs) - 1),
            prof_bot - e * (prof_bot - prof_top)) for i, e in enumerate(elevs)]
    # Filled area
    ctx.move_to(prof_x, prof_bot)
    for x, y in pts:
        ctx.line_to(x, y)
    ctx.line_to(prof_x + prof_w, prof_bot)
    ctx.close_path()
    eg = cairo.LinearGradient(0, prof_top, 0, prof_bot)
    eg.add_color_stop_rgba(0, 0.16, 0.40, 0.84, 0.32)
    eg.add_color_stop_rgba(1, 0.16, 0.40, 0.84, 0.04)
    ctx.set_source(eg)
    ctx.fill()
    # Ridge stroke
    ctx.set_source_rgb(0.16, 0.40, 0.84)
    ctx.set_line_width(2.2)
    ctx.move_to(*pts[0])
    for x, y in pts[1:]:
        ctx.line_to(x, y)
    ctx.stroke()

    return _surface_to_png(surf), W, H


# ---------------------------------------------------------------------------
# Showcase 1: Cedar Street Kitchen Remodel
# ---------------------------------------------------------------------------

def build_kitchen_remodel():
    b = Builder(seed=2026)

    id_dash = 'kitchen-dash'
    id_plan = 'kitchen-plan'
    id_budget = 'kitchen-budget'

    # ---- Note 2: Floor Plan & Lighting (2-page engineering notebook, 3 layers) ----
    plan_objs = []
    # Page 1: Scale Floor Plan on Engineering Paper (612 x 792, margin 36)
    # Handwritten title on Page 1
    title_strokes, tw = b.handwrite('Floor Plan & Lighting', 52, 52, height=24, width=2.4,
                                    color=NAVY, brush='fountain', nib_angle=35, layer='base')
    plan_objs.extend(title_strokes)
    # Underlined heading straight line (for Next/Previous Underlined Heading!)
    plan_objs.append(b.line(50, 82, 50 + tw + 6, 82, width=1.8, color=TEAL, layer='base'))
    plan_objs.append(b.text('14\' × 16\' footprint · Scale 1 sq = 6 in · See [[Kitchen Remodel Dashboard]]',
                            52, 92, 508, 24, layer='base'))

    # Architectural perimeter walls (base layer)
    wx, wy, ww, wh = 76, 148, 460, 404
    # Room shell
    plan_objs.append(b.shape('rect', wx, wy, ww, wh, width=3.2, color=NAVY, layer='base'))
    # North garden window highlight on top wall
    plan_objs.append(b.line(wx + 240, wy, wx + 388, wy, width=6.0, color=TEAL, layer='base'))
    plan_objs.append(b.text('North Garden Window (6\'-0")', wx + 206, wy - 26, 236, 22, color=TEAL, layer='base'))
    # Pantry door opening on left wall
    plan_objs.append(b.line(wx, wy + 292, wx, wy + 362, width=5.0, color=AMBER, layer='base'))
    plan_objs.append(b.text('Pantry', wx - 54, wy + 316, 52, 22, layer='base'))

    # Perimeter L-shaped countertops
    plan_objs.append(b.shape('rect', wx + 4, wy + 4, ww - 8, 66, width=1.6, color=NAVY, layer='base'))
    plan_objs.append(b.shape('rect', wx + 4, wy + 70, 82, 204, width=1.6, color=NAVY, layer='base'))

    # Fixtures (Range, Sink, Fridge)
    sink = b.shape('rect', wx + 264, wy + 12, 102, 48, text='Apron Sink', width=1.8, color=TEAL, layer='base')
    stove = b.shape('rect', wx + 106, wy + 12, 108, 52, text='36" Range', width=1.8, color=NAVY, layer='base')
    fridge = b.shape('rect', wx + 10, wy + 188, 70, 78, text='Fridge', width=1.8, color=NAVY, layer='base')
    plan_objs.extend([sink, stove, fridge])

    # Center Island + 3 Barstools (these IDs are referenced by the Live Excerpt on the Dashboard!)
    island_ids = []
    island = b.shape('rect', wx + 148, wy + 162, 236, 104, text='7\' × 3.5\' Slate Island\nPrep + Seating',
                     width=2.4, color=NAVY, layer='base')
    plan_objs.append(island)
    island_ids.append(island['id'])
    for i in range(3):
        stool = b.shape('ellipse', wx + 178 + i * 70, wy + 280, 36, 36, width=1.6, color=NAVY, layer='base')
        plan_objs.append(stool)
        island_ids.append(stool['id'])

    # Work triangle in translucent Coral Highlighter (also in excerpt!)
    tri_pts = [
        (wx + 155, wy + 52), (wx + 312, wy + 52),
        (wx + 42, wy + 225), (wx + 155, wy + 52),
    ]
    tri = b.stroke(tri_pts, width=14.0, color=CORAL, marker=True, samples_per_seg=6, layer='base')
    plan_objs.append(tri)
    island_ids.append(tri['id'])
    # Also include sink, stove, fridge in the excerpt so the work triangle makes complete visual sense!
    island_ids = [stove['id'], sink['id'], fridge['id']] + island_ids

    # Dimension callouts in neat fineliner handwriting
    dim1, _ = b.handwrite('42" clear aisle', wx + 172, wy + 114, height=13, width=1.5, color=CORAL,
                          brush='fineliner', slant=0.08, layer='base')
    plan_objs.extend(dim1)
    plan_objs.append(b.line(wx + 154, wy + 74, wx + 154, wy + 158, kind='arrow', width=1.4, color=CORAL, layer='base'))

    # Layer 2: Electrical & Lighting (visible overlay!)
    pendant_xs = [wx + 190, wx + 266, wx + 342]
    for px in pendant_xs:
        p = b.shape('ellipse', px - 12, wy + 202, 24, 24, width=2.2, color=AMBER, layer='lighting')
        plan_objs.append(p)
        island_ids.append(p['id'])
    # Pendant circuit run
    plan_objs.append(b.line(pendant_xs[0] + 12, wy + 214, pendant_xs[1] - 12, wy + 214, width=1.5, color=AMBER, layer='lighting'))
    plan_objs.append(b.line(pendant_xs[1] + 12, wy + 214, pendant_xs[2] - 12, wy + 214, width=1.5, color=AMBER, layer='lighting'))
    # Recessed LED cans around perimeter
    for cx, cy in [(wx + 112, wy + 116), (wx + 266, wy + 116), (wx + 412, wy + 116),
                   (wx + 112, wy + 344), (wx + 266, wy + 344), (wx + 412, wy + 344)]:
        plan_objs.append(b.shape('ellipse', cx - 8, cy - 8, 16, 16, width=1.8, color=TEAL, layer='lighting'))
    lt_note, _ = b.handwrite('3 brass pendants on dimmer', wx + 150, wy + 372, height=13.5, width=1.6,
                             color=AMBER, brush='fineliner', slant=0.08, layer='lighting')
    plan_objs.extend(lt_note)
    plan_objs.append(b.text('Lighting: Amber = Island Pendants (2700K) · Teal = 4" Recessed Cans',
                            56, 578, 504, 26, color=TEAL, layer='lighting'))
    plan_objs.append(b.text('Tip: Open Layers (Ctrl+Shift+L) to toggle the hidden Peninsula option!',
                            56, 618, 504, 26, color=PLUM, layer='base'))

    # Layer 3: Hidden Alternate Peninsula Option!
    plan_objs.append(b.shape('rect', wx + 252, wy + 156, 204, 88, text='Alt: Attached Peninsula',
                             width=2.2, color=CORAL, layer='alt-peninsula'))
    alt_note, _ = b.handwrite('Opens floor for dining table', wx + 168, wy + 268, height=14, width=1.7,
                              color=CORAL, brush='pencil', tilt=(28, 16), layer='alt-peninsula')
    plan_objs.extend(alt_note)

    # Page 2 (Bookmarked!): North Wall Elevation PNG + Specs & Pencil Annotations
    p2y = page_y(2)
    p2_title, p2_tw = b.handwrite('North Wall Elevation', 52, p2y + 52, height=23, width=2.4,
                                  color=NAVY, brush='fountain', nib_angle=35, layer='base')
    plan_objs.extend(p2_title)
    plan_objs.append(b.line(50, p2y + 80, 50 + p2_tw + 6, p2y + 80, width=1.8, color=AMBER, layer='base'))

    elev_png, elev_pw, elev_ph = render_kitchen_elevation()
    plan_objs.append(b.image(elev_png, 48, p2y + 104, 516, 273, elev_pw, elev_ph, page=2, layer='base'))

    # Pencil sketch callouts pointing directly onto the elevation image
    plan_objs.append(b.line(235, p2y + 402, 260, p2y + 196, kind='arrow', width=1.8, color=AMBER, layer='base'))
    el_note, _ = b.handwrite('Limewash plaster hood', 68, p2y + 398, height=14, width=1.6,
                             color=AMBER, brush='pencil', tilt=(32, 12), layer='base')
    plan_objs.extend(el_note)

    plan_objs.append(b.text('Appliance & Millwork Spec Notes', 52, p2y + 452, 480, 26, color=NAVY, layer='base'))
    plan_objs.append(b.check('36" dual-fuel slide-in range (confirm 240V rough-in)', 52, p2y + 486, 512, checked=True, layer='base'))
    plan_objs.append(b.check('White oak floating shelves (2.25" thick, hidden brackets)', 52, p2y + 520, 512, checked=True, layer='base'))
    plan_objs.append(b.check('33" fireclay apron sink + unlacquered brass faucet', 52, p2y + 554, 512, checked=False, layer='base'))
    plan_objs.append(b.check('Route 2700K warm LED channel into lower shelf', 52, p2y + 588, 512, checked=False, layer='base'))

    plan_note = {
        'id': id_plan,
        'title': 'Floor Plan & Lighting',
        'paper': 'notebook:engineering',
        'pages': 2,
        'bookmarks': [2],
        'layers': [
            {'id': 'base', 'title': 'Architectural Plan', 'opacity': 1.0, 'hidden': False, 'locked': False},
            {'id': 'lighting', 'title': 'Electrical & Lighting', 'opacity': 0.95, 'hidden': False, 'locked': False},
            {'id': 'alt-peninsula', 'title': 'Alt: Peninsula Option', 'opacity': 0.88, 'hidden': True, 'locked': False},
        ],
        'activeLayer': 'lighting',
        'objects': plan_objs,
        'wikiLinks': {
            plan_objs[len(title_strokes) + 1]['id']: {
                'kitchen remodel dashboard': id_dash,
            },
        },
    }

    # ---- Note 3: Budget & Milestones (Cornell paper with Table + Flowchart + Checklist) ----
    bud_objs = []
    # Topic & Date in Cornell header (page margin 36, header height 3*24=72 -> y=36..108)
    b_title, _ = b.handwrite('Kitchen Budget & Schedule', 46, 58, height=20, width=2.2,
                             color=NAVY, brush='fountain', nib_angle=35)
    bud_objs.extend(b_title)
    bud_objs.append(b.text('Spring 2026', 446, 62, 120, 24, color=TEAL))

    # Cues column (x = 36..171)
    c1, _ = b.handwrite('Target $28k', 42, 152, height=13.5, width=1.6, color=GREEN, brush='fineliner', slant=0.08)
    c2, _ = b.handwrite('Permits first!', 42, 376, height=13.5, width=1.6, color=CORAL, brush='fineliner', slant=0.08)
    c3, _ = b.handwrite('10% buffer', 42, 536, height=13.5, width=1.6, color=AMBER, brush='fineliner', slant=0.08)
    bud_objs.extend(c1 + c2 + c3)
    bud_objs.append(b.text('#remodel #budget', 42, 200, 120, 24, color=BLUE))

    # Notes column (x = 184..572)
    # 1. Editable Budget Table
    tbl_rows = [
        ['Category', 'Estimate', 'Status'],
        ['White Oak Cabinets', '$10,400', 'Quoted'],
        ['Carrara Quartz', '$4,800', 'Sampled'],
        ['Electrical & Lights', '$3,200', 'Booked'],
        ['36" Dual-Fuel Range', '$5,600', 'Ordered'],
        ['Zellige Tile & Paint', '$2,150', 'In Stock'],
        ['Contingency (10%)', '$2,600', 'Reserved'],
    ]
    tbl_objs, _ = b.table(tbl_rows, 184, 136, [196, 90, 102], row_height=31, header_color=NAVY)
    bud_objs.extend(tbl_objs)

    # 2. Permit & Contractor Checklist (these IDs are referenced by the Live Excerpt on the Dashboard!)
    chk_ids = []
    chk_hdr = b.text('Permit & Contractor Milestones', 184, 366, 360, 24, color=NAVY)
    bud_objs.append(chk_hdr)
    chk_ids.append(chk_hdr['id'])
    checks = [
        ('Structural wall check with engineer', True),
        ('Submit electrical & plumbing permit packet', True),
        ('Finalize tile grout color (warm bone)', False),
        ('Schedule cabinet delivery week of May 4', False),
    ]
    for idx, (lbl, done) in enumerate(checks):
        c = b.check(lbl, 184, 394 + idx * 28, 384, checked=done)
        bud_objs.append(c)
        chk_ids.append(c['id'])

    # 3. Permit Approval Flowchart (real bound shapes + elbow connectors!)
    n_sub = b.shape('ellipse', 188, 522, 98, 38, text='Submit', width=2.0, color=NAVY)
    n_rev = b.shape('diamond', 312, 506, 122, 70, text='Permit OK?', width=2.0, color=BLUE)
    n_go = b.shape('rect', 466, 522, 102, 38, text='Rough-In', width=2.0, color=GREEN)
    n_fix = b.shape('rect', 318, 602, 110, 34, text='Revise Plans', width=1.8, color=CORAL)
    e1 = b.line(0, 0, 0, 0, kind='arrow', width=1.8, color=NAVY, from_shape=n_sub, to_shape=n_rev)
    e2 = b.line(0, 0, 0, 0, kind='arrow', width=1.8, color=GREEN, text='Yes', from_shape=n_rev, to_shape=n_go)
    e3 = b.line(0, 0, 0, 0, kind='arrow', width=1.8, color=CORAL, text='No', from_shape=n_rev, to_shape=n_fix)
    e4 = b.line(0, 0, 0, 0, kind='arrow', width=1.6, color=CORAL, route='elbow', from_shape=n_fix, to_shape=n_sub)
    bud_objs.extend([n_sub, n_rev, n_go, n_fix, e1, e2, e3, e4])

    # Summary band (y = 668..756)
    sum_txt = b.text('Total estimated spend: $28,750. Cabinets & range are the critical-path lead items.\nBack to [[Kitchen Remodel Dashboard]] · Inspect [[Floor Plan & Lighting]]',
                     46, 682, 524, 54)
    bud_objs.append(sum_txt)

    budget_note = {
        'id': id_budget,
        'title': 'Budget & Milestones',
        'paper': 'notebook:cornell',
        'pages': 1,
        'objects': bud_objs,
        'wikiLinks': {
            sum_txt['id']: {
                'kitchen remodel dashboard': id_dash,
                'floor plan & lighting': id_plan,
            },
        },
    }

    # ---- Note 1: Kitchen Remodel Dashboard (Infinite dot-grid board with Presentation groups!) ----
    dash_objs = []

    # Group 1: Hero Banner & Overview (Presentation slide 1)
    g1 = ['grp-kitchen-hero']
    dash_objs.append(b.highlighter_band(54, 96, 356, width=20, color=AMBER, groups=g1))
    hero_strokes, hero_w = b.handwrite('Cedar St. Kitchen', 56, 46, height=34, width=3.0,
                                       color=NAVY, brush='fountain', nib_angle=36, groups=g1)
    dash_objs.extend(hero_strokes)
    dash_objs.append(b.line(54, 90, 54 + hero_w + 8, 90, width=2.2, color=TEAL, groups=g1))

    intro = b.text(
        'Warm modern remodel — rift white oak lowers, honed Carrara counters, sage zellige tile, and a 7\' slate island.\n'
        'Open [[Floor Plan & Lighting]] or [[Budget & Milestones]]  ·  #remodel #kitchen',
        56, 112, 584, 72, groups=g1,
    )
    dash_objs.append(intro)

    # Hand-drawn pendant lamp doodle in Pencil + Brush wash beside title
    lamp_cord = b.stroke([(676, 36), (676, 66)], width=2.0, color=NAVY, brush='fineliner', groups=g1)
    lamp_shade = b.stroke([(650, 96), (664, 68), (688, 68), (702, 96), (650, 96)],
                          width=2.6, color=AMBER, brush='pencil', tilt=(35, 18), groups=g1)
    lamp_glow = b.stroke([(658, 108), (676, 114), (694, 108)],
                         width=10.0, color=AMBER, brush='brush', groups=g1)
    dash_objs.extend([lamp_cord, lamp_shade, lamp_glow])

    # Group 2: Material Moodboard PNG + Handwritten Callouts (Presentation slide 2)
    g2 = ['grp-kitchen-mood']
    mood_png, mood_pw, mood_ph = render_kitchen_moodboard()
    dash_objs.append(b.image(mood_png, 56, 206, 544, 306, mood_pw, mood_ph, groups=g2))
    # Pencil note + curved arrow to the sage tile
    dash_objs.append(b.stroke([(366, 538), (376, 520), (384, 506)], width=2.0, color=GREEN, groups=g2))
    m_note, _ = b.handwrite('Love the matte sage glaze!', 212, 528, height=15, width=1.8,
                            color=GREEN, brush='fountain', nib_angle=35, groups=g2)
    dash_objs.extend(m_note)

    # Group 3: Live Excerpt Cards + Quick Decisions (Presentation slide 3)
    g3 = ['grp-kitchen-live']
    ref_plan = b.reference(id_plan, island_ids, 636, 206, 360, 260, groups=g3)
    ref_bud = b.reference(id_budget, chk_ids, 636, 488, 360, 212, groups=g3)
    dash_objs.extend([ref_plan, ref_bud])

    # Quick Decisions card on bottom-left (Group 4)
    g4 = ['grp-kitchen-tasks']
    dash_objs.append(b.shape('rect', 56, 572, 544, 128, width=1.5, color=TEAL, groups=g4))
    dash_objs.append(b.text('This Week\'s Decisions', 74, 584, 300, 24, color=TEAL, groups=g4))
    dash_objs.append(b.check('Approve island overhang (12" vs 14" for stools)', 74, 612, 496, checked=True, groups=g4))
    dash_objs.append(b.check('Pick brass pendant drop height (32" above counter)', 74, 640, 496, checked=False, groups=g4))
    dash_objs.append(b.check('Order extra 15% sage zellige tile for cuts', 74, 668, 496, checked=False, groups=g4))

    dash_note = {
        'id': id_dash,
        'title': 'Kitchen Remodel Dashboard',
        'paper': 'dots',
        'objects': dash_objs,
        'wikiLinks': {
            intro['id']: {
                'floor plan & lighting': id_plan,
                'budget & milestones': id_budget,
            },
        },
    }

    return {
        'format': 'org.lumenstep.notebook',
        'version': 1,
        'collection': 'Kitchen Remodel',
        'notes': [dash_note, plan_note, budget_note],
    }


# ---------------------------------------------------------------------------
# Showcase 2: TrailMap App — Product & Architecture
# ---------------------------------------------------------------------------

def build_trailmap_studio():
    b = Builder(seed=3030)

    id_overview = 'trail-overview'
    id_arch = 'trail-arch'
    id_story = 'trail-story'

    # ---- Note 2: Sync Architecture (Infinite plain canvas, 2 Layers, anchored callouts) ----
    arch_objs = []
    a_title, a_tw = b.handwrite('Offline Sync Architecture', 48, 38, height=26, width=2.5,
                                color=NAVY, brush='fountain', nib_angle=35, layer='base')
    arch_objs.extend(a_title)
    arch_objs.append(b.line(46, 70, 46 + a_tw + 6, 70, width=2.0, color=BLUE, layer='base'))
    arch_objs.append(b.text('Drag any node to see attached elbow connectors reroute automatically · [[TrailMap — Launch Overview]]',
                            48, 82, 660, 24, layer='base'))

    # Diagram nodes (base layer) — clean 3-row layout with zero arrow crossings
    n_edit = b.shape('ellipse', 48, 152, 132, 54, text='Trail Editor', width=2.2, color=NAVY, layer='base')
    n_db = b.shape('rect', 246, 150, 148, 58, text='Local SQLite\nWAL Store', width=2.2, color=TEAL, layer='base')
    n_queue = b.shape('rect', 474, 150, 148, 58, text='Sync Queue', width=2.2, color=BLUE, layer='base')
    n_online = b.shape('diamond', 694, 136, 120, 86, text='Online?', width=2.2, color=AMBER, layer='base')
    n_push = b.shape('rect', 884, 150, 156, 58, text='Delta Push &\nTile Fetch', width=2.2, color=GREEN, layer='base')
    n_retry = b.shape('rect', 680, 278, 148, 52, text='Retry Backoff', width=2.0, color=CORAL, layer='base')
    n_cache = b.shape('rect', 884, 388, 156, 58, text='Offline MBTiles\nCache', width=2.2, color=PLUM, layer='base')
    n_render = b.shape('ellipse', 242, 388, 156, 58, text='Map Renderer', width=2.2, color=NAVY, layer='base')

    edges = [
        b.line(0, 0, 0, 0, kind='arrow', width=2.0, color=NAVY, text='save', from_shape=n_edit, to_shape=n_db, layer='base'),
        b.line(0, 0, 0, 0, kind='arrow', width=2.0, color=TEAL, text='enqueue', from_shape=n_db, to_shape=n_queue, layer='base'),
        b.line(0, 0, 0, 0, kind='arrow', width=2.0, color=BLUE, from_shape=n_queue, to_shape=n_online, layer='base'),
        b.line(0, 0, 0, 0, kind='arrow', width=2.0, color=GREEN, text='Yes', from_shape=n_online, to_shape=n_push, layer='base'),
        b.line(0, 0, 0, 0, kind='arrow', width=2.0, color=CORAL, text='No', from_shape=n_online, to_shape=n_retry, layer='base'),
        b.line(0, 0, 0, 0, kind='arrow', width=1.8, color=CORAL, route='elbow', text='retry', from_shape=n_retry, to_shape=n_queue, layer='base'),
        b.line(0, 0, 0, 0, kind='arrow', width=2.0, color=PLUM, text='pack', from_shape=n_push, to_shape=n_cache, layer='base'),
        b.line(0, 0, 0, 0, kind='arrow', width=2.0, color=PLUM, text='tiles', from_shape=n_cache, to_shape=n_render, layer='base'),
        b.line(0, 0, 0, 0, kind='arrow', width=1.8, color=TEAL, text='pins', from_shape=n_db, to_shape=n_render, layer='base'),
    ]
    core_nodes = [n_edit, n_db, n_queue, n_online, n_push, n_retry, n_cache, n_render]
    arch_objs.extend(core_nodes + edges)
    arch_excerpt_ids = [o['id'] for o in core_nodes + edges]

    # Layer 2: Review Notes (anchored callouts + highlighter + handwritten review notes)
    arch_objs.append(b.highlighter_band(472, 146, 152, width=16, color=AMBER, layer='review'))
    rev1 = b.check('Cap queue retries at 5 min when battery < 20%', 446, 504, 348, checked=False,
                   color=CORAL, anchor=n_queue['id'], layer='review')
    rev2 = b.check('Verify SHA-256 on MBTiles region packs', 816, 504, 240, checked=True,
                   color=PLUM, anchor=n_cache['id'], layer='review')
    arch_objs.extend([rev1, rev2])

    rn_ink, _ = b.handwrite('Zero network calls while hiking!', 52, 504, height=16, width=2.0,
                            color=GREEN, brush='fountain', nib_angle=35, layer='review')
    arch_objs.extend(rn_ink)

    arch_note = {
        'id': id_arch,
        'title': 'Sync Architecture',
        'paper': 'plain',
        'layers': [
            {'id': 'base', 'title': 'Core Pipeline', 'opacity': 1.0, 'hidden': False, 'locked': False},
            {'id': 'review', 'title': 'Architecture Review', 'opacity': 0.94, 'hidden': False, 'locked': False},
        ],
        'activeLayer': 'review',
        'objects': arch_objs,
        'wikiLinks': {
            arch_objs[len(a_title) + 1]['id']: {
                'trailmap — launch overview': id_overview,
            },
        },
    }

    # ---- Note 3: Onboarding Storyboard (notebook:storyboard — 6 widescreen frames!) ----
    # Exact frame geometry from notes/LNPageGuides.h:
    # r = LNPageContentRect(1) = (36, 36, 540, 720)
    # width = (540 - 24)/2 = 258, height = 258 * 9 / 16 = 145.125
    # Frame i: left = 36 + 282*(i%2), top = 36 + 240*(i//2) + 24 (after title line)
    story_objs = []
    story_excerpt_ids = []
    frames_meta = [
        ('1. Welcome & offline promise', 'Tap Start — no account needed.'),
        ('2. Pick mountain region', 'Lasso a trailhead box to cache.'),
        ('3. Download topo pack', 'Shows exact MB & Wi-Fi ETA.'),
        ('4. Live compass & ridge', 'Works offline with GPS only.'),
        ('5. Drop an overlook pin', 'Quick photo + handwritten note.'),
        ('6. Elevation summary', 'Export GPX or share to Notes.'),
    ]
    fw = (540.0 - 24.0) / 2.0
    fh = fw * 9.0 / 16.0
    for idx, (cap1, cap2) in enumerate(frames_meta):
        col = idx % 2
        row = idx // 2
        fx = 36.0 + (fw + 24.0) * col
        fy = 36.0 + (720.0 / 3.0) * row + 24.0
        frame_items = []

        if idx == 0:
            # Frame 1: Mountain silhouette + sun + CTA button
            frame_items.append(b.stroke([(fx + 18, fy + 112), (fx + 76, fy + 44), (fx + 126, fy + 92),
                                         (fx + 178, fy + 32), (fx + 240, fy + 112)],
                                        width=2.4, color=NAVY, brush='pencil', tilt=(30, 15)))
            frame_items.append(b.stroke([(fx + 184, fy + 40), (fx + 206, fy + 26)], width=10, color=AMBER, brush='brush'))
            frame_items.append(b.shape('rect', fx + 78, fy + 114, 102, 22, text='Start', width=1.6, color=BLUE))
        elif idx == 1:
            # Frame 2: Region grid + dashed selection box
            frame_items.append(b.shape('rect', fx + 24, fy + 20, 210, 104, width=1.2, color=NAVY))
            frame_items.append(b.highlighter_band(fx + 72, fy + 70, 96, width=44, color=TEAL))
            frame_items.append(b.shape('rect', fx + 64, fy + 42, 112, 56, text='Cascades', width=2.0, color=TEAL))
        elif idx == 2:
            # Frame 3: Download progress bar
            frame_items.append(b.text('Downloading Topo Pack…', fx + 28, fy + 26, 210, 22, color=NAVY))
            frame_items.append(b.shape('rect', fx + 34, fy + 68, 190, 16, width=1.4, color=NAVY))
            frame_items.append(b.highlighter_band(fx + 40, fy + 76, 134, width=12, color=BLUE))
            frame_items.append(b.text('72% · 18.4 MB', fx + 82, fy + 94, 110, 20, color=BLUE))
        elif idx == 3:
            # Frame 4: Trail curve + compass needle
            frame_items.append(b.stroke([(fx + 28, fy + 118), (fx + 88, fy + 84), (fx + 154, fy + 96), (fx + 226, fy + 36)],
                                        width=3.0, color=BLUE, brush='fountain', nib_angle=35))
            frame_items.append(b.shape('ellipse', fx + 196, fy + 18, 34, 34, text='N', width=1.6, color=CORAL))
            frame_items.append(b.shape('ellipse', fx + 118, fy + 82, 14, 14, width=2.4, color=GREEN))
        elif idx == 4:
            # Frame 5: Dropped pin + popover card
            frame_items.append(b.shape('ellipse', fx + 68, fy + 44, 24, 24, width=2.2, color=CORAL))
            frame_items.append(b.line(fx + 80, fy + 68, fx + 80, fy + 106, width=2.2, color=CORAL))
            frame_items.append(b.shape('rect', fx + 108, fy + 28, 128, 76, text='Granite Ridge\nBest at sunset', width=1.6, color=NAVY))
        elif idx == 5:
            # Frame 6: Elevation sparkline + stats
            frame_items.append(b.stroke([(fx + 24, fy + 108), (fx + 74, fy + 76), (fx + 122, fy + 86),
                                         (fx + 174, fy + 36), (fx + 230, fy + 58)],
                                        width=3.0, color=GREEN, brush='brush'))
            frame_items.append(b.text('8.4 mi · +2,790 ft', fx + 54, fy + 112, 160, 22, color=GREEN))

        # Captions on the two ruled lines below each frame
        t1 = b.text(cap1, fx + 2, fy + fh + 4, fw - 4, 22, color=NAVY)
        t2 = b.text(cap2, fx + 2, fy + fh + 28, fw - 4, 22)
        frame_items.extend([t1, t2])
        story_objs.extend(frame_items)
        if idx < 2:
            story_excerpt_ids.extend([o['id'] for o in frame_items])

    story_back = b.text('Back to [[TrailMap — Launch Overview]] · #storyboard #ux', 36, 758, 520, 22, color=BLUE)
    story_objs.append(story_back)

    story_note = {
        'id': id_story,
        'title': 'Onboarding Storyboard',
        'paper': 'notebook:storyboard',
        'pages': 1,
        'objects': story_objs,
        'wikiLinks': {
            story_back['id']: {
                'trailmap — launch overview': id_overview,
            },
        },
    }

    # ---- Note 1: TrailMap — Launch Overview (Infinite grid canvas with Wireframe + Map PNG + Excerpts) ----
    ov_objs = []

    # Group 1: Header & Vision
    g1 = ['grp-trail-hero']
    ov_objs.append(b.highlighter_band(46, 86, 266, width=20, color=BLUE, groups=g1))
    ov_title, ov_tw = b.handwrite('TrailMap v1.0', 48, 38, height=34, width=3.0,
                                  color=NAVY, brush='fountain', nib_angle=35, groups=g1)
    ov_objs.extend(ov_title)
    ov_objs.append(b.line(46, 82, 46 + ov_tw + 8, 82, width=2.2, color=BLUE, groups=g1))
    ov_intro = b.text(
        'Offline-first alpine hiking companion — instant vector contours and one-tap elevation profiles.\n'
        'Explore [[Sync Architecture]] and [[Onboarding Storyboard]]  ·  #product #offline',
        48, 102, 740, 68, groups=g1,
    )
    ov_objs.append(ov_intro)

    # Group 2: Embedded Topographic Map Card PNG
    g2 = ['grp-trail-map']
    topo_png, topo_pw, topo_ph = render_trailmap_topo()
    ov_objs.append(b.image(topo_png, 48, 194, 496, 304, topo_pw, topo_ph, groups=g2))
    # Handwritten brush callout pointing to elevation profile
    ov_objs.append(b.line(238, 526, 268, 480, kind='arrow', width=2.0, color=BLUE, groups=g2))
    t_note, _ = b.handwrite('Tap ridge to scrub grade', 48, 518, height=14.5, width=1.8,
                            color=BLUE, brush='fountain', nib_angle=35, groups=g2)
    ov_objs.extend(t_note)

    # Group 3: Editable Mobile Phone Wireframe (built from native shapes & checks!)
    g3 = ['grp-trail-wireframe']
    px, py = 584, 194
    ov_objs.append(b.shape('rect', px, py, 224, 376, width=2.2, color=NAVY, groups=g3))
    ov_objs.append(b.line(px + 92, py + 14, px + 132, py + 14, width=4.0, color=NAVY, groups=g3))
    ov_objs.append(b.text('North Ridge Loop', px + 20, py + 34, 184, 24, color=NAVY, groups=g3))
    ov_objs.append(b.line(px + 20, py + 64, px + 204, py + 64, width=1.0, color=TEAL, groups=g3))
    ov_objs.append(b.shape('rect', px + 20, py + 76, 184, 72, text='8.4 mi · +2,790 ft\nOffline Ready', width=1.6, color=TEAL, groups=g3))
    ov_objs.append(b.check('Offline topo tiles', px + 20, py + 164, 188, checked=True, groups=g3))
    ov_objs.append(b.check('Compass HUD', px + 20, py + 198, 188, checked=True, groups=g3))
    ov_objs.append(b.check('Share cabin ETA', px + 20, py + 232, 188, checked=False, groups=g3))
    ov_objs.append(b.shape('rect', px + 20, py + 286, 184, 42, text='Start Hike', width=2.2, color=BLUE, groups=g3))
    ov_objs.append(b.line(px + 80, py + 360, px + 144, py + 360, width=4.0, color=NAVY, groups=g3))

    # Group 4: Live Excerpt Cards + Launch Checklist
    g4 = ['grp-trail-live']
    ref_arch = b.reference(id_arch, arch_excerpt_ids, 844, 194, 344, 212, groups=g4)
    ref_story = b.reference(id_story, story_excerpt_ids, 844, 426, 344, 216, groups=g4)
    ov_objs.extend([ref_arch, ref_story])

    # Launch Readiness Checklist (bottom-left)
    g5 = ['grp-trail-checklist']
    ov_objs.append(b.shape('rect', 48, 562, 496, 128, width=1.5, color=GREEN, groups=g5))
    ov_objs.append(b.text('v1.0 Launch Checklist', 66, 574, 260, 24, color=GREEN, groups=g5))
    ov_objs.append(b.check('Field-test GPS lock in airplane mode (Cascades)', 66, 602, 460, checked=True, groups=g5))
    ov_objs.append(b.check('Verify 60 fps pan/zoom on 18 MB offline tile pack', 66, 630, 460, checked=False, groups=g5))
    ov_objs.append(b.check('Polish onboarding storyboard copy for beta testers', 66, 658, 460, checked=False, groups=g5))

    ov_note = {
        'id': id_overview,
        'title': 'TrailMap — Launch Overview',
        'paper': 'grid',
        'objects': ov_objs,
        'wikiLinks': {
            ov_intro['id']: {
                'sync architecture': id_arch,
                'onboarding storyboard': id_story,
            },
        },
    }

    return {
        'format': 'org.lumenstep.notebook',
        'version': 1,
        'collection': 'TrailMap App',
        'notes': [ov_note, arch_note, story_note],
    }


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    books = [
        ('cedar-street-kitchen.lumenbook', build_kitchen_remodel()),
        ('trailmap-app-studio.lumenbook', build_trailmap_studio()),
    ]
    for name, data in books:
        dest = OUT / name
        raw = json.dumps(data, separators=(',', ':'), ensure_ascii=False).encode('utf-8')
        dest.write_bytes(raw)
        print(f'wrote {dest.name}: {len(raw):,} bytes, {len(data["notes"])} notes')


if __name__ == '__main__':
    main()
