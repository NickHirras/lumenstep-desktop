# SPDX-License-Identifier: GPL-2.0-or-later
"""Displays settings pane backed by wlr-randr for the LumenStep shell."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field, replace
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time

try:
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('Gdk', '3.0')
    from gi.repository import Gtk, Gdk, GLib
except (ImportError, ValueError):  # pragma: no cover - non-GTK headless unit env
    Gtk = Gdk = GLib = None

try:
    import cairo
except ImportError:  # pragma: no cover
    cairo = None

import display_default

__all__ = [
    'SCALE_DENOMINATOR',
    'ScaleOption',
    'DisplayMode',
    'DisplayOutput',
    'DisplayError',
    'get_valid_scales',
    'valid_scales_for_output',
    'scale_options_for_output',
    'scale_to_numerator',
    'validate_scale_num',
    'format_scale_percent',
    'is_internal_connector',
    'device_key',
    'topology_signature',
    'profile_key',
    'find_compatible_mode',
    'WlrRandrBackend',
    'DisplayConfigStore',
    'RollbackWatchdog',
    'DisplaysPane',
]

VALID_TRANSFORMS = (
    'normal',
    '90',
    '180',
    '270',
    'flipped',
    'flipped-90',
    'flipped-180',
    'flipped-270',
)
UI_TRANSFORMS = (
    ('normal', 'Landscape'),
    ('90', 'Portrait Right (90°)'),
    ('180', 'Landscape Flipped (180°)'),
    ('270', 'Portrait Left (270°)'),
)
# Wayland wp_fractional_scale_v1 represents every scale as N / 120.
SCALE_DENOMINATOR = 120
MIN_SCALE_NUM = 30
MAX_SCALE_NUM = 480
DEFAULT_MIN_SCALE_NUM = 120
DEFAULT_MAX_SCALE_NUM = 480
SCALE_GRID_STEP = 10
MIN_SCALE = MIN_SCALE_NUM / SCALE_DENOMINATOR
MAX_SCALE = MAX_SCALE_NUM / SCALE_DENOMINATOR
MIN_LOGICAL_WIDTH = 800
MIN_LOGICAL_HEIGHT = 600
MIN_COORD = -65536
MAX_COORD = 65536
MAX_DIM = 32768
REFRESH_TOLERANCE_HZ = 0.05
CONFIRM_SECONDS = 15
WATCHDOG_GRACE_SECONDS = 1.5
CONFIG_VERSION = 1

_CSS_REGISTERED = False

# Independent rollback watchdog executed in a detached Python child process.
# Communicates exclusively over an anonymous OS pipe (JSON lines):
#   {"cmd": "arm", "timeout": <float>, "argv": [...], "fallback_argv": [...]}
#   {"cmd": "deadline", "at": <monotonic seconds>}
#   {"cmd": "confirm"}
#   {"cmd": "rollback"}
# If the parent process crashes/exits (pipe EOF) or hangs past `timeout` while
# armed, the watchdog executes `argv` (and `fallback_argv` on failure) directly
# via execve (shell=False) to restore the previous display state.
_WATCHDOG_SCRIPT = r"""
import json, os, select, subprocess, sys, time

fd = int(sys.argv[1])
armed = False
deadline = None
argv = None
fallback_argv = None
env = dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')
buf = b''

def run_rollback():
    for cmd in (argv, fallback_argv):
        if not cmd:
            continue
        try:
            res = subprocess.run(
                cmd,
                shell=False,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=10,
                env=env,
            )
            if res.returncode == 0:
                # A compositor may auto-place a still-moving output while
                # processing earlier heads. Reassert the saved positions once.
                if sum(arg.startswith('--pos=') for arg in cmd) > 1:
                    return subprocess.call(cmd, timeout=5, env=env)
                return 0
        except Exception:
            pass
    # The saved command can name an output unplugged during the preview.
    # Retry only surviving connectors, never leaving a lone survivor off.
    if fallback_argv and any(arg.startswith('--output=') for arg in fallback_argv):
        try:
            exe = fallback_argv[0]
            live = json.loads(subprocess.check_output([exe, '--json'], timeout=3, env=env))
            names = {out['name'] for out in live}
            filtered = [exe]
            include = False
            for arg in fallback_argv[1:]:
                if arg.startswith('--output='):
                    include = arg.split('=', 1)[1] in names
                if include:
                    filtered.append(arg)
            if '--on' not in filtered and names:
                filtered = [exe, '--output=' + sorted(names)[0], '--on']
            if names:
                return subprocess.call(filtered, timeout=5, env=env)
        except Exception:
            pass
    return 1

try:
    while True:
        wait = None
        if armed and deadline is not None:
            wait = max(0.0, deadline - time.monotonic())
            if wait <= 0.0:
                sys.exit(run_rollback())
        readable, _, _ = select.select([fd], [], [], wait)
        if not readable:
            if armed:
                sys.exit(run_rollback())
            continue
        chunk = os.read(fd, 65536)
        if not chunk:
            if armed:
                sys.exit(run_rollback())
            sys.exit(0)
        buf += chunk
        while b'\n' in buf:
            line, buf = buf.split(b'\n', 1)
            if not line.strip():
                continue
            try:
                msg = json.loads(line.decode('utf-8'))
            except Exception:
                continue
            cmd = msg.get('cmd')
            if cmd == 'arm':
                argv = msg.get('argv')
                fallback_argv = msg.get('fallback_argv')
                timeout = float(msg.get('timeout', 16.0))
                deadline = time.monotonic() + max(0.05, timeout)
                armed = True
            elif cmd == 'deadline' and armed:
                deadline = float(msg['at'])
            elif cmd == 'confirm':
                armed = False
                sys.exit(0)
            elif cmd == 'rollback':
                sys.exit(run_rollback())
finally:
    try:
        os.close(fd)
    except OSError:
        pass
"""


class DisplayError(RuntimeError):
    """Raised when querying, validating, or applying display settings fails.

    Its words are shown to the person. The tool's name and its own output go to the session log.
    """


UNREADABLE = "The displays couldn't be read. Try again."


@dataclass(frozen=True)
class ScaleOption:
    """Exact rational scale option on the Wayland wp_fractional_scale_v1 (N / 120) grid."""
    numerator: int
    denominator: int = SCALE_DENOMINATOR

    def __post_init__(self) -> None:
        if not _is_real_int(self.numerator) or not _is_real_int(self.denominator):
            raise ValueError(f'Invalid rational scale: {self.numerator!r}/{self.denominator!r}')
        if self.denominator != SCALE_DENOMINATOR:
            raise ValueError(f'Scale denominator must be {SCALE_DENOMINATOR}: {self.denominator!r}')
        validate_scale_num(self.numerator)

    @property
    def factor(self) -> float:
        return self.numerator / self.denominator

    @property
    def percent(self) -> int:
        return round((self.numerator * 100) / self.denominator)

    @property
    def label(self) -> str:
        return f'{self.percent}%'

    @property
    def decimal_label(self) -> str:
        return f'{self.factor:.2f}'


@dataclass(frozen=True)
class DisplayMode:
    width: int
    height: int
    refresh: float = 0.0
    preferred: bool = False
    current: bool = False

    @property
    def refresh_mhz(self) -> int:
        return round(self.refresh * 1000.0) if self.refresh > 0 else 0

    def label(self) -> str:
        size = f'{self.width} × {self.height}'
        return f'{size}   {self.refresh:.2f} Hz' if self.refresh > 0 else size

    def mode_arg(self) -> str:
        if self.refresh > 0:
            return f'{self.width}x{self.height}@{self.refresh:.6f}Hz'
        return f'{self.width}x{self.height}'

    def matches(self, other: DisplayMode, tolerance_hz: float = REFRESH_TOLERANCE_HZ) -> bool:
        if self.width != other.width or self.height != other.height:
            return False
        if self.refresh <= 0 and other.refresh <= 0:
            return True
        if self.refresh <= 0 or other.refresh <= 0:
            return False
        return abs(self.refresh - other.refresh) <= tolerance_hz

    def to_dict(self) -> dict:
        return {
            'width': int(self.width),
            'height': int(self.height),
            'refresh': round(float(self.refresh), 6),
        }


@dataclass
class DisplayOutput:
    name: str
    description: str = ''
    make: str | None = None
    model: str | None = None
    serial: str | None = None
    physical_width: int = 0
    physical_height: int = 0
    enabled: bool = True
    modes: list[DisplayMode] = field(default_factory=list)
    current_mode: DisplayMode | None = None
    x: int = 0
    y: int = 0
    scale_num: int = SCALE_DENOMINATOR
    transform: str = 'normal'
    adaptive_sync: bool = False

    @property
    def scale(self) -> float:
        return self.scale_num / SCALE_DENOMINATOR

    @scale.setter
    def scale(self, value: float) -> None:
        self.scale_num = scale_to_numerator(value)

    def clone(self) -> DisplayOutput:
        return replace(self, modes=list(self.modes))

    def identity(self) -> tuple[str, str, str, str, str]:
        return (
            self.name,
            self.make or '',
            self.model or '',
            self.serial or '',
            self.description or '',
        )

    def device_identity(self) -> tuple[str, str, str, str]:
        """Port-independent hardware identity from EDID (falls back to connector when absent)."""
        return _edid_device_identity(self.name, self.make, self.model, self.serial)

    def display_title(self) -> str:
        parts = [p.strip() for p in (self.make, self.model) if p and p.strip()]
        if parts:
            title = ' '.join(parts)
            # Avoid duplicating make when model already starts with make.
            if self.make and self.model and self.model.strip().lower().startswith(self.make.strip().lower()):
                title = self.model.strip()
            return f'{title} ({self.name})'
        return self.name

    def settings_name(self) -> str:
        if is_internal_connector(self.name):
            return 'Built-in display'
        make, model = (self.make or '').strip(), (self.model or '').strip()
        if make.casefold() == 'lenovo group limited':
            make = 'Lenovo'
            model = model.removeprefix('LEN ')
        if not make or model.casefold().startswith(make.casefold()):
            return model or self.name
        return f'{make} {model}'.strip()

    def short_label(self) -> str:
        if self.model and self.model.strip():
            return self.model.strip()
        return self.name

    def active_mode(self) -> DisplayMode | None:
        if self.current_mode is not None:
            return self.current_mode
        for mode in self.modes:
            if mode.current:
                return mode
        return self.preferred_mode()

    def preferred_mode(self) -> DisplayMode | None:
        for mode in self.modes:
            if mode.preferred:
                return mode
        if self.modes:
            return max(self.modes, key=lambda m: (m.width * m.height, m.refresh))
        return None

    def logical_size(self) -> tuple[int, int]:
        mode = self.active_mode()
        w = mode.width if mode else 1280
        h = mode.height if mode else 720
        return logical_size(w, h, transform=self.transform, scale_num=self.scale_num)


# ---------------------------------------------------------------------------
# Pure validation, parsing, and layout geometry helpers
# ---------------------------------------------------------------------------

def _is_real_int(value) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _is_real_number(value) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(float(value))


def validate_output_name(name: str) -> str:
    if not isinstance(name, str) or not name or len(name) > 128:
        raise ValueError(f'Invalid output name: {name!r}')
    if any(ord(ch) < 33 or ord(ch) == 127 for ch in name):
        raise ValueError(f'Invalid characters in output name: {name!r}')
    return name


def validate_scale_num(scale_num: int) -> int:
    if not _is_real_int(scale_num):
        raise ValueError(f'Invalid scale numerator: {scale_num!r}')
    if scale_num < MIN_SCALE_NUM or scale_num > MAX_SCALE_NUM:
        raise ValueError(
            f'Scale numerator out of range ({MIN_SCALE_NUM}–{MAX_SCALE_NUM}): {scale_num}'
        )
    return int(scale_num)


def scale_to_numerator(scale: float) -> int:
    if not _is_real_number(scale):
        raise ValueError(f'Invalid scale: {scale!r}')
    val = float(scale)
    if val < MIN_SCALE or val > MAX_SCALE:
        raise ValueError(f'Scale out of range ({MIN_SCALE}–{MAX_SCALE}): {val}')
    return validate_scale_num(round(val * SCALE_DENOMINATOR))


def validate_scale(scale: float) -> float:
    return scale_to_numerator(scale) / SCALE_DENOMINATOR


def format_scale(scale: float, *, scale_num: int | None = None) -> str:
    num = validate_scale_num(scale_num) if scale_num is not None else scale_to_numerator(scale)
    if num % SCALE_DENOMINATOR == 0:
        return str(num // SCALE_DENOMINATOR)
    text = f'{num / SCALE_DENOMINATOR:.6f}'.rstrip('0').rstrip('.')
    return text or '1'


def format_scale_percent(scale_num: int) -> str:
    num = validate_scale_num(scale_num)
    return f'{round((num * 100) / SCALE_DENOMINATOR)}%'


def get_valid_scales(
    phys_width: int,
    phys_height: int,
    *,
    min_scale_num: int = DEFAULT_MIN_SCALE_NUM,
    max_scale_num: int = DEFAULT_MAX_SCALE_NUM,
    step: int = SCALE_GRID_STEP,
    min_logical_width: int = MIN_LOGICAL_WIDTH,
    min_logical_height: int = MIN_LOGICAL_HEIGHT,
) -> list[ScaleOption]:
    """Return hardware-aligned N/120 scales yielding exact integer logical resolutions."""
    if not (_is_real_int(phys_width) and _is_real_int(phys_height)):
        return [ScaleOption(SCALE_DENOMINATOR)]
    if phys_width < 1 or phys_height < 1:
        return [ScaleOption(SCALE_DENOMINATOR)]
    if not _is_real_int(step) or step < 1:
        raise ValueError(f'Invalid scale step: {step!r}')

    lo = max(MIN_SCALE_NUM, validate_scale_num(min_scale_num))
    hi = min(MAX_SCALE_NUM, validate_scale_num(max_scale_num))
    min_long = max(int(min_logical_width), int(min_logical_height))
    min_short = min(int(min_logical_width), int(min_logical_height))

    scaled_w = phys_width * SCALE_DENOMINATOR
    scaled_h = phys_height * SCALE_DENOMINATOR
    valid: list[ScaleOption] = []
    for num in range(lo, hi + 1, step):
        if scaled_w % num != 0 or scaled_h % num != 0:
            continue
        lw = scaled_w // num
        lh = scaled_h // num
        if max(lw, lh) < min_long or min(lw, lh) < min_short:
            continue
        valid.append(ScaleOption(num))

    if not valid:
        return [ScaleOption(SCALE_DENOMINATOR)]
    return valid


def valid_scales_for_output(output: DisplayOutput) -> list[ScaleOption]:
    mode = output.active_mode()
    if mode is None:
        return [ScaleOption(SCALE_DENOMINATOR)]
    return get_valid_scales(mode.width, mode.height)


def scale_options_for_output(output: DisplayOutput) -> list[ScaleOption]:
    """Return dynamic valid scales for `output`, keeping its active scale if non-standard."""
    options = valid_scales_for_output(output)
    current_num = validate_scale_num(output.scale_num)
    if all(opt.numerator != current_num for opt in options):
        options = sorted([*options, ScaleOption(current_num)], key=lambda opt: opt.numerator)
    return options


def closest_valid_scale_num(output: DisplayOutput, target_num: int | None = None) -> int:
    """Return `target_num` if valid for `output`'s active mode, else the closest valid numerator."""
    num = validate_scale_num(output.scale_num if target_num is None else target_num)
    options = valid_scales_for_output(output)
    if any(opt.numerator == num for opt in options):
        return num
    return min(options, key=lambda opt: (abs(opt.numerator - num), opt.numerator)).numerator


def transform_label(transform: str) -> str:
    name = validate_transform(transform).replace('-', ' ').capitalize()
    return name + '°' if name[-1].isdigit() else name


def validate_transform(transform: str) -> str:
    if not isinstance(transform, str) or transform not in VALID_TRANSFORMS:
        raise ValueError(f'Unsupported transform: {transform!r}')
    return transform


def validate_coord(value: int) -> int:
    if not _is_real_int(value) or value < MIN_COORD or value > MAX_COORD:
        raise ValueError(f'Coordinate out of range: {value!r}')
    return int(value)


def validate_mode(mode: DisplayMode) -> DisplayMode:
    if not isinstance(mode, DisplayMode):
        raise ValueError('Invalid display mode')
    if not (_is_real_int(mode.width) and _is_real_int(mode.height)):
        raise ValueError(f'Invalid mode dimensions: {mode.width!r}x{mode.height!r}')
    if mode.width < 1 or mode.width > MAX_DIM or mode.height < 1 or mode.height > MAX_DIM:
        raise ValueError(f'Mode dimensions out of range: {mode.width}x{mode.height}')
    if not _is_real_number(mode.refresh) or float(mode.refresh) < 0.0 or float(mode.refresh) > 1000.0:
        raise ValueError(f'Invalid refresh rate: {mode.refresh!r}')
    return mode


def logical_size(
    width: int,
    height: int,
    scale: float = 1.0,
    transform: str = 'normal',
    *,
    scale_num: int | None = None,
) -> tuple[int, int]:
    if transform in ('90', '270', 'flipped-90', 'flipped-270'):
        width, height = height, width
    if scale_num is not None:
        num = validate_scale_num(scale_num)
    elif _is_real_number(scale) and float(scale) > 0:
        try:
            num = scale_to_numerator(scale)
        except ValueError:
            num = max(1, round(float(scale) * SCALE_DENOMINATOR))
    else:
        num = SCALE_DENOMINATOR
    sw = width * SCALE_DENOMINATOR
    sh = height * SCALE_DENOMINATOR
    lw = sw // num if sw % num == 0 else round(sw / num)
    lh = sh // num if sh % num == 0 else round(sh / num)
    return max(1, lw), max(1, lh)


def parse_wlr_randr_json(raw: str) -> list[DisplayOutput]:
    """Parse `wlr-randr --json` output (wlr-randr 0.4.1+)."""
    try:
        payload = json.loads(raw)
    except ValueError as exc:
        print('Displays: wlr-randr output could not be parsed:', exc, flush=True)
        raise DisplayError(UNREADABLE) from exc
    if not isinstance(payload, list):
        print('Displays: unexpected wlr-randr JSON format (expected list)', flush=True)
        raise DisplayError(UNREADABLE)

    outputs: list[DisplayOutput] = []
    seen: set[str] = set()
    for item in payload:
        if not isinstance(item, dict):
            continue
        name = item.get('name')
        try:
            validate_output_name(name)
        except ValueError:
            continue
        if name in seen:
            continue
        seen.add(name)

        phys = item.get('physical_size') or {}
        phys_w = int(phys.get('width', 0)) if _is_real_int(phys.get('width', 0)) else 0
        phys_h = int(phys.get('height', 0)) if _is_real_int(phys.get('height', 0)) else 0

        modes: list[DisplayMode] = []
        current_mode: DisplayMode | None = None
        for m in item.get('modes') or []:
            if not isinstance(m, dict):
                continue
            w = m.get('width')
            h = m.get('height')
            r = m.get('refresh', 0.0)
            if not (_is_real_int(w) and _is_real_int(h) and _is_real_number(r)):
                continue
            if w < 1 or h < 1 or float(r) < 0:
                continue
            dm = DisplayMode(
                width=int(w),
                height=int(h),
                refresh=float(r),
                preferred=bool(m.get('preferred', False)),
                current=bool(m.get('current', False)),
            )
            modes.append(dm)
            if dm.current:
                current_mode = dm

        enabled = bool(item.get('enabled', False))
        # Note: wlr-randr omits position/transform/scale/adaptive_sync when disabled.
        pos = item.get('position') if isinstance(item.get('position'), dict) else {}
        x = int(pos.get('x', 0)) if _is_real_int(pos.get('x', 0)) else 0
        y = int(pos.get('y', 0)) if _is_real_int(pos.get('y', 0)) else 0

        raw_scale = item.get('scale', 1.0)
        try:
            scale_num = scale_to_numerator(raw_scale) if _is_real_number(raw_scale) else SCALE_DENOMINATOR
        except ValueError:
            scale_num = SCALE_DENOMINATOR

        raw_transform = item.get('transform', 'normal')
        transform = raw_transform if raw_transform in VALID_TRANSFORMS else 'normal'

        outputs.append(DisplayOutput(
            name=name,
            description=str(item.get('description') or ''),
            make=str(item['make']) if item.get('make') is not None else None,
            model=str(item['model']) if item.get('model') is not None else None,
            serial=str(item['serial']) if item.get('serial') is not None else None,
            physical_width=max(0, phys_w),
            physical_height=max(0, phys_h),
            enabled=enabled,
            modes=modes,
            current_mode=current_mode,
            x=x,
            y=y,
            scale_num=scale_num,
            transform=transform,
            adaptive_sync=bool(item.get('adaptive_sync', False)),
        ))

    return outputs


def find_matching_mode(output: DisplayOutput, target: DisplayMode | None) -> DisplayMode | None:
    """Return the exact supported mode on `output` matching `target`, or None."""
    if target is None:
        return None
    best: DisplayMode | None = None
    best_diff = float('inf')
    for mode in output.modes:
        if mode.matches(target):
            diff = abs(mode.refresh - target.refresh)
            if diff < best_diff:
                best = mode
                best_diff = diff
    return best


def find_compatible_mode(
    output: DisplayOutput,
    target: DisplayMode | None,
) -> tuple[DisplayMode | None, bool]:
    """Return `(supported_mode, kept_resolution)` for `target` on `output`.

    Prefers an exact `(width, height, refresh)` match, then falls back to the
    best supported refresh rate at the same `(width, height)` (for example when
    a USB-C dock or HDMI cable caps DP bandwidth to 60 Hz), and finally to
    `output.preferred_mode()` if that resolution is unavailable.
    """
    if not output.modes:
        return target, True
    if target is None:
        return output.preferred_mode(), False
    exact = find_matching_mode(output, target)
    if exact is not None:
        return exact, True
    same_res = [m for m in output.modes if m.width == target.width and m.height == target.height]
    if same_res:
        if target.refresh > 0:
            not_above = [m for m in same_res if m.refresh <= target.refresh + REFRESH_TOLERANCE_HZ]
            pool = not_above if not_above else same_res
            chosen = min(
                pool,
                key=lambda m: (abs(target.refresh - m.refresh), not m.preferred, -m.refresh),
            )
        else:
            chosen = min(same_res, key=lambda m: (not m.preferred, -m.refresh))
        return chosen, True
    return output.preferred_mode(), False


def validate_configuration(
    desired: list[DisplayOutput],
    live: list[DisplayOutput] | None = None,
    *,
    require_supported_modes: bool = True,
) -> list[DisplayOutput]:
    """Validate a desired display configuration before applying or persisting.

    Enforces:
      - At least one connected output remains enabled (never turn off all outputs).
      - All outputs exist in `live` (when provided).
      - All numeric/enum parameters are strictly valid.
      - When `require_supported_modes` is True and a live output advertises modes,
        every enabled output's mode must match a supported mode on that live output.
    """
    if not desired:
        raise DisplayError('No displays available to configure.')

    live_by_name = {out.name: out for out in live} if live is not None else None
    seen: set[str] = set()
    enabled_count = 0
    validated: list[DisplayOutput] = []

    for out in desired:
        name = validate_output_name(out.name)
        if name in seen:
            raise DisplayError(f'Duplicate display entry: {name}')
        seen.add(name)

        live_out = None
        if live_by_name is not None:
            if name not in live_by_name:
                raise DisplayError(f'Display is no longer connected: {name}')
            live_out = live_by_name[name]

        if not out.enabled:
            validated.append(out.clone())
            continue

        enabled_count += 1
        scale_num = validate_scale_num(out.scale_num)
        transform = validate_transform(out.transform)
        x = validate_coord(out.x)
        y = validate_coord(out.y)

        mode = out.active_mode()
        if mode is not None:
            validate_mode(mode)
            if require_supported_modes and live_out is not None and live_out.modes:
                matched = find_matching_mode(live_out, mode)
                if matched is None:
                    raise DisplayError(
                        f'Mode {mode.width}×{mode.height}@{mode.refresh:.2f}Hz is not supported on {name}.'
                    )
                mode = matched
        elif live_out is not None and live_out.modes:
            mode = live_out.preferred_mode()

        cloned = out.clone()
        cloned.scale_num = scale_num
        cloned.transform = transform
        cloned.x = x
        cloned.y = y
        cloned.current_mode = mode
        validated.append(cloned)

    if enabled_count < 1:
        raise DisplayError('At least one display must remain enabled.')

    return validated


def build_wlr_randr_args(
    desired: list[DisplayOutput],
    live: list[DisplayOutput] | None = None,
    *,
    dryrun: bool = False,
    include_modes: bool = True,
    require_supported_modes: bool = True,
) -> list[str]:
    """Build a safe, shell-free `wlr-randr` argv list using `--flag=value` syntax."""
    validated = validate_configuration(
        desired,
        live,
        require_supported_modes=require_supported_modes,
    )
    live_by_name = {o.name: o for o in live} if live is not None else {}

    argv = ['wlr-randr']
    if dryrun:
        argv.append('--dryrun')

    for out in validated:
        argv.append(f'--output={out.name}')
        if not out.enabled:
            argv.append('--off')
            continue

        argv.append('--on')
        if include_modes and out.current_mode is not None:
            live_out = live_by_name.get(out.name)
            # Headless outputs report modes=[] when currently disabled; omitting
            # --mode lets labwc bring them back up without an "unknown mode" error.
            if live_out is None or live_out.modes:
                argv.append(f'--mode={out.current_mode.mode_arg()}')
        argv.append(f'--pos={out.x},{out.y}')
        argv.append(f'--scale={format_scale(out.scale, scale_num=out.scale_num)}')
        argv.append(f'--transform={out.transform}')

    return argv


def outputs_equivalent(a: list[DisplayOutput], b: list[DisplayOutput]) -> bool:
    """Return True if two display lists represent the same applied configuration."""
    if len(a) != len(b):
        return False
    map_a = {o.name: o for o in a}
    map_b = {o.name: o for o in b}
    if set(map_a) != set(map_b):
        return False
    for name, oa in map_a.items():
        ob = map_b[name]
        if oa.enabled != ob.enabled:
            return False
        if not oa.enabled:
            continue
        if oa.x != ob.x or oa.y != ob.y:
            return False
        if oa.scale_num != ob.scale_num:
            return False
        if oa.transform != ob.transform:
            return False
        ma, mb = oa.active_mode(), ob.active_mode()
        if ma is None and mb is None:
            continue
        # A compositor can advertise 59.951 and 60 Hz as separate choices.
        # The tolerance for finding a compatible saved mode would conflate them.
        if ma is None or mb is None or not ma.matches(mb) or ma.refresh_mhz != mb.refresh_mhz:
            return False
    return True


_INTERNAL_CONNECTOR_HEADS = ('edp', 'lvds', 'dsi')


def is_internal_connector(name: str | None) -> bool:
    """Return True when `name` denotes a built-in laptop/tablet panel connector."""
    if not isinstance(name, str) or not name:
        return False
    head = name.strip().lower().split('-', 1)[0]
    return head in _INTERNAL_CONNECTOR_HEADS


def _natural_connector_key(name: str | None) -> tuple:
    """Natural sort key for connector names (e.g. DP-2 < DP-10)."""
    text = (name or '').strip()
    if not text:
        return ()
    parts: list[tuple[int, int | str]] = []
    buf = ''
    is_num: bool | None = None
    for ch in text:
        cur_num = ch.isdigit()
        if is_num is not None and cur_num != is_num:
            parts.append((0, int(buf)) if is_num else (1, buf))
            buf = ''
        buf += ch
        is_num = cur_num
    if buf:
        parts.append((0, int(buf)) if is_num else (1, buf))
    return tuple(parts)


def _edid_device_identity(
    name: str | None,
    make: str | None,
    model: str | None,
    serial: str | None,
) -> tuple[str, str, str, str]:
    mk = (make or '').strip()
    md = (model or '').strip()
    sr = (serial or '').strip()
    if mk or md or sr:
        kind = 'internal' if is_internal_connector(name) else 'external'
        return (kind, mk, md, sr)
    return ('connector', (name or '').strip(), '', '')


def _hash_identity(payload_obj) -> str:
    payload = json.dumps(payload_obj, separators=(',', ':'), ensure_ascii=True).encode('utf-8')
    return hashlib.sha256(payload).hexdigest()[:24]


def device_key(output: DisplayOutput) -> str:
    """Stable port-independent hash key identifying a single physical display."""
    return _hash_identity(output.device_identity())


def hardware_signature(outputs: list[DisplayOutput]) -> tuple[tuple[str, str, str, str, str], ...]:
    """Deterministic connector + EDID tuple of currently connected monitors."""
    return tuple(sorted(o.identity() for o in outputs))


def topology_signature(outputs: list[DisplayOutput]) -> tuple[tuple[str, str, str, str], ...]:
    """Port-independent sorted device-identity tuple for the connected monitor set."""
    return tuple(sorted(o.device_identity() for o in outputs))


def _legacy_profile_key(outputs: list[DisplayOutput]) -> str:
    return _hash_identity(hardware_signature(outputs))


def profile_key(outputs: list[DisplayOutput]) -> str:
    """Stable port-independent hash key identifying the connected monitor set."""
    return _hash_identity(topology_signature(outputs))


# ---------------------------------------------------------------------------
# Multi-monitor arrangement geometry
# ---------------------------------------------------------------------------

def normalize_positions(outputs: list[DisplayOutput]) -> None:
    """Shift enabled outputs in-place so their bounding box starts at (0, 0)."""
    enabled = [o for o in outputs if o.enabled]
    if not enabled:
        return
    min_x = min(o.x for o in enabled)
    min_y = min(o.y for o in enabled)
    if min_x != 0 or min_y != 0:
        for o in enabled:
            o.x -= min_x
            o.y -= min_y


def _rects_overlap(ax: int, ay: int, aw: int, ah: int, bx: int, by: int, bw: int, bh: int) -> bool:
    return ax < bx + bw and ax + aw > bx and ay < by + bh and ay + ah > by


def _rects_touch(ax: int, ay: int, aw: int, ah: int, bx: int, by: int, bw: int, bh: int) -> bool:
    horiz_touch = (ax + aw == bx or bx + bw == ax) and (min(ay + ah, by + bh) > max(ay, by))
    vert_touch = (ay + ah == by or by + bh == ay) and (min(ax + aw, bx + bw) > max(ax, bx))
    return horiz_touch or vert_touch


def snap_monitor_position(
    target_name: str,
    cand_x: int,
    cand_y: int,
    outputs: list[DisplayOutput],
    threshold: int = 48,
) -> tuple[int, int]:
    """Magnetically snap a dragged monitor's edges to nearby monitors."""
    target = next((o for o in outputs if o.name == target_name and o.enabled), None)
    if target is None:
        return cand_x, cand_y
    tw, th = target.logical_size()
    others = [o for o in outputs if o.enabled and o.name != target_name]
    if not others:
        return 0, 0

    best_x, best_dx = cand_x, threshold + 1
    best_y, best_dy = cand_y, threshold + 1

    for o in others:
        ow, oh = o.logical_size()
        x_snaps = (
            o.x + ow,          # flush right of o
            o.x - tw,          # flush left of o
            o.x,               # left-aligned
            o.x + ow - tw,     # right-aligned
            o.x + (ow - tw) // 2,  # center-aligned
        )
        for sx in x_snaps:
            d = abs(cand_x - sx)
            if d < best_dx:
                best_dx = d
                best_x = sx

        y_snaps = (
            o.y + oh,          # flush below o
            o.y - th,          # flush above o
            o.y,               # top-aligned
            o.y + oh - th,     # bottom-aligned
            o.y + (oh - th) // 2,  # middle-aligned
        )
        for sy in y_snaps:
            d = abs(cand_y - sy)
            if d < best_dy:
                best_dy = d
                best_y = sy

    return int(best_x), int(best_y)


def place_monitor_adjacent(
    target_name: str,
    cand_x: int,
    cand_y: int,
    outputs: list[DisplayOutput],
) -> None:
    """Place `target_name` at the closest non-overlapping, edge-touching position."""
    target = next((o for o in outputs if o.name == target_name and o.enabled), None)
    if target is None:
        return
    others = [o for o in outputs if o.enabled and o.name != target_name]
    if not others:
        target.x, target.y = 0, 0
        return

    tw, th = target.logical_size()
    other_rects = [(o.x, o.y, *o.logical_size()) for o in others]

    def valid(x: int, y: int) -> bool:
        return not any(_rects_overlap(x, y, tw, th, ox, oy, ow, oh) for ox, oy, ow, oh in other_rects)

    candidates: list[tuple[int, int]] = []
    for ox, oy, ow, oh in other_rects:
        min_v_overlap = min(64, th, oh)
        min_h_overlap = min(64, tw, ow)
        clamped_y = max(oy - th + min_v_overlap, min(cand_y, oy + oh - min_v_overlap))
        clamped_x = max(ox - tw + min_h_overlap, min(cand_x, ox + ow - min_h_overlap))
        # Flush right, left, below, above (plus aligned variants)
        for y in (clamped_y, oy, oy + oh - th, oy + (oh - th) // 2):
            candidates.append((ox + ow, y))
            candidates.append((ox - tw, y))
        for x in (clamped_x, ox, ox + ow - tw, ox + (ow - tw) // 2):
            candidates.append((x, oy + oh))
            candidates.append((x, oy - th))

    valid_cands = [c for c in candidates if valid(c[0], c[1])]
    if valid_cands:
        best = min(valid_cands, key=lambda c: (c[0] - cand_x) ** 2 + (c[1] - cand_y) ** 2)
        target.x, target.y = int(best[0]), int(best[1])
    else:
        max_right = max(ox + ow for ox, oy, ow, oh in other_rects)
        target.x, target.y = int(max_right), 0

    normalize_positions(outputs)


def repack_monitors(outputs: list[DisplayOutput], anchor_name: str | None = None) -> None:
    """Ensure all enabled monitors are non-overlapping and contiguous, preserving layout."""
    enabled = [o for o in outputs if o.enabled]
    if not enabled:
        return
    if len(enabled) == 1:
        enabled[0].x = 0
        enabled[0].y = 0
        return

    # Sort so anchor is placed first, followed by monitors closest to it in current order.
    ordered = sorted(enabled, key=lambda o: (0 if o.name == anchor_name else 1, o.x, o.y, o.name))
    placed: list[DisplayOutput] = [ordered.pop(0)]
    while ordered:
        # Grow the connected group first. A valid L or T layout can look
        # disconnected in coordinate order when its bridge sorts last.
        mon = next((o for o in ordered if any(
            _rects_touch(o.x, o.y, *o.logical_size(), p.x, p.y, *p.logical_size())
            for p in placed)), ordered[0])
        ordered.remove(mon)
        mw, mh = mon.logical_size()
        # Check if already valid & touching the placed set.
        overlaps = any(
            _rects_overlap(mon.x, mon.y, mw, mh, p.x, p.y, *p.logical_size())
            for p in placed
        )
        touches = any(
            _rects_touch(mon.x, mon.y, mw, mh, p.x, p.y, *p.logical_size())
            for p in placed
        )
        if not overlaps and touches:
            placed.append(mon)
            continue
        subset = [*placed, mon]
        place_monitor_adjacent(mon.name, mon.x, mon.y, subset)
        placed.append(mon)

    normalize_positions(outputs)


def move_monitor_direction(target_name: str, direction: str, outputs: list[DisplayOutput]) -> None:
    """Arrange `target_name` to the left/right/above/below the other enabled monitors."""
    target = next((o for o in outputs if o.name == target_name and o.enabled), None)
    others = [o for o in outputs if o.enabled and o.name != target_name]
    if target is None or not others:
        return

    tw, th = target.logical_size()
    min_x = min(o.x for o in others)
    min_y = min(o.y for o in others)
    max_x = max(o.x + o.logical_size()[0] for o in others)
    max_y = max(o.y + o.logical_size()[1] for o in others)

    if direction == 'left':
        target.x = min_x - tw
        target.y = min_y
    elif direction == 'right':
        target.x = max_x
        target.y = min_y
    elif direction == 'above':
        target.x = min_x
        target.y = min_y - th
    elif direction == 'below':
        target.x = min_x
        target.y = max_y
    else:
        raise ValueError(f'Unknown direction: {direction!r}')

    place_monitor_adjacent(target_name, target.x, target.y, outputs)


def default_layout(live: list[DisplayOutput]) -> list[DisplayOutput] | None:
    """Return `live` with each dense screen at its default size, or None when none changes.

    For screens nobody has chosen a size for. A screen already away from 1× is
    left alone, as at the sign-in screen.
    """
    desired = [o.clone() for o in live]
    changed = False
    for out in desired:
        mode = out.current_mode
        if not out.enabled or mode is None or out.scale_num != SCALE_DENOMINATOR:
            continue
        scale = display_default.default_scale(mode.width, mode.height, out.physical_width)
        if scale != 1:
            out.scale_num = scale * SCALE_DENOMINATOR
            changed = True
    if not changed:
        return None
    # A larger scale makes a screen narrower in the layout. Close the gap it leaves.
    anchor = min((o for o in desired if o.enabled),
                 key=lambda o: (o.x, o.y, _natural_connector_key(o.name)))
    repack_monitors(desired, anchor_name=anchor.name)
    try:
        return validate_configuration(desired, live, require_supported_modes=True)
    except DisplayError:
        return None


# ---------------------------------------------------------------------------
# Backend: wlr-randr execution
# ---------------------------------------------------------------------------

class WlrRandrBackend:
    """Safe wrapper around `wlr-randr` (no shell invocation)."""

    def __init__(self, binary: str | None = None, timeout: float = 5.0):
        self._binary = binary
        self.timeout = timeout

    def executable(self) -> str | None:
        if self._binary:
            return self._binary
        return shutil.which('wlr-randr')

    def is_available(self) -> bool:
        return self.executable() is not None

    def _run(self, argv: list[str]) -> subprocess.CompletedProcess:
        exe = self.executable()
        if not exe:
            raise DisplayError("Displays can't be changed here. Install wlr-randr from Store.")
        cmd = [exe, *argv[1:]] if argv and argv[0] in ('wlr-randr', exe) else [exe, *argv]
        env = dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')
        try:
            proc = subprocess.run(
                cmd,
                shell=False,
                capture_output=True,
                text=True,
                errors='replace',
                timeout=self.timeout,
                env=env,
            )
        except OSError as exc:
            print('Displays: wlr-randr could not be run:', exc, flush=True)
            raise DisplayError(UNREADABLE) from exc
        except subprocess.TimeoutExpired as exc:
            print('Displays: wlr-randr timed out', flush=True)
            raise DisplayError('The displays took too long to answer. Try again.') from exc
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout or f'exit code {proc.returncode}').strip()
            print('Displays: wlr-randr failed:', detail, flush=True)
            raise DisplayError("The displays didn't accept that. Try again, or choose another setting.")
        return proc

    def query(self) -> list[DisplayOutput]:
        proc = self._run(['wlr-randr', '--json'])
        return parse_wlr_randr_json(proc.stdout)

    def build_apply_argv(
        self,
        desired: list[DisplayOutput],
        live: list[DisplayOutput] | None = None,
        *,
        dryrun: bool = False,
        include_modes: bool = True,
        require_supported_modes: bool = True,
    ) -> list[str]:
        exe = self.executable() or 'wlr-randr'
        args = build_wlr_randr_args(
            desired,
            live,
            dryrun=dryrun,
            include_modes=include_modes,
            require_supported_modes=require_supported_modes,
        )
        return [exe, *args[1:]]

    def dryrun(
        self,
        desired: list[DisplayOutput],
        live: list[DisplayOutput] | None = None,
    ) -> None:
        argv = self.build_apply_argv(desired, live, dryrun=True)
        self._run(argv)

    def apply(
        self,
        desired: list[DisplayOutput],
        live: list[DisplayOutput] | None = None,
        *,
        include_modes: bool = True,
        require_supported_modes: bool = True,
    ) -> None:
        argv = self.build_apply_argv(
            desired,
            live,
            dryrun=False,
            include_modes=include_modes,
            require_supported_modes=require_supported_modes,
        )
        self._run(argv)
        # labwc can auto-place a head mid-transaction, leaving a gap after
        # swapping three displays despite a successful wlr-randr exit status.
        positions = {o.name: (o.x, o.y) for o in desired if o.enabled}
        if len(positions) > 1:
            for attempt in range(2):
                current = {o.name: o for o in self.query()}
                if any(name not in current for name in positions):
                    raise DisplayError('A display was disconnected during the layout change.')
                if all(current[name].enabled and (current[name].x, current[name].y) == pos
                       for name, pos in positions.items()):
                    return
                if attempt == 0:
                    self._run(argv)
            raise DisplayError("The displays couldn't be put back where they were.")


# ---------------------------------------------------------------------------
# Independent rollback watchdog
# ---------------------------------------------------------------------------

class RollbackWatchdog:
    """Detached child process that restores displays on timeout or parent crash."""

    def __init__(self, python_executable: str | None = None):
        self.python_executable = python_executable or sys.executable
        self._proc: subprocess.Popen | None = None
        self._wfd: int | None = None
        self._lock = threading.Lock()

    def arm(
        self,
        argv: list[str],
        timeout: float,
        fallback_argv: list[str] | None = None,
    ) -> None:
        """Spawn and arm an independent rollback watchdog."""
        self.disarm()
        r_fd, w_fd = os.pipe()
        os.set_inheritable(r_fd, True)
        os.set_inheritable(w_fd, False)
        try:
            proc = subprocess.Popen(
                [self.python_executable, '-c', _WATCHDOG_SCRIPT, str(r_fd)],
                shell=False,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                pass_fds=(r_fd,),
                close_fds=True,
                start_new_session=True,
            )
        except Exception:
            os.close(r_fd)
            os.close(w_fd)
            raise
        os.close(r_fd)

        payload = json.dumps({
            'cmd': 'arm',
            'timeout': float(timeout),
            'argv': list(argv),
            'fallback_argv': list(fallback_argv) if fallback_argv else None,
        }) + '\n'

        with self._lock:
            self._proc = proc
            self._wfd = w_fd
            self._write_locked(payload.encode('utf-8'))

    def set_deadline(self, deadline: float) -> None:
        with self._lock:
            self._write_locked((json.dumps({'cmd': 'deadline', 'at': deadline}) + '\n').encode())

    def _write_locked(self, data: bytes) -> None:
        if self._wfd is None:
            return
        try:
            view = memoryview(data)
            written = 0
            while written < len(data):
                n = os.write(self._wfd, view[written:])
                if n <= 0:
                    break
                written += n
        except OSError:
            pass

    def _close_locked(self) -> subprocess.Popen | None:
        if self._wfd is not None:
            try:
                os.close(self._wfd)
            except OSError:
                pass
            self._wfd = None
        proc = self._proc
        self._proc = None
        return proc

    def disarm(self, wait_timeout: float = 2.0) -> None:
        """Confirm display settings so the watchdog exits without rolling back."""
        with self._lock:
            if self._proc is None and self._wfd is None:
                return
            self._write_locked(b'{"cmd":"confirm"}\n')
            proc = self._close_locked()
        if proc is not None:
            try:
                proc.wait(timeout=wait_timeout)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=1.0)

    def trigger_rollback(self, wait_timeout: float = 12.0) -> int | None:
        """Instruct the watchdog to immediately execute rollback and wait."""
        with self._lock:
            if self._proc is None:
                self._close_locked()
                return None
            self._write_locked(b'{"cmd":"rollback"}\n')
            proc = self._close_locked()
        try:
            return proc.wait(timeout=wait_timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=1.0)
            return -1

    @property
    def active(self) -> bool:
        with self._lock:
            return self._proc is not None and self._proc.poll() is None


# ---------------------------------------------------------------------------
# Persistence store (personal sessions only)
# ---------------------------------------------------------------------------

def default_config_path() -> Path:
    base = os.environ.get('XDG_CONFIG_HOME')
    root = Path(base) if base else (Path.home() / '.config')
    return root / 'lumenstep-displays.json'


def _entry_device_identity(entry: dict) -> tuple[str, str, str, str] | None:
    if not isinstance(entry, dict):
        return None
    raw_id = entry.get('device_identity')
    if (
        isinstance(raw_id, list)
        and len(raw_id) == 4
        and all(isinstance(part, str) for part in raw_id)
        and raw_id[0] in ('internal', 'external', 'connector')
    ):
        return (raw_id[0], raw_id[1], raw_id[2], raw_id[3])
    name = entry.get('name')
    make = entry.get('make')
    model = entry.get('model')
    serial = entry.get('serial')
    if not any(isinstance(v, str) and v.strip() for v in (name, make, model, serial)):
        return None
    return _edid_device_identity(
        name if isinstance(name, str) else '',
        make if isinstance(make, str) else None,
        model if isinstance(model, str) else None,
        serial if isinstance(serial, str) else None,
    )


def _parse_saved_mode(raw_mode) -> DisplayMode | None:
    if raw_mode is None:
        return None
    if not isinstance(raw_mode, dict):
        raise ValueError('Invalid saved mode')
    w = raw_mode.get('width')
    h = raw_mode.get('height')
    r = raw_mode.get('refresh', 0.0)
    if not (_is_real_int(w) and _is_real_int(h) and _is_real_number(r)):
        raise ValueError('Invalid saved mode fields')
    return validate_mode(DisplayMode(int(w), int(h), float(r)))


def _parse_saved_scale_num(entry: dict) -> int:
    if 'scale_num' in entry:
        return validate_scale_num(entry.get('scale_num'))
    return scale_to_numerator(entry.get('scale'))


def _pair_entries_to_live(
    monitors: list[dict],
    live: list[DisplayOutput],
) -> list[tuple[dict, DisplayOutput]] | None:
    """Bijectively pair saved monitor dicts to `live` outputs by EDID device identity.

    Matches across DP-MST / USB-C dock connector renumbering (e.g. DP-5 -> DP-6)
    while using exact connector names and natural connector ordering as deterministic
    tiebreakers when multiple identical serial-less monitors are attached simultaneously.
    """
    if len(monitors) != len(live):
        return None
    saved_groups: dict[tuple[str, str, str, str], list[dict]] = {}
    for entry in monitors:
        dev_id = _entry_device_identity(entry)
        if dev_id is None:
            return None
        saved_groups.setdefault(dev_id, []).append(entry)

    live_groups: dict[tuple[str, str, str, str], list[DisplayOutput]] = {}
    for hw in live:
        live_groups.setdefault(hw.device_identity(), []).append(hw)

    if set(saved_groups) != set(live_groups):
        return None

    paired_by_live_name: dict[str, tuple[dict, DisplayOutput]] = {}
    for dev_id, entries in saved_groups.items():
        hws = live_groups[dev_id]
        if len(entries) != len(hws):
            return None
        if len(entries) == 1:
            paired_by_live_name[hws[0].name] = (entries[0], hws[0])
            continue
        remaining_entries = list(entries)
        remaining_hws = list(hws)
        hw_by_name = {h.name: h for h in remaining_hws}
        matched_entries: list[dict] = []
        for entry in remaining_entries:
            ename = entry.get('name')
            if isinstance(ename, str) and ename in hw_by_name:
                hw = hw_by_name.pop(ename)
                paired_by_live_name[hw.name] = (entry, hw)
                remaining_hws.remove(hw)
                matched_entries.append(entry)
        for entry in matched_entries:
            remaining_entries.remove(entry)
        remaining_entries.sort(key=lambda e: _natural_connector_key(
            e.get('name') if isinstance(e.get('name'), str) else '',
        ))
        remaining_hws.sort(key=lambda h: _natural_connector_key(h.name))
        for entry, hw in zip(remaining_entries, remaining_hws):
            paired_by_live_name[hw.name] = (entry, hw)

    if len(paired_by_live_name) != len(live):
        return None
    return [paired_by_live_name[hw.name] for hw in live]


class DisplayConfigStore:
    """Stores confirmed display topologies and per-device preferences by EDID identity."""

    def __init__(self, path: Path | str | None = None):
        self.path = Path(path) if path is not None else default_config_path()

    def load_raw(self) -> dict:
        empty = {'version': CONFIG_VERSION, 'profiles': {}, 'devices': {}}
        try:
            text = self.path.read_text(encoding='utf-8')
            data = json.loads(text)
        except (OSError, ValueError):
            return empty
        if not isinstance(data, dict) or data.get('version') != CONFIG_VERSION:
            return empty
        profiles = data.get('profiles')
        if not isinstance(profiles, dict):
            return empty
        devices = data.get('devices')
        clean_devices = dict(devices) if isinstance(devices, dict) else {}
        return {
            'version': CONFIG_VERSION,
            'profiles': dict(profiles),
            'devices': clean_devices,
        }

    def save_confirmed(
        self,
        confirmed: list[DisplayOutput],
        live: list[DisplayOutput],
    ) -> str:
        """Persist confirmed topology arrangement and per-device settings atomically."""
        validated = validate_configuration(confirmed, live, require_supported_modes=True)
        # Ensure we store the live hardware identity fields alongside confirmed settings.
        live_by_name = {o.name: o for o in live}
        if set(live_by_name) != {o.name for o in validated}:
            raise DisplayError('Confirmed configuration does not match connected displays.')

        data = self.load_raw()
        entries = []
        for out in sorted(validated, key=lambda o: o.name):
            hw = live_by_name[out.name]
            dev_id = hw.device_identity()
            dev_hash = _hash_identity(dev_id)
            mode = out.active_mode()
            entry = {
                'name': hw.name,
                'make': hw.make,
                'model': hw.model,
                'serial': hw.serial,
                'description': hw.description,
                'device_id': dev_hash,
                'device_identity': list(dev_id),
                'enabled': bool(out.enabled),
                'position': {'x': int(out.x), 'y': int(out.y)},
                'scale': out.scale,
                'scale_num': validate_scale_num(out.scale_num),
                'transform': validate_transform(out.transform),
                'mode': mode.to_dict() if (out.enabled and mode is not None) else None,
            }
            entries.append(entry)
            # Only update per-device preferences from enabled outputs so disabling
            # a panel in clamshell/docked mode never overwrites its standalone scale.
            if out.enabled:
                data['devices'][dev_hash] = {
                    'device_identity': list(dev_id),
                    'make': hw.make,
                    'model': hw.model,
                    'serial': hw.serial,
                    'scale': out.scale,
                    'scale_num': validate_scale_num(out.scale_num),
                    'transform': validate_transform(out.transform),
                    'mode': mode.to_dict() if mode is not None else None,
                }

        key = profile_key(live)
        legacy_key = _legacy_profile_key(live)
        if legacy_key != key:
            data['profiles'].pop(legacy_key, None)
        data['profiles'][key] = {
            'monitors': entries,
        }
        self._write_atomic(data)
        return key

    def _write_atomic(self, data: dict) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        encoded = (json.dumps(data, indent=2, sort_keys=True) + '\n').encode('utf-8')
        fd, tmp_name = tempfile.mkstemp(
            prefix='.lumenstep-displays-',
            suffix='.tmp',
            dir=str(self.path.parent),
        )
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, 'wb') as fh:
                fh.write(encoded)
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp_name, self.path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise

    @staticmethod
    def _candidate_profiles(profiles: dict, live: list[DisplayOutput]) -> list[dict]:
        candidates: list[dict] = []
        seen_ids: set[int] = set()
        for k in (profile_key(live), _legacy_profile_key(live)):
            prof = profiles.get(k)
            if isinstance(prof, dict) and id(prof) not in seen_ids:
                seen_ids.add(id(prof))
                candidates.append(prof)
        target_sig = topology_signature(live)
        for prof in profiles.values():
            if not isinstance(prof, dict) or id(prof) in seen_ids:
                continue
            mons = prof.get('monitors')
            if not isinstance(mons, list) or len(mons) != len(live):
                continue
            entry_ids = [_entry_device_identity(m) for m in mons]
            if any(eid is None for eid in entry_ids):
                continue
            if tuple(sorted(entry_ids)) == target_sig:
                seen_ids.add(id(prof))
                candidates.append(prof)
        return candidates

    @staticmethod
    def _apply_saved_output_fields(
        hw: DisplayOutput,
        entry: dict,
        *,
        include_position: bool,
    ) -> tuple[DisplayOutput, bool] | None:
        out = hw.clone()
        if include_position:
            enabled = entry.get('enabled')
            if not isinstance(enabled, bool):
                return None
            out.enabled = enabled
            if not enabled:
                return out, True
            pos = entry.get('position')
            if not isinstance(pos, dict):
                return None
            try:
                out.x = validate_coord(pos.get('x'))
                out.y = validate_coord(pos.get('y'))
            except ValueError:
                return None
        try:
            saved_scale_num = _parse_saved_scale_num(entry)
            out.transform = validate_transform(entry.get('transform', 'normal'))
            target_mode = _parse_saved_mode(entry.get('mode'))
        except ValueError:
            return None

        matched_mode, kept_resolution = find_compatible_mode(hw, target_mode)
        if hw.modes and matched_mode is None:
            return None
        out.current_mode = matched_mode
        out.scale_num = saved_scale_num
        if not kept_resolution and target_mode is not None:
            out.scale_num = closest_valid_scale_num(out, saved_scale_num)
        elif hw.modes:
            lw, lh = out.logical_size()
            if max(lw, lh) < MIN_LOGICAL_WIDTH or min(lw, lh) < MIN_LOGICAL_HEIGHT:
                out.scale_num = closest_valid_scale_num(out, saved_scale_num)
        return out, kept_resolution

    def _match_profile_for_live(
        self,
        data: dict,
        live: list[DisplayOutput],
        *,
        candidates: list[dict] | None = None,
    ) -> list[DisplayOutput] | None:
        pool = candidates if candidates is not None else self._candidate_profiles(data['profiles'], live)
        for profile in pool:
            monitors = profile.get('monitors')
            if not isinstance(monitors, list):
                continue
            pairs = _pair_entries_to_live(monitors, live)
            if pairs is None:
                continue
            desired: list[DisplayOutput] = []
            needs_repack = False
            ok = True
            for entry, hw in pairs:
                parsed = self._apply_saved_output_fields(hw, entry, include_position=True)
                if parsed is None:
                    ok = False
                    break
                out, kept_res = parsed
                if out.enabled and not kept_res and entry.get('mode') is not None:
                    needs_repack = True
                desired.append(out)
            if not ok or len(desired) != len(live):
                continue
            enabled = [o for o in desired if o.enabled]
            if not enabled:
                continue
            has_overlap = any(
                _rects_overlap(a.x, a.y, *a.logical_size(), b.x, b.y, *b.logical_size())
                for i, a in enumerate(enabled)
                for b in enabled[:i]
            )
            if needs_repack or has_overlap:
                repack_monitors(desired)
            try:
                return validate_configuration(desired, live, require_supported_modes=True)
            except DisplayError:
                continue
        return None

    @staticmethod
    def _known_devices_map(data: dict) -> dict[tuple[str, str, str, str], dict]:
        known: dict[tuple[str, str, str, str], dict] = {}
        # Backfill from legacy v1 profiles so pre-existing configs provide
        # per-device scaling/mode fallback immediately before the next save.
        for prof in data['profiles'].values():
            if not isinstance(prof, dict):
                continue
            mons = prof.get('monitors')
            if not isinstance(mons, list):
                continue
            for entry in mons:
                if not isinstance(entry, dict) or not entry.get('enabled'):
                    continue
                dev_id = _entry_device_identity(entry)
                if dev_id is not None:
                    known[dev_id] = entry
        for entry in data['devices'].values():
            dev_id = _entry_device_identity(entry)
            if dev_id is not None:
                known[dev_id] = entry
        return known

    @staticmethod
    def _seed_subset_positions(data: dict, desired: list[DisplayOutput]) -> None:
        """Preserve saved relative ordering when `desired` is a superset of a saved layout."""
        enabled = [o for o in desired if o.enabled]
        if len(enabled) < 2:
            return
        live_by_dev: dict[tuple[str, str, str, str], list[DisplayOutput]] = {}
        for out in enabled:
            live_by_dev.setdefault(out.device_identity(), []).append(out)

        best_pairs: list[tuple[dict, DisplayOutput]] = []
        best_rank = (0, 0)
        for prof in data['profiles'].values():
            if not isinstance(prof, dict):
                continue
            mons = prof.get('monitors')
            if not isinstance(mons, list):
                continue
            enabled_entries = [m for m in mons if isinstance(m, dict) and m.get('enabled') is True]
            if len(enabled_entries) < 2 or len(enabled_entries) >= len(enabled):
                continue
            grouped: dict[tuple[str, str, str, str], list[dict]] = {}
            valid_entries = True
            for entry in enabled_entries:
                dev_id = _entry_device_identity(entry)
                pos = entry.get('position')
                if dev_id is None or dev_id not in live_by_dev or not isinstance(pos, dict):
                    valid_entries = False
                    break
                try:
                    validate_coord(pos.get('x'))
                    validate_coord(pos.get('y'))
                except ValueError:
                    valid_entries = False
                    break
                grouped.setdefault(dev_id, []).append(entry)
            if not valid_entries or any(len(ents) > len(live_by_dev[d]) for d, ents in grouped.items()):
                continue
            candidate_pairs: list[tuple[dict, DisplayOutput]] = []
            for dev_id, ents in grouped.items():
                cands = sorted(live_by_dev[dev_id], key=lambda h: _natural_connector_key(h.name))
                ents_sorted = sorted(
                    ents,
                    key=lambda e: _natural_connector_key(
                        e.get('name') if isinstance(e.get('name'), str) else '',
                    ),
                )
                for entry, out in zip(ents_sorted, cands):
                    candidate_pairs.append((entry, out))
            rank = (len(candidate_pairs), -len(mons))
            if rank > best_rank:
                best_rank = rank
                best_pairs = candidate_pairs

        if not best_pairs:
            return

        seeded_names: set[str] = set()
        for entry, out in best_pairs:
            pos = entry['position']
            out.x = int(pos['x'])
            out.y = int(pos['y'])
            seeded_names.add(out.name)

        seeded = [o for o in enabled if o.name in seeded_names]
        max_right = max(o.x + o.logical_size()[0] for o in seeded)
        min_y = min(o.y for o in seeded)
        cursor_x = max_right
        for out in sorted(
            (o for o in enabled if o.name not in seeded_names),
            key=lambda o: (o.x, o.y, _natural_connector_key(o.name)),
        ):
            out.x = cursor_x
            out.y = min_y
            cursor_x += out.logical_size()[0]

    def _match_devices_for_live(self, data: dict, live: list[DisplayOutput]) -> list[DisplayOutput] | None:
        known = self._known_devices_map(data)
        if not known:
            return None
        if not any(hw.device_identity() in known for hw in live):
            return None

        desired: list[DisplayOutput] = []
        matched_any = False
        for hw in live:
            dev_entry = known.get(hw.device_identity())
            if dev_entry is None:
                desired.append(hw.clone())
                continue
            parsed = self._apply_saved_output_fields(hw, dev_entry, include_position=False)
            if parsed is None:
                desired.append(hw.clone())
                continue
            out, _ = parsed
            # Ensure a newly connected or lone display has an active mode when enabled.
            if len(live) == 1:
                out.enabled = True
            if out.enabled and out.current_mode is None:
                out.current_mode = hw.preferred_mode()
            desired.append(out)
            matched_any = True

        if not matched_any:
            return None
        if not any(o.enabled for o in desired):
            desired[0].enabled = True
            if desired[0].current_mode is None:
                desired[0].current_mode = desired[0].preferred_mode()

        self._seed_subset_positions(data, desired)
        anchor = next(
            (o.name for o in sorted(
                (o for o in desired if o.enabled),
                key=lambda o: (o.x, o.y, _natural_connector_key(o.name)),
            )),
            None,
        )
        repack_monitors(desired, anchor_name=anchor)
        try:
            return validate_configuration(desired, live, require_supported_modes=True)
        except DisplayError:
            return None

    def match_for_live(self, live: list[DisplayOutput]) -> list[DisplayOutput] | None:
        """Return a validated desired configuration matching `live`, or None if unknown/unsafe."""
        if not live:
            return None
        data = self.load_raw()
        candidates = self._candidate_profiles(data['profiles'], live)
        if candidates:
            return self._match_profile_for_live(data, live, candidates=candidates)
        return self._match_devices_for_live(data, live)


# ---------------------------------------------------------------------------
# UI formatting helpers
# ---------------------------------------------------------------------------

def format_refresh_labels(modes: list[DisplayMode]) -> list[tuple[DisplayMode, str]]:
    """Format refresh rate labels for a single resolution, disambiguating close rates."""
    ordered = sorted(modes, key=lambda m: (-m.refresh, not m.preferred))
    if not ordered:
        return []
    two_dec = {}
    for m in ordered:
        if m.refresh > 0:
            key = f'{m.refresh:.2f}'
            two_dec[key] = two_dec.get(key, 0) + 1

    result: list[tuple[DisplayMode, str]] = []
    for m in ordered:
        if m.refresh <= 0:
            label = 'Default'
        else:
            rounded = round(m.refresh)
            if abs(m.refresh - rounded) < 0.01 and two_dec.get(f'{m.refresh:.2f}', 0) == 1:
                label = f'{rounded} Hz'
            elif two_dec.get(f'{m.refresh:.2f}', 0) > 1:
                label = f'{m.refresh:.3f} Hz'
            else:
                label = f'{m.refresh:.2f} Hz'
        if m.preferred:
            label += ' (Recommended)'
        result.append((m, label))
    return result


def unique_resolutions(modes: list[DisplayMode]) -> list[tuple[int, int, bool]]:
    """Return sorted unique (width, height, is_preferred) tuples descending by area."""
    pref_by_res: dict[tuple[int, int], bool] = {}
    for m in modes:
        key = (m.width, m.height)
        pref_by_res[key] = pref_by_res.get(key, False) or m.preferred
    items = [(w, h, pref) for (w, h), pref in pref_by_res.items()]
    items.sort(key=lambda item: (-(item[0] * item[1]), -item[0], not item[2]))
    return items


def _set_visible_all(widget, visible: bool) -> None:
    if visible:
        widget.set_no_show_all(False)
        widget.show_all()
    else:
        widget.set_no_show_all(True)
        widget.hide()


def _ensure_css() -> None:
    global _CSS_REGISTERED
    if _CSS_REGISTERED or Gtk is None or Gdk is None:
        return
    screen = Gdk.Screen.get_default()
    if screen is None:
        return
    provider = Gtk.CssProvider()
    provider.load_from_data(b"""
    .displays-canvas-frame {
        background: #eaf0f8;
        border: 1px solid #d7e0ed;
        border-radius: 10px;
        padding: 4px;
    }
    .displays-strip button {
        background: white;
        color: #192237;
        border: 1px solid #d7e0ed;
        border-radius: 8px;
        padding: 6px 12px;
    }
    .displays-strip button:checked {
        background: #1766d8;
        color: white;
        border-color: #1766d8;
    }
    .displays-strip button:hover:not(:checked) {
        background: #eef4fc;
    }
    .displays-card {
        background: white;
        border: 1px solid #e1e6ed;
        border-radius: 10px;
        padding: 10px 14px;
    }
    .displays-banner {
        background: #e8effa;
        color: #174999;
        border: 1px solid #c9dbf7;
        border-radius: 8px;
        padding: 8px 12px;
        font-size: 13px;
    }
    .displays-banner-error {
        background: #fdecec;
        color: #9e1f1f;
        border: 1px solid #f5c2c2;
        border-radius: 8px;
        padding: 8px 12px;
        font-size: 13px;
    }
    .displays-primary {
        background: #1766d8;
        color: white;
        font-weight: bold;
    }
    .displays-primary:hover {
        background: #1458bc;
    }
    .displays-primary:disabled {
        background: #d7e0ed;
        color: #7c8aa3;
    }
    .displays-subtle {
        color: #596782;
        font-size: 12px;
    }
    .displays-actions {
        padding-top: 6px;
    }
    """)
    Gtk.StyleContext.add_provider_for_screen(screen, provider, 802)
    _CSS_REGISTERED = True


# ---------------------------------------------------------------------------
# Interactive Cairo arrangement canvas
# ---------------------------------------------------------------------------

class _ArrangementCanvas(Gtk.DrawingArea if Gtk is not None else object):
    """Interactive multi-monitor layout preview with click-select and drag-snap."""

    def __init__(self, pane: DisplaysPane):
        super().__init__()
        self.pane = pane
        self.set_size_request(-1, 168)
        self.set_hexpand(True)
        self.add_events(
            Gdk.EventMask.BUTTON_PRESS_MASK
            | Gdk.EventMask.BUTTON_RELEASE_MASK
            | Gdk.EventMask.POINTER_MOTION_MASK
        )
        self._rects: dict[str, tuple[float, float, float, float, bool]] = {}
        self._scale_px = 0.08
        self._origin_x = 0.0
        self._origin_y = 0.0
        self._drag_name: str | None = None
        self._drag_offset_x = 0.0
        self._drag_offset_y = 0.0
        self._drag_moved = False

        self.connect('draw', self._on_draw)
        self.connect('button-press-event', self._on_press)
        self.connect('motion-notify-event', self._on_motion)
        self.connect('button-release-event', self._on_release)

    def _compute_geometry(self, width: float, height: float) -> None:
        self._rects.clear()
        outputs = self.pane.draft_outputs
        if not outputs:
            return
        enabled = [o for o in outputs if o.enabled]
        disabled = [o for o in outputs if not o.enabled]

        # Reserve a slim right-side strip if any monitors are disabled.
        pad = 16.0
        disabled_w = 104.0 if disabled else 0.0
        avail_w = max(40.0, width - pad * 2 - (disabled_w + 10.0 if disabled else 0.0))
        avail_h = max(40.0, height - pad * 2)

        if enabled:
            min_x = min(o.x for o in enabled)
            min_y = min(o.y for o in enabled)
            max_x = max(o.x + o.logical_size()[0] for o in enabled)
            max_y = max(o.y + o.logical_size()[1] for o in enabled)
            span_w = max(1, max_x - min_x)
            span_h = max(1, max_y - min_y)
            # Keep comfortable breathing room for dragging.
            scale = min(avail_w / (span_w * 1.12), avail_h / (span_h * 1.15))
            scale = max(0.015, min(scale, 0.22))
            self._scale_px = scale
            draw_w = span_w * scale
            draw_h = span_h * scale
            self._origin_x = pad + (avail_w - draw_w) / 2.0 - min_x * scale
            self._origin_y = pad + (avail_h - draw_h) / 2.0 - min_y * scale

            for o in enabled:
                lw, lh = o.logical_size()
                rx = self._origin_x + o.x * scale
                ry = self._origin_y + o.y * scale
                rw = max(48.0, lw * scale)
                rh = max(34.0, lh * scale)
                self._rects[o.name] = (rx, ry, rw, rh, True)

        if disabled:
            tray_x = width - pad - disabled_w
            slot_h = min(44.0, max(28.0, (avail_h - max(0, len(disabled) - 1) * 6.0) / len(disabled)))
            cur_y = pad + (avail_h - (slot_h * len(disabled) + max(0, len(disabled) - 1) * 6.0)) / 2.0
            for o in disabled:
                self._rects[o.name] = (tray_x, cur_y, disabled_w, slot_h, False)
                cur_y += slot_h + 6.0

    @staticmethod
    def _rounded_rect(cr, x: float, y: float, w: float, h: float, r: float) -> None:
        r = min(r, w / 2.0, h / 2.0)
        cr.new_sub_path()
        cr.arc(x + w - r, y + r, r, -math.pi / 2.0, 0)
        cr.arc(x + w - r, y + h - r, r, 0, math.pi / 2.0)
        cr.arc(x + r, y + h - r, r, math.pi / 2.0, math.pi)
        cr.arc(x + r, y + r, r, math.pi, 3.0 * math.pi / 2.0)
        cr.close_path()

    def _on_draw(self, _widget, cr) -> bool:
        alloc = self.get_allocation()
        w, h = float(alloc.width), float(alloc.height)
        self._compute_geometry(w, h)

        # Subtle dot grid background
        cr.set_source_rgba(0.55, 0.63, 0.75, 0.25)
        for gx in range(16, int(w), 18):
            for gy in range(16, int(h), 18):
                cr.arc(gx, gy, 1.0, 0, 2 * math.pi)
                cr.fill()

        outputs = self.pane.draft_outputs
        if not outputs:
            cr.set_source_rgb(0.35, 0.40, 0.51)
            cr.select_font_face('Google Sans Flex', 0, 0)
            cr.set_font_size(13)
            msg = 'No displays detected'
            ext = cr.text_extents(msg)
            cr.move_to((w - ext.width) / 2.0, (h + ext.height) / 2.0)
            cr.show_text(msg)
            return False

        # Draw unselected first, then selected/dragged on top.
        draw_order = sorted(
            enumerate(outputs, start=1),
            key=lambda pair: (
                1 if pair[1].name == self.pane.selected_name else 0,
                2 if pair[1].name == self._drag_name else 0,
            ),
        )

        for idx, out in draw_order:
            rect = self._rects.get(out.name)
            if not rect:
                continue
            rx, ry, rw, rh, is_enabled = rect
            selected = out.name == self.pane.selected_name
            dragging = out.name == self._drag_name

            # Soft shadow for enabled displays
            if is_enabled:
                self._rounded_rect(cr, rx + 1.5, ry + 2.5, rw, rh, 8.0)
                cr.set_source_rgba(0.10, 0.16, 0.28, 0.14 if dragging else 0.08)
                cr.fill()

            # Fill
            self._rounded_rect(cr, rx, ry, rw, rh, 8.0)
            if not is_enabled:
                cr.set_source_rgba(0.95, 0.96, 0.98, 0.92)
            elif selected:
                cr.set_source_rgb(0.09, 0.40, 0.85)  # #1766d8
            else:
                cr.set_source_rgb(1.0, 1.0, 1.0)
            cr.fill_preserve()

            # Stroke
            if not is_enabled:
                cr.set_dash([4.0, 3.0])
                cr.set_source_rgb(0.09, 0.40, 0.85) if selected else cr.set_source_rgb(0.62, 0.68, 0.78)
                cr.set_line_width(2.0 if selected else 1.2)
            elif selected:
                cr.set_dash([])
                cr.set_source_rgb(0.07, 0.31, 0.68)
                cr.set_line_width(2.0)
            else:
                cr.set_dash([])
                cr.set_source_rgb(0.70, 0.77, 0.86)
                cr.set_line_width(1.4)
            cr.stroke()
            cr.set_dash([])

            # Clip labels cleanly inside rectangle
            cr.save()
            self._rounded_rect(cr, rx + 4, ry + 3, max(1.0, rw - 8), max(1.0, rh - 6), 5.0)
            cr.clip()

            # Number badge + name
            title = f'{idx} · {out.short_label()}'
            cr.select_font_face('Google Sans Flex', 0, 1)  # bold
            cr.set_font_size(12.0 if is_enabled else 11.0)
            if is_enabled and selected:
                cr.set_source_rgb(1.0, 1.0, 1.0)
            elif is_enabled:
                cr.set_source_rgb(0.10, 0.13, 0.22)
            else:
                cr.set_source_rgb(0.35, 0.40, 0.51)

            ext = cr.text_extents(title)
            text_x = rx + max(6.0, (rw - ext.width) / 2.0)
            if is_enabled and rh >= 52:
                text_y = ry + rh * 0.46
            else:
                text_y = ry + (rh + ext.height) / 2.0
            cr.move_to(text_x, text_y)
            cr.show_text(title)

            # Subtitle (resolution & scale, or Off)
            if rh >= 50:
                cr.select_font_face('Google Sans Flex', 0, 0)
                cr.set_font_size(10.5)
                if is_enabled:
                    mode = out.active_mode()
                    scale_text = format_scale_percent(out.scale_num)
                    sub = (
                        f'{mode.width}×{mode.height} · {scale_text}'
                        if mode else scale_text
                    )
                    cr.set_source_rgba(1.0, 1.0, 1.0, 0.86) if selected else cr.set_source_rgb(0.35, 0.40, 0.51)
                else:
                    sub = 'Disabled'
                    cr.set_source_rgb(0.45, 0.50, 0.60)
                sub_ext = cr.text_extents(sub)
                cr.move_to(rx + max(6.0, (rw - sub_ext.width) / 2.0), text_y + 15.0)
                cr.show_text(sub)
            elif not is_enabled and rh >= 32:
                cr.select_font_face('Google Sans Flex', 0, 0)
                cr.set_font_size(9.5)
                cr.set_source_rgb(0.45, 0.50, 0.60)
                sub = 'Off'
                sub_ext = cr.text_extents(sub)
                cr.move_to(rx + max(6.0, (rw - sub_ext.width) / 2.0), ry + rh - 5.0)
                cr.show_text(sub)

            cr.restore()

        # Hint text at bottom-left when dragging is available
        if sum(1 for o in outputs if o.enabled) >= 2:
            cr.select_font_face('Google Sans Flex', 0, 0)
            cr.set_font_size(11.0)
            cr.set_source_rgba(0.35, 0.40, 0.51, 0.85)
            cr.move_to(10.0, h - 6.0)
            cr.show_text('Drag displays to arrange')

        return False

    def _hit_test(self, x: float, y: float) -> str | None:
        # Check selected monitor first so overlapping clicks feel natural.
        names = list(self._rects.keys())
        if self.pane.selected_name in names:
            names.remove(self.pane.selected_name)
            names.insert(0, self.pane.selected_name)
        for name in names:
            rx, ry, rw, rh, _ = self._rects[name]
            if rx <= x <= rx + rw and ry <= y <= ry + rh:
                return name
        return None

    def _on_press(self, _widget, event) -> bool:
        if event.button != 1:
            return False
        hit = self._hit_test(event.x, event.y)
        if hit is None:
            return False
        self.pane.select_output(hit)
        rect = self._rects.get(hit)
        enabled_count = sum(1 for o in self.pane.draft_outputs if o.enabled)
        if rect and rect[4] and enabled_count >= 2:
            self._drag_name = hit
            self._drag_offset_x = event.x - rect[0]
            self._drag_offset_y = event.y - rect[1]
            self._drag_moved = False
        self.queue_draw()
        return True

    def _on_motion(self, _widget, event) -> bool:
        if not self._drag_name or self._scale_px <= 0:
            return False
        target = self.pane.get_draft_output(self._drag_name)
        if target is None or not target.enabled:
            self._drag_name = None
            return False
        new_rx = event.x - self._drag_offset_x
        new_ry = event.y - self._drag_offset_y
        cand_x = round((new_rx - self._origin_x) / self._scale_px)
        cand_y = round((new_ry - self._origin_y) / self._scale_px)
        snap_thresh = max(24, round(16.0 / self._scale_px))
        sx, sy = snap_monitor_position(
            self._drag_name,
            cand_x,
            cand_y,
            self.pane.draft_outputs,
            threshold=snap_thresh,
        )
        if sx != target.x or sy != target.y:
            target.x = sx
            target.y = sy
            self._drag_moved = True
            self.pane._on_draft_mutated(update_controls=False)
            self.queue_draw()
        return True

    def _on_release(self, _widget, event) -> bool:
        if event.button != 1 or not self._drag_name:
            return False
        name = self._drag_name
        self._drag_name = None
        if self._drag_moved:
            target = self.pane.get_draft_output(name)
            if target is not None and target.enabled:
                place_monitor_adjacent(name, target.x, target.y, self.pane.draft_outputs)
                self.pane._on_draft_mutated(update_controls=True)
        self.queue_draw()
        return True


# ---------------------------------------------------------------------------
# Main exported GTK3 DisplaysPane
# ---------------------------------------------------------------------------

class DisplaysPane:
    """GTK3 Displays settings page for LumenStep System Settings.

    Args:
        box: Existing vertical Gtk.Box created by Settings.page(...).
        window: Parent Settings Gtk.Window (used for transient dialogs & close rollback).
        personal: True when running in a personal session where persistence is enabled.
    """

    def __init__(
        self,
        box,
        window,
        personal: bool = False,
        *,
        backend: WlrRandrBackend | None = None,
        store: DisplayConfigStore | None = None,
        config_path: Path | str | None = None,
        confirm_seconds: int = CONFIRM_SECONDS,
        watchdog_grace_seconds: float = WATCHDOG_GRACE_SECONDS,
        poll_interval_ms: int = 3000,
        use_watchdog: bool | None = None,
    ):
        self.box = box
        self.window = window
        self.personal = bool(personal)
        self.backend = backend if backend is not None else WlrRandrBackend()
        self.store = store if store is not None else DisplayConfigStore(config_path)
        self.confirm_seconds = max(1, int(confirm_seconds))
        self.watchdog_grace_seconds = max(0.0, float(watchdog_grace_seconds))
        self.poll_interval_ms = int(poll_interval_ms) if poll_interval_ms else 0
        self.use_watchdog = (
            isinstance(self.backend, WlrRandrBackend)
            if use_watchdog is None else bool(use_watchdog)
        )

        self._pool = ThreadPoolExecutor(max_workers=1)
        self._revision = 0
        self._refresh_pending = False
        self._updating_ui = False
        self._destroyed = False
        self._applying = False     # the hardware is being changed
        self._checking = False     # Keep was chosen, and the preview is being looked at once more
        self._closed = False       # Settings went away while a change was on its way

        self.live_outputs: list[DisplayOutput] = []
        self.draft_outputs: list[DisplayOutput] = []
        self.selected_name: str | None = None
        self._last_topology: tuple[tuple[str, str, str, str], ...] | None = None

        # Confirmation & rollback state
        self._confirming = False
        self._confirm_dialog = None
        self._confirm_label = None
        self._confirm_remaining = 0
        self._confirm_deadline = 0.0
        self._confirm_timer_id = 0
        self._rollback_outputs: list[DisplayOutput] | None = None
        self._applied_outputs: list[DisplayOutput] | None = None
        self._watchdog = RollbackWatchdog() if self.use_watchdog else None

        # External change detection handles
        self._gdk_signal_ids: list[tuple[object, int]] = []
        self._window_signal_ids: list[int] = []
        self._debounce_id = 0
        self._poll_id = 0

        # Mode lookups for the currently selected monitor
        self._res_entries: dict[str, tuple[int, int]] = {}
        self._rate_entries: dict[str, DisplayMode] = {}
        self._scale_buttons: list[tuple[float, object]] = []
        self._scale_options: list[ScaleOption] = []

        _ensure_css()
        self._build_ui()
        self._connect_lifecycle_signals()

    # ------------------------------------------------------------------
    # UI Construction
    # ------------------------------------------------------------------

    def _build_ui(self) -> None:
        # Banner for status, errors, and external change notices
        self.banner = Gtk.Label(label='', xalign=0)
        self.banner.set_line_wrap(True)
        self.banner.set_max_width_chars(54)
        self.banner.get_style_context().add_class('displays-banner')
        self.banner.set_no_show_all(True)
        self.banner.hide()
        self.box.pack_start(self.banner, False, False, 0)

        # Scrollable body so everything fits cleanly inside 790x495 Settings window
        self.scroller = Gtk.ScrolledWindow()
        self.scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        self.scroller.set_shadow_type(Gtk.ShadowType.NONE)
        self.scroller.set_hexpand(True)
        self.scroller.set_vexpand(True)
        self.box.pack_start(self.scroller, True, True, 0)

        self.content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        self.content.set_margin_end(4)
        self.scroller.add(self.content)

        # Visual arrangement canvas inside a crisp rounded frame
        self.canvas_frame = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        self.canvas_frame.get_style_context().add_class('displays-canvas-frame')
        self.canvas = _ArrangementCanvas(self)
        self.canvas_frame.pack_start(self.canvas, True, True, 0)
        self.content.pack_start(self.canvas_frame, False, False, 0)

        # Monitor selector strip (shown when 2+ monitors are connected)
        self.strip = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        self.strip.get_style_context().add_class('displays-strip')
        self.strip.set_no_show_all(True)
        self.strip.hide()
        self.content.pack_start(self.strip, False, False, 0)

        # Selected monitor summary line
        self.monitor_heading = Gtk.Label(label='Detecting displays…', xalign=0)
        self.monitor_heading.get_style_context().add_class('note')
        self.content.pack_start(self.monitor_heading, False, False, 0)

        # Controls container
        self.controls_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        self.content.pack_start(self.controls_box, False, False, 0)

        # Row 1: Enable display switch
        self.enable_switch = Gtk.Switch()
        self.enable_switch.connect('notify::active', self._on_enable_toggled)
        self.enable_row = self._make_row(self.controls_box, 'Enable display', self.enable_switch)

        # Row 2: Resolution combo
        self.resolution_combo = Gtk.ComboBoxText()
        self.resolution_combo.connect('changed', self._on_resolution_changed)
        self.resolution_row = self._make_row(self.controls_box, 'Resolution', self.resolution_combo)

        # Row 3: Refresh rate combo
        self.refresh_combo = Gtk.ComboBoxText()
        self.refresh_combo.connect('changed', self._on_refresh_changed)
        self.refresh_row = self._make_row(self.controls_box, 'Refresh rate', self.refresh_combo)

        # Row 4: Scale selector (segmented toggle buttons)
        self.scale_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=3)
        self.scale_row = self._make_row(self.controls_box, 'Scale', self.scale_box)

        # Row 5: Orientation / transform combo
        self.transform_combo = Gtk.ComboBoxText()
        for tid, tlabel in UI_TRANSFORMS:
            self.transform_combo.append(tid, tlabel)
        self.transform_combo.connect('changed', self._on_transform_changed)
        self.transform_row = self._make_row(self.controls_box, 'Orientation', self.transform_combo)

        # Row 6: Multi-monitor arrangement controls (shown when 2+ monitors enabled)
        arrange_controls = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=4)
        self.arrange_buttons: dict[str, Gtk.Button] = {}
        for direction, text in (('left', 'Left'), ('right', 'Right'), ('above', 'Above'), ('below', 'Below')):
            btn = Gtk.Button(label=text)
            btn.connect('clicked', lambda _b, d=direction: self._on_move_direction(d))
            arrange_controls.pack_start(btn, False, False, 0)
            self.arrange_buttons[direction] = btn
        self.position_label = Gtk.Label(label='', xalign=1)
        self.position_label.get_style_context().add_class('displays-subtle')
        arrange_wrap = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        arrange_wrap.pack_start(self.position_label, False, False, 0)
        arrange_wrap.pack_start(arrange_controls, False, False, 0)
        self.arrange_row = self._make_row(self.controls_box, 'Position', arrange_wrap)
        self.arrange_row.set_no_show_all(True)
        self.arrange_row.hide()

        # Non-personal session persistence note
        self.session_note = Gtk.Label(
            label='Display changes apply to this session only.',
            xalign=0,
        )
        self.session_note.get_style_context().add_class('displays-subtle')
        _set_visible_all(self.session_note, not self.personal)
        self.content.pack_start(self.session_note, False, False, 2)

        # Bottom action bar (pinned outside scroller)
        actions = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        actions.get_style_context().add_class('displays-actions')
        self.detect_btn = Gtk.Button(label='Detect Displays')
        self.detect_btn.connect('clicked', lambda *_: self.refresh(user_initiated=True))
        actions.pack_start(self.detect_btn, False, False, 0)

        self.apply_btn = Gtk.Button(label='Apply')
        self.apply_btn.get_style_context().add_class('displays-primary')
        self.apply_btn.set_sensitive(False)
        self.apply_btn.connect('clicked', lambda *_: self.apply_changes())
        actions.pack_end(self.apply_btn, False, False, 0)

        self.reset_btn = Gtk.Button(label='Reset')
        self.reset_btn.set_sensitive(False)
        self.reset_btn.connect('clicked', lambda *_: self.reset_changes())
        actions.pack_end(self.reset_btn, False, False, 0)

        self.box.pack_end(actions, False, False, 0)

        # Show our static widgets (conditionally hidden widgets use no_show_all=True)
        self.scroller.show_all()
        actions.show_all()

    @staticmethod
    def _make_row(parent, title: str, control) -> object:
        line = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=14)
        line.set_name('setting-row')
        lbl = Gtk.Label(label=title, xalign=0)
        line.pack_start(lbl, True, True, 0)
        line.pack_end(control, False, False, 0)
        parent.pack_start(line, False, False, 0)
        return line

    def _connect_lifecycle_signals(self) -> None:
        self.box.connect('destroy', self._on_destroy)

        if self.window is not None:
            for sig in ('delete-event', 'hide', 'destroy'):
                sid = self.window.connect(sig, self._on_window_closing)
                self._window_signal_ids.append(sid)

        display = Gdk.Display.get_default() if Gdk is not None else None
        if display is not None:
            for sig in ('monitor-added', 'monitor-removed'):
                sid = display.connect(sig, self._on_gdk_display_changed)
                self._gdk_signal_ids.append((display, sid))
        screen = Gdk.Screen.get_default() if Gdk is not None else None
        if screen is not None:
            for sig in ('monitors-changed', 'size-changed'):
                sid = screen.connect(sig, self._on_gdk_display_changed)
                self._gdk_signal_ids.append((screen, sid))

        if self.poll_interval_ms > 0 and GLib is not None:
            self._poll_id = GLib.timeout_add(self.poll_interval_ms, self._on_poll_tick)

    def _on_destroy(self, *_args) -> None:
        self._destroyed = True
        if self._confirming:
            self._revert_changes(reason='Settings window closed; previous display settings restored.')
        if self._debounce_id:
            GLib.source_remove(self._debounce_id)
            self._debounce_id = 0
        if self._poll_id:
            GLib.source_remove(self._poll_id)
            self._poll_id = 0
        if self._confirm_timer_id:
            GLib.source_remove(self._confirm_timer_id)
            self._confirm_timer_id = 0
        for obj, sid in self._gdk_signal_ids:
            try:
                obj.disconnect(sid)
            except Exception:
                pass
        self._gdk_signal_ids.clear()
        if self.window is not None:
            for sid in self._window_signal_ids:
                try:
                    self.window.disconnect(sid)
                except Exception:
                    pass
            self._window_signal_ids.clear()
        self._pool.shutdown(wait=False)

    def _on_window_closing(self, *_args):
        self._closed = self._applying and not self._confirming
        if self._confirming and not self._checking:
            self._revert_changes(reason='Settings closed before confirmation; previous display settings restored.')
        return False

    def _on_gdk_display_changed(self, *_args) -> None:
        if self._destroyed or self._applying or self._confirming:
            return
        if self._debounce_id:
            GLib.source_remove(self._debounce_id)
        self._debounce_id = GLib.timeout_add(150, self._debounced_refresh)

    def _debounced_refresh(self) -> bool:
        self._debounce_id = 0
        if self._destroyed or self._applying or self._confirming:
            return False
        if self.personal and self._last_topology is not None and self.backend.is_available():
            try:
                live = self.backend.query()
            except DisplayError:
                live = None
            if live:
                if topology_signature(live) != self._last_topology and self.restore(live=live, quiet=True):
                    return False
                self._apply_queried_outputs(live, self._revision, user_initiated=False)
                return False
        self.refresh()
        return False

    def _on_poll_tick(self) -> bool:
        if self._destroyed:
            self._poll_id = 0
            return False
        if not self._applying and not self._confirming and self.box.get_mapped():
            self.refresh()
        return True

    def _off_loop(self, work, done):
        """Run work(), which waits for the compositor, then done(result, error).

        This pane does both at once. The shell's Outputs keeps work() off its main loop.
        """
        try:
            result, error = work(), None
        except Exception as exc:
            result, error = None, exc
        return done(result, error)

    # ------------------------------------------------------------------
    # Public API: refresh() and restore()
    # ------------------------------------------------------------------

    def refresh(self, *, sync: bool = False, user_initiated: bool = False) -> bool:
        """Query live connected displays via wlr-randr and update the pane."""
        if self._destroyed or self._applying or self._confirming:
            return False
        if sync:
            self._revision += 1
            rev = self._revision
            try:
                outputs = self.backend.query()
                self._apply_queried_outputs(outputs, rev, user_initiated=user_initiated)
                return True
            except DisplayError as exc:
                self._show_banner(str(exc), error=True)
                self._set_unavailable_state()
                return False

        if self._refresh_pending:
            return False
        self._refresh_pending = True
        rev = self._revision

        def worker():
            try:
                return self.backend.query(), None
            except DisplayError as exc:
                return None, str(exc)

        def done(fut):
            outputs, err = fut.result()
            if not self._destroyed:
                GLib.idle_add(self._finish_async_refresh, outputs, err, rev, user_initiated)

        self._pool.submit(worker).add_done_callback(done)
        return True

    def _finish_async_refresh(self, outputs, err: str | None, revision: int, user_initiated: bool) -> bool:
        self._refresh_pending = False
        if self._destroyed or self._applying or self._confirming:
            return False
        if revision != self._revision:
            self.refresh(user_initiated=user_initiated)
            return False
        if err is not None:
            self._show_banner(err, error=True)
            self._set_unavailable_state()
            return False
        self._apply_queried_outputs(outputs, revision, user_initiated=user_initiated)
        return False

    def restore(
        self,
        *,
        live: list[DisplayOutput] | None = None,
        quiet: bool = False,
        temporary: list[DisplayOutput] | None = None,
    ) -> bool:
        """Restore confirmed saved layout or per-device preferences matching connected monitors.

        Called on personal login and automatically on monitor/dock hotplug.
        Connected hardware with no saved settings starts at its default size, which
        is applied and never saved. No-op when `personal` is False.
        """
        if not self.personal or self._applying or self._confirming:
            return False
        if not self.backend.is_available():
            return False
        if live is None:
            try:
                live = self.backend.query()
            except DisplayError:
                return False
        if not live:
            return False

        topo = topology_signature(live)
        desired = temporary if temporary is not None else self.store.match_for_live(live)
        if desired is None:
            desired = default_layout(live)
        if desired is None:
            self._last_topology = topo
            if not self._destroyed and not self.live_outputs:
                self._apply_queried_outputs(live, self._revision, user_initiated=False)
            return False
        if outputs_equivalent(live, desired):
            self._last_topology = topo
            if not self._destroyed:
                self._apply_queried_outputs(live, self._revision, user_initiated=False)
            return True

        def work():
            """The outputs as they are now or None, whether they are what was saved, and what went wrong."""
            try:
                self.backend.dryrun(desired, live)
                self._arm_rollback(live, 5 * getattr(self.backend, 'timeout', 5) + 2)
            except (DisplayError, OSError) as exc:
                return self._query_or_none(), False, f'Could not start display restore: {exc}'
            try:
                self.backend.apply(desired, live)
                refreshed = self.backend.query()
                if not self._matches_preview(desired, refreshed):
                    raise DisplayError('Connected displays changed during restore.')
            except DisplayError as exc:
                self._roll_back(live)
                return self._query_or_none(), False, f'Could not restore saved display settings: {exc}'
            if self._watchdog:
                self._watchdog.disarm()
            return refreshed, True, ''

        def done(result, error):
            self._applying = False
            now, restored, problem = result or (None, False, f'Could not restore saved display settings: {error}')
            # A failure is not tried again until other displays are connected.
            if now is not None and (restored or topology_signature(now) == topo):
                self._last_topology = topology_signature(now)
            if not self._destroyed:
                self._apply_queried_outputs(now or live, self._revision, user_initiated=False)
            if problem and not quiet:
                self._show_banner(problem, error=True)
            return restored

        self._applying = True
        return self._off_loop(work, done)

    def _query_or_none(self):
        try:
            return self.backend.query()
        except DisplayError:
            return None

    def _roll_back(self, snapshot) -> bool:
        """Put snapshot back, through the watchdog when this process cannot."""
        restored = self._execute_rollback_backend(snapshot)
        if self._watchdog is not None:
            if restored:
                self._watchdog.disarm()
            else:
                self._watchdog.trigger_rollback()
        return restored

    @staticmethod
    def _matches_preview(desired, live):
        return hardware_signature(desired) == hardware_signature(live) and outputs_equivalent(desired, live)

    def _arm_rollback(self, snapshot, timeout):
        # With every display off there is nothing to go back to, and refusing
        # would leave the only remaining display dark after an unplug.
        if self._watchdog and any(o.enabled for o in snapshot):
            def command(modes):
                return self.backend.build_apply_argv(snapshot, snapshot, include_modes=modes,
                                                     require_supported_modes=False)
            self._watchdog.arm(command(True), timeout=timeout, fallback_argv=command(False))

    # ------------------------------------------------------------------
    # State & UI Synchronization
    # ------------------------------------------------------------------

    def has_unsaved_changes(self) -> bool:
        if not self.live_outputs or not self.draft_outputs:
            return False
        return not outputs_equivalent(self.live_outputs, self.draft_outputs)

    def get_draft_output(self, name: str | None) -> DisplayOutput | None:
        if not name:
            return None
        return next((o for o in self.draft_outputs if o.name == name), None)

    def select_output(self, name: str) -> None:
        if self.selected_name == name:
            return
        if any(o.name == name for o in self.draft_outputs):
            self.selected_name = name
            self._sync_ui_from_draft()

    def _set_unavailable_state(self) -> None:
        self.live_outputs = []
        self.draft_outputs = []
        self.selected_name = None
        self.monitor_heading.set_text('Display controls unavailable')
        self.controls_box.set_sensitive(False)
        self.apply_btn.set_sensitive(False)
        self.reset_btn.set_sensitive(False)
        _set_visible_all(self.strip, False)
        _set_visible_all(self.arrange_row, False)
        self.canvas.queue_draw()

    def _apply_queried_outputs(
        self,
        outputs: list[DisplayOutput],
        revision: int,
        *,
        user_initiated: bool = False,
    ) -> None:
        had_unsaved = self.has_unsaved_changes()
        prev_live = self.live_outputs
        live_changed = (
            hardware_signature(prev_live) != hardware_signature(outputs)
            or not outputs_equivalent(prev_live, outputs)
        )

        self.live_outputs = [o.clone() for o in outputs]

        if not outputs:
            self._show_banner('No connected displays were found.', error=True)
            self._set_unavailable_state()
            return

        if self._last_topology is None:
            self._last_topology = topology_signature(outputs)

        if live_changed or not self.draft_outputs or not had_unsaved:
            self.draft_outputs = [o.clone() for o in outputs]
            if prev_live and live_changed and had_unsaved:
                self._show_banner('Display configuration changed externally; view updated.', error=False)
            elif user_initiated:
                self._show_banner(
                    f'Detected {len(outputs)} display{"s" if len(outputs) != 1 else ""}.',
                    error=False,
                )
            elif self.banner.get_visible() and self.banner.get_style_context().has_class('displays-banner-error'):
                self._clear_banner()

        if self.selected_name not in {o.name for o in self.draft_outputs}:
            enabled = [o for o in self.draft_outputs if o.enabled]
            self.selected_name = enabled[0].name if enabled else self.draft_outputs[0].name

        self.controls_box.set_sensitive(True)
        self._sync_ui_from_draft()

    def _show_banner(self, text: str, *, error: bool = False) -> None:
        if not text:
            self._clear_banner()
            return
        ctx = self.banner.get_style_context()
        ctx.remove_class('displays-banner')
        ctx.remove_class('displays-banner-error')
        ctx.add_class('displays-banner-error' if error else 'displays-banner')
        self.banner.set_text(text)
        _set_visible_all(self.banner, True)

    def _clear_banner(self) -> None:
        self.banner.set_text('')
        _set_visible_all(self.banner, False)

    def _sync_ui_from_draft(self) -> None:
        self._updating_ui = True
        try:
            outputs = self.draft_outputs
            if not outputs:
                self._set_unavailable_state()
                return

            if self.selected_name not in {o.name for o in outputs}:
                self.selected_name = outputs[0].name

            # Rebuild monitor selector strip when 2+ displays exist
            for child in list(self.strip.get_children()):
                self.strip.remove(child)
            if len(outputs) >= 2:
                group_first = None
                for idx, out in enumerate(outputs, start=1):
                    suffix = '' if out.enabled else ' · Off'
                    btn = Gtk.RadioButton.new_with_label_from_widget(
                        group_first,
                        f'{idx} · {out.short_label()}{suffix}',
                    )
                    if group_first is None:
                        group_first = btn
                    btn.set_mode(False)
                    btn.set_active(out.name == self.selected_name)
                    btn.connect('toggled', self._on_strip_toggled, out.name)
                    self.strip.pack_start(btn, False, False, 0)
                _set_visible_all(self.strip, True)
            else:
                _set_visible_all(self.strip, False)

            sel = self.get_draft_output(self.selected_name)
            if sel is None:
                return

            # Monitor heading details
            details = [sel.display_title()]
            if sel.physical_width > 0 and sel.physical_height > 0:
                diag_in = math.hypot(sel.physical_width, sel.physical_height) / 25.4
                details.append(f'{diag_in:.1f}"')
            self.monitor_heading.set_text('  ·  '.join(details))

            # Enable switch: never allow turning off the last enabled display
            enabled_count = sum(1 for o in outputs if o.enabled)
            can_disable = (not sel.enabled) or (enabled_count > 1)
            self.enable_switch.set_active(sel.enabled)
            self.enable_switch.set_sensitive(can_disable)
            self.enable_switch.set_tooltip_text(
                '' if can_disable else 'At least one display must remain enabled.'
            )

            # Resolution dropdown
            self.resolution_combo.remove_all()
            self._res_entries.clear()
            resolutions = unique_resolutions(sel.modes)
            active_mode = sel.active_mode()
            active_res_id = None
            for w, h, is_pref in resolutions:
                rid = f'{w}x{h}'
                label = f'{w} × {h}' + (' (Recommended)' if is_pref else '')
                self.resolution_combo.append(rid, label)
                self._res_entries[rid] = (w, h)
                if active_mode and active_mode.width == w and active_mode.height == h:
                    active_res_id = rid
            if active_res_id is None and active_mode is not None:
                rid = f'{active_mode.width}x{active_mode.height}'
                self.resolution_combo.append(rid, f'{active_mode.width} × {active_mode.height}')
                self._res_entries[rid] = (active_mode.width, active_mode.height)
                active_res_id = rid
            if active_res_id is not None:
                self.resolution_combo.set_active_id(active_res_id)
            elif resolutions:
                first_id = f'{resolutions[0][0]}x{resolutions[0][1]}'
                self.resolution_combo.set_active_id(first_id)
            self.resolution_combo.set_sensitive(sel.enabled and len(self._res_entries) > 0)

            # Refresh rate dropdown for selected resolution
            self._populate_refresh_combo(sel)

            # Scale segmented toggle buttons
            self._populate_scale_buttons(sel)

            # Transform dropdown
            if sel.transform in {t[0] for t in UI_TRANSFORMS}:
                self.transform_combo.set_active_id(sel.transform)
            else:
                self.transform_combo.set_active_id('normal')
            self.transform_combo.set_sensitive(sel.enabled)

            # Multi-monitor arrangement controls
            if enabled_count >= 2 and sel.enabled:
                self.position_label.set_text(f'{sel.x}, {sel.y}')
                _set_visible_all(self.arrange_row, True)
            else:
                _set_visible_all(self.arrange_row, False)

            self._update_action_buttons()
            self.canvas.queue_draw()
        finally:
            self._updating_ui = False

    def _populate_refresh_combo(self, sel: DisplayOutput) -> None:
        self.refresh_combo.remove_all()
        self._rate_entries.clear()
        active_mode = sel.active_mode()
        res_id = self.resolution_combo.get_active_id()
        target_res = self._res_entries.get(res_id) if res_id else (
            (active_mode.width, active_mode.height) if active_mode else None
        )
        matching = [
            m for m in sel.modes
            if target_res is not None and (m.width, m.height) == target_res
        ]
        if not matching and active_mode is not None:
            matching = [active_mode]

        formatted = format_refresh_labels(matching)
        active_rate_id = None
        for idx, (mode, label) in enumerate(formatted):
            mid = f'm{idx}'
            self.refresh_combo.append(mid, label)
            self._rate_entries[mid] = mode
            if active_mode is not None and mode.matches(active_mode) and active_rate_id is None:
                active_rate_id = mid

        if active_rate_id is not None:
            self.refresh_combo.set_active_id(active_rate_id)
        elif formatted:
            self.refresh_combo.set_active_id('m0')
        self.refresh_combo.set_sensitive(sel.enabled and len(self._rate_entries) > 0)

    def _populate_scale_buttons(self, sel: DisplayOutput) -> None:
        for child in list(self.scale_box.get_children()):
            self.scale_box.remove(child)
        self._scale_buttons.clear()
        self._scale_options = scale_options_for_output(sel)

        first = None
        for opt in self._scale_options:
            btn = Gtk.RadioButton.new_with_label_from_widget(first, opt.label)
            if first is None:
                first = btn
            btn.set_mode(False)
            btn.set_active(sel.scale_num == opt.numerator)
            btn.connect('toggled', self._on_scale_toggled, opt.numerator)
            self.scale_box.pack_start(btn, False, False, 0)
            self._scale_buttons.append((opt.factor, btn))
        self.scale_box.set_sensitive(sel.enabled)
        self.scale_box.show_all()

    def _update_action_buttons(self) -> None:
        dirty = self.has_unsaved_changes()
        enabled_ok = sum(1 for o in self.draft_outputs if o.enabled) >= 1
        busy = self._applying or self._confirming
        self.reset_btn.set_sensitive(dirty and not busy)
        self.apply_btn.set_sensitive(dirty and enabled_ok and not busy)
        self.detect_btn.set_sensitive(not busy)

    def _on_draft_mutated(self, *, update_controls: bool = True) -> None:
        self._revision += 1
        if update_controls:
            self._sync_ui_from_draft()
        else:
            sel = self.get_draft_output(self.selected_name)
            if sel is not None:
                self.position_label.set_text(f'{sel.x}, {sel.y}')
            self._update_action_buttons()

    # ------------------------------------------------------------------
    # Control Signal Handlers
    # ------------------------------------------------------------------

    def _on_strip_toggled(self, button, name: str) -> None:
        if self._updating_ui or not button.get_active():
            return
        self.select_output(name)

    def _on_enable_toggled(self, switch, _pspec) -> None:
        if self._updating_ui:
            return
        sel = self.get_draft_output(self.selected_name)
        if sel is None:
            return
        want = bool(switch.get_active())
        if not want and sum(1 for o in self.draft_outputs if o.enabled) <= 1:
            # Strict invariant: never turn off all outputs.
            self._updating_ui = True
            switch.set_active(True)
            self._updating_ui = False
            self._show_banner('At least one display must remain enabled.', error=True)
            return

        sel.enabled = want
        if want:
            if sel.current_mode is None:
                sel.current_mode = sel.preferred_mode()
            others = [o for o in self.draft_outputs if o.enabled and o.name != sel.name]
            if others:
                sel.x = max(o.x + o.logical_size()[0] for o in others)
                sel.y = min(o.y for o in others)
            else:
                sel.x, sel.y = 0, 0
        repack_monitors(self.draft_outputs, anchor_name=sel.name if want else None)
        self._on_draft_mutated(update_controls=True)

    def _on_resolution_changed(self, combo) -> None:
        if self._updating_ui:
            return
        sel = self.get_draft_output(self.selected_name)
        rid = combo.get_active_id()
        if sel is None or rid not in self._res_entries:
            return
        w, h = self._res_entries[rid]
        prev_rate = sel.active_mode().refresh if sel.active_mode() else 0.0
        candidates = [m for m in sel.modes if m.width == w and m.height == h]
        if candidates:
            # Prefer a mode marked preferred or closest to the previous refresh rate.
            chosen = min(
                candidates,
                key=lambda m: (abs(m.refresh - prev_rate) if prev_rate > 0 else 0.0, not m.preferred, -m.refresh),
            )
            sel.current_mode = chosen
            sel.scale_num = closest_valid_scale_num(sel)
        repack_monitors(self.draft_outputs, anchor_name=sel.name)
        self._on_draft_mutated(update_controls=True)

    def _on_refresh_changed(self, combo) -> None:
        if self._updating_ui:
            return
        sel = self.get_draft_output(self.selected_name)
        mid = combo.get_active_id()
        if sel is None or mid not in self._rate_entries:
            return
        sel.current_mode = self._rate_entries[mid]
        self._on_draft_mutated(update_controls=True)

    def _on_scale_toggled(self, button, scale_num: int) -> None:
        if self._updating_ui or not button.get_active():
            return
        sel = self.get_draft_output(self.selected_name)
        if sel is None:
            return
        sel.scale_num = validate_scale_num(scale_num)
        repack_monitors(self.draft_outputs, anchor_name=sel.name)
        self._on_draft_mutated(update_controls=True)

    def _on_transform_changed(self, combo) -> None:
        if self._updating_ui:
            return
        sel = self.get_draft_output(self.selected_name)
        tid = combo.get_active_id()
        if sel is None or tid not in VALID_TRANSFORMS:
            return
        sel.transform = tid
        repack_monitors(self.draft_outputs, anchor_name=sel.name)
        self._on_draft_mutated(update_controls=True)

    def _on_move_direction(self, direction: str) -> None:
        if self._updating_ui or not self.selected_name:
            return
        move_monitor_direction(self.selected_name, direction, self.draft_outputs)
        self._on_draft_mutated(update_controls=True)

    def reset_changes(self) -> None:
        """Discard unapplied draft edits and restore live display values in UI."""
        if self._applying or self._confirming:
            return
        self._revision += 1
        self.draft_outputs = [o.clone() for o in self.live_outputs]
        self._clear_banner()
        self._sync_ui_from_draft()

    # ------------------------------------------------------------------
    # Apply, Independent Watchdog, Confirmation Timeout, and Rollback
    # ------------------------------------------------------------------

    def _apply_failed(self, message):
        self._show_banner(message, error=True)
        self._update_action_buttons()
        return False

    def apply_changes(self, *, immediate=None) -> bool:
        """Preview a layout, or verify it immediately and report the accepted change."""
        if self._applying or self._confirming:
            return False
        if not self.live_outputs or not self.draft_outputs:
            return False

        self._clear_banner()
        try:
            desired = validate_configuration(
                self.draft_outputs,
                self.live_outputs,
                require_supported_modes=True,
            )
            enabled = [o for o in desired if o.enabled]
            for i, a in enumerate(enabled):
                for b in enabled[:i]:
                    if _rects_overlap(a.x, a.y, *a.logical_size(), b.x, b.y, *b.logical_size()):
                        raise DisplayError('Arrange displays so they do not overlap.')
        except DisplayError as exc:
            return self._apply_failed(str(exc))

        before = [o.clone() for o in self.live_outputs]

        def work():
            """The outputs if they are no longer the ones that were arranged, and what went wrong."""
            now = self.backend.query()
            if hardware_signature(now) != hardware_signature(before) or not outputs_equivalent(now, before):
                return now, ''
            try:
                self.backend.dryrun(desired, before)
            except DisplayError as exc:
                return None, str(exc)
            try:
                # From here on the previous layout comes back by itself, even if this process hangs.
                self._arm_rollback(before, 5 * getattr(self.backend, 'timeout', 5) + 2)
                self.backend.apply(desired, before)
                # A disabled head can advertise no modes until the compositor
                # enables it. Pin its automatic choice for the Keep verification.
                automatic = [o for o in desired if o.enabled and o.active_mode() is None]
                if automatic:
                    actual = {o.name: o for o in self.backend.query()}
                    for output in automatic:
                        output.current_mode = actual[output.name].active_mode()
            except Exception as exc:
                self._roll_back(before)
                return None, f'Could not apply display settings: {exc}'
            return None, ''

        def done(result, error):
            self._applying = False
            if error is not None:
                self._show_banner(str(error), error=True)
                self._set_unavailable_state()
                return False
            now, problem = result
            if now is not None:
                self._apply_queried_outputs(now, self._revision)
                return False
            if problem:
                return self._apply_failed(problem)
            self._rollback_outputs = before
            self._applied_outputs = [o.clone() for o in desired]
            if immediate is not None:
                # Same readback and watchdog as Keep, without a sheet or a timer.
                self._confirming = True
                self._confirm_deadline = time.monotonic() + self.confirm_seconds
                return self.confirm_changes(finished=immediate)
            self._begin_confirmation()
            if self._watchdog:
                self._watchdog.set_deadline(self._confirm_deadline + self.watchdog_grace_seconds)
            if self._closed:
                self._on_window_closing()
            return True

        self._applying, self._closed = True, False
        self._update_action_buttons()
        return self._off_loop(work, done)

    def apply_auto_rotation(self, output_name: str | None, transform: str, finished=None) -> bool:
        """Turn a display the way its sensor says, with no confirmation sheet.

        finished(turned) follows, unless this returns False without trying.
        """
        if transform not in ('normal', '90', '180', '270'):
            return False
        if self._applying or self._confirming:
            return False

        def work():
            live = self.backend.query()
            enabled = [o for o in live if o.enabled]
            target = next((o for o in enabled if o.name == output_name), None) if output_name else None
            if target is None:
                target = next((o for o in enabled if is_internal_connector(o.name)), None)
            if target is None and len(enabled) == 1:
                target = enabled[0]
            if target is None:
                return False, None
            if target.transform == transform:
                return True, None
            desired = [o.clone() for o in live]
            next(o for o in desired if o.name == target.name).transform = transform
            self.backend.apply(desired, live, include_modes=False, require_supported_modes=False)
            return True, desired

        def done(result, _error):
            self._applying = False
            turned, desired = result or (False, None)
            if desired is not None:
                self.live_outputs = [o.clone() for o in desired]
                self.draft_outputs = [o.clone() for o in desired]
                self._sync_ui_from_draft()
                if callable(getattr(self, 'changed', None)):
                    self.changed()
            if finished is not None:
                finished(turned)
            return turned

        self._applying = True
        return self._off_loop(work, done)

    def _begin_confirmation(self) -> None:
        self._confirming = True
        self._confirm_remaining = self.confirm_seconds
        self._confirm_deadline = time.monotonic() + self.confirm_seconds
        self._update_action_buttons()

        dialog = Gtk.Dialog(
            title='Keep these display settings?',
            transient_for=self.window,
            modal=True,
            destroy_with_parent=True,
        )
        dialog.set_resizable(False)
        dialog.set_border_width(14)

        area = dialog.get_content_area()
        area.set_spacing(10)
        heading = Gtk.Label(xalign=0)
        heading.set_markup('<b>Keep these display settings?</b>')
        area.pack_start(heading, False, False, 0)

        self._confirm_label = Gtk.Label(label=self._confirmation_text(), xalign=0)
        self._confirm_label.set_line_wrap(True)
        self._confirm_label.set_max_width_chars(46)
        area.pack_start(self._confirm_label, False, False, 0)

        revert_btn = dialog.add_button('Revert Settings', Gtk.ResponseType.CANCEL)
        keep_btn = dialog.add_button('Keep Changes', Gtk.ResponseType.ACCEPT)
        keep_btn.get_style_context().add_class('displays-primary')
        # Safe default: pressing Enter or Escape blindly on a blank display reverts.
        dialog.set_default_response(Gtk.ResponseType.CANCEL)
        revert_btn.grab_focus()

        dialog.connect('response', self._on_confirm_response)
        dialog.connect('delete-event', lambda *_: (self._on_confirm_response(dialog, Gtk.ResponseType.CANCEL), True)[1])
        self._confirm_dialog = dialog
        dialog.show_all()

        self._confirm_timer_id = GLib.timeout_add(200, self._on_confirm_tick)

    def _confirmation_text(self) -> str:
        s = self._confirm_remaining
        unit = 'second' if s == 1 else 'seconds'
        return f'Previous display settings will be restored automatically in {s} {unit}.'

    def _on_confirm_tick(self) -> bool:
        if not self._confirming:
            self._confirm_timer_id = 0
            return False
        if self._checking:
            return True
        remaining = self._confirm_deadline - time.monotonic()
        if remaining <= 0.0:
            self._confirm_timer_id = 0
            self._revert_changes(reason='Display settings timed out and were restored automatically.')
            return False
        whole = max(1, math.ceil(remaining))
        if whole != self._confirm_remaining:
            self._confirm_remaining = whole
            if self._confirm_label is not None:
                self._confirm_label.set_text(self._confirmation_text())
        return True

    def _on_confirm_response(self, _dialog, response_id: int) -> None:
        if not self._confirming:
            return
        if response_id == Gtk.ResponseType.ACCEPT:
            self.confirm_changes()
        else:
            self._revert_changes(reason='Previous display settings were restored.')

    def _close_confirm_dialog(self) -> None:
        if self._confirm_timer_id:
            GLib.source_remove(self._confirm_timer_id)
            self._confirm_timer_id = 0
        dialog = self._confirm_dialog
        self._confirm_dialog = None
        self._confirm_label = None
        if dialog is not None:
            try:
                dialog.destroy()
            except Exception:
                pass

    def confirm_changes(self, *, finished=None) -> bool:
        """Confirm the applied display settings, disarm rollback, and persist if personal."""
        if not self._confirming or self._checking:
            return False
        preview, deadline = self._applied_outputs or [], self._confirm_deadline

        def work():
            """The outputs if they are still the ones that were previewed."""
            live = self._query_or_none() or []
            if (time.monotonic() >= deadline or not self._matches_preview(preview, live)
                    or (self._watchdog and not self._watchdog.active)):
                return None
            if self._watchdog:
                self._watchdog.disarm()
            return live

        def done(current_live, _error):
            self._checking = False
            if not current_live:
                self._revert_changes(reason='Display preview could not be verified. Previous settings restored.')
                return False
            self._confirming = False
            self._close_confirm_dialog()
            before = self._rollback_outputs
            self._rollback_outputs = None
            self._applied_outputs = None

            self.live_outputs = [o.clone() for o in current_live]
            self.draft_outputs = [o.clone() for o in current_live]
            self._last_topology = topology_signature(current_live)

            if self.personal:
                try:
                    self.store.save_confirmed(current_live, current_live)
                    self._show_banner('Display settings saved.', error=False)
                except (DisplayError, OSError) as exc:
                    self._show_banner(f'Display settings applied, but could not be saved: {exc}', error=True)
            else:
                self._show_banner('Display settings applied for this session.', error=False)

            if finished is not None:
                finished(before, current_live)
            self._sync_ui_from_draft()
            return True

        self._checking = True
        return self._off_loop(work, done)

    def _execute_rollback_backend(self, snapshot: list[DisplayOutput]) -> bool:
        """Restore `snapshot` through the backend, with a safe mode-less fallback."""
        try:
            self.backend.apply(snapshot, snapshot, include_modes=True, require_supported_modes=False)
            return True
        except DisplayError:
            try:
                self.backend.apply(snapshot, snapshot, include_modes=False, require_supported_modes=False)
                return True
            except DisplayError:
                # If a monitor was unplugged mid-confirmation, keep remaining monitors on.
                try:
                    live_now = self.backend.query()
                    live_names = {o.name for o in live_now}
                    filtered = [o.clone() for o in snapshot if o.name in live_names]
                    if filtered and not any(o.enabled for o in filtered):
                        filtered[0].enabled = True
                    if filtered:
                        self.backend.apply(filtered, live_now, include_modes=False, require_supported_modes=False)
                        return True
                except DisplayError:
                    pass
        return False

    def _revert_changes(self, *, reason: str = 'Previous display settings were restored.') -> bool:
        """Rollback unconfirmed display changes and disarm watchdog once restored."""
        if not self._confirming:
            return False
        self._confirming = False
        self._close_confirm_dialog()

        snapshot = self._rollback_outputs
        self._rollback_outputs = None
        self._applied_outputs = None

        def work():
            restored = self._roll_back(snapshot) if snapshot else False
            return restored, self._query_or_none() or snapshot

        def done(result, _error):
            self._applying = False
            restored, now = result or (False, snapshot)
            if self._destroyed:
                return restored
            if now:
                self.live_outputs = [o.clone() for o in now]
                self.draft_outputs = [o.clone() for o in now]
            if restored:
                self._show_banner(reason, error=False)
            else:
                self._show_banner('Could not verify display rollback; please check connections.', error=True)
            self._sync_ui_from_draft()
            return restored

        self._applying = True
        return self._off_loop(work, done)
