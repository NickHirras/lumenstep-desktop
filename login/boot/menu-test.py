# SPDX-License-Identifier: GPL-2.0-or-later
"""Start each startup menu in a virtual computer and check the mode it is
drawn in. Run by login/boot/menu-test, in its container."""
import json
import os
import shutil
import socket
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

FIRMWARE = '/usr/share/OVMF'
SIGNED = '/signed/usr/lib'
LIMIT = 240

# name: the drive's files, the display, Secure Boot, and the size the menu is
# drawn in (None: the one the computer started in).
#
# QEMU's VGA says what its display prefers, and the firmware starts in that
# size as a computer does on its own display. It offers every size that fits
# the card's memory, so each card here has the memory of its own display and
# no more. The ISO's tests use virtio-vga, whose firmware offers nothing dense.
MENUS = {
    'usb-3840x2400': ('usb', 'VGA', 3840, 2400, True, (1920, 1200)),
    'usb-2560x1600': ('usb', 'VGA', 2560, 1600, True, (1280, 800)),
    'usb-1920x1080': ('usb', 'VGA', 1920, 1080, True, None),
    'usb-iso-tests': ('usb', 'virtio-vga', 1440, 900, True, None),
    # The USB drive's menu loads no larger type with Secure Boot off either.
    'usb-open-3840x2400': ('usb', 'VGA', 3840, 2400, False, (1920, 1200)),
    'installed-3840x2400': ('installed', 'VGA', 3840, 2400, True, (1920, 1200)),
    'installed-1920x1080': ('installed', 'VGA', 1920, 1080, True, None),
    'large-3840x2400': ('large', 'VGA', 3840, 2400, True, (1920, 1200)),
    # Large by hand on a display that is not dense: the first common mode offered.
    'large-1920x1080': ('large', 'VGA', 1920, 1080, True, (1280, 800)),
    # Without Secure Boot the larger type is read, in the display's own mode.
    'standard-open-1280x800': ('installed', 'VGA', 1280, 800, False, None),
    'large-open-800x600': ('large', 'VGA', 800, 600, False, None),
    'large-open-3840x2160': ('large', 'VGA', 3840, 2160, False, None),
    'large-open-3840x2400': ('large', 'VGA', 3840, 2400, False, None),
}


def run(*command):
    subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def drive(name):
    """A drive as iso/assemble makes it: Ubuntu's signed shim and GRUB on a
    startup partition, and the files GRUB reads beside it."""
    tree, image, efi = f'/work/{name}', f'/work/{name}.iso', f'/work/{name}.efi'
    # The signed GRUB finds the drive by this file.
    os.makedirs(f'{tree}/.disk')
    with open(f'{tree}/.disk/info', 'w') as info:
        info.write('LumenStep test\n')
    run('truncate', '-s', '16M', efi)
    run('mkfs.vfat', '-n', 'LUMENTEST', efi)
    run('mmd', '-i', efi, '::/EFI', '::/EFI/BOOT')
    for source, target in ((f'{SIGNED}/shim/shimx64.efi.signed.latest', 'BOOTX64.EFI'),
                           (f'{SIGNED}/grub/x86_64-efi-signed/gcdx64.efi.signed', 'grubx64.efi'),
                           (f'{SIGNED}/shim/mmx64.efi', 'mmx64.efi')):
        run('mcopy', '-i', efi, source, f'::/EFI/BOOT/{target}')
    run('xorriso', '-as', 'mkisofs', '-r', '-iso-level', '3', '-V', 'LUMENTEST', '-partition_offset', '16',
        '-append_partition', '2', 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B', efi, '-appended_part_as_gpt',
        '-e', '--interval:appended_partition_2:all::', '-no-emul-boot', '-o', image, tree)
    return image


def picture(path):
    """Width, height and the pixels of a picture QEMU wrote."""
    with open(path, 'rb') as file:
        data = file.read()
    width, height = (int(number) for number in data.split(maxsplit=3)[1:3])
    return width, height, data[-width * height * 3:]


def drawn(width, height, pixels):
    """Whether this is the menu: its landscape has many colors, and the
    firmware's screen and GRUB's bare terminal have a few."""
    colors = set()
    for row in range(8, height, height // 48):
        for column in range(8, width, width // 48):
            at = (row * width + column) * 3
            colors.add(pixels[at:at + 3])
    return len(colors) > 40


def brand(width, height, pixels):
    """The star and the name at the top of the standard layout."""
    left, top = width // 2 - 150, height * 19 // 100 - 80
    return [pixels[(row * width + left) * 3:(row * width + left + 300) * 3] for row in range(top, top + 160)]


def menu(name):
    files, card, width, height, secure, _ = MENUS[name]
    work = f'/work/run-{name}'
    os.makedirs(work)
    suffix = '.ms.fd' if secure else '.fd'
    shutil.copyfile(f'{FIRMWARE}/OVMF_VARS_4M{suffix}', f'{work}/vars.fd')
    display = f'{card},xres={width},yres={height}'
    if card == 'VGA':
        memory = 8
        while memory * 1048576 < width * height * 4:
            memory *= 2
        # At 30 Hz the display's description has room for 3840x2400.
        display += f',vgamem_mb={memory},refresh_rate=30000'
    process = subprocess.Popen([
        'qemu-system-x86_64', '-nodefaults', '-no-user-config', '-machine', 'q35,smm=on,vmport=off',
        '-m', '384', '-accel', 'tcg', '-cpu', 'max', '-global', 'driver=cfi.pflash01,property=secure,value=on',
        '-drive', f'if=pflash,format=raw,unit=0,readonly=on,file={FIRMWARE}/OVMF_CODE_4M{suffix}',
        '-drive', f'if=pflash,format=raw,unit=1,file={work}/vars.fd',
        '-device', display, '-display', 'none', '-device', 'qemu-xhci,id=usb',
        '-drive', f'if=none,id=stick,format=raw,readonly=on,file=/work/{files}.iso',
        '-device', 'usb-storage,bus=usb.0,drive=stick,removable=on,bootindex=1',
        '-nic', 'none', '-qmp', f'unix:{work}/control,server=on,wait=off'], stderr=subprocess.DEVNULL)
    try:
        while not os.path.exists(f'{work}/control'):
            if process.poll() is not None:
                raise RuntimeError('QEMU did not start')
            time.sleep(0.1)
        channel = socket.socket(socket.AF_UNIX)
        channel.connect(f'{work}/control')
        reader = channel.makefile('r')
        reader.readline()

        def ask(execute, **arguments):
            channel.sendall(json.dumps({'execute': execute, 'arguments': arguments}).encode() + b'\n')
            while True:
                answer = json.loads(reader.readline())
                if 'error' in answer:
                    raise RuntimeError(answer['error']['desc'])
                if 'return' in answer:
                    return

        ask('qmp_capabilities')
        started = None
        deadline = time.monotonic() + LIMIT
        while time.monotonic() < deadline:
            ask('screendump', filename=f'{work}/screen.ppm')
            size = picture(f'{work}/screen.ppm')
            # QEMU's card shows 640x480 until the firmware sets a mode.
            if not started and size[:2] != (640, 480):
                started = size[:2]
            if drawn(*size):
                # Once more, in case this one was caught while being drawn.
                time.sleep(1)
                ask('screendump', filename=f'{work}/screen.ppm')
                if os.path.isdir('/shots'):
                    ask('screendump', filename=f'/shots/{name}.png', format='png')
                screen = picture(f'{work}/screen.ppm')
                if name == 'standard-open-1280x800':
                    # Compare only the menu. The first key cancels the timer.
                    def rows(frame):
                        return frame[2][330 * 1280 * 3:540 * 1280 * 3]

                    for key in ('down', 'up'):
                        ask('send-key', keys=[{'type': 'qcode', 'data': key}])
                        time.sleep(0.5)
                        ask('screendump', filename=f'{work}/screen.ppm')
                        if (rows(picture(f'{work}/screen.ppm')) == rows(screen)) != (key == 'up'):
                            raise RuntimeError(f'unexpected menu highlight after {key}')
                return started, screen
            time.sleep(0.5)
        raise RuntimeError(f'no menu within {LIMIT} seconds')
    finally:
        process.kill()
        process.wait()


def main():
    for files in sorted({each[0] for each in MENUS.values()}):
        drive(files)
    with ThreadPoolExecutor(max_workers=min(4, os.cpu_count() or 1)) as pool:
        seen = dict(zip(MENUS, pool.map(menu, MENUS)))
    failed = []
    for name, (files, card, width, height, secure, expected) in MENUS.items():
        started, (shown_width, shown_height, pixels) = seen[name]
        shown = (shown_width, shown_height)
        if card == 'VGA' and started != (width, height):
            failed.append(f'{name}: the computer started in {started}, not in its display\'s {width}x{height}')
        wanted = expected or started
        if shown != wanted:
            failed.append(f'{name}: the menu is drawn in {shown[0]}x{shown[1]}, not {wanted[0]}x{wanted[1]}')
        print(f'{name}: started in {started[0]}x{started[1]}, menu in {shown[0]}x{shown[1]}')
    # Where the menu was redrawn in a lower mode it has the standard layout,
    # which the USB drive always has: the larger one is for the display's own.
    standard = brand(*seen['usb-3840x2400'][1])
    for name in ('installed-3840x2400', 'large-3840x2400'):
        if brand(*seen[name][1]) != standard:
            failed.append(f'{name}: the menu does not have the standard layout')
    if brand(*seen['usb-open-3840x2400'][1]) != standard:
        failed.append('usb-open-3840x2400: the menu differs at the top from the one with Secure Boot on')
    for line in failed:
        print('FAILED', line)
    if failed:
        sys.exit(1)
    print('Startup menu modes passed.')


main()
