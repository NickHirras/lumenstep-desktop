# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared Trash helpers and Cairo icon artwork for the permanent Dock Trash slot."""
from __future__ import annotations

from datetime import datetime
import math
import os
from pathlib import Path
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


def _unique_trash_name(files_dir: Path, name: str) -> str:
    base = Path(name)
    cand = name
    idx = 2
    while (files_dir / cand).exists() or (files_dir / cand).is_symlink():
        if base.suffix and base.stem:
            cand = f'{base.stem} ({idx}){base.suffix}'
        else:
            cand = f'{name} ({idx})'
        idx += 1
    return cand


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
        return moved, [str(exc)]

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
        dest_name = _unique_trash_name(files_dir, src.name)
        dest = files_dir / dest_name
        info_path = info_dir / f'{dest_name}.trashinfo'
        abs_src = str(src.absolute())
        try:
            shutil.move(str(src), str(dest))
        except OSError as exc:
            errors.append(f'Could not move {src.name} to Trash: {exc}')
            continue
        try:
            info_path.write_text(
                f'[Trash Info]\nPath={quote(abs_src, safe="/")}\nDeletionDate={stamp}\n',
                encoding='utf-8',
            )
        except OSError as exc:
            errors.append(f'Moved {src.name}, but could not write metadata: {exc}')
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
                errors.append(f'{entry.name}: {exc}')
    return removed, errors


def open_trash_in_files(desktop) -> bool:
    tdir = trash_dir()
    try:
        tdir.mkdir(parents=True, exist_ok=True)
    except OSError:
        pass
    try:
        desktop.open('files', args=[str(tdir)])
        return True
    except (AttributeError, KeyError, OSError):
        if hasattr(desktop, 'settings'):
            desktop.settings.error('Could not open Trash in Files.')
        return False


def confirm_and_empty_trash(desktop, *, confirm: bool = True, on_done=None) -> bool:
    count = trash_item_count()
    if count <= 0:
        return False

    def _run():
        _removed, errors = empty_trash_now()
        if errors and hasattr(desktop, 'settings'):
            desktop.settings.error('; '.join(errors[:3]))
        if callable(on_done):
            on_done()

    if not confirm:
        _run()
        return True

    dialogs = getattr(desktop, 'dialogs', None)
    noun = 'item' if count == 1 else 'items'
    if dialogs is not None and hasattr(dialogs, 'ask'):
        dialogs.ask(
            'Empty Trash?',
            f'Permanently delete {count} {noun} from Trash? This cannot be undone.',
            buttons=['Cancel', 'Empty Trash'],
            default=1,
            on_response=lambda idx: _run() if idx == 1 else None,
        )
        return True
    if dialogs is not None and hasattr(dialogs, 'confirm'):
        dialogs.confirm(
            'Empty Trash?',
            f'Permanently delete {count} {noun} from Trash? This cannot be undone.',
            confirm_label='Empty Trash',
            on_confirm=_run,
        )
        return True
    _run()
    return True


def render_trash_icon(has_items: bool, size: int, scale: int, palette: dict):
    """Draw a crisp Cairo vector Trash bin (empty or filled with peeking sheets)."""
    if cairo is None:
        raise RuntimeError('Cairo is required to render the Trash icon.')
    px = max(1, int(size * scale))
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, px, px)
    surface.set_device_scale(scale, scale)
    ctx = cairo.Context(surface)
    s = size / 40.0
    ctx.scale(s, s)

    dark = palette.get('scheme') == 'dark'
    ink = tuple(c / 255.0 for c in palette.get('fg_primary', (230, 236, 245) if dark else (28, 34, 48)))
    accent = tuple(c / 255.0 for c in palette.get('accent_outline', (66, 99, 235)))

    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)

    # Peeking crumpled paper sheets when Trash has items.
    if has_items:
        ctx.save()
        ctx.translate(14.5, 11.0)
        ctx.rotate(-0.18)
        ctx.rectangle(-4.5, -5.5, 9.0, 10.0)
        ctx.set_source_rgba(0.95, 0.96, 0.99, 0.95)
        ctx.fill_preserve()
        ctx.set_source_rgba(*accent, 0.55)
        ctx.set_line_width(1.2)
        ctx.stroke()
        ctx.restore()

        ctx.save()
        ctx.translate(23.5, 11.5)
        ctx.rotate(0.20)
        ctx.rectangle(-5.0, -5.5, 10.0, 10.0)
        ctx.set_source_rgba(0.92, 0.94, 0.98, 0.96)
        ctx.fill_preserve()
        ctx.set_source_rgba(*ink, 0.35)
        ctx.set_line_width(1.2)
        ctx.stroke()
        ctx.restore()

    # Lid bar + handle (slightly raised if full).
    lid_y = 9.0 if not has_items else 11.0
    ctx.move_to(16.0, lid_y - 2.2)
    ctx.line_to(16.0, lid_y - 3.6)
    ctx.line_to(24.0, lid_y - 3.6)
    ctx.line_to(24.0, lid_y - 2.2)
    ctx.set_source_rgba(*ink, 0.85)
    ctx.set_line_width(2.0)
    ctx.stroke()

    ctx.move_to(8.5, lid_y)
    ctx.line_to(31.5, lid_y)
    ctx.set_line_width(2.4)
    ctx.stroke()

    # Tapered bin body.
    ctx.new_path()
    ctx.move_to(11.0, 13.5)
    ctx.line_to(29.0, 13.5)
    ctx.line_to(27.2, 32.5)
    ctx.arc(24.2, 32.5, 3.0, 0.0, math.pi * 0.5)
    ctx.line_to(15.8, 35.5)
    ctx.arc(15.8, 32.5, 3.0, math.pi * 0.5, math.pi)
    ctx.close_path()

    body = cairo.LinearGradient(0, 13.5, 0, 35.5)
    if dark:
        body.add_color_stop_rgba(0, 0.72, 0.77, 0.86, 0.28)
        body.add_color_stop_rgba(1, 0.52, 0.58, 0.70, 0.22)
    else:
        body.add_color_stop_rgba(0, 0.22, 0.27, 0.36, 0.16)
        body.add_color_stop_rgba(1, 0.16, 0.20, 0.28, 0.24)
    ctx.set_source(body)
    ctx.fill_preserve()
    ctx.set_source_rgba(*ink, 0.82)
    ctx.set_line_width(1.9)
    ctx.stroke()

    # Vertical ribs inside bin.
    ctx.set_source_rgba(*ink, 0.45)
    ctx.set_line_width(1.4)
    for rx, rxb in ((16.5, 17.2), (20.0, 20.0), (23.5, 22.8)):
        ctx.move_to(rx, 17.5)
        ctx.line_to(rxb, 30.8)
        ctx.stroke()

    return surface
