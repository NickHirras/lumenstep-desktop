# SPDX-License-Identifier: GPL-2.0-or-later
"""A QEMU machine for the ISO and installer tests.

The machine starts through UEFI with Secure Boot enforcing, shows what a person
would see, and is driven the way a person would drive it: keys go in through an
emulated USB keyboard and screenshots come from the emulated display.

Nothing in the shipped system helps the tests. The test host hands systemd a
unit through the virtual machine's firmware tables (systemd.extra-unit
credentials), and that unit runs commands from a directory shared by the host.

Only image files below build/ are ever attached. A path anywhere else, or
anything that is not a regular file, is refused before QEMU starts.
"""

import base64
import hashlib
import json
import os
import platform
import shutil
import socket
import stat
import subprocess
import time

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
BUILD = os.path.join(ROOT, "build")
ARCH = "arm64" if platform.machine() == "aarch64" else "amd64"
FIRMWARE = "/usr/share/AAVMF" if ARCH == "arm64" else "/usr/share/OVMF"

AGENT_UNIT = """\
[Unit]
Description=LumenStep test agent, supplied by the test host
ConditionPathExists=!/etc/initrd-release
After=local-fs.target

[Service]
ExecStartPre=-/sbin/modprobe -a 9p 9pnet_virtio
ExecStartPre=/bin/mkdir -p /run/lumentest
ExecStartPre=/bin/mount -t 9p -o trans=virtio,version=9p2000.L,msize=262144 lumentest /run/lumentest
ExecStart=/bin/bash /run/lumentest/agent
"""

AGENT_WANTS = "[Unit]\nWants=lumenstep-test.service\n"

AGENT = """\
#!/bin/bash
# Runs each command file the test host writes, once. A command that hangs does
# not hold up the next one. What has been started is recorded on the host, so
# a guest that restarts never runs an earlier command again.
cd /run/lumentest || exit 1
run() {
    bash "in/$1.sh" >"out/$1.out" 2>&1
    echo $? >"out/$1.rc.tmp"
    mv "out/$1.rc.tmp" "out/$1.rc"
}
cat /proc/sys/kernel/random/boot_id >out/ready.tmp && mv out/ready.tmp out/ready
while :; do
    for file in in/*.sh; do
        [[ -e $file ]] || continue
        id=${file##*/}
        id=${id%.sh}
        [[ -e out/$id.started ]] && continue
        : >"out/$id.started"
        run "$id" &
    done
    sleep 0.2
done
"""

KEYS = {
    " ": "spc", "\n": "ret", "\t": "tab", "-": "minus", "=": "equal",
    "[": "bracket_left", "]": "bracket_right", ";": "semicolon", "'": "apostrophe",
    "`": "grave_accent", "\\": "backslash", ",": "comma", ".": "dot", "/": "slash",
}
SHIFTED = {
    "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8",
    "(": "9", ")": "0", "_": "minus", "+": "equal", "{": "bracket_left",
    "}": "bracket_right", ":": "semicolon", '"': "apostrophe", "~": "grave_accent",
    "|": "backslash", "<": "comma", ">": "dot", "?": "slash",
}


class Failure(Exception):
    pass


def image(path):
    """Return path if it is safe to attach: a regular file below build/."""
    real = os.path.realpath(path)
    if not real.startswith(BUILD + os.sep):
        raise Failure(f"refusing {path}: tests only use image files below build/")
    if os.path.exists(real) and not stat.S_ISREG(os.stat(real).st_mode):
        raise Failure(f"refusing {path}: not a regular file")
    return real


def create_disk(path, size):
    """Create an empty virtual drive, replacing an earlier one."""
    path = image(path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if os.path.exists(path):
        os.unlink(path)
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", path, size], check=True)
    return path


def overlay(base, path):
    """Create a throwaway drive that starts as a copy of base and leaves it alone."""
    base, path = image(base), image(path)
    if os.path.exists(path):
        os.unlink(path)
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-F", "qcow2",
                    "-b", base, path], check=True)
    return path


def digest(path):
    """Hash what a drive holds, whatever the image file looks like on the host."""
    path = image(path)
    convert = subprocess.Popen(["qemu-img", "convert", "-f", "qcow2", "-O", "raw", path,
                                "/dev/stdout"], stdout=subprocess.PIPE)
    total = hashlib.sha256()
    for block in iter(lambda: convert.stdout.read(1 << 20), b""):
        total.update(block)
    if convert.wait():
        raise Failure(f"could not read {path}")
    return total.hexdigest()


def ocr(picture):
    """Read the text on a screenshot."""
    return subprocess.run(["tesseract", picture, "-", "--psm", "11"], check=True,
                          capture_output=True, text=True).stdout


NEGATIVE = bytes(255 - value for value in range(256))


class Machine:
    def __init__(self, work, *, iso=None, disks=(), discs=(), secure_boot=True, memory=4096,
                 network="isolated", width=1440, height=900, firmware_state=None, direct_boot=None, display="none"):
        """disks is a list of (image path, model name) pairs, attached as SATA drives
        in order. One without a model name is the drive a virtual machine app
        makes: virtio, with no maker or model to report. discs is a list of
        read-only disc images for SATA disc drives, which the firmware tries
        after the drives. network is "none", "isolated" (a link with no way out)
        or "online".
        direct_boot supplies a kernel and initrd below build/ and a kernel command line.
        The interactive fork test uses the GTK display for its outer machine.
        """
        self.work = image(os.path.join(work, "machine")).rsplit(os.sep, 1)[0]
        self.iso = image(iso) if iso else None
        self.direct_boot = direct_boot
        self.display = display
        self.disks = [(image(path), model) for path, model in disks]
        self.discs = [image(path) for path in discs]
        self.secure_boot = secure_boot
        self.memory = memory
        self.network = network
        self.size = (width, height)
        self.vars = image(firmware_state or os.path.join(self.work, "firmware.fd"))
        self.share = os.path.join(self.work, "share")
        self.process = None
        self.channel = None
        self.reader = None
        self.events = []
        self.commands = 0
        os.makedirs(self.work, exist_ok=True)

    # Starting and stopping

    def start(self):
        if self.process:
            raise Failure("machine is already running")
        suffix = ".ms.fd" if self.secure_boot else ".fd"
        arm = ARCH == "arm64"
        code_file = f"{FIRMWARE}/AAVMF_CODE{suffix}" if arm else f"{FIRMWARE}/OVMF_CODE_4M{suffix}"
        vars_template = f"{FIRMWARE}/AAVMF_VARS{suffix}" if arm else f"{FIRMWARE}/OVMF_VARS_4M{suffix}"
        if not os.path.exists(self.vars):
            if arm:
                with open(vars_template, "rb") as src, open(self.vars, "wb") as dst:
                    offset = 0
                    while True:
                        chunk = src.read(65536)
                        if not chunk:
                            break
                        if any(chunk):
                            dst.seek(offset)
                            dst.write(chunk)
                        offset += len(chunk)
                    dst.truncate(offset)
            else:
                shutil.copyfile(vars_template, self.vars)
        for name in ("in", "out"):
            shutil.rmtree(os.path.join(self.share, name), ignore_errors=True)
            os.makedirs(os.path.join(self.share, name))
        with open(os.path.join(self.share, "agent"), "w") as agent:
            agent.write(AGENT)
        control = os.path.join(self.work, "control")
        if os.path.exists(control):
            os.unlink(control)
        kvm = os.access("/dev/kvm", os.R_OK | os.W_OK)
        if arm:
            command = [
                "qemu-system-aarch64", "-name", "lumenstep-test", "-nodefaults", "-no-user-config",
                "-machine", "virt", "-m", str(self.memory), "-smp", "4",
                *(["-accel", "kvm", "-cpu", "host"] if kvm else ["-accel", "tcg", "-cpu", "cortex-a72"]),
                "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={code_file}",
                "-drive", f"if=pflash,format=raw,unit=1,file={self.vars}",
                "-device", f"virtio-gpu-pci,xres={self.size[0]},yres={self.size[1]}", "-display", self.display,
                "-device", "qemu-xhci,id=usb", "-device", "usb-kbd,bus=usb.0",
                "-device", "usb-tablet,bus=usb.0", "-device", "virtio-rng-pci",
                "-audiodev", "none,id=audio", "-device", "intel-hda",
                "-device", "hda-duplex,audiodev=audio",
                "-virtfs", f"local,path={self.share},mount_tag=lumentest,security_model=none",
                "-smbios", "type=11,value=" + credential("systemd.extra-unit.lumenstep-test.service", AGENT_UNIT),
                "-smbios", "type=11,value=" + credential("systemd.unit-dropin.multi-user.target", AGENT_WANTS),
                "-smbios", "type=11,value=" + credential("systemd.unit-dropin.lumenstep-restore.target", AGENT_WANTS),
                "-qmp", "unix:control,server=on,wait=off",
                "-serial", "file:" + os.path.join(self.work, "serial.log"),
            ]
        else:
            command = [
                "qemu-system-x86_64", "-name", "lumenstep-test", "-nodefaults", "-no-user-config",
                "-machine", "q35,smm=on,vmport=off", "-m", str(self.memory), "-smp", "4",
                *(["-accel", "kvm", "-cpu", "host"] if kvm else ["-accel", "tcg", "-cpu", "max"]),
                "-global", "driver=cfi.pflash01,property=secure,value=on",
                "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={code_file}",
                "-drive", f"if=pflash,format=raw,unit=1,file={self.vars}",
                "-device", f"virtio-vga,xres={self.size[0]},yres={self.size[1]}", "-display", self.display,
                "-device", "qemu-xhci,id=usb", "-device", "usb-kbd,bus=usb.0",
                "-device", "usb-tablet,bus=usb.0", "-device", "virtio-rng-pci",
                "-audiodev", "none,id=audio", "-device", "ich9-intel-hda",
                "-device", "hda-duplex,audiodev=audio",
                "-virtfs", f"local,path={self.share},mount_tag=lumentest,security_model=none",
                "-smbios", "type=11,value=" + credential("systemd.extra-unit.lumenstep-test.service", AGENT_UNIT),
                "-smbios", "type=11,value=" + credential("systemd.unit-dropin.multi-user.target", AGENT_WANTS),
                # A system started from a saved copy shows only the restore screen.
                "-smbios", "type=11,value=" + credential("systemd.unit-dropin.lumenstep-restore.target", AGENT_WANTS),
                # By its short name, from inside the directory: a socket's path
                # holds 107 bytes, and a worktree's can be longer than that.
                "-qmp", "unix:control,server=on,wait=off",
                "-serial", "file:" + os.path.join(self.work, "serial.log"),
            ]
        if self.direct_boot:
            kernel, initrd, options = self.direct_boot
            command += ["-kernel", image(kernel), "-initrd", image(initrd), "-append", options]
        if self.iso:
            command += ["-drive", f"if=none,id=stick,format=raw,readonly=on,file={self.iso}",
                        "-device", "usb-storage,bus=usb.0,drive=stick,removable=on,bootindex=1"]
        if arm and (any(model for _, model in self.disks) or self.discs):
            command += ["-device", "virtio-scsi-pci,id=scsi0"]
        for index, (path, model) in enumerate(self.disks):
            if arm:
                kind = (f"scsi-hd,bus=scsi0.0,model={model},rotation_rate=1,serial=LUMENTEST{index:04d}"
                        if model else "virtio-blk-pci")
            else:
                kind = (f"ide-hd,bus=ide.{index},model={model},rotation_rate=1,serial=LUMENTEST{index:04d}"
                        if model else "virtio-blk-pci")
            command += ["-drive", f"if=none,id=disk{index},format=qcow2,discard=unmap,file={path}",
                        "-device", f"{kind},drive=disk{index},bootindex={index + 2}"]
        for index, path in enumerate(self.discs, len(self.disks)):
            disc_dev = "scsi-cd,bus=scsi0.0" if arm else f"ide-cd,bus=ide.{index}"
            command += ["-drive", f"if=none,id=disc{index},format=raw,readonly=on,media=cdrom,file={path}",
                        "-device", f"{disc_dev},drive=disc{index},bootindex={index + 2}"]
        if self.network == "none":
            command += ["-nic", "none"]
        else:
            restrict = "off" if self.network == "online" else "on"
            command += ["-nic", f"user,model=virtio-net-pci,restrict={restrict}"]
        log = open(os.path.join(self.work, "qemu.log"), "w")
        self.process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT,
                                        start_new_session=True, cwd=self.work)
        with open(os.path.join(self.work, "pid"), "w") as file:
            file.write(str(self.process.pid))
        deadline = time.monotonic() + 20
        while not os.path.exists(control):
            if self.process.poll() is not None or time.monotonic() > deadline:
                raise Failure("QEMU did not start; see " + log.name)
            time.sleep(0.05)
        self.attach()

    def attach(self):
        """Take control of the machine, also one started by an earlier command."""
        self.channel = socket.socket(socket.AF_UNIX)
        try:
            folder = os.open(self.work, os.O_PATH)
            try:
                self.channel.connect(f"/proc/self/fd/{folder}/control")
            finally:
                os.close(folder)
        except OSError as error:
            raise Failure(f"no machine is running in {self.work}") from error
        self.reader = self.channel.makefile("r")
        self.events = []
        json.loads(self.reader.readline())
        self.qmp("qmp_capabilities")
        sent = os.listdir(os.path.join(self.share, "in"))
        self.commands = max([int(name[:5]) for name in sent if name.endswith(".sh")], default=0)

    def stop(self):
        if not self.channel:
            return
        try:
            self.qmp("quit")
        except (Failure, OSError):
            if self.process:
                self.process.kill()
        if self.process:
            self.process.wait()
        self.process = None
        self.channel.close()
        self.channel = None

    def running(self):
        if self.process:
            return self.process.poll() is None
        return self.channel is not None

    def __enter__(self):
        self.start()
        return self

    def __exit__(self, *error):
        self.stop()

    # Talking to QEMU

    def qmp(self, execute, **arguments):
        message = {"execute": execute}
        if arguments:
            message["arguments"] = arguments
        try:
            self.channel.sendall(json.dumps(message).encode() + b"\n")
            while True:
                line = self.reader.readline()
                if not line:
                    raise Failure("QEMU closed the control channel")
                reply = json.loads(line)
                if "event" in reply:
                    self.events.append(reply["event"])
                elif "error" in reply:
                    raise Failure(f"{execute}: {reply['error']['desc']}")
                else:
                    return reply.get("return")
        except OSError as error:
            raise Failure(f"{execute}: {error}") from error

    def wait_event(self, name, seconds):
        """Wait until QEMU reports an event such as RESET or SHUTDOWN."""
        deadline = time.monotonic() + seconds
        while name not in self.events:
            if time.monotonic() > deadline:
                raise Failure(f"no {name} within {seconds} seconds")
            self.qmp("query-status")
            time.sleep(0.25)
        self.events.remove(name)

    def wait_off(self, seconds):
        """Wait until the machine has turned itself off."""
        deadline = time.monotonic() + seconds
        while self.process.poll() is None:
            if time.monotonic() > deadline:
                raise Failure(f"still on after {seconds} seconds")
            time.sleep(0.25)

    # What a person does

    def key(self, *names, hold=60):
        """Press one key or a chord, for example key("shift", "tab")."""
        self.qmp("send-key", keys=[{"type": "qcode", "data": name} for name in names],
                 **{"hold-time": hold})
        time.sleep(hold / 1000 + 0.06)

    def type(self, text):
        for character in text:
            if character in SHIFTED:
                self.key("shift", SHIFTED[character])
            elif character.isupper():
                self.key("shift", character.lower())
            else:
                self.key(KEYS.get(character, character))

    def click(self, x, y):
        """Click the primary button at a position in screen pixels."""
        width, height = self.size
        position = [
            {"type": "abs", "data": {"axis": "x", "value": int(x * 32767 / width)}},
            {"type": "abs", "data": {"axis": "y", "value": int(y * 32767 / height)}},
        ]
        self.qmp("input-send-event", events=position)
        time.sleep(0.1)
        for down in (True, False):
            self.qmp("input-send-event",
                     events=[{"type": "btn", "data": {"button": "left", "down": down}}])
            time.sleep(0.08)

    def screenshot(self, path):
        path = image(path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        self.qmp("screendump", filename=path, format="png")
        return path

    def pixels(self):
        """The screen as it is now: its width, its height, and three bytes for
        each pixel, row by row."""
        path = image(os.path.join(self.work, "screen.ppm"))
        self.qmp("screendump", filename=path)
        with open(path, "rb") as picture:
            data = picture.read()
        os.unlink(path)
        width, height = (int(number) for number in data.split(maxsplit=3)[1:3])
        return width, height, data[-width * height * 3:]

    def corners(self):
        """The colours of the four corner pixels of the screen. A page that
        fills the screen has one colour in all of them."""
        width, height, pixels = self.pixels()
        return {tuple(pixels[(y * width + x) * 3:][:3])
                for x in (0, width - 1) for y in (0, height - 1)}

    def pale_text(self):
        """The text on the screen where it is pale on a coloured ground, as in
        a Windows console. The reader finds dark words on a pale ground, so it
        is given one colour of the screen with light and dark exchanged."""
        width, height, pixels = self.pixels()
        path = os.path.join(self.work, "pale.pgm")
        with open(path, "wb") as picture:
            picture.write(b"P5 %d %d 255\n" % (width, height) + pixels[::3].translate(NEGATIVE))
        try:
            return ocr(path)
        finally:
            os.unlink(path)

    def tinted_text(self):
        """The text in the middle of the screen where it is small and coloured
        on a tint of its own colour, as the warning under a password field is.
        The reader makes little of that, so it is given the middle alone, twice
        the size, in the one colour that sets red words apart from pink."""
        width, height, pixels = self.pixels()
        across, down = min(width, 520), min(height, 400)
        left, top = (width - across) // 2, (height - down) // 2
        rows = []
        for row in range(top, top + down):
            start = (row * width + left) * 3 + 1
            wide = bytes(value for value in pixels[start:start + across * 3:3] for _ in range(2))
            rows += [wide, wide]
        path = os.path.join(self.work, "tinted.pgm")
        with open(path, "wb") as picture:
            picture.write(b"P5 %d %d 255\n" % (across * 2, down * 2) + b"".join(rows))
        try:
            return ocr(path)
        finally:
            os.unlink(path)

    def settle(self, path, seconds=20, quiet=0.6):
        """Take a screenshot once the picture has stopped changing."""
        deadline = time.monotonic() + seconds
        last = None
        since = time.monotonic()
        while True:
            self.screenshot(path)
            with open(path, "rb") as picture:
                current = hashlib.sha256(picture.read()).digest()
            now = time.monotonic()
            if current != last:
                last, since = current, now
            elif now - since >= quiet:
                return path
            if now > deadline:
                raise Failure(f"the screen was still changing after {seconds} seconds: {path}")
            time.sleep(0.15)

    def wait_text(self, words, path, seconds=60, pale=False, tinted=False, press=None):
        """Wait until the screen shows the given words, and keep that screenshot.
        pale looks for pale words on a coloured ground: see pale_text. tinted
        looks for small coloured ones in the middle: see tinted_text. press
        is a key to press before each look."""
        deadline = time.monotonic() + seconds
        while True:
            if press:
                self.key(press)
            self.screenshot(path)
            seen = " ".join((self.pale_text() if pale else self.tinted_text() if tinted else ocr(path)).split())
            if words.lower() in seen.lower():
                return path
            if time.monotonic() > deadline:
                raise Failure(f"never saw “{words}” on screen; last screenshot: {path}")
            time.sleep(0.5)

    def serial_end(self):
        """The position its serial port has reached, to read on from later."""
        return os.path.getsize(os.path.join(self.work, "serial.log"))

    def serial(self, since=0):
        """What the machine has written to its serial port, from a position on."""
        with open(os.path.join(self.work, "serial.log"), "rb") as log:
            log.seek(since)
            return log.read().decode(errors="replace")

    def writes(self):
        """How many write requests each attached drive has received since the
        machine started, in the order the drives were given. Zero means the
        drive holds exactly what it held before."""
        counts = {entry["device"]: entry["stats"]["wr_operations"]
                  for entry in self.qmp("query-blockstats")}
        return [counts[f"disk{index}"] for index in range(len(self.disks))]

    # Looking inside the guest

    def wait_agent(self, seconds=180):
        """Wait until the system inside has started far enough to answer."""
        ready = os.path.join(self.share, "out", "ready")
        deadline = time.monotonic() + seconds
        while not os.path.exists(ready):
            if not self.running():
                raise Failure("QEMU exited while the system was starting")
            if time.monotonic() > deadline:
                raise Failure(f"the system did not start within {seconds} seconds")
            time.sleep(0.25)

    def boot(self):
        """The identity of the running system. It changes with every start."""
        try:
            with open(os.path.join(self.share, "out", "ready")) as file:
                return file.read().strip()
        except OSError:
            return ""

    def wait_restart(self, before, seconds=240):
        """Wait until a system other than the one identified by before answers."""
        deadline = time.monotonic() + seconds
        while self.boot() in ("", before):
            if not self.running():
                raise Failure("QEMU exited while the system was restarting")
            if time.monotonic() > deadline:
                raise Failure(f"the system did not come back within {seconds} seconds")
            time.sleep(0.25)

    def guest(self, script, seconds=120, check=True):
        """Run a shell script as root inside the guest. Returns (status, output)."""
        self.commands += 1
        name = f"{self.commands:05d}"
        target = os.path.join(self.share, "in", name + ".sh")
        with open(target + ".tmp", "w") as file:
            file.write(script + "\n")
        os.rename(target + ".tmp", target)
        result = os.path.join(self.share, "out", name)
        deadline = time.monotonic() + seconds
        while not os.path.exists(result + ".rc"):
            if not self.running():
                raise Failure("QEMU exited while running: " + script)
            if time.monotonic() > deadline:
                raise Failure(f"no answer within {seconds} seconds: {script}")
            time.sleep(0.1)
        with open(result + ".rc") as file:
            status = int(file.read())
        with open(result + ".out", errors="replace") as file:
            output = file.read()
        if check and status:
            raise Failure(f"failed inside the guest ({status}): {script}\n{output}")
        return status, output


def credential(name, text):
    return f"io.systemd.credential.binary:{name}=" + base64.b64encode(text.encode()).decode()


def main(arguments):
    """Keep one machine running between commands, for working on a test by hand.

    vm.py up WORK [iso=FILE] [disk=FILE,SIZE,MODEL]... [secure-boot=off] [network=online]
    vm.py guest WORK SCRIPT | key WORK KEY[+KEY]... | type WORK TEXT
    vm.py shot WORK FILE | click WORK X Y | down WORK
    """
    if len(arguments) < 2:
        raise SystemExit(main.__doc__)
    action, work, *rest = arguments
    if action == "up":
        options = dict(item.split("=", 1) for item in rest if not item.startswith("disk="))
        disks = []
        for item in rest:
            if item.startswith("disk="):
                path, size, model = item[5:].split(",")
                if not os.path.exists(path):
                    create_disk(path, size)
                disks.append((path, model))
        machine = Machine(work, iso=options.get("iso"), disks=disks,
                          secure_boot=options.get("secure-boot") != "off",
                          network=options.get("network", "isolated"))
        machine.start()
        return
    machine = Machine(work)
    machine.attach()
    if action == "guest":
        status, output = machine.guest(rest[0], check=False,
                                       seconds=int(rest[1]) if len(rest) > 1 else 120)
        print(output, end="")
        raise SystemExit(status)
    if action == "key":
        for chord in rest:
            machine.key(*chord.split("+"))
    elif action == "type":
        machine.type(rest[0])
    elif action == "shot":
        machine.screenshot(rest[0])
    elif action == "click":
        machine.click(int(rest[0]), int(rest[1]))
    elif action == "down":
        machine.stop()
    else:
        raise SystemExit(main.__doc__)


if __name__ == "__main__":
    import sys
    try:
        main(sys.argv[1:])
    except Failure as failure:
        raise SystemExit(f"vm: {failure}")
