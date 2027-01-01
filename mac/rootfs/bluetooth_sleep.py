# SPDX-License-Identifier: GPL-2.0-or-later
"""Restart the j316s Bluetooth PCI function across sleep, before HCI wedges."""
import json
from pathlib import Path
import sys
import time

DRIVER = Path('/sys/bus/pci/drivers/hci_bcm4377')
PCI = '0000:01:00.1'
STATE = Path('/run/lumen-mac-bluetooth/state')
ADAPTER = 'org.bluez.Adapter1'
DEVICE = 'org.bluez.Device1'
HID = {'00001124-0000-1000-8000-00805f9b34fb', '00001812-0000-1000-8000-00805f9b34fb'}


def inputs(objects, adapter):
    for path, props in objects.items():
        d = props.get(DEVICE, {})
        if (d.get('Adapter') == adapter and d.get('Paired') and d.get('Trusted')
                and not d.get('Blocked') and HID.intersection(d.get('UUIDs', []))):
            yield path, d


def prepare(objects, driver=DRIVER, state=STATE, hci=Path('/sys/class/bluetooth')):
    pci = driver / PCI
    if not pci.exists() or (pci / 'vendor').read_text().strip() != '0x14e4' or (
            pci / 'device').read_text().strip() != '0x5f71':
        return
    for path, props in objects.items():
        a = props.get(ADAPTER, {})
        if a.get('Powered') and (hci / Path(path).name / 'device').resolve() == pci.resolve():
            devices = [d['Address'] for _, d in inputs(objects, path) if d.get('Connected')]
            state.write_text(json.dumps([a['Address'], devices]))
            (driver / 'unbind').write_text(PCI)
            print('Detached Mac Bluetooth for sleep', flush=True)
            return


def restore(call, driver=DRIVER, state=STATE):
    if not state.exists():
        return
    if not (driver / PCI).exists():
        (driver / 'bind').write_text(PCI)
    address, devices = json.loads(state.read_text())
    # BlueZ can assign a new hci index. Wait for the same adapter and its bonds.
    for attempt in range(30):
        objects = call('/', 'org.freedesktop.DBus.ObjectManager', 'GetManagedObjects')[0]
        adapter = next((p for p, o in objects.items()
                        if o.get(ADAPTER, {}).get('Address') == address), None)
        if adapter and objects[adapter][ADAPTER].get('Powered'):
            if set(devices) <= {d['Address'] for _, d in inputs(objects, adapter)} or attempt == 29:
                break
        time.sleep(0.25)
    else:
        raise RuntimeError('Bluetooth did not power back on')
    print('Mac Bluetooth ready', flush=True)
    # Peripherals can initiate a connection at the same time as BlueZ.
    # Recheck actual state before retrying a rejected Connect request.
    deadline = time.monotonic() + 24
    for delay in (1, 2, 2):
        time.sleep(delay)
        objects = call('/', 'org.freedesktop.DBus.ObjectManager', 'GetManagedObjects')[0]
        pending = [path for path, d in inputs(objects, adapter)
                   if d['Address'] in devices and not d.get('Connected')]
        if not pending:
            return
        if time.monotonic() >= deadline:
            break
        for path in pending:
            if time.monotonic() >= deadline:
                break
            try:
                call(path, DEVICE, 'Connect')
            except Exception as error:
                print('Bluetooth input reconnect:', error, flush=True)


def main():
    from gi.repository import Gio
    if sys.argv[1] == 'resume' and not STATE.exists():
        return
    bus = None

    def call(path, interface, method):
        nonlocal bus
        if bus is None:
            bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)
        return bus.call_sync('org.bluez', path, interface, method, None, None,
                             Gio.DBusCallFlags.NO_AUTO_START, 8000, None).unpack()

    if sys.argv[1] == 'sleep':
        if b'apple,j316s' in Path('/proc/device-tree/compatible').read_bytes().split(b'\0'):
            prepare(call('/', 'org.freedesktop.DBus.ObjectManager', 'GetManagedObjects')[0])
    elif sys.argv[1] == 'resume':
        restore(call)


if __name__ == '__main__':
    main()
