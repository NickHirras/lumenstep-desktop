# SPDX-License-Identifier: GPL-2.0-or-later
"""The hardware report Welcome offers to send: what this computer is made of
and whether each part has something to run it.

The report is plain text, and the text is the whole report: what the person
reads is what would be sent. It says the maker and model, the processor, the
memory, the graphics and screen, the chips for Wi-Fi, Bluetooth, sound, the
camera and the touchpad, Secure Boot, and the LumenStep and kernel versions.

It never says who or which: no serial number, no hardware address, no name of
the computer, the person or a network. That holds by construction, because
every value comes from a file that carries none of those, and devices are
named by their maker's numbers and the hardware-ID tables, never by a name
someone could have typed. `scrub` is a second check on the finished text.
"""
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
for _desktop in (HERE.parent / 'desktop', Path('/usr/lib/lumenstep/desktop')):
    if (_desktop / 'system_info.py').is_file():
        sys.path.insert(0, str(_desktop))
        break
import system_info  # noqa: E402

FORMAT = 1
LEFT_OUT = '[left out]'
SECURE_BOOT = 'firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c'
# Drivers that only put a picture on the screen.
BASIC_DISPLAY = ('simpledrm', 'simple-framebuffer', 'efifb', 'vesafb', 'vga16fb')
BUILT_IN = ('eDP', 'LVDS', 'DSI')
# Where an input device is attached: built into the computer, not paired or plugged in.
INTERNAL_BUSES = ('0011', '0018', '001d')
_ADDRESS = re.compile(r'(?<![0-9A-Fa-f])(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}(?![0-9A-Fa-f])')


def _text(path):
    try:
        return Path(path).read_text(encoding='utf-8', errors='replace').strip()
    except OSError:
        return ''


def _hex(path):
    """A four-digit hardware number from a file that holds 0x8086 or 8086."""
    value = _text(path).lower().removeprefix('0x')
    return value if re.fullmatch(r'[0-9a-f]{4}', value) else ''


def _driver(device):
    try:
        return os.path.basename(os.readlink(Path(device) / 'driver'))
    except OSError:
        return ''


def _usb_name(vendor, product, tables):
    """The maker and product for two USB numbers, from the hardware-ID table."""
    for table in tables:
        maker = ''
        try:
            with open(table, encoding='utf-8', errors='replace') as lines:
                for line in lines:
                    if line.startswith('#') or not line.strip():
                        continue
                    if not line[0].isspace():
                        if maker:
                            return maker
                        if line[:4].lower() == vendor:
                            maker = line[4:].strip()
                    elif maker and line.startswith('\t') and not line.startswith('\t\t') and line[1:5].lower() == product:
                        return f'{maker} {line[5:].strip()}'
        except OSError:
            continue
        if maker:
            return maker
    return ''


class _Reader:
    def __init__(self, root, pci_ids, usb_ids):
        self.sys, self.proc = Path(root) / 'sys', Path(root) / 'proc'
        self.pci_ids, self.usb_ids = pci_ids, usb_ids

    def describe(self, device):
        """A PCI device or USB function as 'Name [vendor:product]', and its driver."""
        device = Path(device)
        driver = _driver(device)
        if (device / 'bInterfaceClass').exists():
            # The driver runs the function. The device above it carries the numbers.
            holder = device.parent
            vendor, product = _hex(holder / 'idVendor'), _hex(holder / 'idProduct')
            name = _usb_name(vendor, product, self.usb_ids) if vendor and product else ''
        else:
            vendor, product = _hex(device / 'vendor'), _hex(device / 'device')
            name = system_info._lookup_pci_name(vendor, product, pci_ids_paths=self.pci_ids) if vendor and product else ''
        if not (vendor and product):
            return (driver or 'found'), driver
        return f'{name} [{vendor}:{product}]'.strip(), driver

    def part(self, devices):
        """One line's worth: each device once, with what runs it."""
        seen, found = set(), []
        for device in devices:
            try:
                real = Path(device).resolve()
            except OSError:
                continue
            # A USB device is counted once, however many of its functions were found.
            whole = real.parent if (real / 'bInterfaceClass').exists() else real
            if whole in seen or not real.is_dir():
                continue
            seen.add(whole)
            label, driver = self.describe(real)
            found.append(f'{label}, driver {driver}' if driver else f'{label}, no driver')
        return '; '.join(found) if found else 'none found'

    def pci(self, *classes):
        try:
            devices = sorted((self.sys / 'bus/pci/devices').iterdir())
        except OSError:
            return []
        return [device for device in devices
                if _text(device / 'class').lower().removeprefix('0x')[:4] in classes]

    def usb(self, kind, sub=None, protocol=None):
        """USB functions of one kind, such as cameras."""
        try:
            functions = sorted((self.sys / 'bus/usb/devices').iterdir())
        except OSError:
            return []
        return [function for function in functions
                if _text(function / 'bInterfaceClass').lower() == kind
                and (sub is None or _text(function / 'bInterfaceSubClass').lower() == sub)
                and (protocol is None or _text(function / 'bInterfaceProtocol').lower() == protocol)]

    def computer(self):
        dmi = self.sys / 'class/dmi/id'
        maker = system_info._clean(_text(dmi / 'sys_vendor'))
        model = system_info._clean(_text(dmi / 'product_name'))
        version = system_info._clean(_text(dmi / 'product_version'))
        if model and maker and model.lower().startswith(maker.lower()):
            maker = ''
        name = ' '.join(part for part in (maker, model) if part)
        # Some makers put the name people know in the version and a part number in the name.
        if version and version.lower() not in name.lower():
            name = f'{name} ({version})' if name else version
        return name or 'unknown'

    def memory(self):
        for line in _text(self.proc / 'meminfo').splitlines():
            if line.startswith('MemTotal:'):
                try:
                    return f'{max(1, round(int(line.split()[1]) / 1048576))} GB usable'
                except (IndexError, ValueError):
                    break
        return 'unknown'

    def graphics(self):
        found = []
        try:
            cards = sorted(entry for entry in (self.sys / 'class/drm').iterdir() if re.fullmatch(r'card\d+', entry.name))
        except OSError:
            cards = []
        seen = set()
        for card in cards:
            device = (card / 'device').resolve()
            if device in seen or not device.is_dir():
                continue
            seen.add(device)
            label, driver = self.describe(device)
            renders = driver and driver not in BASIC_DISPLAY and any((device / 'drm').glob('renderD*'))
            found.append(f'{label}, {"driver " + driver if driver else "no driver"}, '
                         f'{"accelerated" if renders else "not accelerated"}')
        return '; '.join(found) if found else 'none found'

    def screens(self):
        found = []
        try:
            outputs = sorted(entry for entry in (self.sys / 'class/drm').iterdir()
                             if re.fullmatch(r'card\d+-.+', entry.name))
        except OSError:
            outputs = []
        for output in outputs:
            if _text(output / 'status') != 'connected':
                continue
            size = re.fullmatch(r'(\d+)x(\d+)\w*', (_text(output / 'modes').splitlines() or [''])[0])
            kind = output.name.split('-', 1)[1]
            where = 'built in' if kind.startswith(BUILT_IN) else 'connected'
            found.append(f'{size.group(1)} × {size.group(2)}, {where}' if size else where)
        return '; '.join(found) if found else 'none found'

    def wifi(self):
        radios = []
        try:
            radios = [entry / 'device' for entry in sorted((self.sys / 'class/net').iterdir())
                      if (entry / 'wireless').is_dir() or (entry / 'phy80211').exists()]
        except OSError:
            pass
        # A chip nothing runs has no network entry, so look for the part as well.
        return self.part([*radios, *self.pci('0280')])

    def bluetooth(self):
        try:
            radios = [entry / 'device' for entry in sorted((self.sys / 'class/bluetooth').iterdir())
                      if re.fullmatch(r'hci\d+', entry.name)]
        except OSError:
            radios = []
        return self.part([*radios, *self.usb('e0', '01', '01')])

    def touchpad(self):
        found = []
        for block in _text(self.proc / 'bus/input/devices').split('\n\n'):
            identity = re.search(r'^I: Bus=(\w{4}) Vendor=(\w{4}) Product=(\w{4})', block, flags=re.M)
            properties = re.search(r'^B: PROP=(\w+)', block, flags=re.M)
            if not identity or not properties or identity.group(1).lower() not in INTERNAL_BUSES:
                continue
            # A pointer that is a pad you touch: it reports where the finger is, which a mouse on the same
            # bus does not, and it is not a pointing stick.
            bits = int(properties.group(1), 16)
            place = re.search(r'^B: ABS=(?:\w+ )*(\w+)$', block, flags=re.M)
            if (bits & 1 and not bits & 0x20 and place and int(place.group(1), 16) & 3 == 3
                    and re.search(r'^H: Handlers=.*\bmouse\d', block, flags=re.M)):
                found.append(f'[{identity.group(2).lower()}:{identity.group(3).lower()}], works')
        return '; '.join(dict.fromkeys(found)) if found else 'none found'

    def secure_boot(self):
        if not (self.sys / 'firmware/efi').is_dir():
            return 'not available'
        try:
            state = (self.sys / SECURE_BOOT).read_bytes()
        except FileNotFoundError:
            # Firmware built without Secure Boot has its other variables and not this one.
            return 'not supported' if any((self.sys / SECURE_BOOT).parent.glob('*-*')) else 'unknown'
        except OSError:
            return 'unknown'
        return 'on' if len(state) >= 5 and state[4] == 1 else 'off'


def collect(root='/', *, pci_ids=system_info.PCI_IDS_PATHS,
            usb_ids=('/usr/share/misc/usb.ids', '/usr/share/hwdata/usb.ids'), version=None):
    """The report's lines, in order, as (label, value)."""
    reader = _Reader(root, pci_ids, usb_ids)
    if version is None:
        version = system_info._read_lumenstep_version()
    processor = system_info._read_cpu(procfs=reader.proc, sysfs=reader.sys)
    return [
        ('Computer', reader.computer()),
        ('Processor', processor['full'] if _text(reader.proc / 'cpuinfo') else 'unknown'),
        ('Memory', reader.memory()),
        ('Graphics', reader.graphics()),
        ('Screen', reader.screens()),
        ('Wi-Fi', reader.wifi()),
        ('Bluetooth', reader.bluetooth()),
        ('Sound', reader.part(reader.pci('0403', '0401'))),
        ('Camera', reader.part(reader.usb('0e', '01'))),
        ('Touchpad', reader.touchpad()),
        ('Secure Boot', reader.secure_boot()),
        ('LumenStep', version or 'unknown'),
        ('Kernel', _text(reader.proc / 'sys/kernel/osrelease') or 'unknown'),
    ]


def scrub(text, private=()):
    """Take out anything shaped like a hardware address, and each private word.

    The report is built from sources that hold neither. This is the second
    check, for a maker that wrote one into a field meant for a model.
    """
    text = _ADDRESS.sub(LEFT_OUT, text)
    for word in sorted({word.strip() for word in private if word and len(word.strip()) >= 3}, key=len, reverse=True):
        text = re.sub(rf'(?<![A-Za-z0-9]){re.escape(word)}(?![A-Za-z0-9])', LEFT_OUT, text, flags=re.I)
    return text


def render(lines, private=()):
    body = '\n'.join(f'{label}: {value}' for label, value in lines)
    return scrub(f'LumenStep hardware report {FORMAT}\n\n{body}\n', private)


def private_words():
    """What this account goes by, for `scrub`.

    The computer's name is not among them. People often name a computer after
    its model, and taking the model out of the report would help nobody.
    """
    import pwd
    try:
        account = pwd.getpwuid(os.getuid())
    except KeyError:
        return []
    return [account.pw_name, *account.pw_gecos.split(',')[0].split()]


def report(root='/'):
    return render(collect(root), private_words())


if __name__ == '__main__':
    sys.stdout.write(report())
