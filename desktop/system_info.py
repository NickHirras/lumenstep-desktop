# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only hardware, firmware, storage and brand detection for System Settings → About."""
from datetime import date
import os
from pathlib import Path
import platform
import re
import shutil
import socket
import subprocess

SYS_ROOT = Path('/sys')
PROC_ROOT = Path('/proc')
ETC_ROOT = Path('/etc')
PCI_IDS_PATHS = (
    Path('/usr/share/misc/pci.ids'),
    Path('/usr/share/hwdata/pci.ids'),
)

# Common unpopulated SMBIOS / DMI placeholder strings to ignore.
_PLACEHOLDERS = frozenset({
    '', 'none', 'n/a', 'na', 'unknown', 'default', 'default string',
    'not defined', 'not specified', 'not available', 'not applicable',
    'to be filled by o.e.m.', 'to be filled by o.e.m', 'o.e.m.', 'oem',
    'system manufacturer', 'system product name', 'system version',
    'system serial number', 'base board serial number', 'chassis serial number',
    'chassis manufacturer', 'chassis version', 'no asset information',
    'type1productconfigid', '00000000', 'ffffffff', '0', 'x.x', '1.0',
})

# SMBIOS Table 3 Chassis Types (DMTF DSP0134).
_CHASSIS_TYPES = {
    1: ('Other', 'desktop'),
    2: ('Unknown', 'desktop'),
    3: ('Desktop', 'desktop'),
    4: ('Low-Profile Desktop', 'desktop'),
    5: ('Pizza Box', 'desktop'),
    6: ('Mini Tower', 'desktop'),
    7: ('Tower', 'desktop'),
    8: ('Portable', 'laptop'),
    9: ('Laptop', 'laptop'),
    10: ('Notebook', 'laptop'),
    11: ('Hand Held', 'tablet'),
    12: ('Docking Station', 'desktop'),
    13: ('All-in-One', 'all-in-one'),
    14: ('Sub Notebook', 'laptop'),
    15: ('Space-Saving Desktop', 'desktop'),
    16: ('Lunch Box', 'desktop'),
    17: ('Main Server Chassis', 'server'),
    23: ('Rack Mount Chassis', 'server'),
    24: ('Sealed-Case PC', 'desktop'),
    30: ('Tablet', 'tablet'),
    31: ('Convertible', 'laptop'),
    32: ('Detachable', 'laptop'),
    35: ('Mini PC', 'desktop'),
    36: ('Stick PC', 'desktop'),
}

# Brand definitions: id, display badge, primary accent hex, secondary accent hex.
BRANDS = {
    'lenovo-thinkpad': dict(
        id='lenovo-thinkpad',
        badge='LENOVO · THINKPAD',
        vendor='Lenovo',
        accent='E2231A',
    ),
    'lenovo': dict(
        id='lenovo',
        badge='LENOVO',
        vendor='Lenovo',
        accent='E2231A',
    ),
    'dell': dict(
        id='dell',
        badge='DELL',
        vendor='Dell',
        accent='007DB8',
    ),
    'hp': dict(
        id='hp',
        badge='HP',
        vendor='HP',
        accent='0096D6',
    ),
    'framework': dict(
        id='framework',
        badge='FRAMEWORK',
        vendor='Framework',
        accent='F15A24',
    ),
    'apple': dict(
        id='apple',
        badge='APPLE',
        vendor='Apple',
        accent='6E6E73',
    ),
    'system76': dict(
        id='system76',
        badge='SYSTEM76',
        vendor='System76',
        accent='D97706',
    ),
    'asus': dict(
        id='asus',
        badge='ASUS',
        vendor='ASUS',
        accent='00539B',
    ),
    'microsoft': dict(
        id='microsoft',
        badge='MICROSOFT',
        vendor='Microsoft',
        accent='0078D4',
    ),
    'acer': dict(
        id='acer',
        badge='ACER',
        vendor='Acer',
        accent='65A30D',
    ),
    'vm': dict(
        id='vm',
        badge='VIRTUAL MACHINE',
        vendor='',
        accent='64738B',
    ),
    'generic': dict(
        id='generic',
        badge='LUMENSTEP',
        vendor='',
        accent='',
    ),
}

_PCI_VENDORS = {
    '1002': 'AMD',
    '10de': 'NVIDIA',
    '8086': 'Intel',
    '1af4': 'Virtio',
    '1234': 'QEMU',
    '15ad': 'VMware',
    '80ee': 'VirtualBox',
    '1b36': 'QEMU',
}

_VM_TOKENS = (
    'qemu', 'kvm', 'bochs', 'vmware', 'virtualbox', 'innotek', 'xen',
    'parallels', 'hyper-v', 'virtual machine', 'openstack', 'bhyve',
    'standard pc (q35', 'standard pc (i440fx',
)


def _clean(value):
    if value is None:
        return ''
    text = re.sub(r'\s+', ' ', str(value)).strip()
    text = re.sub(r'\(\s+', '(', text)
    text = re.sub(r'\s+\)', ')', text)
    if text.lower() in _PLACEHOLDERS:
        return ''
    return text


def _read_text(path):
    try:
        return Path(path).read_text(encoding='utf-8', errors='replace').strip()
    except OSError:
        return None


def _read_dmi_field(dmi_dir, name):
    """Return (cleaned_value, protected_bool) for a DMI sysfs attribute."""
    path = Path(dmi_dir) / name
    try:
        raw = path.read_text(encoding='utf-8', errors='replace').strip()
        return _clean(raw), False
    except PermissionError:
        return '', True
    except OSError:
        return '', False


def _format_bytes_si(num_bytes):
    """Format storage capacity using decimal units (GB / TB), matching drive labels."""
    if not num_bytes or num_bytes <= 0:
        return ''
    units = ('B', 'KB', 'MB', 'GB', 'TB', 'PB')
    value = float(num_bytes)
    idx = 0
    while value >= 1000.0 and idx < len(units) - 1:
        value /= 1000.0
        idx += 1
    if idx == 0:
        return f'{int(value)} B'
    if value >= 100:
        return f'{value:.0f} {units[idx]}'
    if value >= 10:
        formatted = f'{value:.1f}'.rstrip('0').rstrip('.')
        return f'{formatted} {units[idx]}'
    formatted = f'{value:.2f}'.rstrip('0').rstrip('.')
    return f'{formatted} {units[idx]}'


def _format_bytes_iec(num_bytes):
    """Format memory capacity using binary units (MiB / GiB) or exact GiB when power-of-two."""
    if not num_bytes or num_bytes <= 0:
        return ''
    gib = num_bytes / (1024 ** 3)
    if gib >= 1.0:
        rounded = round(gib)
        if abs(gib - rounded) < 0.02:
            return f'{rounded} GB'
        return f'{gib:.1f} GiB'
    mib = num_bytes / (1024 ** 2)
    return f'{round(mib)} MB'


def format_dmi_date(raw):
    """Format SMBIOS MM/DD/YYYY (or YYYY-MM-DD) into a readable date string."""
    text = _clean(raw)
    if not text:
        return ''
    m = re.fullmatch(r'(\d{1,2})/(\d{1,2})/(\d{2,4})', text)
    if m:
        month, day, year = int(m.group(1)), int(m.group(2)), int(m.group(3))
        if year < 100:
            year += 2000 if year < 80 else 1900
        try:
            return date(year, month, day).strftime('%B %-d, %Y')
        except ValueError:
            return text
    m = re.fullmatch(r'(\d{4})-(\d{1,2})-(\d{1,2})', text)
    if m:
        try:
            return date(int(m.group(1)), int(m.group(2)), int(m.group(3))).strftime('%B %-d, %Y')
        except ValueError:
            return text
    return text


def format_uptime(seconds):
    if seconds is None or seconds < 0:
        return ''
    total = int(seconds)
    days, rem = divmod(total, 86400)
    hours, rem = divmod(rem, 3600)
    minutes = rem // 60
    parts = []
    if days:
        parts.append(f'{days} day' + ('' if days == 1 else 's'))
    if hours:
        parts.append(f'{hours} hour' + ('' if hours == 1 else 's'))
    if minutes or not parts:
        parts.append(f'{minutes} minute' + ('' if minutes == 1 else 's'))
    return ', '.join(parts)


def detect_brand(vendor='', product='', family='', version='', board_vendor=''):
    """Identify recognized hardware brands for bespoke styling and vector emblems."""
    combined = ' '.join(filter(None, (vendor, product, family, version, board_vendor))).lower()
    vendor_low = (vendor or board_vendor or '').lower()

    if any(tok in combined for tok in _VM_TOKENS):
        return dict(BRANDS['vm'])

    if 'framework' in combined:
        return dict(BRANDS['framework'])
    if 'lenovo' in vendor_low or any(k in combined for k in ('thinkpad', 'thinkbook', 'ideapad', 'thinkcentre', 'thinkstation', 'legion')):
        if 'thinkpad' in combined:
            return dict(BRANDS['lenovo-thinkpad'])
        return dict(BRANDS['lenovo'])
    if 'apple' in vendor_low or any(k in combined for k in ('macbook', 'imac', 'mac mini', 'mac studio', 'mac pro')):
        return dict(BRANDS['apple'])
    if 'dell' in vendor_low or any(k in combined for k in ('alienware', 'optiplex', 'latitude', 'precision')):
        return dict(BRANDS['dell'])
    if (vendor_low in ('hp', 'hp inc.', 'hp inc', 'hewlett-packard', 'hewlett packard')
            or vendor_low.startswith(('hp ', 'hewlett-packard', 'hewlett packard'))
            or any(k in combined for k in ('elitebook', 'probook', 'zbook', 'spectre', 'envy ', 'pavilion', 'omen '))):
        return dict(BRANDS['hp'])
    if 'system76' in combined:
        return dict(BRANDS['system76'])
    if 'asus' in vendor_low or 'asustek' in vendor_low or any(k in combined for k in ('zenbook', 'vivobook', 'rog ')):
        return dict(BRANDS['asus'])
    if 'microsoft' in vendor_low and 'surface' in combined:
        return dict(BRANDS['microsoft'])
    if 'acer' in vendor_low:
        return dict(BRANDS['acer'])

    brand = dict(BRANDS['generic'])
    if _clean(vendor):
        brand['vendor'] = _clean(vendor)
    return brand


def _udev_dmi_properties(runner=None):
    """Read udev's cached DMI properties (SMBIOS memory modules, normalized vendor/model)."""
    props = {}
    if runner is None:
        if not shutil.which('udevadm'):
            return props
        try:
            proc = subprocess.run(
                ['udevadm', 'info', '--query=property', '--path=/sys/devices/virtual/dmi/id'],
                capture_output=True, text=True, timeout=1.5,
            )
            if proc.returncode != 0:
                return props
            output = proc.stdout
        except (OSError, subprocess.SubprocessError):
            return props
    else:
        output = runner() or ''
    for line in output.splitlines():
        key, sep, val = line.partition('=')
        if sep and key:
            props[key.strip()] = val.strip()
    return props


def _read_dmi(sysfs=SYS_ROOT, udev_props=None):
    dmi_dir = Path(sysfs) / 'class' / 'dmi' / 'id'
    udev = udev_props or {}

    def get(name):
        val, _ = _read_dmi_field(dmi_dir, name)
        return val

    raw_vendor = get('sys_vendor') or get('board_vendor') or get('chassis_vendor')
    vendor = _clean(udev.get('ID_VENDOR_FROM_DATABASE')) or raw_vendor
    product_name = get('product_name')
    product_family = get('product_family')
    product_version = get('product_version')
    product_sku = get('product_sku')
    board_vendor = get('board_vendor')
    board_name = get('board_name')
    board_version = get('board_version')
    bios_vendor = get('bios_vendor')
    bios_version = get('bios_version')
    bios_date = format_dmi_date(get('bios_date'))
    ec_release = get('ec_firmware_release')
    chassis_raw = get('chassis_type')

    serial, serial_protected = _read_dmi_field(dmi_dir, 'product_serial')
    if not serial and not serial_protected:
        b_serial, b_prot = _read_dmi_field(dmi_dir, 'board_serial')
        serial = b_serial
        serial_protected = serial_protected or b_prot

    # Fallback for ARM / device-tree platforms without SMBIOS DMI.
    dt_model = _clean((_read_text(Path(sysfs).parent / 'proc/device-tree/model') or '').replace('\x00', ''))
    if not product_name and dt_model:
        product_name = dt_model

    brand = detect_brand(vendor=vendor or raw_vendor, product=product_name,
                         family=product_family, version=product_version,
                         board_vendor=board_vendor)
    if brand.get('vendor'):
        vendor = brand['vendor']

    # Choose the clearest human-facing model title and separate model number / SKU.
    udev_model = _clean(udev.get('ID_MODEL'))
    model_title = ''
    model_number = ''
    if brand['id'].startswith('lenovo'):
        # Lenovo puts the marketing name in product_version/product_family and MTM in product_name.
        model_title = product_version or product_family or udev_model or product_name
        if product_name and product_name.lower() != model_title.lower():
            model_number = product_name
    elif brand['id'] == 'apple':
        if product_family and product_name and product_family.lower() not in product_name.lower():
            model_title = product_family
            model_number = product_name
        else:
            model_title = product_name or product_family or udev_model
    else:
        model_title = product_name or udev_model or product_family or product_version
        if product_version and product_version.lower() != (model_title or '').lower():
            model_number = product_version

    if not model_title:
        model_title = board_name or ('Virtual Machine' if brand['id'] == 'vm' else 'Linux Computer')

    # Clean up redundant SKU when identical to model name or model number.
    sku = product_sku if product_sku and product_sku.lower() not in {model_title.lower(), model_number.lower()} else ''

    # Motherboard line
    motherboard = ''
    if board_name:
        if board_vendor and not board_name.lower().startswith(board_vendor.lower()):
            motherboard = f'{board_vendor} {board_name}'
        else:
            motherboard = board_name
        if board_version and board_version.lower() not in motherboard.lower():
            motherboard = f'{motherboard} ({board_version})'

    # Chassis
    chassis_label, chassis_kind = ('', 'desktop')
    try:
        chassis_num = int(chassis_raw)
        chassis_label, chassis_kind = _CHASSIS_TYPES.get(chassis_num, ('', 'desktop'))
    except (TypeError, ValueError):
        pass
    if brand['id'] == 'vm':
        chassis_label = 'Virtual Machine'
        chassis_kind = 'vm'
    elif not chassis_label:
        # Infer laptop if a system battery is present.
        supply_dir = Path(sysfs) / 'class' / 'power_supply'
        try:
            has_bat = any(_read_text(p / 'type') == 'Battery' and _read_text(p / 'scope') != 'Device'
                          for p in supply_dir.iterdir() if p.is_dir())
        except OSError:
            has_bat = False
        if has_bat:
            chassis_label, chassis_kind = ('Laptop', 'laptop')
        else:
            chassis_label, chassis_kind = ('Desktop', 'desktop')

    # Firmware mode & Secure Boot
    efi_dir = Path(sysfs) / 'firmware' / 'efi'
    if efi_dir.is_dir():
        firmware_mode = 'UEFI'
        sb_state = None
        efivars = efi_dir / 'efivars'
        try:
            for entry in efivars.iterdir():
                if entry.name.startswith('SecureBoot-'):
                    raw_bytes = entry.read_bytes()
                    if len(raw_bytes) >= 5:
                        sb_state = bool(raw_bytes[4])
                    break
        except OSError:
            pass
        if sb_state is True:
            firmware_mode = 'UEFI · Secure Boot on'
        elif sb_state is False:
            firmware_mode = 'UEFI · Secure Boot off'
    else:
        firmware_mode = 'Legacy BIOS' if (bios_vendor or bios_version) else ''

    bios_summary = ''
    if bios_vendor and bios_version:
        if bios_version.lower().startswith(bios_vendor.lower()):
            bios_summary = bios_version
        else:
            bios_summary = f'{bios_vendor} · {bios_version}'
    else:
        bios_summary = bios_version or bios_vendor

    # Optional manufacture date from DMI/udev if exposed by platform.
    manufacture_date = format_dmi_date(
        get('manufacture_date') or udev.get('ID_MANUFACTURE_DATE') or ''
    )

    # Built-in display panel manufacture year/week from EDID (eDP / LVDS / DSI).
    panel_date = ''
    drm_dir = Path(sysfs) / 'class' / 'drm'
    try:
        for entry in sorted(drm_dir.iterdir(), key=lambda p: p.name):
            name = entry.name
            if not any(tag in name for tag in ('-eDP-', '-LVDS-', '-DSI-')):
                continue
            edid_path = entry / 'edid'
            if not edid_path.is_file():
                continue
            data = edid_path.read_bytes()
            if len(data) >= 18 and data[:8] == b'\x00\xff\xff\xff\xff\xff\xff\x00':
                week, year = data[16], 1990 + data[17]
                if 1995 <= year <= 2099:
                    if 1 <= week <= 53:
                        panel_date = f'Week {week}, {year}'
                    else:
                        panel_date = str(year)
                    break
    except OSError:
        pass

    # TPM version
    tpm = ''
    tpm_major = _read_text(Path(sysfs) / 'class' / 'tpm' / 'tpm0' / 'tpm_version_major')
    if tpm_major == '2':
        tpm = 'TPM 2.0'
    elif tpm_major == '1':
        tpm = 'TPM 1.2'

    return dict(
        brand=brand,
        vendor=vendor,
        model=model_title,
        modelNumber=model_number,
        sku=sku,
        motherboard=motherboard,
        chassis=chassis_label,
        chassisKind=chassis_kind,
        serial=serial,
        serialProtected=serial_protected,
        bios=bios_summary,
        firmwareMode=firmware_mode,
        firmwareDate=bios_date,
        ecFirmware=ec_release,
        manufactureDate=manufacture_date,
        panelDate=panel_date,
        tpm=tpm,
    )


def _read_cpu(procfs=PROC_ROOT, sysfs=SYS_ROOT):
    cpuinfo = _read_text(Path(procfs) / 'cpuinfo') or ''
    model = ''
    logical = 0
    physical_cores = set()
    reported_cores = 0
    for block in cpuinfo.split('\n\n'):
        if not block.strip():
            continue
        fields = {}
        for line in block.splitlines():
            k, sep, v = line.partition(':')
            if sep:
                fields[k.strip().lower()] = v.strip()
        if 'processor' in fields:
            logical += 1
        if not model:
            model = _clean(fields.get('model name') or fields.get('hardware') or fields.get('cpu model'))
        if 'physical id' in fields and 'core id' in fields:
            physical_cores.add((fields['physical id'], fields['core id']))
        if not reported_cores and fields.get('cpu cores'):
            try:
                reported_cores = int(fields['cpu cores'])
            except ValueError:
                pass

    cores = len(physical_cores) or reported_cores
    if not logical:
        logical = os.cpu_count() or 0

    max_khz = None
    freq_path = Path(sysfs) / 'devices' / 'system' / 'cpu' / 'cpu0' / 'cpufreq' / 'cpuinfo_max_freq'
    raw_freq = _read_text(freq_path)
    if raw_freq:
        try:
            max_khz = int(raw_freq)
        except ValueError:
            pass

    arch = platform.machine() or ''
    details = []
    if cores and logical and logical > cores:
        details.append(f'{cores} cores, {logical} threads')
    elif logical:
        details.append(f'{logical} ' + ('core' if logical == 1 else 'cores'))
    if max_khz and max_khz >= 100000:
        details.append(f'up to {max_khz / 1_000_000:.2f} GHz')

    summary = model or (arch or 'Unknown processor')
    full = f'{summary} ({", ".join(details)})' if details else summary
    short = model or summary
    # Trim trailing "with Radeon Graphics" etc. only for compact hero pill.
    short_hero = re.sub(r'\s+with\s+.*$', '', short, flags=re.IGNORECASE).strip() or short
    return dict(model=summary, full=full, short=short_hero, cores=cores, threads=logical, arch=arch)


def _lookup_pci_name(vendor_hex, device_hex, pci_ids_paths=PCI_IDS_PATHS):
    v = (vendor_hex or '').lower().removeprefix('0x')
    d = (device_hex or '').lower().removeprefix('0x')
    if len(v) != 4 or len(d) != 4:
        return ''
    vendor_name = _PCI_VENDORS.get(v, '')
    for path in pci_ids_paths:
        if not Path(path).is_file():
            continue
        try:
            in_vendor = False
            with open(path, 'r', encoding='utf-8', errors='replace') as fh:
                for line in fh:
                    if not line or line[0] == '#':
                        continue
                    if not line[0].isspace():
                        if in_vendor:
                            break
                        if line[:4].lower() == v:
                            in_vendor = True
                            if not vendor_name:
                                vendor_name = line[4:].strip()
                    elif in_vendor and line[0] == '\t' and not line.startswith('\t\t'):
                        if line[1:5].lower() == d:
                            chip = line[5:].strip()
                            # Prefer the concise marketing name inside brackets when present
                            # (e.g. "Navi 24 [Radeon RX 6400/6500 XT/6500M]" -> "AMD Radeon RX 6400/6500 XT/6500M").
                            bracket = re.search(r'\[([^\]]+)\]', chip)
                            name = bracket.group(1) if bracket else chip
                            if vendor_name and not name.lower().startswith(vendor_name.lower()):
                                return f'{vendor_name} {name}'
                            return name
        except OSError:
            continue
    return vendor_name


def _read_gpus(sysfs=SYS_ROOT, pci_ids_paths=PCI_IDS_PATHS):
    drm_dir = Path(sysfs) / 'class' / 'drm'
    gpus = []
    seen_inodes = set()
    try:
        entries = sorted(drm_dir.iterdir(), key=lambda p: p.name)
    except OSError:
        entries = []

    for entry in entries:
        if not re.fullmatch(r'card\d+', entry.name):
            continue
        dev = entry / 'device'
        if not dev.is_dir():
            continue
        try:
            ino = dev.stat().st_ino
        except OSError:
            continue
        if ino in seen_inodes:
            continue
        seen_inodes.add(ino)

        product = _clean(_read_text(dev / 'product_name'))
        vendor_id = _read_text(dev / 'vendor') or ''
        device_id = _read_text(dev / 'device') or ''
        name = product or _lookup_pci_name(vendor_id, device_id, pci_ids_paths=pci_ids_paths)

        driver = ''
        try:
            driver = os.path.basename(os.readlink(dev / 'driver'))
        except OSError:
            pass

        if not name:
            name = f'{driver} graphics' if driver else f'Graphics ({entry.name})'

        vram_bytes = 0
        raw_vram = _read_text(dev / 'mem_info_vram_total')
        if raw_vram:
            try:
                vram_bytes = int(raw_vram)
            except ValueError:
                pass

        parts = [name]
        if vram_bytes >= 64 * 1024 * 1024:
            parts.append(f'{_format_bytes_iec(vram_bytes)} VRAM')
        label = ' · '.join(parts)
        if driver:
            label = f'{label} ({driver})'
        gpus.append(dict(name=name, label=label, driver=driver, vramBytes=vram_bytes))

    return gpus


def _read_memory(procfs=PROC_ROOT, udev_props=None):
    udev = udev_props or {}
    mem_total_kb = 0
    meminfo = _read_text(Path(procfs) / 'meminfo') or ''
    for line in meminfo.splitlines():
        if line.startswith('MemTotal:'):
            parts = line.split()
            if len(parts) >= 2:
                try:
                    mem_total_kb = int(parts[1])
                except ValueError:
                    pass
            break

    # Extract SMBIOS memory modules from udev properties when available (no root needed).
    dimm_sizes = []
    mem_types = []
    speeds = []
    vendors = []
    for idx in range(32):
        prefix = f'MEMORY_DEVICE_{idx}_'
        raw_size = udev.get(prefix + 'SIZE')
        if raw_size is None:
            if idx >= 4 and not dimm_sizes:
                break
            continue
        try:
            size_b = int(raw_size)
        except ValueError:
            continue
        if size_b <= 0:
            continue
        dimm_sizes.append(size_b)
        mtype = _clean(udev.get(prefix + 'TYPE'))
        if mtype and mtype.lower() not in ('other', 'unknown'):
            mem_types.append(mtype)
        speed = _clean(udev.get(prefix + 'CONFIGURED_SPEED_MTS') or udev.get(prefix + 'SPEED_MTS'))
        if speed and speed.isdigit() and int(speed) > 0:
            speeds.append(int(speed))
        mfr = _clean(udev.get(prefix + 'MANUFACTURER'))
        if mfr and not re.fullmatch(r'0x[0-9a-f]+|[0-9a-f]{4}', mfr.lower()):
            vendors.append(mfr)

    installed_bytes = sum(dimm_sizes)
    usable_bytes = mem_total_kb * 1024
    primary_bytes = installed_bytes if installed_bytes >= usable_bytes and installed_bytes > 0 else usable_bytes
    short_label = _format_bytes_iec(primary_bytes) if primary_bytes else ''

    # Build rich human description, e.g. "32 GB LPDDR5 · 6400 MT/s (4 × 8 GB, Micron Technology)"
    headline = short_label
    mem_type = mem_types[0] if mem_types else ''
    if mem_type and headline:
        headline = f'{headline} {mem_type}'
    if speeds and headline:
        headline = f'{headline} · {max(speeds)} MT/s'

    extra = []
    if len(dimm_sizes) > 1 and len(set(dimm_sizes)) == 1:
        extra.append(f'{len(dimm_sizes)} × {_format_bytes_iec(dimm_sizes[0])}')
    elif len(dimm_sizes) > 1:
        extra.append(f'{len(dimm_sizes)} modules')
    unique_vendors = list(dict.fromkeys(vendors))
    if len(unique_vendors) == 1:
        extra.append(unique_vendors[0])

    detail = f'{headline} ({", ".join(extra)})' if (headline and extra) else headline
    short_hero = f'{short_label} {mem_type}'.strip() if mem_type else short_label
    return dict(detail=detail or 'Unknown', short=short_hero or short_label, totalBytes=primary_bytes)


def _read_storage(sysfs=SYS_ROOT, root_path='/'):
    disks = []
    block_dir = Path(sysfs) / 'block'
    try:
        entries = sorted(block_dir.iterdir(), key=lambda p: p.name)
    except OSError:
        entries = []

    for entry in entries:
        name = entry.name
        if name.startswith(('loop', 'ram', 'zram', 'dm-', 'md', 'sr', 'fd', 'nbd')):
            continue
        raw_sectors = _read_text(entry / 'size')
        try:
            sectors = int(raw_sectors or '0')
        except ValueError:
            sectors = 0
        size_bytes = sectors * 512
        if size_bytes <= 0:
            continue

        model = _clean(_read_text(entry / 'device' / 'model'))
        vendor = _clean(_read_text(entry / 'device' / 'vendor'))
        if vendor and model and not model.lower().startswith(vendor.lower()):
            full_model = f'{vendor} {model}'
        else:
            full_model = model or vendor

        rotational = _read_text(entry / 'queue' / 'rotational')
        if name.startswith('nvme'):
            kind = 'NVMe SSD'
        elif name.startswith('mmcblk'):
            kind = 'eMMC / SD'
        elif name.startswith('vd'):
            kind = 'Virtual Disk'
        elif rotational == '0':
            kind = 'SSD'
        elif rotational == '1':
            kind = 'Hard Disk'
        else:
            kind = 'Drive'

        size_text = _format_bytes_si(size_bytes)
        if full_model:
            label = f'{full_model} · {size_text} ({kind})'
        else:
            label = f'{size_text} {kind} ({name})'
        disks.append(dict(name=name, model=full_model, kind=kind, sizeBytes=size_bytes,
                          sizeText=size_text, label=label))

    root_usage = {}
    try:
        st = os.statvfs(root_path)
        total = st.f_frsize * st.f_blocks
        avail = st.f_frsize * st.f_bavail
        free = st.f_frsize * st.f_bfree
        used = max(0, total - free)
        if total > 0:
            pct = max(0, min(100, round(used * 100 / total)))
            root_usage = dict(
                totalBytes=total,
                usedBytes=used,
                availBytes=avail,
                percent=pct,
                summary=f'{_format_bytes_si(used)} used of {_format_bytes_si(total)} · {_format_bytes_si(avail)} available',
            )
    except OSError:
        pass

    hero = ''
    if disks:
        total_disk = sum(d['sizeBytes'] for d in disks)
        kind = disks[0]['kind'] if len(disks) == 1 else 'Storage'
        hero = f'{_format_bytes_si(total_disk)} {kind}'
    elif root_usage:
        hero = f'{_format_bytes_si(root_usage["totalBytes"])} Storage'

    return dict(disks=disks, root=root_usage, short=hero)


def _read_battery_health(sysfs=SYS_ROOT):
    supply_dir = Path(sysfs) / 'class' / 'power_supply'
    try:
        entries = sorted(supply_dir.iterdir(), key=lambda p: p.name)
    except OSError:
        return ''
    for entry in entries:
        if not entry.is_dir():
            continue
        if _read_text(entry / 'type') != 'Battery' or _read_text(entry / 'scope') == 'Device':
            continue
        if _read_text(entry / 'present') == '0':
            continue
        parts = []
        full = _read_text(entry / 'energy_full') or _read_text(entry / 'charge_full')
        design = _read_text(entry / 'energy_full_design') or _read_text(entry / 'charge_full_design')
        try:
            if full and design and int(design) > 0:
                health = min(100, max(1, round(int(full) * 100 / int(design))))
                parts.append(f'{health}% health')
        except ValueError:
            pass
        cycles = _read_text(entry / 'cycle_count')
        try:
            if cycles and int(cycles) > 0:
                c = int(cycles)
                parts.append(f'{c} ' + ('cycle' if c == 1 else 'cycles'))
        except ValueError:
            pass
        tech = _clean(_read_text(entry / 'technology'))
        if tech and tech.lower() != 'unknown':
            parts.append(tech)
        if parts:
            return ' · '.join(parts)
    return ''


def _parse_os_release_text(raw):
    data = {}
    for line in (raw or '').splitlines():
        line = line.strip()
        if not line or line.startswith('#') or '=' not in line:
            continue
        k, _, v = line.partition('=')
        v = v.strip()
        if len(v) >= 2 and v[0] == v[-1] and v[0] in ('"', "'"):
            v = v[1:-1]
        data[k.strip()] = v
    return data


def _read_os_release(etc=ETC_ROOT):
    path = Path(etc) / 'os-release'
    raw = _read_text(path) or _read_text(Path('/usr/lib/os-release')) or ''
    data = _parse_os_release_text(raw)
    return data.get('PRETTY_NAME') or data.get('NAME') or 'Linux'


def _read_base_os_release(etc=ETC_ROOT):
    etc_path = Path(etc)
    candidates = [etc_path / 'os-release.distrib']
    if etc_path == Path(ETC_ROOT):
        candidates.append(Path('/usr/lib/os-release.distrib'))
    else:
        candidates.append(etc_path.parent / 'usr/lib/os-release.distrib')
    for candidate in candidates:
        raw = _read_text(candidate)
        if raw:
            data = _parse_os_release_text(raw)
            name = data.get('PRETTY_NAME') or data.get('NAME') or ''
            if name:
                return name
    return ''


def _read_lumenstep_version():
    # Check checkout login/version relative to desktop/system_info.py first.
    candidates = [
        Path(__file__).resolve().parent.parent / 'login' / 'version',
    ]
    for path in candidates:
        val = _read_text(path)
        if val:
            return val.split('-')[0].split('+')[0]
    if shutil.which('dpkg-query'):
        try:
            proc = subprocess.run(
                ['dpkg-query', '-W', '-f=${Version}', 'lumenstep-shell'],
                capture_output=True, text=True, timeout=1.0,
            )
            if proc.returncode == 0 and proc.stdout.strip():
                return proc.stdout.strip().split('-')[0].split('+')[0]
        except (OSError, subprocess.SubprocessError):
            pass
    return ''


def _read_uptime(procfs=PROC_ROOT):
    raw = _read_text(Path(procfs) / 'uptime')
    if not raw:
        return ''
    try:
        return format_uptime(float(raw.split()[0]))
    except (ValueError, IndexError):
        return ''


def _format_history_bytes(num_bytes):
    """Format reclaimable history size with one decimal place (SI units)."""
    try:
        value = float(num_bytes or 0)
    except (TypeError, ValueError):
        return ''
    if value <= 0:
        return ''
    if value >= 1_000_000_000_000:
        return f'{value / 1_000_000_000_000:.1f} TB'
    if value >= 1_000_000_000:
        return f'{value / 1_000_000_000:.1f} GB'
    if value >= 1_000_000:
        return f'{value / 1_000_000:.1f} MB'
    return f'{max(1, round(value / 1000.0))} KB'


def _read_history_bytes(helper_runner=None):
    """Safely read reclaimable File History bytes without blocking or crashing."""
    env_override = os.getenv('LUMEN_TEST_HISTORY_BYTES')
    if env_override is not None and env_override.strip() != '':
        try:
            return max(0, int(env_override.strip()))
        except ValueError:
            return 0
    if helper_runner is not None:
        try:
            val = helper_runner()
            return max(0, int(val or 0))
        except (OSError, TypeError, ValueError, subprocess.SubprocessError):
            return 0
    exe = (os.getenv('LUMEN_HISTORY_HELPER') or '').strip() or '/usr/lib/lumenstep/restore/history'
    if not (os.path.isfile(exe) and os.access(exe, os.X_OK)):
        return 0
    try:
        proc = subprocess.run(
            [exe, 'status'],
            capture_output=True,
            text=True,
            timeout=1.0,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return 0
    if proc.returncode != 0:
        return 0
    import json
    for line in reversed((proc.stdout or '').splitlines()):
        line = line.strip()
        if not line:
            continue
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict) and (event.get('event') == 'status' or 'history_bytes' in event):
            try:
                return max(0, int(event.get('history_bytes') or 0))
            except (TypeError, ValueError):
                return 0
    return 0


# Files in memory take no room on a disk: temporary filesystems, memory files and huge pages.
_MEMORY_FILESYSTEMS = (0x01021994, 0x858458f6, 0x958458f6)
# Below this the room is what programs make and delete for themselves all day, and no news in About.
HELD_WORTH_SAYING = 100_000_000


def _in_memory(path):
    """Whether a file is kept in memory, from the kind of filesystem it is on."""
    import ctypes
    buffer = ctypes.create_string_buffer(256)
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.statfs(os.fsencode(path), buffer) != 0:
            return True
    except (OSError, AttributeError):
        return True
    return (ctypes.c_long.from_buffer(buffer).value & 0xffffffff) in _MEMORY_FILESYSTEMS


def _app_folders():
    """The folders where this account's apps are described, the account's own first."""
    home = os.getenv('XDG_DATA_HOME') or os.path.expanduser('~/.local/share')
    rest = (os.getenv('XDG_DATA_DIRS') or '/usr/local/share:/usr/share').split(':')
    return [os.path.join(folder, 'applications') for folder in [home, *rest] if folder]


# Folders that hold the programs of many apps, so that two programs there are not thereby one app.
_SHARED_FOLDERS = ('/usr/bin', '/bin', '/usr/sbin', '/sbin', '/usr/local/bin', '/usr/libexec', '/usr/lib')


class _AppNames:
    """What a person calls the app a process belongs to, from the descriptions of the installed apps."""

    def __init__(self, folders=None):
        self.by_id, self.by_program, self.by_folder, self.by_class = {}, {}, {}, {}
        for folder in folders if folders is not None else _app_folders():
            try:
                found = sorted(name for name in os.listdir(folder) if name.endswith('.desktop'))
            except OSError:
                continue
            for name in found[:2000]:
                self._read(os.path.join(folder, name), name[:-8])

    def _read(self, path, app_id):
        keys, main = {}, False
        try:
            with open(path, encoding='utf-8', errors='replace') as file:
                for line in file.read(65536).splitlines():
                    if line.startswith('['):
                        main = line.strip() == '[Desktop Entry]'
                    elif main and '=' in line:
                        key, _, value = line.partition('=')
                        keys.setdefault(key.strip(), value.strip())
        except OSError:
            return
        said = ''.join(ch for ch in keys.get('Name', '') if ch.isprintable()).strip()[:48]
        if not said or keys.get('Type', 'Application') != 'Application' or app_id.lower() in self.by_id:
            return
        self.by_id[app_id.lower()] = said
        if keys.get('StartupWMClass'):
            self.by_class.setdefault(keys['StartupWMClass'].lower(), said)
        words = [word for word in keys.get('Exec', '').split() if '=' not in word and word != 'env']
        if not words:
            return
        program = words[0].strip('"')
        self.by_program.setdefault(os.path.basename(program), said)
        whole = shutil.which(program) if '/' not in program else program
        # A launcher beside the program, as apps in a folder of their own have: both are that one app.
        folder = os.path.dirname(os.path.realpath(whole)) if whole else ''
        if folder and folder not in _SHARED_FOLDERS:
            self.by_folder.setdefault(folder, said)

    def _of_unit(self, unit):
        """The app of a unit that follows systemd's names for apps: app[-LAUNCHER]-ID-RANDOM.scope, app-ID@N.service."""
        if unit.startswith('snap.'):
            parts = unit.split('.')
            return self.by_id.get('_'.join(parts[1:3]).lower(), '') if len(parts) > 2 else ''
        if not unit.startswith('app-') or not unit.endswith(('.scope', '.service')):
            return ''
        body = unit[4:].rsplit('.', 1)[0]
        body = body.split('@', 1)[0] if unit.endswith('.service') else re.sub(r'-[0-9a-fA-F]+$', '', body)
        body = re.sub(r'\\x([0-9a-fA-F]{2})', lambda found: chr(int(found.group(1), 16)), body)
        pieces = body.split('-')
        for start in range(len(pieces)):
            said = self.by_id.get('-'.join(pieces[start:]).lower())
            if said:
                return said
        return ''

    def of(self, procfs, pid):
        """The app's name, or the name of the process when no app is known for it."""
        base = Path(procfs) / str(pid)
        comm = ''.join(ch for ch in (_read_text(base / 'comm') or '') if ch.isprintable()).strip()[:32]
        for line in (_read_text(base / 'cgroup') or '').splitlines():
            if line.startswith('0::'):
                for unit in reversed(line[3:].split('/')):
                    said = self._of_unit(unit)
                    if said:
                        return said
        try:
            program = os.readlink(base / 'exe').removesuffix(' (deleted)')
        except OSError:
            program = ''
        name = os.path.basename(program)
        return (self.by_folder.get(os.path.dirname(program)) or self.by_program.get(name)
                or self.by_id.get(name.lower()) or self.by_class.get(name.lower())
                or self.by_id.get(comm.lower()) or self.by_class.get(comm.lower()) or comm)


def _held_answer(alone, shared):
    """What to say of held room: (bytes, name, rows) from what each app alone holds and what several share.

    The name is the app that alone holds more than half, or '': quitting an app frees only what no other holds
    too. The rows add up to the whole: the apps that hold a hundredth or more, largest first, then the rest as
    one row, then what more than one app holds and so no single one frees.
    """
    total = sum(alone.values()) + shared
    most = max(alone, key=alone.get, default='')
    rows, rest = [], 0
    for name, room in sorted(alone.items(), key=lambda item: (-item[1], item[0])):
        if room * 100 >= total and len(rows) < 12:
            rows.append({'name': name, 'bytes': room})
        else:
            rest += room
    if rest:
        rows.append({'name': 'Other apps', 'bytes': rest})
    if shared:
        rows.append({'name': 'Held by more than one app', 'bytes': shared})
    for row in rows:
        row['size'] = _format_history_bytes(row['bytes'])
    return total, most if most and alone[most] * 2 > total else '', rows


def _read_held_space(procfs=PROC_ROOT, budget=0.5, apps=None, worth=HELD_WORTH_SAYING):
    """The room on disks taken by deleted files that this account's programs still have open.

    Returns (bytes, name, rows) as `_held_answer` does, with each file counted once however often it is held.
    An app's name is its own where its description is installed (`apps` lists the folders), and the
    process's otherwise, and is looked for only when there are `worth` bytes to speak of. No folder shows
    such a file, and the room comes back when its holders quit. Reads what each process has open, never what
    a file holds, and stops when it has taken `budget` seconds.
    """
    override = os.getenv('LUMEN_TEST_HELD_SPACE')
    if override is not None:
        # For a test: BYTES:NAME for one app, or NAME=BYTES,NAME=BYTES with * for what several share.
        try:
            if '=' in override:
                given = {name.strip(): max(0, int(size)) for name, _, size in
                         (part.rpartition('=') for part in override.split(','))}
                return _held_answer(given, given.pop('*', 0))
            size, _, name = override.partition(':')
            return _held_answer({name.strip(): max(0, int(size.strip() or 0))}, 0) if name.strip() else (
                max(0, int(size.strip() or 0)), '', [])
        except ValueError:
            return 0, '', []
    import stat as kinds
    import time
    files, holders, names_of = {}, {}, {}
    end = time.monotonic() + budget
    try:
        entries = list(os.scandir(procfs))
    except OSError:
        return 0, '', []
    for entry in entries:
        if not entry.name.isdigit() or time.monotonic() > end:
            continue
        folder = os.path.join(procfs, entry.name, 'fd')
        try:
            if os.stat(os.path.join(procfs, entry.name)).st_uid != os.getuid():
                continue
            names = os.listdir(folder)
        except OSError:
            continue
        for name in names[:8192]:
            path = os.path.join(folder, name)
            try:
                about = os.stat(path)
            except OSError:
                continue
            # The name is what was deleted, so the count of names tells.
            if not kinds.S_ISREG(about.st_mode) or about.st_nlink or _in_memory(path):
                continue
            files[(about.st_dev, about.st_ino)] = about.st_blocks * 512
            holders.setdefault((about.st_dev, about.st_ino), set()).add(entry.name)
    total = sum(files.values())
    if not total or total < worth:
        return total, '', []
    known = _AppNames(apps)
    alone, shared = {}, 0
    for file, pids in holders.items():
        for pid in pids:
            if pid not in names_of:
                names_of[pid] = known.of(procfs, pid)
        names = {names_of[pid] for pid in pids}
        if len(names) == 1:
            name = next(iter(names))
            alone[name] = alone.get(name, 0) + files[file]
        else:
            shared += files[file]
    return _held_answer(alone, shared)


def _held_summary(size, name):
    if size < HELD_WORTH_SAYING:
        return ''
    where = f'when {name} quits' if name else 'when apps quit'
    return f'Deleted files still open · {_format_history_bytes(size)}, freed {where}'


def _held_detail(rows):
    """The rows as lines to read, for the sheet that opens from the storage bar. Nothing for one row or none."""
    return '\n'.join(f"{row['name']} · {row['size']}" for row in rows) if len(rows) > 1 else ''


def read_system_info(*, sysfs=SYS_ROOT, procfs=PROC_ROOT, etc=ETC_ROOT, root_path='/',
                     pci_ids_paths=PCI_IDS_PATHS, udev_runner=None, personal=True,
                     can_reveal_serial=False, revealed_serial='', displays=None,
                     xwayland=False, history_bytes=None, history_runner=None, held=None):
    """Collect a snapshot of hardware, firmware, storage and OS details."""
    udev_props = _udev_dmi_properties(runner=udev_runner)
    dmi = _read_dmi(sysfs=sysfs, udev_props=udev_props)
    cpu = _read_cpu(procfs=procfs, sysfs=sysfs)
    gpus = _read_gpus(sysfs=sysfs, pci_ids_paths=pci_ids_paths)
    memory = _read_memory(procfs=procfs, udev_props=udev_props)
    storage = _read_storage(sysfs=sysfs, root_path=root_path)
    battery_health = _read_battery_health(sysfs=sysfs)
    if history_bytes is None:
        resolved_history = _read_history_bytes(helper_runner=history_runner)
    else:
        try:
            resolved_history = max(0, int(history_bytes))
        except (TypeError, ValueError):
            resolved_history = 0
    history_text = _format_history_bytes(resolved_history) if resolved_history > 0 else ''
    history_summary = f'Saved history · {history_text} reclaimable' if history_text else ''
    if storage['root'] and resolved_history > 0:
        storage['root']['historyBytes'] = resolved_history
        storage['root']['historySummary'] = history_summary

    held_bytes, held_name, held_rows = held if held is not None else _read_held_space(procfs=procfs)
    held_summary = _held_summary(held_bytes, held_name)
    if storage['root'] and held_summary:
        storage['root']['heldBytes'] = held_bytes
        storage['root']['heldSummary'] = held_summary
        storage['root']['heldApps'] = held_rows
        storage['root']['heldDetail'] = _held_detail(held_rows)

    os_name = _read_os_release(etc=etc)
    lumen_ver = _read_lumenstep_version()
    desktop_label = f'LumenStep {lumen_ver}' if lumen_ver else 'LumenStep'
    uname = platform.uname()
    kernel = f'{uname.system} {uname.release}'.strip()
    hostname = socket.gethostname() if personal else 'lumenstep-preview'

    windowing = 'Wayland (XWayland compatibility)' if xwayland else 'Wayland (native)'
    renderer = 'AppKit (native)'
    uptime = _read_uptime(procfs=procfs)

    # Privacy boundary: never expose host hardware serials in Preview sessions.
    if not personal:
        serial = ''
        serial_protected = False
        can_reveal = False
    elif revealed_serial:
        serial = _clean(revealed_serial)
        serial_protected = False
        can_reveal = False
    else:
        serial = dmi['serial']
        serial_protected = dmi['serialProtected'] and not serial
        can_reveal = bool(can_reveal_serial and serial_protected)

    # Build concise glanceable summary for the Hero Card.
    hero_specs = ' · '.join(filter(None, (cpu['short'], memory['short'], storage['short'])))
    hero_sub = ' · '.join(filter(None, (dmi['vendor'], dmi['chassis'], hostname)))
    if os_name.lower().startswith('lumenstep'):
        base_os = _read_base_os_release(etc=etc)
        if base_os and not base_os.lower().startswith('lumenstep'):
            hero_os = ' · '.join(filter(None, (desktop_label, base_os)))
        else:
            hero_os = os_name if (not lumen_ver or lumen_ver in os_name) else desktop_label
    else:
        hero_os = ' · '.join(filter(None, (desktop_label, os_name)))

    info = dict(
        brand=dmi['brand'],
        model=dmi['model'],
        vendor=dmi['vendor'],
        modelNumber=dmi['modelNumber'],
        sku=dmi['sku'],
        motherboard=dmi['motherboard'],
        chassis=dmi['chassis'],
        chassisKind=dmi['chassisKind'],
        serial=serial,
        serialProtected=serial_protected,
        canRevealSerial=can_reveal,
        bios=dmi['bios'],
        firmwareMode=dmi['firmwareMode'],
        firmwareDate=dmi['firmwareDate'],
        ecFirmware=dmi['ecFirmware'],
        manufactureDate=dmi['manufactureDate'],
        panelDate=dmi['panelDate'],
        tpm=dmi['tpm'],
        cpu=cpu['full'],
        architecture=cpu['arch'],
        gpus=[g['label'] for g in gpus],
        memory=memory['detail'],
        battery=battery_health,
        displays=list(displays or []),
        disks=[d['label'] for d in storage['disks']],
        storage=storage['root'],
        history_bytes=resolved_history,
        historySummary=history_summary,
        held_bytes=held_bytes if held_summary else 0,
        heldSummary=held_summary,
        desktop=desktop_label,
        os=os_name,
        kernel=kernel,
        windowing=windowing,
        renderer=renderer,
        hostname=hostname,
        uptime=uptime,
        heroSpecs=hero_specs,
        heroSubtitle=hero_sub,
        heroOs=hero_os,
    )
    info['copyText'] = format_copy_text(info)
    return info


def format_copy_text(info):
    """Render a clean plain-text system report suitable for clipboard / bug reports."""
    lines = []
    if info.get('model'):
        lines.append(info['model'])
        lines.append('=' * min(len(info['model']), 48))

    def add(label, value):
        if value:
            lines.append(f'{label}: {value}')

    add('Manufacturer', info.get('vendor'))
    add('Model Number', info.get('modelNumber'))
    add('SKU', info.get('sku'))
    add('Motherboard', info.get('motherboard'))
    add('Chassis', info.get('chassis'))
    if info.get('serial'):
        add('Serial Number', info['serial'])
    add('Processor', info.get('cpu'))
    add('Architecture', info.get('architecture'))
    gpus = info.get('gpus') or []
    for i, gpu in enumerate(gpus):
        add('Graphics' if len(gpus) == 1 else f'Graphics {i + 1}', gpu)
    add('Memory', info.get('memory'))
    for i, disp in enumerate(info.get('displays') or []):
        add('Display' if len(info.get('displays') or []) == 1 else f'Display {i + 1}', disp)
    add('Battery', info.get('battery'))
    for i, disk in enumerate(info.get('disks') or []):
        add('Storage' if len(info.get('disks') or []) == 1 else f'Drive {i + 1}', disk)
    root = info.get('storage') or {}
    if root.get('summary'):
        add('Root Volume', f'{root["summary"]} ({root.get("percent", 0)}%)')
    if info.get('history_bytes') and info.get('historySummary'):
        add('Saved History', f'{_format_history_bytes(info["history_bytes"])} reclaimable')
    if info.get('heldSummary'):
        add('Deleted Files Still Open', info['heldSummary'].split(' · ', 1)[-1])
        for line in ((info.get('storage') or {}).get('heldDetail') or '').splitlines():
            lines.append('  ' + line)
    add('BIOS / UEFI', info.get('bios'))
    add('Firmware Mode', info.get('firmwareMode'))
    add('Firmware Date', info.get('firmwareDate'))
    add('EC Firmware', info.get('ecFirmware'))
    add('Manufacture Date', info.get('manufactureDate'))
    add('Built-in Display Date', info.get('panelDate'))
    add('Security Chip', info.get('tpm'))
    add('Desktop', info.get('desktop'))
    add('Operating System', info.get('os'))
    add('Kernel', info.get('kernel'))
    add('Windowing System', info.get('windowing'))
    add('Shell Renderer', info.get('renderer'))
    add('Hostname', info.get('hostname'))
    add('Uptime', info.get('uptime'))
    return '\n'.join(lines)


def reveal_hardware_serial():
    """Ask systemd-hostnamed for the hardware serial number, with a password only when one is needed."""
    # Imported here: Welcome reads this module without the desktop's others.
    import as_root
    from computer_name import OBJECT, SERVICE
    answer = as_root.call(SERVICE, OBJECT, 'GetHardwareSerial')
    if answer is None:
        from gi.repository import Gio, GLib
        bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        answer = bus.call_sync(
            SERVICE, OBJECT, SERVICE,
            'GetHardwareSerial',
            None,
            GLib.VariantType.new('(s)'),
            Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION,
            30000,
            None,
        ).unpack()
    serial = _clean(answer[0])
    if not serial:
        raise ValueError('No hardware serial number is reported by firmware.')
    return serial
