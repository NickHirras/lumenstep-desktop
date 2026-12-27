# SPDX-License-Identifier: GPL-2.0-or-later
"""Cairo artwork for the LumenStep session, in logical display coordinates."""
import math
import random
import cairo
from datetime import date


def color(value, opacity=1):
    return (*[int(value[k:k+2], 16)/255 for k in (0, 2, 4)], opacity)


def gradient(ctx, height, stops):
    fill = cairo.LinearGradient(0, 0, 0, height)
    for pos, value in stops:
        fill.add_color_stop_rgb(pos, *color(value)[:3])
    ctx.set_source(fill)
    ctx.paint()


def disk(ctx, x, y, r, value, opacity=1):
    ctx.set_source_rgba(*color(value, opacity))
    ctx.arc(x, y, r, 0, math.tau)
    ctx.fill()


def _linear(x0, y0, x1, y1, stops):
    fill = cairo.LinearGradient(x0, y0, x1, y1)
    for stop in stops:
        pos, value = stop[0], stop[1]
        alpha = stop[2] if len(stop) > 2 else 1
        fill.add_color_stop_rgba(pos, *color(value, alpha))
    return fill


def _radial(cx, cy, r0, r1, stops):
    fill = cairo.RadialGradient(cx, cy, r0, cx, cy, r1)
    for stop in stops:
        pos, value = stop[0], stop[1]
        alpha = stop[2] if len(stop) > 2 else 1
        fill.add_color_stop_rgba(pos, *color(value, alpha))
    return fill


def _canvas(width, height):
    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, width, height)
    c = cairo.Context(surface)
    c.scale(width / 1600, height / 1000)
    return surface, c, height * 1.6 / width


def _orb_disk(c, aspect, x, y, r, value, opacity=1):
    c.save()
    c.translate(x, y)
    c.scale(aspect, 1)
    disk(c, 0, 0, r, value, opacity)
    c.restore()


def _orb_glow(c, aspect, x, y, r0, r1, stops):
    c.save()
    c.translate(x, y)
    c.scale(aspect, 1)
    c.set_source(_radial(0, 0, r0, r1, stops))
    c.arc(0, 0, r1, 0, math.tau)
    c.fill()
    c.restore()


def _spline(c, points, move=True, tension=1 / 6):
    if move:
        c.move_to(*points[0])
    else:
        c.line_to(*points[0])
    n = len(points)
    for i in range(n - 1):
        p0 = points[max(0, i - 1)]
        p1 = points[i]
        p2 = points[i + 1]
        p3 = points[min(n - 1, i + 2)]
        c1x = p1[0] + (p2[0] - p0[0]) * tension
        c1y = p1[1] + (p2[1] - p0[1]) * tension
        c2x = p2[0] - (p3[0] - p1[0]) * tension
        c2y = p2[1] - (p3[1] - p1[1]) * tension
        c.curve_to(c1x, c1y, c2x, c2y, p2[0], p2[1])


def _sample_spline(points, steps, tension=1 / 6):
    out = []
    n = len(points)
    segs = n - 1
    for step in range(steps + 1):
        u = step / steps * segs
        i = min(segs - 1, int(u))
        t = u - i
        p0 = points[max(0, i - 1)]
        p1 = points[i]
        p2 = points[i + 1]
        p3 = points[min(n - 1, i + 2)]
        c1x = p1[0] + (p2[0] - p0[0]) * tension
        c1y = p1[1] + (p2[1] - p0[1]) * tension
        c2x = p2[0] - (p3[0] - p1[0]) * tension
        c2y = p2[1] - (p3[1] - p1[1]) * tension
        mt = 1 - t
        x = mt**3 * p1[0] + 3 * mt**2 * t * c1x + 3 * mt * t**2 * c2x + t**3 * p2[0]
        y = mt**3 * p1[1] + 3 * mt**2 * t * c1y + 3 * mt * t**2 * c2y + t**3 * p2[1]
        out.append((x, y))
    return out


def _aurora(width, height):
    surface, c, aspect = _canvas(width, height)
    rng = random.Random(307)
    gradient(c, 675, [(0, '040a17'), (.24, '061022'), (.54, '091c2f'), (.8, '0d2638'), (1, '13354b')])

    # Broad atmospheric borealis glow across the arctic sky.
    _orb_glow(c, aspect, 840, 420, 20, 700, [(0, '10b981', .18), (.5, '0d9488', .08), (1, '0d2638', 0)])
    _orb_glow(c, aspect, 520, 210, 10, 540, [(0, '7c3aed', .17), (.55, '6d28d9', .06), (1, '061022', 0)])
    _orb_glow(c, aspect, 1220, 240, 10, 500, [(0, '06b6d4', .15), (.6, '3b82f6', .05), (1, '061022', 0)])

    star_tints = ('ffffff', 'e0f2fe', 'd1fae5', 'ede9fe')
    for i in range(250):
        x, y = rng.uniform(0, 1600), rng.uniform(8, 455)
        fade = max(0.08, 1 - y / 485)
        alpha = rng.uniform(.18, .92) * fade
        r = rng.uniform(.35, 1.5)
        tint = star_tints[i % 4]
        _orb_disk(c, aspect, x, y, r, tint, alpha)
        if i < 10:
            _orb_glow(c, aspect, x, y, 0, rng.uniform(7, 13),
                      [(0, tint, alpha * .28), (1, tint, 0)])

    def borealis_ribbon(spine, height_base, ray_w, alpha_scale, palette, phase):
        # Smooth continuous base veil + feathered 2D Gaussian ray spindles (zero hard edges).
        pts = _sample_spline(spine, 136, tension=0.18)
        n = len(pts)
        for i, (x, y) in enumerate(pts):
            t = i / (n - 1)
            envelope = math.sin(math.pi * t) ** 0.72
            shimmer = (0.62 + 0.24 * math.sin(t * 25 + phase)
                       + 0.14 * math.sin(t * 59 + phase * 1.6))
            a = alpha_scale * envelope * max(0.24, shimmer)
            h = height_base * (0.74 + 0.24 * math.sin(t * 8 + phase * .6)
                               + 0.10 * math.cos(t * 19 - phase))
            tilt = (690 - x) * 0.00055
            w = ray_w * (0.86 + 0.28 * math.sin(t * 13 + phase))

            # Upper violet-indigo borealis crown spindle.
            c.save()
            c.translate(x + tilt * h * .58, y - h * .56)
            c.rotate(-tilt * h * .0016)
            c.scale(w * 1.65, h * .56)
            c.set_source(_radial(0, 0, 0, 1, [
                (0, palette[3], a * .48), (.48, palette[4], a * .22), (1, palette[4], 0)
            ]))
            c.arc(0, 0, 1, 0, math.tau)
            c.fill()
            c.restore()

            # Mid cyan-emerald curtain body spindle.
            c.save()
            c.translate(x + tilt * h * .28, y - h * .28)
            c.rotate(-tilt * h * .0016)
            c.scale(w * 1.35, h * .38)
            c.set_source(_radial(0, 0, 0, 1, [
                (0, palette[1], a * .84), (.5, palette[2], a * .42), (1, palette[2], 0)
            ]))
            c.arc(0, 0, 1, 0, math.tau)
            c.fill()
            c.restore()

            # Crisp luminous emerald-aquamarine lower fringe along the S-curve.
            c.save()
            c.translate(x, y - h * .05)
            c.scale(w * 1.32, h * .135)
            c.set_source(_radial(0, 0, 0, 1, [
                (0, palette[0], min(1, a * 1.12)), (.48, palette[1], a * .54), (1, palette[1], 0)
            ]))
            c.arc(0, 0, 1, 0, math.tau)
            c.fill()
            c.restore()

    # High distant violet-cyan borealis veil.
    borealis_ribbon(
        [(-70, 285), (250, 225), (560, 265), (860, 198), (1190, 242), (1660, 182)],
        215, 36, 0.072, ('5eead4', '14b8a6', '0ea5e9', '7c3aed', 'a855f7'), 0.7
    )
    # Primary sweeping emerald-cyan-violet borealis S-wave with gentle perspective turns.
    borealis_ribbon(
        [(-60, 388), (220, 326), (470, 294), (665, 344), (925, 272),
         (1165, 246), (1380, 304), (1660, 232)],
        270, 32, 0.112, ('a7f3d0', '10b981', '06b6d4', '8b5cf6', 'c084fc'), 1.9
    )
    # Secondary luminous fold accentuating the central borealis arc.
    borealis_ribbon(
        [(280, 355), (495, 302), (710, 352), (985, 282), (1245, 260), (1490, 325)],
        220, 26, 0.088, ('d1fae5', '34d399', '14b8a6', '8b5cf6', 'a855f7'), 4.1
    )
    # Lower horizon-skimming emerald veil behind the alpine peaks.
    borealis_ribbon(
        [(90, 452), (420, 412), (760, 442), (1085, 392), (1395, 418), (1650, 376)],
        155, 31, 0.078, ('a7f3d0', '34d399', '0d9488', '6366f1', '8b5cf6'), 3.2
    )

    def alpine(points, top_hex, bot_hex, facet_hex=None, facet_alpha=0.18):
        c.save()
        ridge_pts = []
        for (x, y), (xx, yy) in zip(points, points[1:]):
            steps = max(2, (xx - x) // 4)
            for s in range(steps):
                t = s / steps
                k = x + (xx - x) * t
                ry = y + (yy - y) * t + 2.4 * math.sin(k * .08) + 1.3 * math.cos(k * .21)
                ridge_pts.append((k, ry))
        ridge_pts.append(points[-1])

        c.move_to(0, 680)
        for px, py in ridge_pts:
            c.line_to(px, py)
        c.line_to(1600, 680)
        c.close_path()
        ymin = min(p[1] for p in points)
        c.set_source(_linear(0, ymin, 0, 670, [(0, top_hex), (1, bot_hex)]))
        if facet_hex:
            c.fill_preserve()
            c.clip()
            # Soft aurora-lit snow sheen hugging the upper ridge contour smoothly.
            c.move_to(ridge_pts[0][0], ridge_pts[0][1])
            for px, py in ridge_pts[1:]:
                c.line_to(px, py)
            for px, py in reversed(ridge_pts):
                c.line_to(px, py + 28 + 12 * math.sin(px * .03))
            c.close_path()
            c.set_source(_linear(0, ymin, 0, ymin + 155, [
                (0, facet_hex, facet_alpha), (.6, facet_hex, facet_alpha * .3), (1, top_hex, 0)
            ]))
            c.fill()
        else:
            c.fill()
        c.restore()

    alpine([(0, 470), (140, 428), (295, 366), (455, 486), (620, 440), (775, 524),
            (945, 454), (1120, 380), (1275, 488), (1445, 394), (1604, 450)],
           '16384f', '0c2032', '6ee7b7', 0.20)
    alpine([(0, 434), (185, 514), (355, 448), (540, 564), (725, 596), (890, 558),
            (1055, 594), (1230, 500), (1410, 452), (1604, 504)],
           '0e2438', '081626', '2dd4bf', 0.12)
    alpine([(0, 512), (235, 586), (450, 632), (660, 656), (955, 656),
            (1165, 616), (1385, 558), (1604, 492)],
           '081728', '050f1c')

    # Calm dark arctic fjord water & borealis reflection.
    c.save()
    c.rectangle(0, 654, 1600, 346)
    c.clip()
    c.set_source(_linear(0, 654, 0, 1000, [
        (0, '0d283b'), (.22, '091d2e'), (.62, '061322'), (1, '040a14')
    ]))
    c.paint()

    for cx, w, hex_top, hex_mid, a in [
        (485, 320, '34d399', '7c3aed', .24),
        (820, 380, '0d9488', '6366f1', .16),
        (1155, 340, '10b981', '8b5cf6', .25),
    ]:
        c.save()
        c.translate(cx, 654)
        c.scale(w / 100, 3.46)
        c.set_source(_radial(0, 10, 4, 100, [
            (0, hex_top, a), (.48, hex_mid, a * .48), (1, '040a14', 0)
        ]))
        c.rectangle(-100, 0, 200, 100)
        c.fill()
        c.restore()

    c.set_source(_linear(0, 654, 0, 676, [(0, '030913', .65), (1, '030913', 0)]))
    c.rectangle(0, 654, 1600, 22)
    c.fill()

    for _ in range(540):
        ry = rng.uniform(0, 1) ** 1.35 * 336
        y = 657 + ry
        x = rng.uniform(0, 1600)
        near_fold = min(abs(x - 485), abs(x - 1155))
        tint = '6ee7b7' if near_fold < 210 else ('a78bfa' if abs(x - 820) < 190 else '7dd3fc')
        alpha = rng.uniform(.03, .22) * (1 - ry / 365) * (1.25 if near_fold < 210 else 0.72)
        w = rng.uniform(8, 78) * (0.45 + ry / 340)
        c.set_source_rgba(*color(tint, alpha))
        c.rectangle(x - w / 2, y, w, rng.uniform(.35, 1.35))
        c.fill()
    c.restore()

    # Tapered fjord pine headlands matching Dusk/Dawn's crisp shoreline silhouette.
    for start, end, base, rise, shade in [
        (0, 640, 722, 115, '061322'),
        (1060, 1600, 768, 120, '05101e'),
        (0, 790, 968, 135, '040b16'),
        (1240, 1600, 994, 118, '030811'),
    ]:
        c.set_source_rgba(*color(shade))
        c.move_to(start, base)
        for x in range(start, end, 3):
            t = (x - start) / (end - start)
            slope = 1 - t if start == 0 else t
            y = base - rise * (slope ** 1.65) + 3 * math.sin(x / 28)
            h = (2.5 + (slope ** 2.1) * rng.uniform(6, 74)) * (1.35 if base > 900 else 0.95)
            c.line_to(x, y)
            for n in (1, .7, .44):
                c.line_to(x - h * n * .17, y - h * (1 - n))
                c.line_to(x, y - h * (1 - n + .52 * n))
                c.line_to(x + h * n * .17, y - h * (1 - n))
            c.line_to(x, y - h)
            c.line_to(x + 2, y)
        c.line_to(end, base + 1)
        c.line_to(start, base + 1)
        c.fill()

    return surface


def _dunes(width, height):
    surface, c, aspect = _canvas(width, height)
    rng = random.Random(412)

    # Golden-hour desert sky extending smoothly past all horizon valleys (zero horizon seam).
    gradient(c, 540, [
        (0, '5c1f0c'), (.24, '9a3412'), (.5, 'd95b0e'),
        (.72, 'f59e0b'), (.88, 'fcd34d'), (1, 'fde68a')
    ])
    c.set_source_rgba(*color('3b1106'))
    c.rectangle(0, 538, 1600, 462)
    c.fill()

    # Low golden-hour sun & warm desert horizon haze.
    _orb_glow(c, aspect, 1170, 315, 24, 540, [
        (0, 'fffbeb', .74), (.24, 'fde68a', .44), (.6, 'f59e0b', .16), (1, 'ea580c', 0)
    ])
    _orb_disk(c, aspect, 1170, 315, 56, 'fff7d6', .93)
    c.set_source(_linear(0, 260, 0, 465, [
        (0, 'fde68a', 0), (.62, 'fde68a', .22), (1, 'fef3c7', .46)
    ]))
    c.rectangle(0, 260, 1600, 205)
    c.fill()

    def dune(top_pts, spine_pts, shadow_right, lit_grad, dark_grad, rim_grad, ripples=0):
        c.save()
        _spline(c, top_pts, move=True)
        c.line_to(1620, 1020)
        c.line_to(-20, 1020)
        c.close_path()
        c.set_source(lit_grad)
        c.fill_preserve()
        c.clip()

        if ripples:
            c.set_line_width(1.1)
            ymin = min(p[1] for p in top_pts)
            for k in range(ripples):
                ry = ymin + 24 + k * 14
                c.set_source_rgba(*color('fde68a', .055))
                pts = [(x, ry + 16 * math.sin(x / 185 + k * .32)) for x in range(-40, 1660, 170)]
                _spline(c, pts, move=True)
                c.stroke()

        # Close around the exterior of the clip bounds so the S-spine never self-intersects.
        _spline(c, spine_pts, move=True, tension=0.18)
        sx0, sy0 = spine_pts[0]
        sx1, sy1 = spine_pts[-1]
        if shadow_right:
            c.line_to(sx1, 1040)
            c.line_to(1640, 1040)
            c.line_to(1640, -40)
            c.line_to(sx0, -40)
        else:
            c.line_to(sx1, 1040)
            c.line_to(-40, 1040)
            c.line_to(-40, -40)
            c.line_to(sx0, -40)
        c.close_path()
        c.set_source(dark_grad)
        c.fill()

        # Subtle golden-hour rim light catching the sand ridge and S-curve crest.
        c.set_line_width(1.35)
        c.set_source(rim_grad)
        _spline(c, top_pts, move=True)
        c.stroke()
        c.set_line_width(1.2)
        _spline(c, spine_pts, move=True, tension=0.18)
        c.stroke()
        c.restore()

    # 1. Distant hazy dune range veiled in warm amber mist (0-alpha entry & exit so zero horizon line).
    dune(
        [(-20, 442), (210, 392), (470, 416), (760, 374), (1055, 406), (1365, 372), (1620, 404)],
        [(760, 374), (835, 410), (795, 456), (885, 535)],
        True,
        _linear(160, 370, 920, 540, [(0, 'fde68a'), (.45, 'f59e0b'), (1, 'd97706')]),
        _linear(760, 374, 1520, 530, [(0, 'c2410c'), (.6, '9a3412'), (1, '7c2d12')]),
        _linear(0, 375, 1600, 375, [(0, 'fde68a', .2), (.55, 'fffbeb', .52), (1, 'fde68a', .28)]),
    )
    c.set_source(_linear(0, 305, 0, 535, [
        (0, 'fde68a', 0), (.38, 'fde68a', .30), (.74, 'f59e0b', .12), (1, 'ea580c', 0)
    ]))
    c.rectangle(0, 305, 1600, 230)
    c.fill()

    # 2. Midground sweeping S-curve dune rising gracefully on the left.
    dune(
        [(-20, 515), (225, 458), (495, 404), (805, 464), (1145, 530), (1620, 568)],
        [(495, 404), (585, 454), (520, 524), (645, 608), (785, 745)],
        True,
        _linear(30, 405, 640, 740, [(0, 'fde68a'), (.32, 'f59e0b'), (.74, 'ea580c'), (1, 'c2410c')]),
        _linear(495, 404, 1180, 720, [(0, '9a3412'), (.48, '6e220c'), (1, '3b1106')]),
        _linear(0, 404, 1200, 560, [(0, 'fde68a', .32), (.34, 'fffbeb', .68), (.72, 'fbbf24', .18), (1, 'ea580c', 0)]),
        ripples=14,
    )

    # 3. Hero sculptural S-curve dune catching low golden sun on the right, deep clay slip-face on the left.
    dune(
        [(-20, 748), (335, 672), (685, 578), (960, 474), (1165, 438), (1395, 476), (1620, 520)],
        [(1165, 438), (1042, 498), (1118, 582), (938, 688), (715, 818), (575, 985)],
        False,
        _linear(1520, 445, 760, 890, [(0, 'fef08a'), (.22, 'fde68a'), (.52, 'f59e0b'), (.82, 'ea580c'), (1, 'b45309')]),
        _linear(1150, 455, 220, 890, [(0, '9a3412'), (.42, '6b200b'), (.82, '3b1106'), (1, '2c0c04')]),
        _linear(550, 750, 1550, 440, [(0, 'f59e0b', .08), (.48, 'fde68a', .58), (.76, 'fffbeb', .74), (1, 'fde68a', .24)]),
        ripples=22,
    )

    # 4. Foreground sweeping desert ridge with a natural crest at x=255 cradling the lower workspace.
    dune(
        [(-20, 762), (120, 722), (255, 704), (565, 788), (915, 868), (1265, 832), (1620, 776)],
        [(255, 704), (378, 776), (318, 858), (480, 952), (595, 1020)],
        False,
        _linear(255, 704, 1400, 990, [(0, 'f59e0b'), (.34, 'ea580c'), (.70, '9a3412'), (1, '481507')]),
        _linear(380, 710, 0, 1000, [(0, '5c1b09'), (.52, '3b1106'), (1, '240903')]),
        _linear(0, 704, 1600, 830, [(0, '9a3412', .12), (.18, 'fde68a', .54), (.65, 'f59e0b', .26), (1, 'ea580c', .14)]),
        ripples=10,
    )

    # Restrained atmospheric golden sand-dust shimmer.
    for _ in range(340):
        x, y = rng.uniform(0, 1600), rng.uniform(220, 980)
        tint = 'fef3c7' if y < 620 else 'fb923c'
        _orb_disk(c, aspect, x, y, rng.uniform(.35, 1.05), tint, rng.uniform(.014, .05))

    return surface


def _fjord(width, height):
    surface, c, aspect = _canvas(width, height)
    rng = random.Random(523)

    # Airy cool Nordic daylight sky melting into silver glacier mist.
    gradient(c, 605, [
        (0, '5b9df8'), (.26, '8ac2fc'), (.54, 'bae6fd'),
        (.8, 'e0f2fe'), (1, 'f0f9ff')
    ])

    # Soft high Nordic daylight radiance & airy cloud veils.
    _orb_glow(c, aspect, 420, 130, 20, 560, [
        (0, 'ffffff', .50), (.38, 'f0f9ff', .25), (1, 'bae6fd', 0)
    ])
    for y_cloud, x_start, span, h_cloud, alpha in [
        (116, 110, 860, 44, .22), (174, 570, 920, 50, .20),
        (240, 40, 740, 38, .24), (296, 720, 820, 40, .18),
    ]:
        pts = [(x_start, y_cloud + h_cloud),
               (x_start + span * .24, y_cloud + h_cloud * .15),
               (x_start + span * .54, y_cloud),
               (x_start + span * .8, y_cloud + h_cloud * .25),
               (x_start + span, y_cloud + h_cloud)]
        _spline(c, pts, move=True)
        c.close_path()
        c.set_source(_linear(0, y_cloud, 0, y_cloud + h_cloud,
                             [(0, 'ffffff', alpha), (1, 'f0f9ff', 0)]))
        c.fill()

    def mist_plume(cx, cy, rx, ry, alpha):
        c.save()
        c.translate(cx, cy)
        c.scale(rx, ry)
        c.set_source(_radial(0, 0, 0, 1, [
            (0, 'f0f9ff', alpha), (.52, 'e0f2fe', alpha * .48), (1, 'e0f2fe', 0)
        ]))
        c.arc(0, 0, 1, 0, math.tau)
        c.fill()
        c.restore()

    def coastal_ridge(points, base_y, top_hex, bot_hex, snow_alpha=0.0):
        c.save()
        poly = _sample_spline(points, 160, tension=0.16)
        ridge_pts = [(px, py + 1.8 * math.sin(px * .07) + 0.9 * math.cos(px * .19)) for px, py in poly]
        c.move_to(points[0][0], base_y)
        for px, py in ridge_pts:
            c.line_to(px, py)
        c.line_to(points[-1][0], base_y)
        c.close_path()
        ymin = min(p[1] for p in points)
        c.set_source(_linear(0, ymin, 0, base_y, [(0, top_hex), (1, bot_hex)]))
        if snow_alpha > 0:
            c.fill_preserve()
            c.clip()
            # Smooth continuous glacier snow-mantle hugging the upper ridge (zero boxy facets).
            c.move_to(ridge_pts[0][0], ridge_pts[0][1])
            for px, py in ridge_pts[1:]:
                c.line_to(px, py)
            for px, py in reversed(ridge_pts):
                c.line_to(px, py + 34 + 14 * math.sin(px * .025))
            c.close_path()
            c.set_source(_linear(0, ymin, 0, ymin + 145, [
                (0, 'f0f9ff', snow_alpha), (.55, 'e0f2fe', snow_alpha * .32), (1, top_hex, 0)
            ]))
            c.fill()
        else:
            c.fill()
        c.restore()

    # 1. Far glacier-crowned massif across the horizon.
    coastal_ridge(
        [(-20, 442), (175, 390), (365, 342), (555, 434), (795, 488),
         (995, 420), (1195, 346), (1395, 412), (1620, 380)],
        605, '93c5fd', 'cfeafe', snow_alpha=0.52
    )
    mist_plume(800, 545, 760, 95, .62)

    # 2. Mid-distant fjord headlands framing the central glacial U-valley.
    coastal_ridge(
        [(-20, 386), (205, 414), (425, 374), (640, 482), (830, 566),
         (1045, 456), (1285, 382), (1470, 414), (1620, 370)],
        605, '60a5fa', 'a8d7fc', snow_alpha=0.34
    )
    mist_plume(790, 566, 620, 74, .56)
    mist_plume(320, 558, 380, 52, .34)
    mist_plume(1280, 558, 380, 52, .34)

    # 3. Closer Nordic cobalt-slate fjord walls opening onto the water channel.
    coastal_ridge(
        [(-20, 398), (175, 426), (365, 472), (565, 558), (740, 604)],
        606, '3668c9', '69a3f2', snow_alpha=0.18
    )
    coastal_ridge(
        [(860, 604), (1055, 552), (1250, 464), (1440, 422), (1620, 388)],
        606, '3160bf', '639def', snow_alpha=0.16
    )
    mist_plume(800, 586, 480, 46, .48)

    # 4. Crisp foreground deep cobalt-slate steep headlands on left and right.
    coastal_ridge(
        [(-20, 446), (155, 478), (335, 538), (520, 604)],
        608, '1e3a8a', '335cb4'
    )
    coastal_ridge(
        [(1085, 604), (1275, 534), (1455, 476), (1620, 438)],
        608, '1e3a8a', '2f56ab'
    )

    # Mirror-calm fjord water reflecting silver mist in the center & soft cliffs at the flanks.
    c.save()
    c.rectangle(0, 594, 1600, 406)
    c.clip()
    c.set_source(_linear(0, 594, 0, 1000, [
        (0, 'e8f6ff'), (.16, 'c4e7fd'), (.42, '7dbcfb'),
        (.72, '3b76db'), (1, '1e3a8a')
    ]))
    c.paint()

    # Soft feathered cliff reflections flanking the open central glacier-mist sound.
    for cx, cy, rx, ry, shade, a in [
        (80, 625, 580, 290, '1e3a8a', .44),
        (1520, 625, 580, 290, '1e3a8a', .44),
        (260, 605, 480, 175, '2d5cb8', .26),
        (1340, 605, 480, 175, '2d5cb8', .26),
    ]:
        c.save()
        c.translate(cx, cy)
        c.scale(rx, ry)
        c.set_source(_radial(0, 0, 0, 1, [
            (0, shade, a), (.52, shade, a * .45), (1, '60a5fa', 0)
        ]))
        c.arc(0, 0, 1, 0, math.tau)
        c.fill()
        c.restore()

    # Soft luminous silver-mist reflection glowing down the open central fjord sound.
    mist_plume(800, 608, 490, 88, .58)
    c.set_source(_linear(0, 594, 0, 636, [(0, 'f0f9ff', .55), (1, 'f0f9ff', 0)]))
    c.rectangle(0, 594, 1600, 42)
    c.fill()

    # Glass-calm horizontal Nordic silver & ice-blue waterlines.
    for _ in range(380):
        t = rng.uniform(0, 1) ** 1.28
        y = 598 + t * 394
        x = rng.uniform(0, 1600)
        center_boost = 0.45 + 0.55 * max(0, 1 - abs(x - 800) / 720)
        w = rng.uniform(18, 145) * (0.38 + 0.72 * t)
        tint = 'f0f9ff' if abs(x - 800) < 400 or t < .32 else 'bae6fd'
        c.set_source_rgba(*color(tint, rng.uniform(.05, .28) * center_boost * (1 - .32 * t)))
        c.rectangle(x - w / 2, y, w, rng.uniform(.35, 1.15))
        c.fill()
    c.restore()

    # Subtle low foreground coastal slate shelves framing the bottom corners.
    coastal_ridge([(-20, 892), (145, 920), (320, 962), (485, 1008)], 1008, '1a347d', '152a66')
    coastal_ridge([(1135, 1008), (1305, 962), (1470, 922), (1620, 894)], 1008, '183175', '142761')

    return surface


def _canopy(width, height):
    surface, c, aspect = _canvas(width, height)
    rng = random.Random(619)

    # Luminous morning mist sky from sunlit mint-ivory to soft celadon sage.
    c.set_source(_linear(120, 0, 1480, 480, [
        (0, 'ecfdf5'), (.28, 'd7fbe8'), (.62, 'a7f3d0'), (1, '6ee7b7')
    ]))
    c.rectangle(0, 0, 1600, 540)
    c.fill()
    c.set_source_rgba(*color('052e2b'))
    c.rectangle(0, 535, 1600, 465)
    c.fill()

    # Warm golden-sage morning sun source in the upper-left canopy break.
    _orb_glow(c, aspect, 185, 62, 15, 580, [
        (0, 'fefce8', .78), (.3, 'ecfdf5', .44), (.68, 'a7f3d0', .14), (1, 'a7f3d0', 0)
    ])

    def sunbeams(beams):
        # Volumetric soft-edged diagonal light shafts using rotated 2D Gaussian spindles.
        for x0, y0, x1, y1, half_w, alpha in beams:
            dx, dy = x1 - x0, y1 - y0
            length = math.hypot(dx, dy)
            angle = math.atan2(dy, dx)
            c.save()
            c.translate((x0 + x1) * .5, (y0 + y1) * .5)
            c.rotate(angle)
            c.scale(length * .55, half_w)
            c.set_source(_radial(-.28, 0, 0, 1.05, [
                (0, 'fefce8', alpha), (.35, 'ecfdf5', alpha * .65),
                (.72, 'a7f3d0', alpha * .22), (1, 'a7f3d0', 0)
            ]))
            c.arc(0, 0, 1.08, 0, math.tau)
            c.fill()
            c.restore()

    def forest_ridge(points, base_y, top_hex, bot_hex, crown=2.6, phase=0.0, rim_alpha=0.0):
        c.save()
        poly = _sample_spline(points, 200, tension=0.18)
        c.move_to(points[0][0], base_y)
        path_pts = []
        for px, py in poly:
            # Irregular multi-frequency botanical canopy crowns (organic, non-repetitive).
            scallop = -(
                abs(math.sin(px * .041 + phase)) * crown * .75
                + abs(math.sin(px * .109 - phase * 1.4)) * crown * .55
                + abs(math.cos(px * .243 + phase * 2.1)) * crown * .30
            )
            ry = py + scallop
            path_pts.append((px, ry))
            c.line_to(px, ry)
        c.line_to(points[-1][0], base_y)
        c.close_path()
        ymin = min(p[1] for p in points) - crown * 2
        c.set_source(_linear(180, ymin, 920, base_y, [(0, top_hex), (1, bot_hex)]))
        if rim_alpha > 0:
            c.fill_preserve()
            c.clip()
            c.set_line_width(2.2)
            c.set_source(_linear(0, ymin, 1450, ymin + 180, [
                (0, 'ecfdf5', rim_alpha), (.55, 'a7f3d0', rim_alpha * .52), (1, '0d9488', 0)
            ]))
            c.move_to(*path_pts[0])
            for px, py in path_pts[1:]:
                c.line_to(px, py)
            c.stroke()
        else:
            c.fill()
        c.restore()

    def valley_mist(y0, y_peak, y1, tint, alpha):
        # Smoothly fades in AND out below the next ridge so no horizontal cut line ever appears.
        mid = (y_peak - y0) / (y1 - y0)
        c.set_source(_linear(0, y0, 0, y1, [
            (0, tint, 0), (mid, tint, alpha), (1, tint, 0)
        ]))
        c.rectangle(0, y0, 1600, y1 - y0)
        c.fill()

    # 1. Distant misty botanical ridge.
    forest_ridge(
        [(-20, 295), (235, 336), (510, 282), (815, 355), (1120, 312), (1390, 268), (1620, 310)],
        600, '56b89c', '368c78', crown=1.8, phase=0.4
    )
    valley_mist(285, 430, 560, 'ecfdf5', .52)

    # Upper volumetric sunbeams catching the high valley fog.
    sunbeams([
        (70, -40, 760, 560, 95, .28),
        (195, -40, 1080, 560, 115, .25),
        (345, -40, 1410, 535, 100, .18),
    ])

    # 2. Second eucalyptus ridge dipping into a sunlit central valley.
    forest_ridge(
        [(-20, 342), (195, 378), (455, 432), (760, 468), (1050, 412), (1345, 352), (1620, 382)],
        700, '18a594', '0d7a6f', crown=2.5, phase=1.7, rim_alpha=.34
    )
    valley_mist(375, 515, 675, 'd1fae5', .38)

    # Mid-valley diagonal golden-sage sunbeams occluded naturally by the third ridge.
    sunbeams([
        (45, -30, 590, 700, 78, .28),
        (155, -30, 910, 715, 96, .30),
        (285, -30, 1230, 690, 86, .22),
        (420, -30, 1495, 650, 74, .15),
    ])

    # 3. Third rich teal-eucalyptus ridge sweeping from the right.
    forest_ridge(
        [(-20, 495), (250, 458), (540, 526), (835, 578), (1135, 494), (1415, 432), (1620, 458)],
        820, '0d9488', '115e59', crown=3.1, phase=3.1, rim_alpha=.28
    )
    valley_mist(485, 625, 795, 'a7f3d0', .26)

    # Delicate foreground light shafts & floating sunlit forest motes.
    sunbeams([
        (85, 10, 680, 825, 68, .20),
        (220, 10, 1020, 835, 82, .18),
    ])
    for _ in range(150):
        t = rng.uniform(0, 1)
        bx = rng.uniform(70, 360) + t * rng.uniform(350, 920)
        by = 55 + t * 675
        _orb_disk(c, aspect, bx, by, rng.uniform(.45, 1.4), 'ecfdf5', rng.uniform(.04, .20) * (1 - t * .6))

    # 4. Fourth deep spruce-botanical ridge sweeping down from the left.
    forest_ridge(
        [(-20, 534), (240, 574), (535, 652), (860, 706), (1195, 656), (1450, 598), (1620, 622)],
        940, '0f766e', '093f3b', crown=3.8, phase=4.6, rim_alpha=.22
    )
    valley_mist(610, 745, 910, '99f6e4', .16)

    # 5. Deep botanical foreground canopy ridges framing a calm #052e2b dock base.
    forest_ridge(
        [(-20, 708), (225, 748), (510, 822), (830, 846), (1145, 782), (1425, 718), (1620, 690)],
        1008, '0c4f4a', '052e2b', crown=4.4, phase=5.9, rim_alpha=.14
    )
    forest_ridge(
        [(-20, 846), (285, 888), (610, 936), (980, 928), (1325, 874), (1620, 838)],
        1008, '073935', '042422', crown=5.0, phase=2.3
    )

    return surface


def _prism(width, height):
    surface, c, aspect = _canvas(width, height)
    rng = random.Random(733)

    # Deep midnight-indigo studio base keeping panel & dock margins calm and legible.
    c.set_source(_linear(0, 0, 1600, 1000, [
        (0, '110f2e'), (.32, '1e1b4b'), (.66, '2c266e'), (1, '141136')
    ]))
    c.paint()

    # Soft ambient indigo, magenta, and warm coral light fields.
    _orb_glow(c, aspect, 450, 340, 20, 650, [
        (0, '4338ca', .56), (.55, '312e81', .22), (1, '1e1b4b', 0)
    ])
    _orb_glow(c, aspect, 980, 520, 20, 690, [
        (0, 'db2777', .46), (.48, '6d28d9', .20), (1, '1e1b4b', 0)
    ])
    _orb_glow(c, aspect, 1180, 480, 10, 470, [
        (0, 'fb7185', .34), (.55, 'fbbf24', .12), (1, '1e1b4b', 0)
    ])

    def silk_wave(upper, lower, fill_grad, rim_grad=None, shadow_dy=0):
        if shadow_dy:
            c.save()
            c.translate(0, shadow_dy)
            _spline(c, upper, move=True, tension=0.2)
            _spline(c, list(reversed(lower)), move=False, tension=0.2)
            c.close_path()
            c.set_source_rgba(*color('09071d', .32))
            c.fill()
            c.restore()
        _spline(c, upper, move=True, tension=0.2)
        _spline(c, list(reversed(lower)), move=False, tension=0.2)
        c.close_path()
        c.set_source(fill_grad)
        c.fill()
        if rim_grad:
            c.set_line_width(1.5)
            c.set_source(rim_grad)
            _spline(c, upper, move=True, tension=0.2)
            c.stroke()

    # Wave 1: Royal Indigo -> Violet -> Deep Rose flowing ribbon.
    silk_wave(
        [(-80, 760), (290, 660), (620, 340), (1040, 215), (1680, 145)],
        [(-80, 960), (390, 865), (785, 625), (1220, 495), (1680, 420)],
        _linear(120, 840, 1480, 200, [
            (0, '1e1b4b', .92), (.28, '4338ca', .94),
            (.58, '7e22ce', .88), (.84, 'db2777', .86), (1, 'fb7185', .76)
        ]),
        _linear(120, 700, 1480, 160, [
            (0, '818cf8', 0), (.35, 'a5b4fc', .42),
            (.72, 'f472b6', .52), (1, 'fda4af', 0)
        ]),
        shadow_dy=16,
    )

    # Wave 2: Expressive Indigo -> Magenta -> Coral -> Golden Amber silk fold.
    silk_wave(
        [(-80, 635), (275, 695), (665, 515), (1045, 362), (1380, 392), (1680, 475)],
        [(-80, 855), (335, 885), (745, 725), (1120, 582), (1425, 612), (1680, 700)],
        _linear(80, 785, 1620, 445, [
            (0, '2e2778', .88), (.22, '4338ca', .95), (.46, 'db2777', .96),
            (.68, 'fb7185', .96), (.86, 'fbbf24', .93), (1, 'f59e0b', .88)
        ]),
        _linear(180, 690, 1560, 400, [
            (0, '818cf8', 0), (.3, 'e879f9', .45),
            (.64, 'fecdd3', .76), (.88, 'fef08a', .84), (1, 'fde68a', .35)
        ]),
        shadow_dy=18,
    )

    # Wave 3: Luminous Coral-Amber inner caustic ribbon.
    silk_wave(
        [(180, 790), (540, 685), (885, 502), (1215, 452), (1660, 548)],
        [(260, 875), (625, 790), (965, 628), (1290, 578), (1660, 682)],
        _linear(320, 810, 1540, 495, [
            (0, '4338ca', 0), (.24, 'db2777', .72), (.52, 'fb7185', .88),
            (.78, 'fbbf24', .88), (1, 'fde68a', .42)
        ]),
        _linear(420, 720, 1480, 460, [
            (0, 'fb7185', 0), (.48, 'fff1f2', .68), (.8, 'fef3c7', .80), (1, 'fbbf24', .2)
        ]),
    )

    # Complete, seamless 3D frosted architectural glass lenses (zero blunt arc endpoints).
    def glass_disc(cx, cy, radius, gx0, gy0, gx1, gy1, glass_stops, rim_stops, glow_tint):
        c.save()
        c.translate(cx, cy)
        c.scale(aspect, 1)

        # Seamless 360-degree feathered radial shadow outside the glass rim.
        c.set_source(_radial(0, 0, max(1, radius - 4), radius + 42, [
            (0, '070518', .34), (.38, '070518', .14), (1, '070518', 0)
        ]))
        c.arc(0, 0, radius + 42, 0, math.tau)
        c.fill()

        # Frosted refractive glass interior + subtle inner edge Fresnel glow.
        c.save()
        c.arc(0, 0, radius, 0, math.tau)
        c.clip()
        c.set_source(_linear(gx0, gy0, gx1, gy1, glass_stops))
        c.paint()
        c.set_source(_radial(0, 0, radius * .72, radius, [
            (0, glow_tint, 0), (.74, glow_tint, .08), (1, 'ffffff', .20)
        ]))
        c.paint()
        c.restore()

        # Continuous 360-degree specular rim highlight fading smoothly on the shadow side.
        c.arc(0, 0, radius, 0, math.tau)
        c.set_line_width(1.55)
        c.set_source(_linear(gx0, gy0, gx1, gy1, rim_stops))
        c.stroke()
        c.restore()

    # Large left-sweeping indigo-frosted architectural glass lens.
    glass_disc(
        290, 520, 485,
        -240, -320, 485, 240,
        [(0, '1e1b4b', 0), (.48, '4338ca', .08), (.82, 'fbcfe8', .18), (1, 'ffffff', .26)],
        [(0, '312e81', 0), (.45, '818cf8', .22), (.78, 'fde68a', .72), (1, 'ffffff', .82)],
        'a5b4fc',
    )

    # Central refracting prism glass disc overlapping the magenta-coral-amber fold.
    glass_disc(
        925, 510, 350,
        -350, -210, 350, 230,
        [(0, 'ffffff', .24), (.26, 'fb7185', .16), (.66, '4338ca', .12), (1, '1e1b4b', .02)],
        [(0, 'fef3c7', .84), (.34, 'fda4af', .58), (.72, '818cf8', .22), (1, '312e81', .04)],
        'fbcfe8',
    )

    # Upper-right sweeping architectural glass arc catching warm amber-coral rim light.
    glass_disc(
        1360, 230, 460,
        -460, 210, 240, -240,
        [(0, 'fbbf24', .22), (.32, 'db2777', .14), (.72, '312e81', .08), (1, '1e1b4b', 0)],
        [(0, 'fef08a', .80), (.38, 'fbcfe8', .52), (.76, '818cf8', .16), (1, '1e1b4b', 0)],
        'fde68a',
    )

    # Lower sweeping glass horizon lens grounding the lower workspace.
    glass_disc(
        820, 1210, 710,
        -320, -710, 320, -220,
        [(0, 'fde68a', .18), (.35, 'db2777', .12), (.75, '312e81', .06), (1, '1e1b4b', 0)],
        [(0, 'fef3c7', .66), (.38, 'fda4af', .36), (.75, '6366f1', .08), (1, '1e1b4b', 0)],
        'fda4af',
    )

    # Calm top & bottom edge vignette + ultra-fine anti-banding micro-shimmer.
    c.set_source(_linear(0, 0, 0, 105, [(0, '0d0b26', .42), (1, '0d0b26', 0)]))
    c.rectangle(0, 0, 1600, 105)
    c.fill()
    c.set_source(_linear(0, 885, 0, 1000, [(0, '0d0b26', 0), (1, '0d0b26', .48)]))
    c.rectangle(0, 885, 1600, 115)
    c.fill()

    for _ in range(320):
        x, y = rng.uniform(0, 1600), rng.uniform(40, 960)
        tint = 'fef3c7' if abs(y - 520) < 220 else 'c7d2fe'
        _orb_disk(c, aspect, x, y, rng.uniform(.35, .95), tint, rng.uniform(.012, .036))

    return surface


def _obsidian(width, height):
    surface, c, aspect = _canvas(width, height)
    rng = random.Random(859)

    # Low-distraction studio charcoal-obsidian base canvas.
    c.set_source(_linear(0, 0, 1600, 1000, [
        (0, '080c14'), (.36, '090d16'), (.72, '111827'), (1, '080b13')
    ]))
    c.paint()

    # Soft cool-slate overhead studio key light.
    _orb_glow(c, aspect, 1130, 235, 30, 840, [
        (0, '1e293b', .72), (.45, '131c2e', .38), (1, '090d16', 0)
    ])
    _orb_glow(c, aspect, 340, 740, 20, 620, [
        (0, '162032', .36), (1, '090d16', 0)
    ])

    def contour_ribbon(pts, close_top, body_grad, bevel_grad, rim_grad, shadow_dy):
        # Multi-pass feathered ambient-occlusion shadow (zero hard trench edge or visible end-cap).
        for sw, sa in [(44, .08), (28, .13), (16, .18), (8, .22)]:
            c.save()
            c.translate(0, shadow_dy * (sw / 26))
            _spline(c, pts, move=True, tension=0.2)
            c.set_line_width(sw)
            c.set_source_rgba(*color('03050a', sa))
            c.stroke()
            c.restore()

        c.save()
        _spline(c, pts, move=True, tension=0.2)
        if close_top:
            c.line_to(1680, -80)
            c.line_to(-80, -80)
        else:
            c.line_to(1680, 1080)
            c.line_to(-80, 1080)
        c.close_path()
        c.set_source(body_grad)
        c.fill_preserve()
        c.clip()

        # Multi-pass feathered brushed-titanium inner bevel sheen along the sculpted edge.
        c.set_source(bevel_grad)
        for bw in (28, 18, 10, 4):
            _spline(c, pts, move=True, tension=0.2)
            c.set_line_width(bw)
            c.stroke()
        c.restore()

        # Crisp cool-silver specular rim highlight.
        _spline(c, pts, move=True, tension=0.2)
        c.set_line_width(1.35)
        c.set_source(rim_grad)
        c.stroke()

    # Subtle upper-left architectural counter-contour exiting well past y=-60 (zero visible cap).
    contour_ribbon(
        [(-60, 392), (260, 334), (585, 224), (895, 88), (1185, -65)],
        True,
        _linear(0, 0, 880, 360, [(0, '090d16'), (.6, '111827'), (1, '192336')]),
        _linear(40, 370, 960, 40, [(0, '64748b', .015), (.55, '94a3b8', .045), (1, '64748b', 0)]),
        _linear(40, 370, 960, 40, [(0, '64748b', 0), (.45, 'cbd5e1', .26), (.82, '94a3b8', .16), (1, '475569', 0)]),
        shadow_dy=10,
    )

    # Five cascading architectural obsidian & brushed-slate contour planes exiting cleanly off-canvas.
    layers = [
        (
            [(-60, 654), (310, 585), (675, 455), (1045, 315), (1365, 248), (1660, 230)],
            (220, 230, 1380, 760),
            [(0, '1e293b'), (.38, '151f30'), (.78, '0e1523'), (1, '090d16')],
            [(0, '64748b', 0), (.32, '94a3b8', .045), (.68, 'e2e8f0', .072), (1, '94a3b8', .02)],
            [(0, '64748b', 0), (.24, '94a3b8', .22), (.62, 'e2e8f0', .52), (.88, 'cbd5e1', .28), (1, '64748b', 0)],
        ),
        (
            [(-60, 768), (345, 708), (735, 575), (1105, 438), (1410, 372), (1660, 353)],
            (260, 360, 1420, 860),
            [(0, '222f44'), (.35, '182234'), (.74, '0f1625'), (1, '090d16')],
            [(0, '64748b', 0), (.35, '94a3b8', .052), (.7, 'e2e8f0', .078), (1, '94a3b8', .02)],
            [(0, '64748b', 0), (.28, '94a3b8', .24), (.64, 'f1f5f9', .56), (.88, 'cbd5e1', .26), (1, '64748b', 0)],
        ),
        (
            [(-60, 878), (390, 825), (795, 702), (1165, 572), (1445, 508), (1660, 490)],
            (320, 490, 1460, 950),
            [(0, '1e293b'), (.38, '141d2d'), (.78, '0d1320'), (1, '080c14')],
            [(0, '64748b', 0), (.38, '94a3b8', .045), (.72, 'cbd5e1', .066), (1, '64748b', .018)],
            [(0, '475569', 0), (.32, '94a3b8', .22), (.68, 'e2e8f0', .48), (.9, '94a3b8', .22), (1, '475569', 0)],
        ),
        (
            [(-30, 1065), (475, 940), (885, 822), (1235, 705), (1485, 650), (1660, 634)],
            (480, 635, 1520, 1000),
            [(0, '192334'), (.42, '111827'), (.82, '0b101b'), (1, '070b12')],
            [(0, '64748b', 0), (.45, '94a3b8', .04), (.76, 'cbd5e1', .055), (1, '64748b', .015)],
            [(0, '475569', 0), (.36, '94a3b8', .18), (.72, 'cbd5e1', .38), (.92, '94a3b8', .16), (1, '475569', 0)],
        ),
        (
            [(460, 1068), (945, 940), (1305, 838), (1515, 795), (1660, 780)],
            (760, 780, 1560, 1000),
            [(0, '141d2c'), (.5, '0d1320'), (1, '080b13')],
            [(0, '64748b', 0), (.55, '94a3b8', .035), (1, '64748b', .012)],
            [(0, '475569', 0), (.45, '94a3b8', .16), (.76, 'cbd5e1', .30), (1, '475569', 0)],
        ),
    ]

    for pts, gbox, body_stops, bevel_stops, rim_stops in layers:
        gx0, gy0, gx1, gy1 = gbox
        contour_ribbon(
            pts, False,
            _linear(gx1, gy0, gx0, gy1, body_stops),
            _linear(0, gy0, 1600, gy0, bevel_stops),
            _linear(0, gy0, 1600, gy0, rim_stops),
            shadow_dy=-10,
        )

    # Subtle micro-fine studio stipple to prevent 8-bit dark gradient banding.
    for _ in range(420):
        x, y = rng.uniform(0, 1600), rng.uniform(0, 1000)
        tint = 'cbd5e1' if (x * 0.4 + (1000 - y) * 0.6) > 620 else '64748b'
        _orb_disk(c, aspect, x, y, rng.uniform(.35, .9), tint, rng.uniform(.01, .028))

    return surface


SCENES = {
    'Aurora': _aurora,
    'Dunes': _dunes,
    'Fjord': _fjord,
    'Canopy': _canopy,
    'Prism': _prism,
    'Obsidian': _obsidian,
}


def wallpaper(width, height, dawn=False):
    if isinstance(dawn, str):
        scene = SCENES.get(dawn)
        if scene:
            return scene(width, height)
        dawn = dawn == 'Dawn'
    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, width, height)
    c = cairo.Context(surface)
    rng = random.Random(146)
    c.scale(width/1600, height/1000)
    gradient(c, 1000, [(0,'394494'),(.31,'b389c3'),(.5,'ffa28a'),(.65,'ffdbac'),(1,'925f99')]
             if dawn else [(0,'122768'),(.32,'385faf'),(.55,'f09da7'),(.66,'ffcc92'),(1,'6562a0')])
    for _ in range(210):
        x, y = rng.randrange(1600), rng.randrange(390)
        disk(c, x, y, rng.uniform(.4,1.7), 'ffffff', rng.random()*(1-y/420))
    # Keep the sun circular when the compositor output changes aspect ratio.
    c.save()
    c.translate(1300,395)
    c.scale(height*1.6/width,1)
    glow = cairo.RadialGradient(0,0,40,0,0,345)
    glow.add_color_stop_rgba(0,1,.76,.52,.85)
    glow.add_color_stop_rgba(1,1,.6,.44,0)
    c.set_source(glow)
    c.paint()
    disk(c,0,0,73,'fff4cc')
    c.restore()
    for _ in range(44):
        x, y = rng.uniform(0,1600), rng.randrange(290,540)
        c.set_source_rgba(*color('fffad7',rng.uniform(.04,.27)))
        c.move_to(x,y)
        c.rel_line_to(rng.randrange(70,340),0)
        c.rel_line_to(-rng.randrange(85,285),rng.randrange(1,6))
        c.fill()
    def ridge(points, shade):
        c.move_to(0,1000)
        for (x,y),(xx,yy) in zip(points,points[1:]):
            for k in range(x,xx,3):
                t=(k-x)/(xx-x)
                c.line_to(k,y+t*(yy-y)+3*math.sin(k*.11)+rng.uniform(-3,3))
        c.line_to(1600,1000)
        c.close_path()
        c.set_source_rgba(*color(shade))
        c.fill()
    ridge([(0,342),(164,405),(360,300),(502,465),(663,410),(880,495),(1000,393),
           (1080,475),(1150,439),(1260,525),(1390,468),(1520,360),(1604,445)],'786daf' if dawn else '6065ab')
    ridge([(0,286),(167,484),(300,404),(475,510),(693,576),(790,523),(900,573),
           (1140,476),(1210,526),(1340,568),(1450,513),(1604,423)],'554e92' if dawn else '344d94')
    ridge([(0,436),(272,542),(425,515),(596,590),(782,652),(1030,588),(1150,625),
           (1350,575),(1450,545),(1604,474)],'403979' if dawn else '223d80')
    c.save()
    c.rectangle(0,660,1600,340)
    c.clip()
    c.translate(0,660)
    gradient(c,340,[(0,'dca0ad' if dawn else '9c9bd1'),(.25,'756cad' if dawn else '516bb0'),(1,'172e66')])
    for _ in range(850):
        y=rng.randrange(340)
        x=rng.randrange(1600)
        c.set_source_rgba(*color('ffe0be' if abs(x-1300)<120 else 'a6d9ff',rng.uniform(.04,.35)))
        c.rectangle(x,y,rng.uniform(2,70),rng.uniform(.3,2))
        c.fill()
    c.restore()
    for start, end, base, shade in [(0,750,713,'1d326a'),(1080,1600,772,'192d60'),
                                    (0,860,965,'112450'),(1300,1600,995,'101d43')]:
        c.set_source_rgba(*color(shade))
        c.move_to(start,base)
        for x in range(start,end,3):
            t=(x-start)/(end-start)
            slope = 1-t if start==0 else t
            y=base-155*slope**1.6 + 4*math.sin(x/25)
            h=(3+slope**2*rng.uniform(8,100))*(1.5 if base>900 else 1)
            c.line_to(x,y)
            for n in (1,.72,.46):
                c.line_to(x-h*n*.18,y-h*(1-n))
                c.line_to(x,y-h*(1-n+.54*n))
                c.line_to(x+h*n*.18,y-h*(1-n))
            c.line_to(x,y-h)
            c.line_to(x+2,y)
        c.line_to(end,base+1)
        c.line_to(start,base+1)
        c.fill()
    return surface


def icon(c, name):
    palettes = {'Store':('52cefd','3044dd'), 'Files':('69dcff','006bd9'), 'Calendar':('ffffff','e7efff'),
                'Contacts':('ffbf72','e26239'), 'Mail':('56c6ff','145de2'),
                'Editor':('31c8c1','2452b7'), 'Assistant':('8b7bff','4c35de'),
                'Controls':('ae86ff','5344d7')}
    c.save()
    for x,y,a,b in [(13,13,math.pi,1.5*math.pi),(39,13,1.5*math.pi,math.tau),
                    (39,39,0,.5*math.pi),(13,39,.5*math.pi,math.pi)]:
        c.arc(x,y,12,a,b)
    c.close_path()
    c.clip()
    top,bottom=palettes[name]
    gradient(c,52,[(0,top),(1,bottom)])
    c.set_line_width(3)
    c.set_line_cap(cairo.LINE_CAP_ROUND)
    c.set_line_join(cairo.LINE_JOIN_ROUND)
    def stroke(points, shade='ffffff'):
        c.set_source_rgba(*color(shade))
        for point in points:
            c.line_to(*point)
        c.stroke()
    if name=='Files':
        stroke([(10,37),(10,14),(22,14),(26,19),(42,19),(42,37),(10,37)])
        stroke([(12,23),(40,23)])
    elif name=='Store':
        stroke([(13,18),(39,18),(41,41),(11,41),(13,18)])
        c.arc(26,18,7,math.pi,math.tau)
        c.stroke()
        stroke([(26,23),(26,35),(21,30),(26,35),(31,30)])
    elif name=='Mail':
        stroke([(9,15),(43,15),(43,38),(9,38),(9,15),(26,29),(43,15)])
    elif name=='Contacts':
        disk(c,24,19,8,'ffffff')
        c.arc(24,40,12,math.pi,math.tau)
        c.fill()
        for y in [13,22,31]:
            stroke([(46,y),(51,y)])
    elif name=='Calendar':
        c.set_source_rgba(*color('f04a51'))
        c.rectangle(0,0,52,14)
        c.fill()
        c.set_source_rgba(*color('26283c'))
        c.select_font_face('Google Sans Flex Display',0,1)
        c.set_font_size(27)
        text=str(date.today().day)
        c.move_to(26-c.text_extents(text).width/2,42)
        c.show_text(text)
    elif name=='Editor':
        for y,end in [(13,41),(21,29),(29,23),(37,20)]:
            stroke([(11,y),(end,y)])
        stroke([(31,24),(41,24)])
        stroke([(36,24),(36,40)])
        stroke([(31,40),(41,40)])
    elif name=='Assistant':
        c.set_source_rgba(*color('ffffff'))
        c.move_to(24, 10)
        c.curve_to(24, 20, 28, 24, 38, 24)
        c.curve_to(28, 24, 24, 28, 24, 38)
        c.curve_to(24, 28, 20, 24, 10, 24)
        c.curve_to(20, 24, 24, 20, 24, 10)
        c.close_path()
        c.stroke()
        stroke([(39, 10), (39, 16)])
        stroke([(36, 13), (42, 13)])
    else:
        for y,x in [(14,20),(26,34),(38,23)]:
            stroke([(10,y),(42,y)])
            disk(c,x,y,5,'ffffff')
            disk(c,x,y,2,'6657dc')
    c.restore()
