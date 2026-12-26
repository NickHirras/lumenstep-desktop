# SPDX-License-Identifier: GPL-2.0-or-later
"""Suggest VM settings from a small, read-only sample of a local image."""

from pathlib import PurePath
import re
import struct
import uuid
from zlib import crc32


ISO_SECTOR = 2048
SUPPORTED_ARCHES = ("amd64", "arm64")
PE_MACHINES = {0x8664: "amd64", 0xAA64: "arm64", 0x014C: "i386", 0x01C2: "armhf"}
EFI_LOADERS = {b"bootx64.efi": "amd64", b"bootaa64.efi": "arm64",
               b"bootia32.efi": "i386", b"bootarm.efi": "armhf"}
EFI_PARTITION = uuid.UUID("c12a7328-f81f-11d2-ba4b-00a0c93ec93b").bytes_le
ARCH_NAMES = {"amd64": "64-bit Intel or AMD", "arm64": "64-bit Arm", "i386": "32-bit Intel or AMD",
              "armhf": "32-bit Arm", "armel": "32-bit Arm",
              "riscv64": "64-bit RISC-V", "ppc64el": "64-bit PowerPC",
              "s390x": "IBM Z", "loong64": "64-bit LoongArch"}

# Label prefix, user-facing name, memory in MiB, blank disk in GiB, CPUs.
SYSTEMS = {
    "lumenstep": (r"lumenstep", "LumenStep", 4096, 64, 2),
    "mint": (r"linux[-_ ]?mint", "Linux Mint", 4096, 48, 2),
    "ubuntu": (r"ubuntu", "Ubuntu", 6144, 32, 2),
    "kubuntu": (r"kubuntu", "Kubuntu", 4096, 40, 2),
    "xubuntu": (r"xubuntu", "Xubuntu", 2048, 32, 2),
    "debian": (r"debian", "Debian", 2048, 32, 2),
    "fedora": (r"fedora", "Fedora", 4096, 48, 2),
    "alpine": (r"alpine", "Alpine Linux", 1024, 16, 1),
    "arch": (r"archlinux|arch linux", "Arch Linux", 2048, 32, 2),
    "opensuse": (r"opensuse", "openSUSE", 4096, 48, 2),
    "nixos": (r"nixos", "NixOS", 4096, 48, 2),
    "freebsd": (r"freebsd", "FreeBSD", 2048, 32, 2),
    "windows": (r"windows|win(?:7|8|10|11)(?![0-9])|(?:cccoma|cpra|cev|cena|csa)_(?:x64|arm64|x86)fre",
                "Windows", 4096, 96, 2),
}
ARCH_TOKENS = (
    ("amd64", r"amd64|x86[_-]64|x64(?:fre|v[0-9]+)?"),
    ("arm64", r"aarch64|arm64(?:fre)?"),
    ("i386", r"i[3-6]86|x86(?:fre)?|ia32"),
    ("armhf", r"armhf|armv[5-8](?:h|l)?"),
    ("armel", r"armel"),
    ("riscv64", r"riscv64"),
    ("ppc64el", r"ppc64el|ppc64le"),
    ("s390x", r"s390x"),
    ("loong64", r"loong64|loongarch64"),
)


def u16(data, offset):
    return struct.unpack_from("<H", data, offset)[0]


def u32(data, offset):
    return struct.unpack_from("<I", data, offset)[0]


def be64(data, offset):
    return struct.unpack_from(">Q", data, offset)[0]


class Image:
    """Bound both bytes and seeks, including when data structures point to themselves."""

    def __init__(self, stream):
        self.stream = stream
        self.size = stream.seek(0, 2)
        self.bytes_left = 1024 * 1024
        self.reads_left = 1024

    def read(self, offset, count):
        if not (0 <= offset <= self.size - count and 0 < count <= self.bytes_left and self.reads_left):
            return b""
        self.reads_left -= 1
        self.bytes_left -= count
        self.stream.seek(offset)
        data = self.stream.read(count)
        return data if len(data) == count else b""


class Qcow:
    """Read ordinary allocated clusters only, without decompression or external data."""

    def __init__(self, image, header):
        self.image = image
        self.size = be64(header, 24)
        self.shift = struct.unpack_from(">I", header, 20)[0]
        self.l1_count = struct.unpack_from(">I", header, 36)[0]
        self.l1_offset = be64(header, 40)
        self.cluster = 1 << self.shift

    @classmethod
    def open(cls, image):
        header = image.read(0, 104)
        if not header.startswith(b"QFI\xfb"):
            return None
        version, backing, backing_length, shift, size, encryption = struct.unpack_from(">IQIIQI", header, 4)
        if (version not in (2, 3) or backing or backing_length or encryption or
                not 9 <= shift <= 21 or not 0 < size <= 2 << 40):
            return None
        # Unsupported incompatible features include external data files and extended L2 entries.
        if (version == 3 and be64(header, 72)) or be64(header, 40) < 1 << shift:
            return None
        return cls(image, header)

    def read(self, offset, count):
        if not (0 <= offset <= self.size - count and 0 < count <= self.image.bytes_left):
            return b""
        data = bytearray()
        mask = 0x00FFFFFFFFFFFE00
        l2_count = self.cluster // 8
        while count:
            cluster, within = divmod(offset, self.cluster)
            l1, l2 = divmod(cluster, l2_count)
            if l1 >= self.l1_count:
                return b""
            entry = self.image.read(self.l1_offset + l1 * 8, 8)
            table = be64(entry, 0) & mask if entry else 0
            if not table or table % self.cluster:
                return b""
            entry = self.image.read(table + l2 * 8, 8)
            if not entry:
                return b""
            descriptor = be64(entry, 0)
            physical = descriptor & mask
            if not physical or physical % self.cluster or descriptor & ((1 << 62) | 1):
                return b""
            taken = min(count, self.cluster - within)
            piece = self.image.read(physical + within, taken)
            if not piece:
                return b""
            data.extend(piece)
            offset += taken
            count -= taken
        return bytes(data)


def iso_entry(record):
    if (len(record) < 34 or record[1] or record[26] or record[27] or
            not 1 <= record[32] <= len(record) - 33):
        return None
    sector, size = u32(record, 2), u32(record, 10)
    if struct.unpack_from(">I", record, 6)[0] != sector or struct.unpack_from(">I", record, 14)[0] != size:
        return None
    # ISO 9660 may encode .disk as _DISK. Rock Ridge can preserve the original name.
    end = 33 + record[32]
    name = record[33:end].lower().split(b";", 1)[0].rstrip(b".")
    extra = record[end + (end % 2):]
    while len(extra) >= 4 and 4 <= extra[2] <= len(extra):
        length = extra[2]
        if extra[:2] == b"NM" and length >= 6 and not extra[4]:
            name = extra[5:length].lower()
            break
        extra = extra[length:]
    return name, (sector * ISO_SECTOR, size), bool(record[25] & 2)


def iso_dir(image, entry):
    entries = {}
    start, size = entry
    for position in range(0, min(size, 64 * 1024), ISO_SECTOR):
        block = image.read(start + position, min(ISO_SECTOR, size - position))
        cursor = 0
        while cursor < len(block) and 34 <= block[cursor] <= len(block) - cursor:
            length = block[cursor]
            record = iso_entry(block[cursor:cursor + length])
            if record:
                name, location, directory = record
                entries.setdefault((name, directory), location)
            cursor += length
    return entries


def iso_metadata(image):
    """Inspect the primary ISO tree and its El Torito boot catalog location."""
    label, catalog, root, info, windows = "", 0, None, "", False
    for sector in range(16, 48):
        block = image.read(sector * ISO_SECTOR, ISO_SECTOR)
        if block[1:6] in (b"BEA01", b"NSR02", b"NSR03", b"TEA01"):
            continue
        if block[1:7] != b"CD001\x01" or block[0] == 255:
            break
        if block[0] == 0 and block[7:39].rstrip(b"\0 ") == b"EL TORITO SPECIFICATION":
            catalog = u32(block, 71)
        if block[0] == 1 and not label:
            label = block[40:72].decode("ascii", "replace").strip(" \0")
            if block[128:132] == b"\x00\x08\x08\x00":
                root = iso_entry(block[156:190])
    if root and root[2]:
        entries = iso_dir(image, root[1])
        disk = entries.get((b".disk", True)) or entries.get((b"_disk", True))
        if disk:
            entry = iso_dir(image, disk).get((b"info", False))
            if entry:
                info = image.read(entry[0], min(entry[1], 512)).decode("ascii", "replace").partition("\n")[0]
        sources = entries.get((b"sources", True))
        if sources:
            children = iso_dir(image, sources)
            windows = (b"boot.wim", False) in children and any(
                (name, False) in children for name in (b"install.wim", b"install.esd", b"install.swm"))
    return label, info, windows, catalog


def udf_label(image):
    """Read just the primary volume name from a UDF descriptor sequence."""
    anchor = image.read(256 * ISO_SECTOR, 32)
    if (not anchor or u16(anchor, 0) != 2 or u32(anchor, 12) != 256 or
            (sum(anchor[:4]) + sum(anchor[5:16])) % 256 != anchor[4]):
        return ""
    size, start = struct.unpack_from("<II", anchor, 16)
    for sector in range(start, start + min(size // ISO_SECTOR, 32)):
        block = image.read(sector * ISO_SECTOR, 56)
        if not block or u16(block, 0) == 8:
            break
        length, compression = block[55], block[24]
        if u16(block, 0) == 1 and u32(block, 12) == sector and 2 <= length <= 31:
            if compression in (8, 16):
                codec = "latin-1" if compression == 8 else "utf-16-be"
                return block[25:24 + length].decode(codec, "replace").strip()
    return ""


def pe_arch(read):
    dos = read(0, 64)
    if not dos.startswith(b"MZ"):
        return None
    offset = u32(dos, 60)
    if not 64 <= offset <= 16384:
        return None
    pe = read(offset, 94)
    if not pe.startswith(b"PE\0\0") or not 70 <= u16(pe, 20) or u16(pe, 92) != 10:
        return None
    machine, magic = u16(pe, 4), u16(pe, 24)
    arch = PE_MACHINES.get(machine)
    if arch and magic == (0x10B if arch in ("i386", "armhf") else 0x20B):
        return arch
    return None


class Fat:
    """Read the short-name EFI fallback loaders from a FAT boot volume."""

    def __init__(self, read, size):
        self.read = read
        self.bits = 0
        self.complete = True
        boot = read(0, 512)
        if not boot or boot[510:512] != b"\x55\xaa":
            return
        sector, sectors_per_cluster, reserved, fats, roots = struct.unpack_from("<HBHBH", boot, 11)
        sectors = u16(boot, 19) or u32(boot, 32)
        fat_sectors = u16(boot, 22) or u32(boot, 36)
        if (sector not in (512, 1024, 2048, 4096) or sectors_per_cluster not in (1, 2, 4, 8, 16, 32, 64, 128)
                or not reserved or fats not in (1, 2) or not fat_sectors or sectors * sector > size):
            return
        self.cluster_size = sector * sectors_per_cluster
        self.fat_start, self.fat_size = reserved * sector, fat_sectors * sector
        self.root_offset = self.fat_start + fats * self.fat_size
        self.root_size = roots * 32
        self.data_offset = self.root_offset + (self.root_size + sector - 1) // sector * sector
        self.clusters = (sectors * sector - self.data_offset) // self.cluster_size
        if self.clusters <= 0:
            return
        if not roots and not u16(boot, 22):
            self.bits = 32
            self.root_cluster = u32(boot, 44)
        elif roots and u16(boot, 22) and self.clusters < 65525:
            self.bits = 12 if self.clusters < 4085 else 16
            self.root_cluster = 0

    def chain(self, cluster):
        seen = set()
        max_value = 1 << (28 if self.bits == 32 else self.bits)
        limit = min(self.clusters + 2, max_value - 16)
        while 2 <= cluster < limit and cluster not in seen and len(seen) < 32:
            seen.add(cluster)
            yield self.data_offset + (cluster - 2) * self.cluster_size
            pointer = cluster * self.bits // 8
            count = 4 if self.bits == 32 else 2
            data = self.read(self.fat_start + pointer, count) if pointer + count <= self.fat_size else b""
            if not data:
                break
            cluster = int.from_bytes(data, "little") >> (4 if self.bits == 12 and cluster % 2 else 0)
            cluster &= max_value - 1
            if cluster >= max_value - 8:
                return
        self.complete = False

    def directory(self, cluster):
        # FAT12/16 root directories are stored outside the data clusters.
        if cluster is None and self.bits != 32:
            blocks = (self.read(self.root_offset, min(self.root_size, 64 * 1024)),)
        else:
            blocks = (self.read(offset, self.cluster_size) for offset in self.chain(
                self.root_cluster if cluster is None else cluster))
        for block in blocks:
            if not block:
                self.complete = False
            for position in range(0, len(block), 32):
                record = block[position:position + 32]
                if len(record) != 32 or not record[0]:
                    return
                if record[0] != 0xE5 and not record[11] & 8:
                    name = record[:8].rstrip().lower()
                    suffix = record[8:11].rstrip().lower()
                    if suffix:
                        name += b"." + suffix
                    high = u16(record, 20) << 16 if self.bits == 32 else 0
                    yield name, bool(record[11] & 16), high | u16(record, 26), u32(record, 28)

    def prefix(self, cluster, size):
        # A PE header and its EFI subsystem field fit in the first 16 KiB + 94 bytes.
        chunks = []
        remaining = min(size, 16384 + 94)
        for offset in self.chain(cluster):
            count = min(self.cluster_size, remaining)
            data = self.read(offset, count)
            if not data:
                break
            chunks.append(data)
            remaining -= count
            if not remaining:
                break
        return b"".join(chunks)

    def architectures(self):
        if not self.bits:
            return set(), False
        cluster = None
        for name in (b"efi", b"boot"):
            entry = next((row for row in self.directory(cluster) if row[:2] == (name, True)), None)
            if not entry or not entry[2]:
                return set(), False
            cluster = entry[2]
        found = set()
        for name, directory, cluster, size in self.directory(cluster):
            if not directory and name in EFI_LOADERS:
                prefix = self.prefix(cluster, size)
                arch = pe_arch(lambda offset, count: prefix[offset:offset + count]
                               if offset + count <= len(prefix) else b"")
                if arch == EFI_LOADERS[name]:
                    found.add(arch)
                else:
                    self.complete = False
        return found, self.complete and bool(found)


def fat_architectures(image, start, size):
    if not 0 <= start < start + size <= image.size:
        return set(), False
    return Fat(lambda offset, count: image.read(start + offset, count)
               if 0 <= offset <= size - count else b"", size).architectures()


def iso_boot(image, catalog):
    """The default entry and section headers describe BIOS and EFI boot paths."""
    data = image.read(catalog * ISO_SECTOR, ISO_SECTOR) if catalog else b""
    if data[:1] != b"\x01" or data[30:32] != b"\x55\xaa" or sum(struct.unpack_from("<16H", data)) % 65536:
        return set(), False, False, False
    entries = [(data[1], data[32:64])]
    complete = True
    cursor = 64
    while cursor < len(data) and data[cursor]:
        header = data[cursor:cursor + 32]
        cursor += 32
        count = u16(header, 2)
        if header[0] not in (0x90, 0x91) or cursor + 32 * count > len(data):
            complete = False
            break
        for _ in range(count):
            entries.append((header[1], data[cursor:cursor + 32]))
            cursor += 32
        if header[0] == 0x91:
            break
        if cursor == len(data) or not data[cursor]:
            complete = False
    found, bios, efi = set(), False, False
    for platform, entry in entries:
        if entry[0] != 0x88:
            continue
        if platform == 0:
            bios = True
        elif platform == 0xEF:
            efi = True
            start = u32(entry, 8) * ISO_SECTOR
            archs, known = (fat_architectures(image, start, image.size - start)
                            if start and not entry[1] else (set(), False))
            found.update(archs)
            complete &= known
        else:
            complete = False
    return found, bios, efi, complete


def disk_boot(image):
    """Recognize a directly bootable FAT volume or the EFI partition of a disk."""
    mbr = image.read(0, 512)
    if not mbr or mbr[510:512] != b"\x55\xaa":
        return set(), False
    entries = [mbr[offset:offset + 16] for offset in range(446, 510, 16)]
    partitions, verified = [], True
    if any(entry[4] == 0xEE for entry in entries):
        # Hard disk images can use 512-byte or 4096-byte logical sectors.
        for sector in (512, 4096):
            header = image.read(sector, sector)
            if not header.startswith(b"EFI PART"):
                continue
            size, checksum = struct.unpack_from("<II", header, 12)
            if not 92 <= size <= sector or crc32(header[:16] + bytes(4) + header[20:size]) != checksum:
                break
            start = struct.unpack_from("<Q", header, 72)[0]
            count, length = struct.unpack_from("<II", header, 80)
            if length < 128 or length > 4096 or not count or not start:
                break
            table = image.read(start * sector, min(count, 128) * length)
            if not table:
                break
            verified = count <= 128 and crc32(table) == u32(header, 88)
            for index in range(0, len(table), length):
                entry = table[index:index + 48]
                if entry[:16] == EFI_PARTITION:
                    first, last = struct.unpack_from("<QQ", entry, 32)
                    partitions.append((first * sector, (last - first + 1) * sector))
            break
    else:
        partitions = [(u32(entry, 8) * 512, u32(entry, 12) * 512)
                      for entry in entries if entry[4] == 0xEF]
    if not partitions:
        partitions = [(0, image.size)]
    results = [fat_architectures(image, start, size) for start, size in partitions]
    # Nonempty boot code could supply a legacy path even when the EFI loader cannot run.
    arches = set().union(*(found for found, _known in results))
    return arches, verified and not any(mbr[:440]) and all(known for _found, known in results)


def architecture(text):
    # Recognize an architecture token, including variants like x86_64, without
    # misreading its x86 component as a second architecture.
    arches = {arch for arch, aliases in ARCH_TOKENS if re.search(
        rf"(?<![a-z0-9])(?:{aliases})(?![a-z0-9]|[_-]64)", text, re.I | re.ASCII)}
    return next(iter(arches)) if len(arches) == 1 else None


def system(text):
    normalized = text.lstrip().lower()
    for key, (pattern, name, *_settings) in SYSTEMS.items():
        match = re.match(rf"(?:{pattern})(?![a-z])", normalized, re.ASCII)
        if not match:
            continue
        rest = normalized[match.end():]
        if key == "windows":
            version = re.match(r"win(?:dows)?[ _-]*(11|10|8\.1|8|7)(?![0-9])", normalized)
        else:
            version = re.match(
                r"[ _-]*(?:(?:gnu/linux|linux|workstation|desktop|server|live|ws|dvd|netinst|standard|"
                r"extended|virtual|mini|leap|minimal)[ _-]+)*v?([0-9]{1,2}(?:\.[0-9]{1,2}){0,2})"
                r"(?![a-z0-9]|\.[0-9])", rest, re.ASCII)
        if version:
            name += " " + version[1]
            if key == "ubuntu" and re.match(r"[ _-]+lts\b", rest[version.end():]):
                name += " LTS"
        return key, name
    return None


def identify(stream, filename, kind, defaults, requested_arch=None):
    """Suggest settings for an already-open image and report known boot paths."""
    position = stream.tell()
    try:
        physical = Image(stream)
        image = Qcow.open(physical) if kind == "qcow2" else physical
        label, info, windows, catalog = iso_metadata(image) if image else ("", "", False, 0)
        arches, bios, efi, complete = set(), False, False, False
        if image and kind == "iso":
            arches, bios, efi, complete = iso_boot(image, catalog)
            label = label if system(label) else udf_label(image) or label
        elif image:
            arches, verified = disk_boot(image)
            complete = verified
    finally:
        stream.seek(position)

    stem = PurePath(filename).stem
    stem = "".join(character if character.isprintable() else " " for character in stem).strip()
    result = dict(os="unknown", name=stem[:80].rstrip() or "Virtual Machine", image_arch="unknown",
                  evidence="Unrecognized image", compatible=True, warning="",
                  **{key: defaults[key] for key in ("memory", "cpus", "disk", "firmware")})
    evidence = []
    for text, source in ((info, "Installer metadata"), (label, "Disc label"),
                         ("Windows" if windows else "", "Installer files"), (stem, "File name")):
        known = system(text)
        if known:
            result["os"], result["name"] = known
            evidence.append(source)
            break
    profile = SYSTEMS.get(result["os"])
    if profile:
        _, _, memory, disk, cpus = profile
        descriptions = " ".join(text.lower() for text in (info, label, stem)
                                if (system(text) or (None,))[0] == result["os"])
        variants = set(re.findall(r"[a-z0-9]+", descriptions))
        if result["os"] == "alpine" and variants & {"virtual", "virt"}:
            memory, disk = 512, 4
        if result["os"] == "debian" and "netinst" in variants:
            disk = 20
        result["memory"] = min(memory, defaults.get("memory_limit", defaults["memory"]))
        result["cpus"] = min(cpus, defaults["cpus"])
        if kind == "iso":
            result["disk"] = disk

    host = defaults["arch"]
    other_host = "arm64" if host == "amd64" else "amd64"
    host_order = [host, other_host]
    filename_arch = architecture(stem)
    info_arch = architecture(info)
    stored_arch = info_arch or architecture(label)
    if arches:
        if requested_arch in arches:
            detected = requested_arch
        elif host in arches:
            detected = host
        elif len(arches) == 1:
            detected = next(iter(arches))
        elif len(arches & set(SUPPORTED_ARCHES)) == 1:
            detected = next(iter(arches & set(SUPPORTED_ARCHES)))
        else:
            detected = None
        evidence.append("UEFI bootloader")
    else:
        detected = stored_arch or filename_arch
        source = ("Installer metadata" if info_arch else "Disc label") if stored_arch else "File name"
        if detected and source not in evidence:
            evidence.append(source)
        if bios and complete:
            evidence.append("BIOS boot catalog")
    result["image_arch"] = detected or "unknown"
    if evidence:
        result["evidence"] = " and ".join(evidence)

    if complete:
        if arches:
            bootable = (arches & set(SUPPORTED_ARCHES)) | ({"amd64"} if bios else set())
        elif bios and not efi:
            bootable = {"amd64"}
        else:
            bootable = None
    else:
        bootable = None

    if bootable is not None and not bootable:
        processors = " or ".join(ARCH_NAMES[arch] for arch in sorted(arches))
        result.update(
            compatible=False,
            arch=host,
            supported_arches=[],
            warning=(f"This image needs {processors} UEFI firmware. "
                     "Choose a 64-bit Intel or AMD (amd64) or 64-bit Arm (arm64) image."),
        )
        return result

    if requested_arch and bootable is not None and requested_arch not in bootable:
        if bios and requested_arch == "arm64" and "arm64" not in arches:
            if not efi:
                warning = ("This disc starts with Legacy BIOS, which requires an amd64 virtual machine. "
                           "Choose amd64 or pick a 64-bit Arm (arm64) image with UEFI.")
            else:
                processors = " or ".join(ARCH_NAMES[arch] for arch in sorted(arches))
                warning = (f"This disc starts with Legacy BIOS or {processors} UEFI, which cannot start as "
                           "64-bit Arm (arm64). Choose amd64 or pick a 64-bit Arm (arm64) image with UEFI.")
        else:
            processors = " or ".join(ARCH_NAMES[arch] for arch in sorted(arches or bootable))
            warning = (f"This image needs {processors} UEFI firmware and cannot start as "
                       f"{ARCH_NAMES[requested_arch]} ({requested_arch}).")
        result.update(
            compatible=False,
            arch=requested_arch,
            supported_arches=[arch for arch in host_order if arch in bootable],
            warning=warning,
        )
        return result

    supported_arches = [arch for arch in host_order if arch in bootable] if bootable is not None else list(host_order)
    if requested_arch in SUPPORTED_ARCHES:
        target_arch = requested_arch
    elif len(supported_arches) == 1:
        target_arch = supported_arches[0]
    elif host in arches:
        target_arch = host
    elif detected in SUPPORTED_ARCHES:
        target_arch = detected
    else:
        target_arch = host

    result["arch"] = target_arch
    result["supported_arches"] = supported_arches
    if bios and target_arch == "amd64" and ((not efi and complete) or (arches and "amd64" not in arches)):
        result["firmware"] = "bios"
    elif target_arch == "arm64":
        result["firmware"] = "uefi"

    if stored_arch and filename_arch and stored_arch != filename_arch and not arches:
        hint = "installer metadata" if info_arch else "disc label"
        result["warning"] = f"The file name and {hint} disagree about the processor type."
    elif arches and target_arch not in arches and not (bios and target_arch == "amd64"):
        processors = " or ".join(ARCH_NAMES[arch] for arch in sorted(arches))
        result["warning"] = (f"The detected UEFI bootloader is for {processors}. "
                             "Check the architecture under Customize hardware.")
    elif target_arch != host:
        if arches and filename_arch and filename_arch not in arches:
            result["warning"] = (f"The file name and UEFI bootloader disagree. "
                                 f"This {ARCH_NAMES[target_arch]} ({target_arch}) image will run with software emulation on this computer.")
        elif arches or (bios and not efi and complete):
            result["warning"] = (f"This {ARCH_NAMES[target_arch]} ({target_arch}) image will run with "
                                 "software emulation on this computer.")
        elif detected == target_arch:
            hint = ("installer metadata" if info_arch else "disc label") if stored_arch else "file name"
            result["warning"] = (f"The {hint} suggests {ARCH_NAMES[target_arch]} ({target_arch}), "
                                 "which runs with software emulation on this computer.")
        else:
            result["warning"] = (f"This {ARCH_NAMES[target_arch]} ({target_arch}) machine will run with "
                                 "software emulation on this computer.")
    elif detected == host and filename_arch and arches and filename_arch not in arches:
        result["warning"] = (f"The file name and UEFI bootloader disagree. "
                             f"The bootloader is for {ARCH_NAMES[detected]}.")
    elif detected and not arches and detected != host and (detected, host) != ("i386", "amd64"):
        hint = "installer metadata" if stored_arch else "file name"
        processor = ARCH_NAMES[detected]
        result["warning"] = f"The {hint} suggests {processor}. Check that the image matches the selected architecture."
    return result
