# SPDX-License-Identifier: GPL-2.0-or-later
"""Automatic screen rotation backed by the system orientation sensor or Linux IIO."""
from __future__ import annotations

import json
import math
import os
from pathlib import Path
import tempfile

try:
    from gi.repository import Gio, GLib
except (ImportError, ValueError):  # pragma: no cover - pure unit tests
    Gio = GLib = None

SENSOR_SERVICE = 'net.hadess.SensorProxy'
SENSOR_PATH = '/net/hadess/SensorProxy'
SENSOR_IFACE = 'net.hadess.SensorProxy'
PREF_FILENAME = 'lumenstep-autorotate.json'
TEST_FILENAME = 'lumen-autorotate-test.json'
DEBOUNCE_MS = 250
IIO_POLL_MS = 750

ORIENTATION_TO_TRANSFORM: dict[str, str] = {
    'normal': 'normal',
    'left-up': '90',
    'bottom-up': '180',
    'right-up': '270',
}


def default_config_path() -> Path:
    xdg = (os.environ.get('XDG_CONFIG_HOME') or '').strip()
    base = Path(xdg) if xdg.startswith('/') else Path.home() / '.config'
    return base / PREF_FILENAME


def _parse_mount_matrix(raw: str) -> tuple[float, ...] | None:
    try:
        vals = [float(part.strip()) for part in raw.replace(';', ',').split(',') if part.strip()]
    except ValueError:
        return None
    if len(vals) != 9:
        return None
    return tuple(vals)


def accel_to_orientation(x: float, y: float, z: float, *, threshold: float = 0.55) -> str | None:
    """Map a normalized acceleration vector (g units) to a discrete orientation."""
    mag = math.sqrt(x * x + y * y + z * z)
    if mag < 1e-3:
        return None
    nx, ny, nz = x / mag, y / mag, z / mag
    # Ignore flat-on-table poses so screen doesn't jitter while lying flat.
    if abs(nz) > 0.85:
        return None
    if abs(nx) >= abs(ny) and abs(nx) >= threshold:
        return 'right-up' if nx > 0 else 'left-up'
    if abs(ny) > abs(nx) and abs(ny) >= threshold:
        return 'normal' if ny < 0 else 'bottom-up'
    return None


def find_iio_accelerometer(root: Path = Path('/sys/bus/iio/devices')) -> Path | None:
    """Return the first sysfs IIO accelerometer device directory, or None."""
    try:
        entries = sorted(root.glob('iio:device*'))
    except OSError:
        return None
    for dev in entries:
        if ((dev / 'in_accel_x_raw').is_file()
                and (dev / 'in_accel_y_raw').is_file()
                and (dev / 'in_accel_z_raw').is_file()):
            return dev
    return None


def read_iio_orientation(dev: Path) -> str | None:
    """Read raw x/y/z acceleration from sysfs and apply scale & mount_matrix."""
    try:
        rx = float((dev / 'in_accel_x_raw').read_text(encoding='utf-8').strip())
        ry = float((dev / 'in_accel_y_raw').read_text(encoding='utf-8').strip())
        rz = float((dev / 'in_accel_z_raw').read_text(encoding='utf-8').strip())
        scale_path = dev / 'in_accel_scale'
        scale = float(scale_path.read_text(encoding='utf-8').strip()) if scale_path.is_file() else 1.0
    except (OSError, ValueError):
        return None
    x, y, z = rx * scale, ry * scale, rz * scale
    matrix_path = dev / 'mount_matrix'
    if matrix_path.is_file():
        try:
            m = _parse_mount_matrix(matrix_path.read_text(encoding='utf-8'))
        except OSError:
            m = None
        if m is not None:
            x, y, z = (
                m[0] * x + m[1] * y + m[2] * z,
                m[3] * x + m[4] * y + m[5] * z,
                m[6] * x + m[7] * y + m[8] * z,
            )
    # Convert m/s^2 to approximate g units when scale outputs SI units.
    norm_div = 9.81 if math.sqrt(x * x + y * y + z * z) > 2.5 else 1.0
    return accel_to_orientation(x / norm_div, y / norm_div, z / norm_div)


def load_enabled(path: Path | None = None, *, default: bool = True) -> bool:
    if path is None or not path.is_file():
        return default
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return default
    if isinstance(data, dict) and isinstance(data.get('enabled'), bool):
        return data['enabled']
    return default


def save_enabled(enabled: bool, path: Path) -> bool:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps({'version': 1, 'enabled': bool(enabled)}, indent=2) + '\n'
        fd, tmp_name = tempfile.mkstemp(prefix='.autorotate-', suffix='.tmp', dir=str(path.parent))
        try:
            with os.fdopen(fd, 'w', encoding='utf-8') as handle:
                handle.write(payload)
            os.chmod(tmp_name, 0o600)
            os.replace(tmp_name, path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
        return True
    except OSError:
        return False


class AutoRotateController:
    """Tracks hardware screen orientation and applies transforms immediately."""

    def __init__(
        self,
        desktop,
        *,
        runtime: Path | None = None,
        personal: bool = False,
        config_path: Path | None = None,
        iio_root: Path = Path('/sys/bus/iio/devices'),
        on_change=None,
        apply_transform=None,
    ) -> None:
        self.desktop = desktop
        self.runtime = Path(runtime) if runtime is not None else Path(
            os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR', '/tmp')
        )
        self.personal = bool(personal)
        self.config_path = (
            Path(config_path) if config_path is not None else (default_config_path() if self.personal else None)
        )
        self.iio_root = Path(iio_root)
        self._on_change = on_change
        self._apply_transform = apply_transform

        self.enabled = load_enabled(self.config_path, default=True)
        self.available = False
        self.orientation = 'normal'
        self.transform = 'normal'
        self._backend = 'none'
        self._locked = (self.runtime / 'locked').exists()
        self._claimed = False       # what the sensor was last asked for
        self._claims = 0
        self._latest = 'normal'     # what it last said, also while the display is still turning
        self._turning = False
        self._proxy = None
        self._proxy_sig = 0
        self._iio_dev: Path | None = None
        self._iio_timer = 0
        self._debounce_timer = 0
        self._pending_orientation = ''
        self._test_monitor = None
        self._test_path = self.runtime / TEST_FILENAME
        self._lock_monitor = None
        self._destroyed = False

        self._watch_lock()
        self._init_backend()

    def _notify(self) -> None:
        if callable(self._on_change):
            try:
                self._on_change()
            except Exception:
                pass
        settings = getattr(self.desktop, 'settings', None)
        if settings is not None:
            qs = getattr(settings, 'quick_settings', None)
            if getattr(qs, '_is_quick_settings', False) is True:
                qs.on_external_change()
            if getattr(settings, 'channel', None):
                settings.publish()

    def _watch_lock(self) -> None:
        if Gio is None:
            return
        try:
            self._lock_monitor = Gio.File.new_for_path(str(self.runtime)).monitor_directory(
                Gio.FileMonitorFlags.NONE, None
            )
            self._lock_monitor.connect('changed', self._on_runtime_changed)
        except Exception:
            self._lock_monitor = None

    def _on_runtime_changed(self, _monitor, file_obj, _other, _event) -> None:
        if file_obj is None:
            return
        name = file_obj.get_basename()
        if name == 'locked':
            locked = (self.runtime / 'locked').exists()
            if locked != self._locked:
                self._locked = locked
                self._sync_polling()
                self._notify()
        elif name == TEST_FILENAME and self._backend == 'test':
            self._read_test_file()

    def _init_backend(self) -> None:
        if os.getenv('LUMEN_AUTOROTATE_TEST') == '1':
            self._backend = 'test'
            if Gio is not None:
                try:
                    self._test_monitor = Gio.File.new_for_path(str(self._test_path)).monitor_file(
                        Gio.FileMonitorFlags.NONE, None
                    )
                    self._test_monitor.connect('changed', lambda *_: self._read_test_file())
                except Exception:
                    self._test_monitor = None
            self._read_test_file()
            return

        if Gio is not None and (
            os.getenv('LUMEN_SENSOR_BUS', '').strip().lower() == 'session'
            or (self.personal and 'DBUS_SYSTEM_BUS_ADDRESS' in os.environ)
        ):
            if self._connect_sensor_proxy():
                return

        self._iio_dev = find_iio_accelerometer(self.iio_root)
        if self._iio_dev is not None:
            self._backend = 'iio'
            self.available = True
            self._sync_polling()
            return

        self._backend = 'none'
        self.available = False

    def _connect_sensor_proxy(self) -> bool:
        try:
            use_session = os.getenv('LUMEN_SENSOR_BUS', '').strip().lower() == 'session'
            bus_type = Gio.BusType.SESSION if use_session else Gio.BusType.SYSTEM
            proxy = Gio.DBusProxy.new_for_bus_sync(
                bus_type,
                Gio.DBusProxyFlags.NONE,
                None,
                SENSOR_SERVICE,
                SENSOR_PATH,
                SENSOR_IFACE,
                None,
            )
            has_prop = proxy.get_cached_property('HasAccelerometer')
            if has_prop is None:
                return False
            self._proxy = proxy
            self._backend = 'dbus'
            self.available = bool(has_prop.unpack())
            self._proxy_sig = proxy.connect('g-properties-changed', self._on_proxy_changed)
            self._sync_polling()
            return self.available
        except Exception:
            self._proxy = None
            return False

    def _on_proxy_changed(self, proxy, changed, _invalidated) -> None:
        props = changed.unpack() if changed is not None else {}
        if 'HasAccelerometer' in props:
            self.available = bool(props['HasAccelerometer'])
            self._sync_polling()
            self._notify()
        if 'AccelerometerOrientation' in props:
            self.handle_orientation(str(props['AccelerometerOrientation']))

    def _read_test_file(self) -> None:
        if not self._test_path.is_file():
            self.available = False
            self._notify()
            return
        try:
            data = json.loads(self._test_path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return
        if not isinstance(data, dict):
            return
        if 'available' in data:
            self.available = bool(data['available'])
        orient = data.get('orientation')
        if isinstance(orient, str) and orient in ORIENTATION_TO_TRANSFORM:
            self.handle_orientation(orient, immediate=bool(data.get('immediate')))
        self._notify()

    def _sync_polling(self) -> None:
        active = self.enabled and self.available and not self._locked and not self._destroyed
        if self._backend == 'dbus' and self._proxy is not None:
            if active and not self._claimed:
                self._ask_sensor(True)
            elif not active and self._claimed:
                self._ask_sensor(False)
        elif self._backend == 'iio' and self._iio_dev is not None and GLib is not None:
            if active and not self._iio_timer:
                self._iio_timer = GLib.timeout_add(IIO_POLL_MS, self._poll_iio)
            elif not active and self._iio_timer:
                GLib.source_remove(self._iio_timer)
                self._iio_timer = 0

    def _ask_sensor(self, claim: bool) -> None:
        """Start or stop the sensor. It answers in order, and the panel never waits for it."""
        self._claimed = claim
        self._claims += 1
        self._proxy.call('ClaimAccelerometer' if claim else 'ReleaseAccelerometer', None,
                         Gio.DBusCallFlags.NONE, 5000, None, self._sensor_answered, self._claims)

    def _sensor_answered(self, proxy, answer, claim: int) -> None:
        try:
            proxy.call_finish(answer)
        except GLib.Error:
            # Asked again the next time something changes.
            if claim == self._claims:
                self._claimed = False
            return
        if claim == self._claims and self._claimed:
            now = proxy.get_cached_property('AccelerometerOrientation')
            if now is not None:
                self.handle_orientation(str(now.unpack()))

    def _poll_iio(self) -> bool:
        if self._destroyed or not self.enabled or self._locked or self._iio_dev is None:
            self._iio_timer = 0
            return False
        orient = read_iio_orientation(self._iio_dev)
        if orient is not None:
            self.handle_orientation(orient)
        return True

    def handle_orientation(self, orientation: str, *, immediate: bool = False) -> bool:
        if not self.enabled or not self.available or self._locked:
            return False
        if orientation not in ORIENTATION_TO_TRANSFORM:
            return False
        self._latest = orientation
        if orientation == self.orientation and ORIENTATION_TO_TRANSFORM[orientation] == self.transform:
            if self._debounce_timer and GLib is not None:
                GLib.source_remove(self._debounce_timer)
                self._debounce_timer = 0
            self._pending_orientation = ''
            return False
        self._pending_orientation = orientation
        if immediate or GLib is None:
            return self._commit_orientation(orientation)
        if self._debounce_timer:
            GLib.source_remove(self._debounce_timer)
        self._debounce_timer = GLib.timeout_add(DEBOUNCE_MS, self._on_debounce_fired)
        return True

    def _on_debounce_fired(self) -> bool:
        self._debounce_timer = 0
        orient = self._pending_orientation
        self._pending_orientation = ''
        if orient:
            self._commit_orientation(orient)
        return False

    def _commit_orientation(self, orientation: str) -> bool:
        if not self.enabled or self._locked:
            return False
        target = ORIENTATION_TO_TRANSFORM.get(orientation)
        if not target:
            return False
        if self._turning:
            return False    # finished() goes on to the latest orientation
        def finished(ok):
            self._turning = False
            if ok:
                self.orientation = orientation
                self.transform = target
                self._notify()
                if self._latest != orientation:
                    self.handle_orientation(self._latest)
        self._turning = True
        if callable(self._apply_transform):
            ok = bool(self._apply_transform(None, target))
            finished(ok)
            return ok
        displays = getattr(getattr(self.desktop, 'settings', None), 'displays', None)
        if displays is None or not displays.apply_auto_rotation(None, target, finished):
            self._turning = False
            return False
        return True

    def set_enabled(self, value: bool) -> None:
        want = bool(value)
        if want == self.enabled:
            return
        self.enabled = want
        if self.config_path is not None:
            save_enabled(self.enabled, self.config_path)
        if not self.enabled and self._debounce_timer and GLib is not None:
            GLib.source_remove(self._debounce_timer)
            self._debounce_timer = 0
            self._pending_orientation = ''
        self._sync_polling()
        self._notify()

    def toggle(self) -> None:
        self.set_enabled(not self.enabled)

    def snapshot(self) -> dict:
        return {
            'available': int(self.available),
            'enabled': int(self.enabled),
            'locked': int(not self.enabled),
            'orientation': self.orientation,
            'transform': self.transform,
        }

    def shutdown(self) -> None:
        self._destroyed = True
        if self._debounce_timer and GLib is not None:
            GLib.source_remove(self._debounce_timer)
            self._debounce_timer = 0
        if self._iio_timer and GLib is not None:
            GLib.source_remove(self._iio_timer)
            self._iio_timer = 0
        self._sync_polling()
        if self._proxy is not None and self._proxy_sig:
            try:
                self._proxy.disconnect(self._proxy_sig)
            except Exception:
                pass
            self._proxy_sig = 0
        self._test_monitor = None
        self._lock_monitor = None
