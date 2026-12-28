# SPDX-License-Identifier: GPL-2.0-or-later
"""Give a touchscreen or touchpad that failed at startup one more try.

Some firmware, that of Chromebooks above all, lists every touchscreen a model
was ever built with and leaves it to the kernel to find the one that is there.
The entries can share the pins that power them. The kernel tries them at the
same time, so giving up on one that is not fitted takes the power from the one
that is, and it never tries again.

Trying one that is not fitted moves those pins too. So a bus on which any
device works is left alone, and the first one that answers ends its bus.
"""
import sys
from pathlib import Path

BUS = Path('/sys/bus/i2c')
# HID over I2C, and the touchscreens Chromebooks have that speak their own protocol.
KINDS = {'PNP0C50', 'ACPI0C50', 'ELAN0001', 'RAYD0001', 'ATML0001'}


def probe(name, bus=BUS):
    """Have the kernel look for a driver. It answers once that has tried the device."""
    (bus / 'drivers_probe').write_text(name)


def works(device):
    return (device / 'driver').exists()


def is_touch(device):
    try:
        return not KINDS.isdisjoint((device / 'modalias').read_text().strip().split(':'))
    except OSError:  # an adapter, or a device that has just gone
        return False


def retry(bus=BUS, probe=probe):
    """Try again on each bus where nothing works. Return the devices that came back."""
    adapters = {}
    for device in sorted((bus / 'devices').glob('*')):
        adapters.setdefault(device.resolve().parent, []).append(device)
    back = []
    for devices in adapters.values():
        if any(map(works, devices)):
            continue
        for device in filter(is_touch, devices):
            try:
                probe(device.name)
            except OSError as error:
                print(f'{device.name} could not be tried again: {error}', file=sys.stderr)
                continue
            if works(device):
                print(f'{device.name} works after a second try')
                back.append(device.name)
                break
    return back


if __name__ == '__main__':
    retry()
