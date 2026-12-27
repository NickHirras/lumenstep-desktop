# SPDX-License-Identifier: GPL-2.0-or-later
"""Hold the sign-in screen until the display's own driver has the display.

Ubuntu's kernel shows the firmware's picture through a graphics card of its
own (simpledrm) from the first moment, and Ubuntu's initramfs leaves the
drivers of most real cards to be loaded later, from the installed system. A
compositor that starts in between takes the firmware's card and loses it when
the real driver replaces it a moment later.

So while a firmware card is there and udev is still working through the
devices it found at startup, which is when a driver is loaded, wait. A card
that no driver claims keeps the firmware's picture, and the sign-in screen is
drawn on that. lumenstep-display.service runs this before greetd.
"""
import glob
import os
import sys
import time

# The platform drivers behind simpledrm, efidrm, vesadrm and ofdrm.
FIRMWARE = {'simple-framebuffer', 'efi-framebuffer', 'vesa-framebuffer', 'of-display'}
# A driver that is still loading after this long is not waited for. The
# compositor leaves if its display is replaced later, and greetd starts over.
LIMIT = 15.0
STEP = 0.1


def firmware_cards(sys_root='/sys'):
    """The cards that show the firmware's framebuffer, such as ['card0']."""
    cards = []
    for path in sorted(glob.glob(os.path.join(sys_root, 'class/drm/card[0-9]*'))):
        name = os.path.basename(path)
        if '-' in name:     # A connector, as in card0-eDP-1.
            continue
        try:
            driver = os.path.basename(os.readlink(os.path.join(path, 'device/driver')))
        except OSError:
            continue
        if driver in FIRMWARE:
            cards.append(name)
    return cards


def loading(run='/run'):
    """Whether udev still has device events to finish, as `udevadm settle` reads it."""
    return os.path.exists(os.path.join(run, 'udev/queue'))


def wait(firmware, busy, limit=LIMIT, clock=time.monotonic, sleep=time.sleep):
    """Return what the display is when the sign-in screen may start, and how long that took.

    'driver': no firmware card is left. 'firmware': one is, and nothing more is
    being loaded. 'late': one is, and drivers were still loading at the limit.
    """
    started = clock()
    while firmware():
        if not busy():
            # The driver may have finished between the two looks.
            return ('firmware' if firmware() else 'driver'), clock() - started
        if clock() - started >= limit:
            return 'late', clock() - started
        sleep(STEP)
    return 'driver', clock() - started


def main():
    cards = firmware_cards()
    state, seconds = wait(firmware_cards, loading)
    if state == 'driver' and cards:
        print(f'The display\'s driver took over from {", ".join(cards)} after {seconds:.1f} s.')
    elif state == 'firmware':
        print(f'No driver took over from {", ".join(cards)}. The sign-in screen starts on the firmware\'s display.')
    elif state == 'late':
        print(f'Drivers were still loading after {seconds:.0f} s. The sign-in screen starts on '
              f'{", ".join(cards)} and starts over if a driver replaces it.', file=sys.stderr)
    return 0


if __name__ == '__main__':
    sys.exit(main())
