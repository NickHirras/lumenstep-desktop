#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Verify a Live ISO's GPT/ESP layout, checksums, squashfs, and UEFI Secure Boot menu.

Usage:
  python3 -B iso/boot_test.py <iso_path> [out_dir]
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import uuid

_EFI_PART_GUID = uuid.UUID("C12A7328-F81F-11D2-BA4B-00A0C93EC93B").bytes_le
_ARCH_SPECS = {
    "amd64": {
        "efi_files": ("BOOTX64.EFI", "grubx64.efi", "mmx64.efi"),
        "qemu": "qemu-system-x86_64",
        "code": "/usr/share/OVMF/OVMF_CODE_4M.ms.fd",
        "vars": "/usr/share/OVMF/OVMF_VARS_4M.ms.fd",
        "machine": ("q35,smm=on,vmport=off",),
        "extra": ("-global", "driver=cfi.pflash01,property=secure,value=on"),
        "display": "virtio-vga,xres=1440,yres=900",
    },
    "arm64": {
        "efi_files": ("BOOTAA64.EFI", "grubaa64.efi", "mmaa64.efi"),
        "qemu": "qemu-system-aarch64",
        "code": "/usr/share/AAVMF/AAVMF_CODE.ms.fd",
        "vars": "/usr/share/AAVMF/AAVMF_VARS.ms.fd",
        "machine": ("virt",),
        "extra": (),
        "display": "virtio-gpu-pci,xres=1440,yres=900",
    },
}


def infer_arch(iso_path: Path) -> str:
    match = re.search(r"-(amd64|arm64)\.iso$", iso_path.name)
    if not match:
        raise ValueError(f"Cannot infer arch from ISO filename: {iso_path.name!r}")
    return match.group(1)


def find_esp_offset(iso_path: Path) -> int:
    """Parse the GPT header at LBA 1 and return the byte offset of the EFI System Partition."""
    with iso_path.open("rb") as fh:
        fh.seek(512)
        header = fh.read(92)
        if len(header) < 92 or header[:8] != b"EFI PART":
            raise RuntimeError("Missing GPT header (EFI PART) on ISO image")
        entries_lba = struct.unpack_from("<Q", header, 72)[0]
        num_entries, entry_size = struct.unpack_from("<II", header, 80)
        fh.seek(entries_lba * 512)
        for _ in range(num_entries):
            entry = fh.read(entry_size)
            if len(entry) < 128:
                break
            if entry[:16] == _EFI_PART_GUID:
                first_lba = struct.unpack_from("<Q", entry, 32)[0]
                return first_lba * 512
    raise RuntimeError("No EFI System Partition found in GPT table")


def check_iso_contents(iso_path: Path, arch: str, notes: list[str]) -> None:
    spec = _ARCH_SPECS[arch]
    esp_offset = find_esp_offset(iso_path)
    notes.append(f"ESP byte offset: {esp_offset}")

    listing = subprocess.run(
        ["mdir", "-b", "-i", f"{iso_path}@@{esp_offset}", "::/EFI/BOOT"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    present = {Path(line.strip().replace("\\", "/")).name.lower() for line in listing.splitlines() if line.strip()}
    for required in spec["efi_files"]:
        if required.lower() not in present:
            raise RuntimeError(f"Missing EFI binary {required} in ::/EFI/BOOT (found: {sorted(present)})")
    notes.append(f"EFI binaries verified: {', '.join(spec['efi_files'])}")

    with tempfile.TemporaryDirectory(prefix="lumen-iso-check-") as stage_str:
        stage = Path(stage_str)
        subprocess.run(
            [
                "xorriso",
                "-osirrox",
                "on",
                "-indev",
                str(iso_path),
                "-extract",
                "/.disk",
                str(stage / ".disk"),
                "-extract",
                "/boot/grub/grub.cfg",
                str(stage / "grub.cfg"),
                "-extract",
                "/live",
                str(stage / "live"),
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        # Ensure extracted dirs/files are writable so TemporaryDirectory cleans up cleanly.
        for root_dir, dirs, files in os.walk(stage):
            os.chmod(root_dir, 0o700)
            for name in files:
                os.chmod(os.path.join(root_dir, name), 0o600)

        disk_info = (stage / ".disk" / "info").read_text(encoding="utf-8").strip()
        if not re.match(rf"^LumenStep \S+ {re.escape(arch)} \([0-9]{{4}}-[0-9]{{2}}-[0-9]{{2}}\)$", disk_info):
            raise RuntimeError(f"Unexpected .disk/info for {arch}: {disk_info!r}")
        notes.append(f".disk/info: {disk_info}")

        grub_cfg = (stage / "grub.cfg").read_text(encoding="utf-8")
        if 'menuentry "Start LumenStep"' not in grub_cfg:
            raise RuntimeError("Missing 'Start LumenStep' entry in /boot/grub/grub.cfg")

        subprocess.run(
            ["sha256sum", "-c", str(stage / ".disk" / "sha256sums")],
            cwd=stage / "live",
            check=True,
            capture_output=True,
            text=True,
        )
        notes.append("Live payload SHA-256 sums verified")

        sq_stat = subprocess.run(
            ["unsquashfs", "-s", str(stage / "live" / "filesystem.squashfs")],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
        for line in sq_stat.splitlines():
            if line.startswith(("Compression ", "Filesystem size ")):
                notes.append(line.strip())

        fs_size = int((stage / "live" / "filesystem.size").read_text(encoding="utf-8").strip())
        if fs_size <= 1_000_000_000:
            raise RuntimeError(f"filesystem.size unexpectedly small: {fs_size}")
        notes.append(f"filesystem.size: {fs_size} bytes")

        shutil.rmtree(stage / "live")


def copy_sparse(src: Path, dst: Path) -> None:
    with src.open("rb") as inp, dst.open("wb") as out:
        offset = 0
        while True:
            chunk = inp.read(65536)
            if not chunk:
                break
            if any(chunk):
                out.seek(offset)
                out.write(chunk)
            offset += len(chunk)
        out.truncate(offset)


def sample_colors(ppm_path: Path) -> int:
    data = ppm_path.read_bytes()
    header_parts = data.split(maxsplit=3)
    width, height = int(header_parts[1]), int(header_parts[2])
    pixels = data[-width * height * 3 :]
    colors = set()
    step_y = max(1, height // 48)
    step_x = max(1, width // 48)
    for row in range(8, height, step_y):
        for col in range(8, width, step_x):
            at = (row * width + col) * 3
            colors.add(pixels[at : at + 3])
    return len(colors)


def qmp_call(sock: socket.socket, reader, events: list[str], execute: str, **arguments):
    payload = {"execute": execute}
    if arguments:
        payload["arguments"] = arguments
    sock.sendall(json.dumps(payload).encode("utf-8") + b"\n")
    while True:
        line = reader.readline()
        if not line:
            raise RuntimeError("QEMU closed QMP socket unexpectedly")
        reply = json.loads(line)
        if "event" in reply:
            events.append(reply["event"])
        elif "error" in reply:
            raise RuntimeError(f"QMP {execute}: {reply['error']['desc']}")
        else:
            return reply.get("return")


def boot_secure_menu(iso_path: Path, arch: str, out_dir: Path, notes: list[str]) -> None:
    spec = _ARCH_SPECS[arch]
    shots_dir = out_dir / "shots"
    shots_dir.mkdir(parents=True, exist_ok=True)
    shot_path = shots_dir / "01-secure-boot-menu.png"
    serial_dest = out_dir / "serial.log"

    if not Path(spec["code"]).is_file() or not Path(spec["vars"]).is_file():
        raise RuntimeError(f"Missing UEFI Secure Boot firmware files: {spec['code']} / {spec['vars']}")

    with tempfile.TemporaryDirectory(prefix="lumen-boot-") as run_str:
        run_dir = Path(run_str)
        vars_path = run_dir / "vars.fd"
        copy_sparse(Path(spec["vars"]), vars_path)
        control = run_dir / "control"
        serial_log = run_dir / "serial.log"
        qemu_log = run_dir / "qemu.log"
        ppm_path = run_dir / "screen.ppm"

        kvm = os.access("/dev/kvm", os.R_OK | os.W_OK)
        cmd = [
            spec["qemu"],
            "-name",
            f"lumenstep-boot-{arch}",
            "-nodefaults",
            "-no-user-config",
            "-machine",
            *spec["machine"],
            "-m",
            "1024",
            "-smp",
            "2",
            *(["-accel", "kvm", "-cpu", "host"] if kvm else ["-accel", "tcg", "-cpu", "max"]),
            *spec["extra"],
            "-drive",
            f"if=pflash,format=raw,unit=0,readonly=on,file={spec['code']}",
            "-drive",
            f"if=pflash,format=raw,unit=1,file={vars_path}",
            "-device",
            spec["display"],
            "-display",
            "none",
            "-device",
            "qemu-xhci,id=usb",
            "-device",
            "usb-kbd,bus=usb.0",
            "-drive",
            f"if=none,id=stick,format=raw,readonly=on,file={iso_path.resolve()}",
            "-device",
            "usb-storage,bus=usb.0,drive=stick,removable=on,bootindex=1",
            "-nic",
            "none",
            "-qmp",
            "unix:control,server=on,wait=off",
            "-serial",
            f"file:{serial_log}",
        ]
        notes.append(f"QEMU accel: {'kvm' if kvm else 'tcg'}, command: {spec['qemu']} -machine {spec['machine'][0]}")

        with qemu_log.open("w", encoding="utf-8") as log_fh:
            proc = subprocess.Popen(cmd, stdout=log_fh, stderr=subprocess.STDOUT, cwd=run_dir)
            sock = None
            try:
                wait_sock = time.monotonic() + 20
                while not control.exists():
                    if proc.poll() is not None or time.monotonic() > wait_sock:
                        detail = qemu_log.read_text(encoding="utf-8", errors="replace").strip()
                        raise RuntimeError(f"QEMU did not open QMP socket: {detail}")
                    time.sleep(0.05)

                sock = socket.socket(socket.AF_UNIX)
                sock.connect(str(control))
                reader = sock.makefile("r")
                events: list[str] = []
                json.loads(reader.readline())
                qmp_call(sock, reader, events, "qmp_capabilities")

                deadline = time.monotonic() + 120
                last_colors = 0
                last_ocr = ""
                while time.monotonic() < deadline:
                    if proc.poll() is not None:
                        raise RuntimeError("QEMU exited before showing the Dusk startup menu")
                    try:
                        qmp_call(
                            sock,
                            reader,
                            events,
                            "send-key",
                            keys=[{"type": "qcode", "data": "up"}],
                            **{"hold-time": 60},
                        )
                    except RuntimeError:
                        pass
                    time.sleep(0.5)
                    qmp_call(sock, reader, events, "screendump", filename=str(ppm_path))
                    last_colors = sample_colors(ppm_path)
                    qmp_call(sock, reader, events, "screendump", filename=str(shot_path), format="png")
                    if last_colors > 40:
                        last_ocr = subprocess.run(
                            ["tesseract", str(shot_path), "-", "--psm", "11"],
                            check=True,
                            capture_output=True,
                            text=True,
                        ).stdout
                        if "start lumenstep" in " ".join(last_ocr.split()).lower():
                            notes.append(f"Secure Boot Dusk GRUB menu verified ({last_colors} sampled colors)")
                            return
                    time.sleep(1.0)

                raise RuntimeError(
                    f"Timed out waiting for graphical Dusk GRUB menu under Secure Boot "
                    f"(colors={last_colors}, ocr={last_ocr!r})"
                )
            finally:
                if sock is not None:
                    try:
                        qmp_call(sock, reader, events, "quit")
                    except Exception:
                        proc.kill()
                    sock.close()
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
                if serial_log.exists():
                    shutil.copyfile(serial_log, serial_dest)


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if not (1 <= len(args) <= 2):
        print("Usage: boot_test.py <iso_path> [out_dir]", file=sys.stderr)
        return 2
    iso_path = Path(args[0]).resolve()
    if not iso_path.is_file():
        print(f"boot_test: ISO not found: {iso_path}", file=sys.stderr)
        return 2
    arch = infer_arch(iso_path)
    out_dir = Path(args[1]).resolve() if len(args) == 2 else iso_path.parent / "test" / f"boot-{arch}"
    out_dir.mkdir(parents=True, exist_ok=True)
    notes: list[str] = [f"ISO: {iso_path.name}", f"Arch: {arch}"]

    try:
        check_iso_contents(iso_path, arch, notes)
        boot_secure_menu(iso_path, arch, out_dir, notes)
        notes.append("Result: PASS")
        return 0
    except Exception as exc:
        notes.append(f"Result: FAIL: {exc}")
        print(f"boot_test: FAILED: {exc}", file=sys.stderr)
        return 1
    finally:
        (out_dir / "notes.txt").write_text("\n".join(notes) + "\n", encoding="utf-8")
        print("\n".join(notes))


if __name__ == "__main__":
    raise SystemExit(main())
