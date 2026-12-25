# SPDX-License-Identifier: GPL-2.0-or-later
"""Trusted discovery functions for packaged, llama-server compatible runtimes."""
from dataclasses import dataclass
import os
from pathlib import Path
import re

SERVER = 'llama-server'
_DRI = Path('/dev/dri')
_DRM = Path('/sys/class/drm')
_DRIVER_FILES = (Path('/sys'), Path('/usr/share/vulkan'), Path('/usr/share/libdrm'))


@dataclass(frozen=True)
class Device:
    """One launch candidate. Only code shipped with the shell constructs these."""
    id: str
    label: str
    runtime: Path
    options: tuple[str, ...]
    node: Path | None = None
    resources: tuple[Path, ...] = ()
    env: tuple[tuple[str, str], ...] = ()
    fingerprint: tuple[str, ...] = ()

    def available(self):
        server = self.runtime / SERVER
        if not server.is_file() or not os.access(server, os.X_OK):
            return False
        if self.node is not None:
            if not re.fullmatch(r'/dev/(?:dri/renderD|accel/accel)[0-9]+', str(self.node)):
                return False
            if (self.node.is_symlink() or not self.node.is_char_device()
                    or not os.access(self.node, os.R_OK | os.W_OK)):
                return False
        # Keep extra mounts and environment separate from arbitrary bwrap arguments.
        return (all(resource in _DRIVER_FILES for resource in self.resources)
                and all(name.startswith('GGML_') for name, _ in self.env))

    def signature(self):
        """Fingerprint the backend and its packaged libraries independently of UI wording."""
        return (self.id, self.node, self.options, self.resources, self.env, self.fingerprint,
                stamp(self.runtime / SERVER), tuple(stamp(lib) for lib in sorted(self.runtime.glob('*.so*'))))


def stamp(path):
    try:
        info = path.stat()
        return (str(path), info.st_size, info.st_mtime_ns)
    except OSError:
        return (str(path),)


def _read(path):
    try:
        return path.read_text().strip()
    except (OSError, UnicodeError):
        return ''


def cpu(runtime):
    return Device('cpu', 'CPU', runtime, ('--device', 'none', '--gpu-layers', '0'))


def vulkan(runtime, model_path):
    """Try devices reporting more dedicated memory first, one render node per sandbox."""
    nodes = []
    for node in _DRI.glob('renderD[0-9]*'):
        sys = _DRM / node.name / 'device'
        memory = _read(sys / 'mem_info_vram_total')
        nodes.append((int(memory) if memory.isdecimal() else 0, node, sys))
    if not nodes:
        return
    drivers = tuple(str(stamp(lib)) for lib in sorted(Path('/usr/lib').glob('*-linux-gnu/libvulkan*.so*')))
    for memory, node, sys in sorted(nodes, reverse=True):
        cards = (sys / 'drm').glob('card[0-9]*')
        number = next((card.name[4:] for card in cards if card.name[4:].isdigit()), None)
        label = f'GPU {number} · Vulkan' if number else f'Vulkan · {node.name}'
        # The PCI path survives changed card numbers and distinguishes identical GPUs.
        identity = str(sys.resolve()) if sys.exists() else node.name
        yield Device(f'vulkan:{identity}', label, runtime,
                     ('--device', 'Vulkan0', '--fit', 'on', '--fit-target', '768'),
                     node=node, resources=_DRIVER_FILES,
                     fingerprint=(_read(sys / 'vendor'), _read(sys / 'device'), str(memory), *drivers))


# A probe may filter by model, skip missing hardware, or choose a separate package.
# Never load code, launch arguments or device paths from settings or cached profiles.
ACCELERATORS = (vulkan,)


def discover(runtime, model_path):
    devices = {}
    fallback = cpu(runtime)
    for probe in ACCELERATORS:
        try:
            for device in probe(runtime, model_path):
                if device.id and device.id != fallback.id and device.available():
                    devices.setdefault(device.id, device)
        except (OSError, ValueError, RuntimeError):
            # Missing drivers or malformed metadata must leave other probes usable.
            continue
    # Reserve the CPU identity and its place at the end of the default order.
    if fallback.available():
        devices[fallback.id] = fallback
    return list(devices.values())
