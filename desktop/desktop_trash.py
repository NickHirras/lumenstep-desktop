# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared Trash helpers and Cairo icon artwork for the permanent Dock Trash slot."""
from __future__ import annotations

from datetime import datetime
import math
import os
from pathlib import Path
import re
import shutil
from urllib.parse import quote

try:
    import cairo
except ImportError:  # pragma: no cover
    cairo = None

try:
    from lumen_mcp import is_protected_credential_path
except ImportError:  # pragma: no cover
    def is_protected_credential_path(_path: Path) -> bool:
        return False


def trash_root() -> Path:
    override = os.getenv('LUMEN_TRASH')
    if override:
        p = Path(os.path.expanduser(override))
        return p.parent if p.name == 'files' else p
    xdg = os.getenv('XDG_DATA_HOME')
    base = Path(os.path.expanduser(xdg)) if xdg else (Path.home() / '.local' / 'share')
    return base / 'Trash'


def trash_dir() -> Path:
    override = os.getenv('LUMEN_TRASH')
    if override:
        return Path(os.path.expanduser(override))
    return trash_root() / 'files'


def trash_info_dir() -> Path:
    return trash_dir().parent / 'info'


def trash_item_count() -> int:
    files = trash_dir()
    if not files.is_dir():
        return 0
    try:
        return sum(1 for _ in files.iterdir())
    except OSError:
        return 0


def trash_accessible_label(count: int | None = None) -> str:
    n = trash_item_count() if count is None else max(0, int(count))
    if n == 0:
        return 'Trash, empty'
    if n == 1:
        return 'Trash, 1 item'
    return f'Trash, {n} items'


def _is_refused_path(path: Path) -> str | None:
    try:
        resolved = path.resolve(strict=False)
    except OSError:
        return f'Cannot resolve path: {path}'
    if resolved == Path('/'):
        return 'Refusing to trash the filesystem root.'
    home = Path.home().resolve(strict=False)
    if resolved == home:
        return 'Refusing to trash your home folder.'
    t_root = trash_dir().parent.resolve(strict=False)
    if resolved == t_root or t_root in resolved.parents:
        return 'Item is already inside Trash.'
    if is_protected_credential_path(resolved):
        return f'Refusing to trash protected path: {path.name}'
    return None


def _reserve_trash_name(files_dir: Path, info_dir: Path, name: str, record: str) -> str:
    """Write where an item comes from under a name that is free, and return that name.

    The record comes before the item, as the Trash specification has it: an item is
    never in Trash without its origin, whenever the computer stops.
    """
    base = Path(name)
    cand = name
    idx = 2
    while True:
        info = info_dir / f'{cand}.trashinfo'
        if not os.path.lexists(files_dir / cand):
            try:
                with open(info, 'x', encoding='utf-8') as stream:
                    stream.write(record)
                return cand
            except FileExistsError:
                pass
            except OSError:
                info.unlink(missing_ok=True)
                raise
        if base.suffix and base.stem:
            cand = f'{base.stem} ({idx}){base.suffix}'
        else:
            cand = f'{name} ({idx})'
        idx += 1


def _undo_move(src: Path, dest: Path, error: OSError) -> bool:
    """After a move that failed: whether nothing of it is left in Trash.

    To another drive the item is copied, then deleted. What a copy left goes while the
    original is whole. Once deleting has begun, Trash has the only whole copy.
    """
    if os.path.lexists(dest) and os.path.lexists(src):
        if not dest.is_dir() or dest.is_symlink():
            dest.unlink(missing_ok=True)
        elif isinstance(error, shutil.Error):    # The copy of a folder, not the deletion.
            shutil.rmtree(dest, ignore_errors=True)
    return not os.path.lexists(dest)


def _reason(error: OSError) -> str:
    """“No space left on device”, without the number and path the exception adds."""
    if isinstance(error, shutil.Error) and error.args and isinstance(error.args[0], list) and error.args[0]:
        # The copy of a folder reports each file, as “[Errno 28] No space left on device: 'name'”.
        return re.sub(r'\A\[Errno \d+\] ', '', str(error.args[0][0][-1])).split(': ')[0]
    return error.strerror or str(error)


def move_paths_to_trash(paths: list[str] | tuple[str, ...]) -> tuple[list[str], list[str]]:
    """Safely move paths to Trash/files with RFC .trashinfo metadata and Keep Both naming."""
    files_dir = trash_dir()
    info_dir = trash_info_dir()
    moved: list[str] = []
    errors: list[str] = []

    if not paths:
        return moved, errors
    try:
        files_dir.mkdir(parents=True, exist_ok=True)
        info_dir.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        return moved, [f'Trash could not be used: {_reason(exc)}']

    stamp = datetime.now().strftime('%Y-%m-%dT%H:%M:%S')
    for raw in paths:
        if not isinstance(raw, str) or not raw.strip():
            continue
        src = Path(os.path.expanduser(raw))
        if not src.exists() and not src.is_symlink():
            errors.append(f'Not found: {src.name}')
            continue
        reason = _is_refused_path(src)
        if reason:
            errors.append(reason)
            continue
        record = f'[Trash Info]\nPath={quote(str(src.absolute()), safe="/")}\nDeletionDate={stamp}\n'
        try:
            dest_name = _reserve_trash_name(files_dir, info_dir, src.name, record)
        except OSError as exc:
            errors.append(f'Could not move {src.name} to Trash: {_reason(exc)}')
            continue
        dest = files_dir / dest_name
        try:
            shutil.move(str(src), str(dest))
        except OSError as exc:
            errors.append(f'Could not move {src.name} to Trash: {_reason(exc)}')
            if _undo_move(src, dest, exc):
                (info_dir / f'{dest_name}.trashinfo').unlink(missing_ok=True)
            continue
        moved.append(str(dest))
    return moved, errors


def empty_trash_now() -> tuple[int, list[str]]:
    """Remove all files and .trashinfo entries inside Trash."""
    removed = 0
    errors: list[str] = []
    for directory in (trash_dir(), trash_info_dir()):
        if not directory.is_dir():
            continue
        for entry in list(directory.iterdir()):
            try:
                if entry.is_symlink() or not entry.is_dir():
                    entry.unlink(missing_ok=True)
                else:
                    shutil.rmtree(entry)
                if directory == trash_dir():
                    removed += 1
            except OSError as exc:
                errors.append(f'{entry.name}: {_reason(exc)}')
    return removed, errors


def open_trash_in_files(desktop) -> bool:
    """Show Trash in Files, in the window that is open or in a new one."""
    tdir = trash_dir()
    try:
        tdir.mkdir(parents=True, exist_ok=True)
    except OSError:
        pass
    bridge = getattr(desktop, 'file_manager', None)
    if bridge is None or 'Files' not in bridge.programs:
        if hasattr(desktop, 'settings'):
            desktop.settings.error('Trash needs Files, which is not installed.')
        return False
    bridge.dispatch_files([str(tdir)])
    return True


def confirm_and_empty_trash(desktop, empty) -> bool:
    """Ask first, always: what leaves Trash cannot be brought back."""
    count = trash_item_count()
    if count <= 0 or not desktop.layers:
        return False
    desktop.layers.dialogs.confirm_loss(
        'Empty Trash?',
        f'{count:,} {"item" if count == 1 else "items"} will be deleted permanently. This cannot be undone.',
        'Empty Trash', empty)
    return True


def _ellipse_path(ctx, cx: float, cy: float, rx: float, ry: float) -> None:
    ctx.save()
    ctx.translate(cx, cy)
    ctx.scale(rx, ry)
    ctx.new_path()
    ctx.arc(0.0, 0.0, 1.0, 0.0, math.tau)
    ctx.restore()


def _ellipse_arc_subpath(ctx, cx: float, cy: float, rx: float, ry: float,
                         a0: float, a1: float, *, negative: bool = False) -> None:
    ctx.save()
    ctx.translate(cx, cy)
    ctx.scale(rx, ry)
    if negative:
        ctx.arc_negative(0.0, 0.0, 1.0, a0, a1)
    else:
        ctx.arc(0.0, 0.0, 1.0, a0, a1)
    ctx.restore()


def _frustum_path(ctx, cx: float, top_y: float, top_rx: float, top_ry: float,
                  bot_y: float, bot_rx: float, bot_ry: float, *, front_only: bool) -> None:
    ctx.new_path()
    if front_only:
        _ellipse_arc_subpath(ctx, cx, top_y, top_rx, top_ry, math.pi, 0.0, negative=True)
    else:
        _ellipse_arc_subpath(ctx, cx, top_y, top_rx, top_ry, math.pi, math.tau)
    ctx.line_to(cx + bot_rx, bot_y)
    _ellipse_arc_subpath(ctx, cx, bot_y, bot_rx, bot_ry, 0.0, math.pi)
    ctx.close_path()


def _draw_helical_mesh(ctx, cx: float, top_y: float, top_rx: float, top_ry: float,
                       bot_y: float, bot_rx: float, bot_ry: float,
                       *, front: bool, strand_count: int, twist: float,
                       line_width: float, rgba: tuple[float, float, float, float]) -> None:
    """Draw perspective-wrapped diamond wire mesh strands across the frustum wall."""
    ctx.save()
    ctx.set_source_rgba(*rgba)
    ctx.set_line_width(line_width)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)

    steps = 14
    span = math.tau / strand_count
    # Sweep enough starting angles so diagonals enter cleanly from both side edges.
    start_lo = -math.pi * 0.5 - twist if front else math.pi * 0.5 - twist
    start_hi = math.pi * 0.5 + twist if front else math.pi * 1.5 + twist
    k_lo = int(math.floor(start_lo / span))
    k_hi = int(math.ceil(start_hi / span))

    ctx.new_path()
    for sign in (1.0, -1.0):
        for k in range(k_lo, k_hi + 1):
            theta0 = k * span
            started = False
            for st in range(steps + 1):
                v = st / steps
                theta = theta0 + sign * twist * v
                if front:
                    visible = -math.pi * 0.5 - 0.02 <= theta <= math.pi * 0.5 + 0.02
                else:
                    visible = math.pi * 0.5 - 0.02 <= theta <= math.pi * 1.5 + 0.02
                if not visible:
                    started = False
                    continue
                rx = top_rx + (bot_rx - top_rx) * v
                ry = top_ry + (bot_ry - top_ry) * v
                cy = top_y + (bot_y - top_y) * v
                px = cx + rx * math.sin(theta)
                py = cy + ry * math.cos(theta)
                if not started:
                    ctx.move_to(px, py)
                    started = True
                else:
                    ctx.line_to(px, py)
    ctx.stroke()
    ctx.restore()


def _draw_paper_wad(ctx, wx: float, wy: float, r: float, angle: float,
                    hi_rgb: tuple[float, float, float],
                    lo_rgb: tuple[float, float, float],
                    seed: float = 0.0) -> None:
    """Draw a faceted crumpled paper ball with 3D shading and crisp fold creases."""
    radii = (1.00, 0.80, 1.04, 0.78, 0.96, 0.82, 1.02, 0.84)
    pts = []
    for i, rf in enumerate(radii):
        a = angle + i * (math.tau / len(radii)) + 0.14 * math.sin(seed + i * 2.1)
        pts.append((wx + r * rf * math.cos(a), wy + r * rf * 0.92 * math.sin(a)))

    ctx.save()
    ctx.new_path()
    ctx.move_to(*pts[0])
    for pt in pts[1:]:
        ctx.line_to(*pt)
    ctx.close_path()

    grad = cairo.RadialGradient(wx - r * 0.32, wy - r * 0.36, r * 0.08,
                                wx + r * 0.10, wy + r * 0.12, r * 1.25)
    grad.add_color_stop_rgb(0.0, *hi_rgb)
    grad.add_color_stop_rgb(0.62, *((hi_rgb[c] * 0.60 + lo_rgb[c] * 0.40) for c in range(3)))
    grad.add_color_stop_rgb(1.0, *lo_rgb)
    ctx.set_source(grad)
    ctx.fill_preserve()

    ctx.set_source_rgba(0.38, 0.44, 0.56, 0.55)
    ctx.set_line_width(0.58)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    ctx.stroke()

    # Faceted internal shadow triangle + angular fold creases.
    p_mid = (wx + r * 0.10 * math.cos(angle), wy + r * 0.08 * math.sin(angle))
    ctx.new_path()
    ctx.move_to(*pts[3])
    ctx.line_to(*p_mid)
    ctx.line_to(*pts[5])
    ctx.close_path()
    ctx.set_source_rgba(lo_rgb[0] * 0.84, lo_rgb[1] * 0.86, lo_rgb[2] * 0.90, 0.30)
    ctx.fill()

    ctx.set_source_rgba(0.42, 0.49, 0.62, 0.42)
    ctx.set_line_width(0.44)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.new_path()
    ctx.move_to(pts[0][0] * 0.78 + wx * 0.22, pts[0][1] * 0.78 + wy * 0.22)
    ctx.line_to(*p_mid)
    ctx.line_to(pts[4][0] * 0.78 + wx * 0.22, pts[4][1] * 0.78 + wy * 0.22)
    ctx.move_to(*p_mid)
    ctx.line_to(pts[2][0] * 0.74 + wx * 0.26, pts[2][1] * 0.74 + wy * 0.26)
    ctx.move_to(pts[6][0] * 0.70 + wx * 0.30, pts[6][1] * 0.70 + wy * 0.30)
    ctx.line_to(pts[1][0] * 0.42 + wx * 0.58, pts[1][1] * 0.42 + wy * 0.58)
    ctx.stroke()
    ctx.restore()


def render_trash_icon(has_items: bool, size: int, scale: int, palette: dict):
    """Draw a 3D indoor/office open-top silver wire-mesh wastebasket (empty or filled with paper wads)."""
    if cairo is None:
        raise RuntimeError('Cairo is required to render the Trash icon.')
    px = max(1, int(size * scale))
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, px, px)
    surface.set_device_scale(scale, scale)
    ctx = cairo.Context(surface)
    s = size / 40.0
    ctx.scale(s, s)

    dark = palette.get('scheme') == 'dark'
    cx = 20.0
    top_y, top_rx, top_ry = 8.8, 13.0, 3.1
    bot_y, bot_rx, bot_ry = 32.6, 9.2, 2.2
    base_y = 34.8

    # 1. Soft ambient ground shadow underneath the base collar.
    ctx.save()
    ctx.translate(cx, 35.3)
    ctx.scale(10.2, 2.3)
    shadow = cairo.RadialGradient(0.0, 0.0, 0.15, 0.0, 0.0, 1.0)
    shadow.add_color_stop_rgba(0.0, 0.04, 0.06, 0.12, 0.38 if dark else 0.26)
    shadow.add_color_stop_rgba(1.0, 0.04, 0.06, 0.12, 0.0)
    ctx.set_source(shadow)
    ctx.arc(0.0, 0.0, 1.0, 0.0, math.tau)
    ctx.fill()
    ctx.restore()

    # 2. Translucent interior backdrop + faint back-wall diamond wire mesh.
    ctx.save()
    _frustum_path(ctx, cx, top_y, top_rx, top_ry, bot_y, bot_rx, bot_ry, front_only=False)
    ctx.clip()
    interior = cairo.LinearGradient(cx - top_rx, 0.0, cx + top_rx, 0.0)
    if dark:
        interior.add_color_stop_rgba(0.0, 0.62, 0.68, 0.78, 0.14)
        interior.add_color_stop_rgba(0.35, 0.80, 0.85, 0.94, 0.08)
        interior.add_color_stop_rgba(0.75, 0.45, 0.50, 0.60, 0.10)
        interior.add_color_stop_rgba(1.0, 0.58, 0.64, 0.75, 0.16)
    else:
        interior.add_color_stop_rgba(0.0, 0.32, 0.37, 0.45, 0.14)
        interior.add_color_stop_rgba(0.35, 0.60, 0.66, 0.75, 0.06)
        interior.add_color_stop_rgba(0.75, 0.28, 0.33, 0.42, 0.09)
        interior.add_color_stop_rgba(1.0, 0.26, 0.31, 0.39, 0.16)
    ctx.set_source(interior)
    ctx.paint()
    back_wire = (0.76, 0.81, 0.90, 0.22) if dark else (0.36, 0.41, 0.50, 0.24)
    _draw_helical_mesh(
        ctx, cx, top_y, top_rx, top_ry, bot_y, bot_rx, bot_ry,
        front=False, strand_count=20, twist=1.55, line_width=0.48, rgba=back_wire,
    )
    ctx.restore()

    # 3. Solid stamped brushed-aluminum bottom disc visible inside the basket.
    _ellipse_path(ctx, cx, bot_y, bot_rx - 0.2, bot_ry - 0.1)
    disc_grad = cairo.LinearGradient(cx - bot_rx, 0.0, cx + bot_rx, 0.0)
    disc_grad.add_color_stop_rgb(0.0, 0.37, 0.40, 0.45)
    disc_grad.add_color_stop_rgb(0.36, 0.74, 0.77, 0.82)
    disc_grad.add_color_stop_rgb(0.65, 0.62, 0.66, 0.72)
    disc_grad.add_color_stop_rgb(1.0, 0.32, 0.35, 0.41)
    ctx.set_source(disc_grad)
    ctx.fill_preserve()
    ctx.set_source_rgba(0.24, 0.27, 0.33, 0.55)
    ctx.set_line_width(0.55)
    ctx.stroke()

    _ellipse_path(ctx, cx, bot_y, 6.6, 1.5)
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.28)
    ctx.set_line_width(0.45)
    ctx.stroke()

    # 4. Back half of rolled aluminum top rim (behind paper wads).
    ctx.save()
    ctx.new_path()
    _ellipse_arc_subpath(ctx, cx, top_y, top_rx, top_ry, math.pi, math.tau)
    back_rim = cairo.LinearGradient(cx - top_rx, 0.0, cx + top_rx, 0.0)
    back_rim.add_color_stop_rgb(0.0, 0.42, 0.46, 0.53)
    back_rim.add_color_stop_rgb(0.34, 0.78, 0.82, 0.88)
    back_rim.add_color_stop_rgb(0.75, 0.54, 0.58, 0.65)
    back_rim.add_color_stop_rgb(1.0, 0.36, 0.40, 0.47)
    ctx.set_source(back_rim)
    ctx.set_line_width(1.65)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.stroke()
    ctx.restore()

    # 5. Crumpled paper wads filling the basket when Trash is not empty.
    if has_items:
        white_hi, white_lo = (1.00, 1.00, 1.00), (0.77, 0.81, 0.87)
        cream_hi, cream_lo = (1.00, 0.99, 0.96), (0.81, 0.79, 0.73)
        sky_hi, sky_lo = (0.93, 0.96, 1.00), (0.71, 0.77, 0.88)
        # Clip lower wads cleanly inside the frustum so nothing pokes out the sides.
        ctx.save()
        _frustum_path(ctx, cx, top_y, top_rx - 0.6, top_ry, bot_y - 0.3, bot_rx - 0.6, bot_ry, front_only=False)
        ctx.clip()
        _draw_paper_wad(ctx, 16.4, 28.4, 4.4, 0.35, white_hi, white_lo, seed=1.1)
        _draw_paper_wad(ctx, 23.4, 28.6, 4.2, -0.55, sky_hi, sky_lo, seed=2.4)
        _draw_paper_wad(ctx, 20.0, 24.4, 4.9, 0.80, cream_hi, cream_lo, seed=3.7)
        _draw_paper_wad(ctx, 20.0, 19.2, 5.1, -0.15, sky_hi, sky_lo, seed=4.1)
        _draw_paper_wad(ctx, 15.2, 18.2, 4.7, -0.25, white_hi, white_lo, seed=4.5)
        _draw_paper_wad(ctx, 24.2, 18.4, 4.6, 0.50, white_hi, white_lo, seed=5.3)
        _draw_paper_wad(ctx, 19.9, 14.2, 4.9, -0.80, white_hi, white_lo, seed=6.2)
        ctx.restore()

        # Upper mound peeking cleanly above the back rim, tucked behind the front lip.
        _draw_paper_wad(ctx, 15.0, 10.6, 4.4, -0.30, cream_hi, cream_lo, seed=7.1)
        _draw_paper_wad(ctx, 24.4, 10.8, 4.3, 0.42, white_hi, white_lo, seed=8.3)
        _draw_paper_wad(ctx, 19.8, 9.0, 4.9, 0.15, white_hi, white_lo, seed=9.5)

    # 6. Front see-through diamond wire mesh + subtle cylindrical sheen.
    ctx.save()
    _frustum_path(ctx, cx, top_y, top_rx, top_ry, bot_y, bot_rx, bot_ry, front_only=True)
    ctx.clip()
    sheen = cairo.LinearGradient(cx - top_rx, 0.0, cx + top_rx, 0.0)
    if dark:
        sheen.add_color_stop_rgba(0.0, 0.72, 0.78, 0.88, 0.10)
        sheen.add_color_stop_rgba(0.28, 0.96, 0.98, 1.00, 0.10)
        sheen.add_color_stop_rgba(0.62, 0.65, 0.71, 0.82, 0.04)
        sheen.add_color_stop_rgba(1.0, 0.45, 0.50, 0.60, 0.10)
    else:
        sheen.add_color_stop_rgba(0.0, 0.35, 0.40, 0.48, 0.10)
        sheen.add_color_stop_rgba(0.28, 0.96, 0.98, 1.00, 0.12)
        sheen.add_color_stop_rgba(0.62, 0.50, 0.55, 0.64, 0.05)
        sheen.add_color_stop_rgba(1.0, 0.28, 0.33, 0.42, 0.11)
    ctx.set_source(sheen)
    ctx.paint()

    # Dual-pass metallic strands keep the mesh crisp over both bright paper and dark Dock fills.
    if dark:
        _draw_helical_mesh(
            ctx, cx, top_y, top_rx, top_ry, bot_y, bot_rx, bot_ry,
            front=True, strand_count=20, twist=1.55, line_width=0.82, rgba=(0.14, 0.18, 0.26, 0.42),
        )
        _draw_helical_mesh(
            ctx, cx, top_y, top_rx, top_ry, bot_y, bot_rx, bot_ry,
            front=True, strand_count=20, twist=1.55, line_width=0.52, rgba=(0.82, 0.86, 0.94, 0.56),
        )
    else:
        _draw_helical_mesh(
            ctx, cx, top_y, top_rx, top_ry, bot_y, bot_rx, bot_ry,
            front=True, strand_count=20, twist=1.55, line_width=0.80, rgba=(0.95, 0.97, 1.00, 0.40),
        )
        _draw_helical_mesh(
            ctx, cx, top_y, top_rx, top_ry, bot_y, bot_rx, bot_ry,
            front=True, strand_count=20, twist=1.55, line_width=0.54, rgba=(0.33, 0.38, 0.47, 0.58),
        )
    ctx.restore()

    # 7. Crisp tapered outer side silhouette wires.
    ctx.save()
    side_col = (0.76, 0.81, 0.89, 0.85) if dark else (0.34, 0.39, 0.48, 0.85)
    ctx.set_source_rgba(*side_col)
    ctx.set_line_width(1.15)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.move_to(cx - top_rx, top_y)
    ctx.line_to(cx - bot_rx, bot_y)
    ctx.move_to(cx + top_rx, top_y)
    ctx.line_to(cx + bot_rx, bot_y)
    ctx.stroke()
    ctx.restore()

    # 8. Solid brushed-aluminum bottom collar band.
    ctx.save()
    ctx.new_path()
    _ellipse_arc_subpath(ctx, cx, bot_y, bot_rx, bot_ry, math.pi, 0.0, negative=True)
    ctx.line_to(cx + bot_rx, base_y)
    _ellipse_arc_subpath(ctx, cx, base_y, bot_rx, bot_ry, 0.0, math.pi)
    ctx.close_path()
    collar = cairo.LinearGradient(cx - bot_rx, 0.0, cx + bot_rx, 0.0)
    collar.add_color_stop_rgb(0.0, 0.33, 0.37, 0.42)
    collar.add_color_stop_rgb(0.28, 0.92, 0.93, 0.96)
    collar.add_color_stop_rgb(0.55, 0.59, 0.63, 0.69)
    collar.add_color_stop_rgb(0.84, 0.72, 0.76, 0.82)
    collar.add_color_stop_rgb(1.0, 0.29, 0.33, 0.38)
    ctx.set_source(collar)
    ctx.fill()

    ctx.new_path()
    _ellipse_arc_subpath(ctx, cx, bot_y, bot_rx, bot_ry, math.pi, 0.0, negative=True)
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.55)
    ctx.set_line_width(0.55)
    ctx.stroke()

    ctx.new_path()
    _ellipse_arc_subpath(ctx, cx, base_y, bot_rx, bot_ry, 0.0, math.pi)
    ctx.set_source_rgba(0.18, 0.22, 0.28, 0.62)
    ctx.set_line_width(0.65)
    ctx.stroke()
    ctx.restore()

    # 9. Front half of the rolled brushed-aluminum top rim + specular catchlight.
    ctx.save()
    ctx.new_path()
    _ellipse_arc_subpath(ctx, cx, top_y, top_rx, top_ry, 0.0, math.pi)
    front_rim = cairo.LinearGradient(cx - top_rx, 0.0, cx + top_rx, 0.0)
    front_rim.add_color_stop_rgb(0.0, 0.36, 0.40, 0.47)
    front_rim.add_color_stop_rgb(0.28, 0.92, 0.94, 0.97)
    front_rim.add_color_stop_rgb(0.60, 0.58, 0.62, 0.69)
    front_rim.add_color_stop_rgb(0.86, 0.78, 0.82, 0.88)
    front_rim.add_color_stop_rgb(1.0, 0.34, 0.38, 0.45)
    ctx.set_source(front_rim)
    ctx.set_line_width(1.85)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.stroke()

    ctx.new_path()
    _ellipse_arc_subpath(ctx, cx, top_y - 0.22, top_rx - 0.10, top_ry - 0.08, 0.05 * math.pi, 0.95 * math.pi)
    ctx.set_source_rgba(0.97, 0.98, 1.00, 0.84)
    ctx.set_line_width(0.72)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.stroke()
    ctx.restore()

    return surface
