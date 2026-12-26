# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise bounded image identification with synthetic boot media."""
from io import BytesIO
import struct
import unittest
from zlib import crc32

from vm_identify import EFI_PARTITION, ISO_SECTOR, identify


DEFAULTS = dict(arch="amd64", memory=4096, cpus=2, disk=64, network="off", firmware="uefi")


def directory_record(name, lba, size, directory=False):
    length = 33 + len(name) + (len(name) % 2 == 0)
    data = bytearray(length)
    data[0] = length
    struct.pack_into("<I", data, 2, lba)
    struct.pack_into(">I", data, 6, lba)
    struct.pack_into("<I", data, 10, size)
    struct.pack_into(">I", data, 14, size)
    data[25] = 2 if directory else 0
    data[28:32] = b"\x01\x00\x00\x01"
    data[32] = len(name)
    data[33:33 + len(name)] = name
    return data


def iso(label=b"DISC", info=b"", boots=()):
    installer = bytearray(32 * ISO_SECTOR)
    pvd = 16 * ISO_SECTOR
    installer[pvd:pvd + 7] = b"\x01CD001\x01"
    installer[pvd + 40:pvd + 72] = label.ljust(32, b" ")
    installer[pvd + 128:pvd + 132] = b"\x00\x08\x08\x00"
    installer[pvd + 156:pvd + 190] = directory_record(b"\0", 24, ISO_SECTOR, directory=True)
    root = directory_record(b"_DISK", 25, ISO_SECTOR, directory=True)
    if info:
        installer[24 * ISO_SECTOR:24 * ISO_SECTOR + len(root)] = root
        record = directory_record(b"INFO.;1", 26, len(info))
        installer[25 * ISO_SECTOR:25 * ISO_SECTOR + len(record)] = record
        installer[26 * ISO_SECTOR:26 * ISO_SECTOR + len(info)] = info

    term = 17
    if boots:
        boot_record = 17 * ISO_SECTOR
        installer[boot_record:boot_record + 7] = b"\0CD001\x01"
        installer[boot_record + 7:boot_record + 30] = b"EL TORITO SPECIFICATION"
        struct.pack_into("<I", installer, boot_record + 71, 22)
        catalog = bytearray(ISO_SECTOR)
        catalog[0] = 1
        catalog[1] = 0 if boots[0] == "bios" else 0xEF
        catalog[30:32] = b"\x55\xaa"
        struct.pack_into("<H", catalog, 28, -sum(struct.unpack_from("<16H", catalog)) % 65536)
        for index, boot in enumerate(boots):
            if index:
                offset = 64 * index
                catalog[offset] = 0x91 if index == len(boots) - 1 else 0x90
                catalog[offset + 1] = 0 if boot == "bios" else 0xEF
                struct.pack_into("<H", catalog, offset + 2, 1)
            entry = 32 + index * 64
            catalog[entry] = 0x88
            sector = len(installer) // ISO_SECTOR
            struct.pack_into("<I", catalog, entry + 8, sector)
            installer.extend(bytes(ISO_SECTOR) if boot in ("bios", "invalid") else fat(boot))
        installer[22 * ISO_SECTOR:23 * ISO_SECTOR] = catalog
        term = 18
    installer[term * ISO_SECTOR:term * ISO_SECTOR + 7] = b"\xffCD001\x01"
    return installer


def fat(architecture):
    filesystem = bytearray(64 * 512)
    filesystem[:3] = b"\xeb\x3c\x90"
    struct.pack_into("<HBHBHHBHHH", filesystem, 11, 512, 1, 1, 1, 16, 64, 0xF8, 1, 1, 1)
    filesystem[510:512] = b"\x55\xaa"
    # Cluster 2 holds EFI, cluster 3 holds BOOT, cluster 4 holds the EFI application.
    filesystem[512:520] = b"\xf8\xff\xff\xff\xff\xff\xff\x0f"
    names = {"amd64": (b"BOOTX64 EFI", 0x8664), "arm64": (b"BOOTAA64EFI", 0xAA64),
             "i386": (b"BOOTIA32EFI", 0x014C)}
    loader, machine = names[architecture]
    for sector, name, is_dir, cluster, size in (
        (2, b"EFI        ", True, 2, 0), (3, b"BOOT       ", True, 3, 0), (4, loader, False, 4, 512)
    ):
        offset = sector * 512
        filesystem[offset:offset + 11] = name
        filesystem[offset + 11] = 16 if is_dir else 0
        struct.pack_into("<HI", filesystem, offset + 26, cluster, size)
    offset = 5 * 512
    filesystem[offset:offset + 2] = b"MZ"
    struct.pack_into("<I", filesystem, offset + 60, 64)
    filesystem[offset + 64:offset + 68] = b"PE\0\0"
    struct.pack_into("<H", filesystem, offset + 68, machine)
    struct.pack_into("<H", filesystem, offset + 84, 224 if architecture == "i386" else 240)
    struct.pack_into("<H", filesystem, offset + 88, 0x10B if architecture == "i386" else 0x20B)
    struct.pack_into("<H", filesystem, offset + 156, 10)
    return filesystem


def gpt(partition):
    image = bytearray(8 * 512)
    image[450] = 0xEE
    struct.pack_into("<II", image, 454, 1, len(partition) // 512 + 7)
    image[510:512] = b"\x55\xaa"
    image[512:520] = b"EFI PART"
    struct.pack_into("<II", image, 520, 0x00010000, 92)
    struct.pack_into("<QII", image, 512 + 72, 2, 1, 128)
    image[1024:1040] = EFI_PARTITION
    struct.pack_into("<QQ", image, 1024 + 32, 8, 8 + len(partition) // 512 - 1)
    struct.pack_into("<I", image, 512 + 88, crc32(image[1024:1152]))
    struct.pack_into("<I", image, 512 + 16, crc32(image[512:604]))
    image.extend(partition)
    return image


def qcow(disk):
    cluster = 4096
    disk = disk + bytes(-len(disk) % cluster)
    clusters = len(disk) // cluster
    assert clusters <= cluster // 8
    data = bytearray(3 * cluster)
    struct.pack_into(">4sIQIIQIIQ", data, 0, b"QFI\xfb", 3, 0, 0, 12, len(disk), 0, 1, cluster)
    struct.pack_into(">Q", data, cluster, 2 * cluster | 1 << 63)
    for index in range(clusters):
        struct.pack_into(">Q", data, 2 * cluster + index * 8, len(data) | 1 << 63)
        data.extend(disk[index * cluster:(index + 1) * cluster])
    return data


class Identification(unittest.TestCase):
    def inspect(self, data, name="sample.iso", kind="iso", requested_arch=None, **settings):
        stream = BytesIO(data)
        stream.seek(7)
        result = identify(stream, name, kind, dict(DEFAULTS, **settings), requested_arch=requested_arch)
        self.assertEqual(stream.tell(), 7)
        self.assertEqual(stream.getvalue(), data)
        return result

    def test_lumenstep_metadata_wins_over_renamed_file(self):
        media = iso(b"LUMENSTEP", b"LumenStep 0.14.0 amd64 (2026-12-24)\n", ("amd64",))
        result = self.inspect(media, "/private/ubuntu-24.04-arm64.iso", memory=1536, cpus=1)
        self.assertEqual(result["os"], "lumenstep")
        self.assertEqual(result["name"], "LumenStep 0.14.0")
        self.assertEqual(result["image_arch"], "amd64")
        self.assertEqual(result["evidence"], "Installer metadata and UEFI bootloader")
        self.assertTrue(result["compatible"])
        self.assertIn("disagree", result["warning"])
        self.assertEqual((result["memory"], result["disk"], result["cpus"], result["firmware"]),
                         (1536, 64, 1, "uefi"))
        self.assertNotIn("private", str(result))

    def test_disc_labels_and_filename_profiles(self):
        for label, filename, os, name, evidence in (
            (b"Debian 13.1.0 arm64", "installer.iso", "debian", "Debian 13.1.0", "Disc label"),
            (b"Ubuntu 24.04.3 LTS amd64", "stage.iso", "ubuntu", "Ubuntu 24.04.3 LTS", "Disc label"),
            (b"Linux Mint 22.2 Cinnamon 64-bit", "stage.iso", "mint", "Linux Mint 22.2", "Disc label"),
            (b"Fedora-WS-Live-43-1-6", "stage.iso", "fedora", "Fedora 43", "Disc label"),
            (b"CCCOMA_X64FRE_EN-US_DV9", "stage.iso", "windows", "Windows", "Disc label"),
            (b"ISOIMAGE", "Win11_24H2_English_x64.iso", "windows", "Windows 11", "File name"),
            (b"ISOIMAGE", "alpine-standard-3.22.1-aarch64.iso", "alpine", "Alpine Linux 3.22.1", "File name"),
        ):
            with self.subTest(os=os, evidence=evidence):
                result = self.inspect(iso(label), filename)
                self.assertEqual((result["os"], result["name"], result["evidence"]), (os, name, evidence))
                self.assertTrue(result["compatible"])

    def test_cross_arch_and_wrong_boot_architecture(self):
        name = "debian-13-arm64-netinst.iso"
        advisory = self.inspect(iso(), name)
        self.assertEqual(advisory["image_arch"], "arm64")
        self.assertEqual(advisory["arch"], "arm64")
        self.assertEqual(advisory["supported_arches"], ["amd64", "arm64"])
        self.assertTrue(advisory["compatible"])
        self.assertIn("file name", advisory["warning"])
        self.assertIn("software emulation", advisory["warning"])
        override = self.inspect(iso(), name, requested_arch="amd64")
        self.assertEqual(override["arch"], "amd64")
        self.assertTrue(override["compatible"])
        self.assertIn("file name", override["warning"])
        verified = self.inspect(iso(boots=("arm64",)), "debian-13-amd64-netinst.iso")
        self.assertEqual(verified["image_arch"], "arm64")
        self.assertEqual(verified["arch"], "arm64")
        self.assertEqual(verified["supported_arches"], ["arm64"])
        self.assertTrue(verified["compatible"])
        self.assertIn("software emulation", verified["warning"])
        self.assertIn("disagree", verified["warning"])
        rejected = self.inspect(iso(boots=("arm64",)), "debian-13-amd64-netinst.iso", requested_arch="amd64")
        self.assertFalse(rejected["compatible"])
        self.assertEqual(rejected["supported_arches"], ["arm64"])
        self.assertIn("64-bit Arm", rejected["warning"])
        mislabeled = self.inspect(iso(info=b"Debian 13 GNU/Linux amd64"), name)
        self.assertTrue(mislabeled["compatible"])
        self.assertIn("disagree", mislabeled["warning"])
        arm_host = self.inspect(iso(boots=("amd64",)), "installer.iso", arch="arm64")
        self.assertTrue(arm_host["compatible"])
        self.assertEqual(arm_host["arch"], "amd64")
        self.assertEqual(arm_host["supported_arches"], ["amd64"])
        self.assertIn("software emulation", arm_host["warning"])
        arm_rejected = self.inspect(iso(boots=("amd64",)), "installer.iso", requested_arch="arm64", arch="arm64")
        self.assertFalse(arm_rejected["compatible"])
        self.assertIn("Intel or AMD", arm_rejected["warning"])

    def test_multiple_boot_paths(self):
        media = iso(boots=("amd64", "arm64"))
        for host in ("amd64", "arm64"):
            result = self.inspect(media, arch=host)
            self.assertTrue(result["compatible"])
            self.assertEqual(result["image_arch"], host)
            self.assertEqual(result["arch"], host)
            self.assertEqual(result["supported_arches"][0], host)
            self.assertEqual(set(result["supported_arches"]), {"amd64", "arm64"})
            self.assertEqual(result["warning"], "")
        for boots in (("bios",), ("bios", "i386")):
            self.assertEqual(self.inspect(iso(boots=boots))["firmware"], "bios")
            bios_on_arm = self.inspect(iso(boots=boots), arch="arm64")
            self.assertTrue(bios_on_arm["compatible"])
            self.assertEqual((bios_on_arm["arch"], bios_on_arm["firmware"]), ("amd64", "bios"))
            self.assertEqual(bios_on_arm["supported_arches"], ["amd64"])
            self.assertIn("software emulation", bios_on_arm["warning"])
            bios_wrong = self.inspect(iso(boots=boots), requested_arch="arm64", arch="arm64")
            self.assertFalse(bios_wrong["compatible"])
            self.assertIn("Legacy BIOS", bios_wrong["warning"])
        self.assertFalse(self.inspect(iso(boots=("i386",)))["compatible"])
        self.assertEqual(self.inspect(iso(boots=("i386",)))["supported_arches"], [])
        self.assertTrue(self.inspect(iso(boots=("arm64", "invalid")))["compatible"])
        media = iso(boots=("arm64",))
        alternative = 32 * ISO_SECTOR + 4 * 512 + 32
        media[alternative:alternative + 11] = b"BOOTX64 EFI"
        struct.pack_into("<HI", media, alternative + 26, 5, 512)
        # An unreadable alternate loader leaves the architecture advisory.
        self.assertTrue(self.inspect(media)["compatible"])

    def test_efi_disks_and_existing_capacity(self):
        for data, kind, name in (
            (gpt(fat("arm64")), "raw", "alpine-virt-aarch64.img"),
            (gpt(fat("arm64")), "raw", "alpine-virt-aarch64.raw"),
            (qcow(gpt(fat("arm64"))), "qcow2", "alpine-virt-aarch64.qcow2"),
        ):
            with self.subTest(name=name):
                result = self.inspect(data, name, kind)
                self.assertEqual((result["os"], result["image_arch"], result["arch"]), ("alpine", "arm64", "arm64"))
                self.assertTrue(result["compatible"])
                self.assertEqual(result["supported_arches"], ["arm64"])
                self.assertIn("software emulation", result["warning"])
                self.assertEqual(result["disk"], DEFAULTS["disk"])
                self.assertEqual((result["memory"], result["cpus"]), (512, 1))
                self.assertFalse(self.inspect(data, name, kind, requested_arch="amd64")["compatible"])
        superfloppy = self.inspect(fat("arm64"), "disk.raw", "raw")
        self.assertEqual(superfloppy["image_arch"], "arm64")
        self.assertTrue(superfloppy["compatible"])
        disk = gpt(fat("arm64"))
        disk[0] = 0xFA
        self.assertTrue(self.inspect(disk, "disk.raw", "raw")["compatible"])

    def test_unsupported_qcow_layout_is_advisory_only(self):
        for offset, patch in ((8, struct.pack(">Q", 4096)), (72, struct.pack(">Q", 4)),
                              (8192, struct.pack(">Q", 1 << 62))):
            image = qcow(fat("arm64"))
            image[offset:offset + len(patch)] = patch
            result = self.inspect(image, "Fedora-Cloud-43.aarch64.qcow2", "qcow2")
            self.assertTrue(result["compatible"])
            self.assertEqual(result["evidence"], "File name")
            self.assertEqual(result["image_arch"], "arm64")

    def test_recommendations_match_catalog_profiles_within_host_budget(self):
        ubuntu = self.inspect(iso(b"Ubuntu 24.04 LTS amd64"), memory_limit=8192)
        self.assertEqual((ubuntu["memory"], ubuntu["disk"]), (6144, 32))
        ubuntu = self.inspect(iso(b"Ubuntu 24.04 LTS amd64"), memory_limit=3072)
        self.assertEqual(ubuntu["memory"], 3072)
        debian = self.inspect(iso(b"Debian 13.1.0 amd64"), "debian-13.1.0-amd64-netinst.iso")
        self.assertEqual((debian["memory"], debian["disk"]), (2048, 20))
        alpine = self.inspect(iso(b"alpine-virt-3.22.1-x86_64"))
        self.assertEqual((alpine["memory"], alpine["disk"], alpine["cpus"]), (512, 4, 1))

    def test_udf_windows_disc_label(self):
        image = bytearray(258 * ISO_SECTOR)
        image[16 * ISO_SECTOR:16 * ISO_SECTOR + 7] = b"\0BEA01\x01"
        anchor = 256 * ISO_SECTOR
        struct.pack_into("<H", image, anchor, 2)
        struct.pack_into("<III", image, anchor + 12, 256, ISO_SECTOR, 257)
        image[anchor + 4] = sum(image[anchor:anchor + 16]) % 256
        pvd = 257 * ISO_SECTOR
        struct.pack_into("<H", image, pvd, 1)
        struct.pack_into("<I", image, pvd + 12, 257)
        label = b"\x08CCCOMA_X64FRE_EN-US_DV9"
        image[pvd + 24:pvd + 24 + len(label)] = label
        image[pvd + 55] = len(label)
        profile = self.inspect(image)
        self.assertEqual((profile["os"], profile["image_arch"], profile["evidence"]),
                         ("windows", "amd64", "Disc label"))
        image[anchor + 4] ^= 1
        self.assertEqual(self.inspect(image)["os"], "unknown")

    def test_unknown_image_preserves_hardware_defaults_and_safe_stem(self):
        name = "not-ubuntu-x64\n" + "z" * 85
        result = self.inspect(iso(b"MYSTERY"), f"/private/{name}.iso")
        self.assertEqual(result["os"], "unknown")
        self.assertEqual(result["arch"], DEFAULTS["arch"])
        self.assertEqual(result["supported_arches"], ["amd64", "arm64"])
        self.assertEqual(len(result["name"]), 80)
        self.assertTrue(result["name"].isprintable())
        self.assertTrue(result["name"].startswith("not-ubuntu-x64"))
        self.assertNotIn("private", str(result))
        for key in ("memory", "disk", "cpus", "firmware"):
            self.assertEqual(result[key], DEFAULTS[key])
        other = self.inspect(iso(b"MYSTERY"), "mystery.iso", requested_arch="arm64")
        self.assertTrue(other["compatible"])
        self.assertEqual((other["arch"], other["firmware"]), ("arm64", "uefi"))
        self.assertIn("software emulation", other["warning"])

    def test_malformed_metadata_and_reads_are_bounded(self):
        media = iso(b"MYSTERY", b"Debian 99 arm64", ("arm64",))
        struct.pack_into("<I", media, 24 * ISO_SECTOR + 2, 0xFFFFFFFF)
        media[22 * ISO_SECTOR + 4] ^= 1  # Break the catalog checksum.
        for query in (media, media[:24 * ISO_SECTOR + 40], bytes(20)):
            self.assertEqual(self.inspect(query)["os"], "unknown")
            self.assertTrue(self.inspect(query)["compatible"])

        class CountingStream(BytesIO):
            read_size = reads = 0

            def read(self, size=-1):
                self.reads += 1
                self.read_size += size
                return super().read(size)

        stream = CountingStream(iso(boots=("invalid",) * 30))
        identify(stream, "unknown.iso", "iso", DEFAULTS)
        self.assertLessEqual(stream.read_size, 1024 * 1024)
        self.assertLessEqual(stream.reads, 1024)


if __name__ == "__main__":
    unittest.main()
