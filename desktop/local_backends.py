# SPDX-License-Identifier: GPL-2.0-or-later
"""Trusted discovery functions for packaged inference runtimes."""
from dataclasses import dataclass, replace
from functools import cache
import os
from pathlib import Path
import re

import local_ryzen as ryzen

SERVER = 'llama-server'
_DRI = Path('/dev/dri')
_DRM = Path('/sys/class/drm')
_ACCEL = Path('/sys/class/accel')
_ARM_LIB = Path('/usr/lib/aarch64-linux-gnu')
_TREE = Path('/sys/firmware/devicetree/base')
_DSP = Path('/usr/share/hexagon-dsp')
_CDSP = Path('/dev/fastrpc-cdsp')
_HEAP = Path('/dev/dma_heap/system')
# Debian's hexagon-dsp-binaries board configurations. Don't guess from a
# Snapdragon marketing name or use an arbitrary board's unsigned DSP shell.
_DSP_BOARDS = {
    'Qualcomm Technologies, Inc. Hamoa IoT EVK': 'x1e80100/Qualcomm/Hamoa-IoT-EVK',
    'Qualcomm Technologies, Inc. Glymur CRD': 'glymur/Qualcomm/Glymur-CRD',
    'Qualcomm Technologies, Inc. Lemans EVK': 'sa8775p/Qualcomm/IQ9075-EVK',
    'Qualcomm Technologies, Inc. Monaco EVK': 'qcs8300/Qualcomm/IQ8275-EVK',
}
_INTEL_LIB = Path('/usr/lib/x86_64-linux-gnu')
_NPU_MODELS = {'qwen3-0.6b.gguf', 'qwen3-1.7b.gguf', 'qwen3-4b.gguf', 'gemma3-4b.gguf'}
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
    plugin: Path | None = None
    startup_seconds: int = 120
    requires_optimization: bool = False
    fastflow: bool = False

    @property
    def backend(self):
        return self.id.partition(':')[0]

    def available(self):
        server = self.runtime / ('flm-real' if self.fastflow else SERVER)
        if not server.is_file() or not os.access(server, os.X_OK):
            return False
        if self.backend == 'hexagon':
            if self.node != _CDSP or not (_matches_device(_CDSP, 'misc', os.R_OK)
                                          and _matches_device(_HEAP, 'dma_heap', os.R_OK | os.W_OK)):
                return False
        elif self.node is not None:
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
        if self.fastflow:
            return (self.id, self.node, self.fingerprint, stamp(self.runtime/'flm-real'))
        signature = (self.id, self.node, self.options, self.resources, self.env, self.fingerprint,
                     stamp(self.runtime / SERVER), tuple(stamp(lib) for lib in sorted(self.runtime.glob('*.so*'))))
        if self.plugin:
            signature += tuple(stamp(lib) for lib in sorted(self.plugin.parent.glob('*.so*')))
        return signature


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


def _matches_device(node, subsystem, access):
    if node.is_symlink() or not node.is_char_device() or not os.access(node, access):
        return False
    number = node.stat().st_rdev
    return _read(Path('/sys/class')/subsystem/node.name/'dev') == f'{os.major(number)}:{os.minor(number)}'


def cpu(runtime):
    return Device('cpu', 'CPU', runtime, ('--device', 'none', '--gpu-layers', '0'))


def main_memory(device):
    """Whether a processor works from the computer's main memory, not from a graphics card's own."""
    if device.backend == 'cpu':
        return True
    if device.backend != 'vulkan' or device.node is None:
        return False
    sys = _DRM / device.node.name / 'device'
    vendor = _read(sys / 'vendor')
    if vendor == '0x1002':
        # amdgpu names the maker of a card's memory chips. Built-in graphics have none.
        return not (sys / 'mem_info_vram_vendor').exists()
    if vendor == '0x8086':
        return sys.resolve().name.startswith('0000:00:')
    return not vendor  # graphics in a system on a chip are not on PCI


def nvidia():
    return any(_read(_DRM / node.name / 'device/vendor') == '0x10de' for node in _DRI.glob('renderD[0-9]*'))


def _intel_or_amd_vram(sys: Path) -> int:
    for name in ('mem_info_vram_total', 'local_memory_total_bytes'):
        raw = _read(sys / name)
        if raw.isdecimal():
            return int(raw)
    # Some Intel discrete drivers expose local memory through gt0/addr_range.
    raw = _read(sys / 'gt/gt0/addr_range')
    if raw.isdecimal():
        return int(raw)
    return 0


def graphics_memory():
    """Bytes on the largest AMD or Intel discrete card reporting dedicated VRAM."""
    sizes = (_intel_or_amd_vram(_DRM / node.name / 'device') for node in _DRI.glob('renderD[0-9]*'))
    return max(sizes, default=0)


def vulkan(runtime, model_path):
    """Order Vulkan render nodes for the given model, one node per sandbox.

    Dedicated VRAM is preferred when it fits the model. On hybrid laptops where
    a small discrete card cannot hold a large model, prefer an integrated GPU
    using main memory before the undersized card when RAM has headroom.
    """
    nodes = []
    for node in _DRI.glob('renderD[0-9]*'):
        sys = _DRM / node.name / 'device'
        memory = _intel_or_amd_vram(sys)
        nodes.append((memory, node, sys))
    if not nodes:
        return
    try:
        model_size = model_path.stat().st_size if model_path and model_path.is_file() else 0
    except OSError:
        model_size = 0
    try:
        ram = os.sysconf('SC_PHYS_PAGES') * os.sysconf('SC_PAGE_SIZE')
    except (OSError, ValueError):
        ram = 0
    fit_needed = model_size + (1024 << 20) if model_size else 0
    ram_ok = bool(model_size and ram >= model_size + (2048 << 20))

    def _is_shared(sys_path):
        vendor = _read(sys_path / 'vendor')
        if vendor == '0x1002':
            return not (sys_path / 'mem_info_vram_vendor').exists()
        if vendor == '0x8086':
            return sys_path.resolve().name.startswith('0000:00:')
        return not vendor

    def _sort_key(item):
        memory, node, sys_path = item
        if model_size:
            shared = _is_shared(sys_path)
            fits_vram = memory >= fit_needed
            if fits_vram:
                return (2, memory, node.name)
            if shared and ram_ok:
                return (1, memory, node.name)
            return (0, memory, node.name)
        return (0, memory, node.name)

    drivers = tuple(str(stamp(lib)) for lib in sorted(Path('/usr/lib').glob('*-linux-gnu/libvulkan*.so*')))
    for memory, node, sys in sorted(nodes, key=_sort_key, reverse=True):
        cards = (sys / 'drm').glob('card[0-9]*')
        number = next((card.name[4:] for card in cards if card.name[4:].isdigit()), None)
        label = f'GPU {number} · Vulkan' if number else f'Vulkan · {node.name}'
        # The PCI path survives changed card numbers and distinguishes identical GPUs.
        identity = str(sys.resolve()) if sys.exists() else node.name
        yield Device(f'vulkan:{identity}', label, runtime,
                     ('--device', 'Vulkan0', '--fit', 'on', '--fit-target', '768'),
                     node=node, resources=_DRIVER_FILES,
                     fingerprint=(_read(sys / 'vendor'), _read(sys / 'device'), str(memory), *drivers))


def intel_npu(runtime, model_path):
    """Only offer the optional OpenVINO package to matching, driver-bound devices."""
    if os.uname().machine != 'x86_64' or model_path.name not in _NPU_MODELS:
        return
    plugin = runtime.with_name('inference-openvino')
    if not all((plugin / name).is_file() for name in (
            'libggml-openvino.so', 'libopenvino.so.2651', 'libopenvino_intel_npu_plugin.so')):
        return
    drivers = [_INTEL_LIB / 'libze_loader.so.1', _INTEL_LIB / 'libze_intel_npu.so.1']
    if not all(lib.is_file() for lib in drivers):
        return
    # Intel ships either a compiler and loader pair or a single older library.
    compiler = [_INTEL_LIB / 'libopenvino_intel_npu_compiler.so',
                _INTEL_LIB / 'libopenvino_intel_npu_compiler_loader.so']
    if not all(lib.is_file() for lib in compiler):
        compiler = [_INTEL_LIB / 'libnpu_driver_compiler.so']
        if not compiler[0].is_file():
            return
    libraries = tuple(str(stamp(lib)) for lib in drivers + compiler)
    for accel in sorted(_ACCEL.glob('accel[0-9]*')):
        sys = accel / 'device'
        if _read(sys / 'vendor') != '0x8086' or (sys / 'driver').resolve().name != 'intel_vpu':
            continue
        # Only the NPU plugin ships in this directory. Require the corresponding
        # ggml device too, so a failed dlopen cannot turn this into a CPU trial.
        yield Device(f'openvino:{sys.resolve()}', 'Intel NPU · OpenVINO', runtime,
                     ('--device', 'OPENVINO0', '--gpu-layers', 'all', '--fit', 'off'),
                     node=Path('/dev/accel') / accel.name, resources=(Path('/sys'),),
                     env=(('GGML_OPENVINO_DEVICE', 'NPU'), ('GGML_OPENVINO_COMPILATION_NUM_THREADS', '4')),
                     plugin=plugin / 'libggml-openvino.so', fingerprint=('verify-offload-v1', _read(sys / 'device'), *libraries),
                     startup_seconds=300, requires_optimization=True)


@cache
def _has_avx512():
    return 'avx512f' in _read(Path('/proc/cpuinfo')).split()


def ryzen_devices(runtime, key):
    """Offer downloads only on a usable XDNA 2 device with the matching add-on."""
    bundle = ryzen.BUNDLES.get(key)
    engine = runtime.with_name('inference-ryzen')
    if not bundle or os.uname().machine != 'x86_64' or not (engine/'flm-real').is_file():
        return
    kernels = engine/'xclbins'/bundle[0]
    if not kernels.is_dir() or not _has_avx512():
        return
    for accel in sorted(_ACCEL.glob('accel[0-9]*')):
        sys = accel / 'device'
        if (_read(sys/'vendor') != '0x1022' or _read(sys/'device') != '0x17f0'
                or (sys/'driver').resolve().name != 'amdxdna'):
            continue
        yield Device(f'ryzen:{sys.resolve()}', 'Ryzen AI · NPU', engine, (),
                     node=Path('/dev/accel') / accel.name, resources=(Path('/sys'),),
                     fastflow=True, requires_optimization=True,
                     fingerprint=(bundle[1], _read(sys/'revision'), str(stamp(kernels))))


def amd_npu(runtime, model_path):
    if model_path.suffix != '.gguf' or model_path.stem not in ryzen.BUNDLES:
        return
    for device in ryzen_devices(runtime, model_path.stem):
        files = []
        for path, _, _, size, _ in ryzen.files(model_path.parent, model_path.stem):
            if path.is_symlink() or not path.is_file() or path.stat().st_size != size:
                return
            files.append(str(stamp(path)))
        yield replace(device, fingerprint=device.fingerprint + tuple(files))


def snapdragon(runtime, model_path):
    """Only the two dense Q8_0 text GGUFs are candidates for the local b13368 build."""
    if os.uname().machine != 'aarch64' or model_path.name not in ('qwen3-0.6b.gguf', 'qwen3-1.7b.gguf'):
        return
    engine = runtime.with_name('inference-snapdragon')
    loader = _ARM_LIB/'libOpenCL.so.1'
    # Both accelerators are direct dependencies, even when only one is selected.
    if not loader.is_file() or not all((engine/name).is_file() for name in (
            SERVER, 'libggml-hexagon.so.1', 'libggml-opencl.so.1', 'libllama-server-impl.so')):
        return
    # The upstream Linux binary targets armv8.2-a+fp16+dotprod.
    if not {'asimdhp', 'fphp', 'asimddp'} <= set(_read(Path('/proc/cpuinfo')).split()):
        return
    board = _read(_TREE/'model').rstrip('\0')
    compatible = _read(_TREE/'compatible').split('\0')
    if not any(item.startswith('qcom,') for item in compatible):
        return
    base = (board, *compatible, str(stamp(loader)))
    options = ('--gpu-layers', 'all', '--fit', 'off')
    driver = _ARM_LIB/'libcdsprpc.so.1'
    firmware = _DSP/_DSP_BOARDS[board]/'dsp/cdsp' if board in _DSP_BOARDS else None
    if (firmware and driver.is_file() and (firmware/'fastrpc_shell_unsigned_3').is_file()
            and all((engine/f'libggml-htp-v{arch}.so').is_file() for arch in (73, 75, 79, 81, 85))):
        yield Device('hexagon:cdsp', 'Hexagon NPU (experimental)', engine,
                     ('--device', 'HTP0', *options),
                     node=_CDSP, resources=(Path('/sys'),),
                     env=(('GGML_HEXAGON_DEVICES', 'HTP0'), ('GGML_HEXAGON_PROFILE', '1')),
                     fingerprint=(*base, str(stamp(driver)), str(stamp(firmware/'fastrpc_shell_unsigned_3'))),
                     requires_optimization=True)

    icd = _ARM_LIB/'libOpenCL_adreno.so.1'
    if not icd.is_file():
        return
    for node in sorted(_DRI.glob('renderD[0-9]*')):
        sys = _DRM/node.name/'device'
        if (sys/'driver').resolve().name not in ('msm', 'msm_drm'):
            continue
        yield Device(f'adreno:{sys.resolve()}', 'Adreno OpenCL (experimental)', engine,
                     ('--device', 'GPUOpenCL', *options), node=node, resources=(Path('/sys'),),
                     fingerprint=(*base, str(stamp(icd)), _read(sys/'uevent')),
                     requires_optimization=True)


# A probe may filter by model, skip missing hardware, or choose a separate package.
# Never load code, launch arguments or device paths from settings or cached profiles.
ACCELERATORS = (intel_npu, amd_npu, snapdragon, vulkan)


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
