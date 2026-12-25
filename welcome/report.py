# SPDX-License-Identifier: GPL-2.0-or-later
"""The hardware report LumenStep offers to send: what this computer is made
of, whether each part has something to run it, and what the system made of it.

The report is plain text, and the text is the whole report: what the person
reads is what would be sent. It says the maker and model, the processor, the
memory, the graphics and screen, the chips for Wi-Fi, Bluetooth, sound, the
camera, the touchpad and a fingerprint reader, the battery, the sleep modes,
Secure Boot, and the LumenStep and kernel versions.

Every line says what was seen, never that something works. Looking is all it
does: it reads what the kernel already shows an ordinary account, and plays,
opens, scans and switches nothing.

It never says who or which: no serial number, no hardware address, no name of
the computer, the person or a network. That holds by construction, because
every value comes from a file that carries none of those, and devices are
named by their maker's numbers and the hardware-ID tables, never by a name
someone could have typed. Where a file that could name someone sits beside
one the report needs, such as a battery's serial number beside its charge,
only the second is opened. `scrub` is a second check on the finished text.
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

FORMAT = 2
LEFT_OUT = '[left out]'
SECURE_BOOT = 'firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c'
# The fingerprint readers Debian knows, with the program that runs each: the table udev ships.
FINGERPRINTS = '/usr/lib/udev/hwdb.d/60-autosuspend-fingerprint-reader.hwdb'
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


def _fingerprint_readers(table):
    """Each reader in the table by its two USB numbers, with the libfprint driver that runs it, or ''."""
    known, driver = {}, ''
    try:
        with open(table, encoding='utf-8', errors='replace') as lines:
            for line in lines:
                if line.startswith('#'):
                    supported = re.match(r'# Supported by libfprint driver (\w+)', line)
                    driver = supported.group(1) if supported else ''
                    continue
                reader = re.match(r'usb:v([0-9A-Fa-f]{4})p([0-9A-Fa-f]{4})', line)
                if reader:
                    known[reader.group(1).lower(), reader.group(2).lower()] = driver
    except OSError:
        pass
    return known


def _seen(found, *facts):
    """A line's parts, then what the system made of them. A computer without the part says only that."""
    facts = [fact for fact in facts if fact]
    return f'{found}; {", ".join(facts)}' if facts else found


class _Reader:
    def __init__(self, root, pci_ids, usb_ids, fingerprints=FINGERPRINTS):
        self.sys, self.proc = Path(root) / 'sys', Path(root) / 'proc'
        self.pci_ids, self.usb_ids, self.fingerprints = pci_ids, usb_ids, fingerprints

    def entries(self, folder, pattern):
        """The entries of a sysfs folder whose kernel-given names match. A name is only ever a path."""
        try:
            return sorted(entry for entry in (self.sys / folder).iterdir() if re.fullmatch(pattern, entry.name))
        except OSError:
            return []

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
        return [device for device in self.entries('bus/pci/devices', r'.+')
                if _text(device / 'class').lower().removeprefix('0x')[:4] in classes]

    def usb(self, kind, sub=None, protocol=None):
        """USB functions of one kind, such as cameras."""
        return [function for function in self.entries('bus/usb/devices', r'.+')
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
        found, seen = [], set()
        for card in self.entries('class/drm', r'card\d+'):
            device = (card / 'device').resolve()
            if device in seen or not device.is_dir():
                continue
            seen.add(device)
            label, driver = self.describe(device)
            # A driver that can draw with the chip gives it a render device. One that only shows a picture does not.
            renders = any((device / 'drm').glob('renderD*'))
            found.append(f'{label}, {"driver " + driver if driver else "no driver"}, '
                         f'{"render device present" if renders else "no render device"}')
        return '; '.join(found) if found else 'none found'

    def screens(self):
        found = []
        for output in self.entries('class/drm', r'card\d+-.+'):
            if _text(output / 'status') != 'connected':
                continue
            size = re.fullmatch(r'(\d+)x(\d+)\w*', (_text(output / 'modes').splitlines() or [''])[0])
            kind = output.name.split('-', 1)[1]
            where = 'built in' if kind.startswith(BUILT_IN) else 'connected'
            found.append(f'{size.group(1)} × {size.group(2)}, {where}' if size else where)
        return '; '.join(found) if found else 'none found'

    def switched(self, kind):
        """Whether the radios of one kind are switched off, by the system or by a switch on the computer."""
        switches = [switch for switch in self.entries('class/rfkill', r'rfkill\d+') if _text(switch / 'type') == kind]
        if not switches:
            return ''
        for name, words in (('hard', 'switched off in hardware'), ('soft', 'switched off')):
            if any(_text(switch / name) == '1' for switch in switches):
                return words
        return 'switched on'

    def wifi(self):
        # An adapter's name can be its hardware address, so the name is used as a path and nothing more.
        radios = [entry / 'device' for entry in self.entries('class/net', r'.+')
                  if (entry / 'wireless').is_dir() or (entry / 'phy80211').exists()]
        # A chip nothing runs has no network entry, so look for the part as well.
        found = self.part([*radios, *self.pci('0280')])
        if not radios and found == 'none found':
            return found
        return _seen(found, 'interface present' if radios else 'no interface', self.switched('wlan'))

    def bluetooth(self):
        radios = [entry / 'device' for entry in self.entries('class/bluetooth', r'hci\d+')]
        found = self.part([*radios, *self.usb('e0', '01', '01')])
        if not radios and found == 'none found':
            return found
        return _seen(found, 'adapter present' if radios else 'no adapter', self.switched('bluetooth'))

    def sound(self):
        found = self.part(self.pci('0403', '0401'))
        outputs = len(self.entries('class/sound', r'pcmC\d+D\d+p'))
        if not outputs and found == 'none found':
            return found
        return _seen(found, f'{outputs} playback device{"" if outputs == 1 else "s"}' if outputs else 'no playback device')

    def camera(self):
        # A camera on USB, and the kind newer laptops wire to an Intel image unit, which is not on USB at all.
        # Other makers use the same class for parts that are not cameras.
        units = [unit for unit in self.pci('0480') if _hex(unit / 'vendor') == '8086']
        found = self.part([*self.usb('0e', '01'), *units])
        captures = bool(self.entries('class/video4linux', r'video\d+'))
        if not captures and found == 'none found':
            return found
        return _seen(found, 'capture device present' if captures else 'no capture device')

    def fingerprint(self):
        known, found = _fingerprint_readers(self.fingerprints), []
        for device in self.entries('bus/usb/devices', r'.+'):
            numbers = _hex(device / 'idVendor'), _hex(device / 'idProduct')
            if numbers not in known:
                continue
            label = f'{_usb_name(*numbers, self.usb_ids)} [{numbers[0]}:{numbers[1]}]'.strip()
            found.append(f'{label}, libfprint driver {known[numbers]}' if known[numbers]
                         else f'{label}, no libfprint driver')
        return '; '.join(dict.fromkeys(found)) if found else 'none found'

    def battery(self):
        # A mouse or headset reports a battery too. The computer's own powers the system.
        batteries = [supply for supply in self.entries('class/power_supply', r'.+')
                     if _text(supply / 'type') == 'Battery' and _text(supply / 'scope') != 'Device'
                     and _text(supply / 'present') != '0']
        if not batteries:
            return 'none found'
        reporting = all(_text(battery / 'capacity').isdigit() for battery in batteries)
        count = f'{len(batteries)} present' if len(batteries) > 1 else 'present'
        return f'{count}, {"reporting its charge" if reporting else "not reporting its charge"}'

    def brightness(self):
        return 'control present' if self.entries('class/backlight', r'.+') else 'no control found'

    def sleep(self):
        modes = re.findall(r'\[?[a-z0-9]+\]?', _text(self.sys / 'power/mem_sleep'))
        if not modes:
            return 'none offered'
        chosen = [mode.strip('[]') for mode in modes if mode.startswith('[')]
        offered = ', '.join(mode.strip('[]') for mode in modes)
        return f'{offered}; {chosen[0]} in use' if chosen and len(modes) > 1 else offered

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
                found.append(f'[{identity.group(2).lower()}:{identity.group(3).lower()}], recognized')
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
            usb_ids=('/usr/share/misc/usb.ids', '/usr/share/hwdata/usb.ids'), fingerprints=FINGERPRINTS,
            version=None):
    """The report's lines, in order, as (label, value)."""
    reader = _Reader(root, pci_ids, usb_ids, fingerprints)
    if version is None:
        version = system_info._read_lumenstep_version()
    processor = system_info._read_cpu(procfs=reader.proc, sysfs=reader.sys)
    return [
        ('Computer', reader.computer()),
        ('Processor', processor['full'] if _text(reader.proc / 'cpuinfo') else 'unknown'),
        ('Memory', reader.memory()),
        ('Graphics', reader.graphics()),
        ('Screen', reader.screens()),
        ('Brightness', reader.brightness()),
        ('Wi-Fi', reader.wifi()),
        ('Bluetooth', reader.bluetooth()),
        ('Sound', reader.sound()),
        ('Camera', reader.camera()),
        ('Touchpad', reader.touchpad()),
        ('Fingerprint reader', reader.fingerprint()),
        ('Battery', reader.battery()),
        ('Sleep', reader.sleep()),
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


def listed(text):
    """The two lines of a report the form lists reports by: which computer, and which LumenStep.

    A report that was sent is remembered by these two, so it is offered again
    when either has changed.
    """
    lines = {}
    for line in text.splitlines():
        label, found, value = line.partition(': ')
        if found:
            lines.setdefault(label, value)
    return dict(computer=lines.get('Computer', ''), lumenstep=lines.get('LumenStep', ''))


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
