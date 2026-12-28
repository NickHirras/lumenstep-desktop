#!/usr/bin/python3 -B
# SPDX-License-Identifier: GPL-2.0-or-later
"""Stand in for UDisks on a private bus, with ordinary files for drives.

    fake-udisks.py STATE LOG

STATE is a JSON file, read again for every request so a test can pull a drive
out or change a disc: {"drives": [{"name", "file", "size", ...}], "deny": bool,
"slow": seconds a new partition table takes, "fails": bool for the file system,
"images": {"image path": "folder to show"}}. A drive with a "format" folder shows
that once it is formatted, under the name it was given. Each request is appended
to LOG, and what a drive was formatted as to LOG.formats: its table, the kind and
size of its partition, the file system, the name and the other options.
"""
import itertools
import json
import os
import sys
import time
from pathlib import Path

from gi.repository import Gio, GLib

ROOT = '/org/freedesktop/UDisks2'
NAME = 'org.freedesktop.UDisks2'
XML = '''<node><interface name="org.freedesktop.DBus.ObjectManager">
<method name="GetManagedObjects"><arg direction="out" type="a{oa{sa{sv}}}"/></method></interface>
<interface name="org.freedesktop.UDisks2.Manager"><method name="LoopSetup"><arg direction="in" type="h"/>
<arg direction="in" type="a{sv}"/><arg direction="out" type="o"/></method></interface>
<interface name="org.freedesktop.UDisks2.Block"><method name="Format"><arg direction="in" type="s"/><arg direction="in" type="a{sv}"/></method>
<method name="OpenDevice"><arg direction="in" type="s"/>
<arg direction="in" type="a{sv}"/><arg direction="out" type="h"/></method></interface>
<interface name="org.freedesktop.UDisks2.PartitionTable"><method name="CreatePartitionAndFormat">
<arg direction="in" type="t"/><arg direction="in" type="t"/><arg direction="in" type="s"/><arg direction="in" type="s"/>
<arg direction="in" type="a{sv}"/><arg direction="in" type="s"/><arg direction="in" type="a{sv}"/>
<arg direction="out" type="o"/></method></interface>
<interface name="org.freedesktop.UDisks2.Filesystem">
<method name="Mount"><arg direction="in" type="a{sv}"/><arg direction="out" type="s"/></method>
<method name="Unmount"><arg direction="in" type="a{sv}"/></method></interface>
<interface name="org.freedesktop.UDisks2.Loop">
<method name="SetAutoclear"><arg direction="in" type="b"/><arg direction="in" type="a{sv}"/></method>
<method name="Delete"><arg direction="in" type="a{sv}"/></method></interface></node>'''
state_path, log_path = map(Path, sys.argv[1:])
interfaces = {i.name: i for i in Gio.DBusNodeInfo.new_for_xml(XML).interfaces}
numbers = itertools.count()
closed, loops, exported, formatted, tables, labels = {}, {}, set(), {}, {}, {}


def state():
    return json.loads(state_path.read_text())


def is_closed(path):
    # A new state is a drive plugged in afresh, with its volumes open.
    return closed.get(path) == state_path.stat().st_mtime_ns


def raw(text):
    return GLib.Variant('ay', os.fsencode(text) + b'\0')


def objects():
    result = {}
    for index, drive in enumerate(state()['drives']):
        optical = drive.get('optical')
        device = drive.get('device', f'/dev/sd{chr(118 + index)}')
        name = Path(device).name
        info = {
            'Vendor': ('s', drive.get('vendor', '')), 'Model': ('s', drive['name']), 'Id': ('s', drive['name']),
            'Serial': ('s', drive.get('serial', name)), 'ConnectionBus': ('s', drive.get('bus', 'usb')),
            'Removable': ('b', drive.get('removable', True)), 'MediaRemovable': ('b', bool(optical)),
            'MediaAvailable': ('b', drive.get('present', True)), 'Media': ('s', optical or ''),
            'MediaCompatibility': ('as', ['optical_cd', 'optical_dvd_r'] if optical else []),
            'OpticalBlank': ('b', drive.get('blank', False)), 'OpticalNumDataTracks': ('u', drive.get('data', 1)),
            'OpticalNumAudioTracks': ('u', drive.get('audio', 0)),
            'TimeMediaDetected': ('t', drive.get('detected', 1)),
        }
        result[f'{ROOT}/drives/{name}'] = {NAME + '.Drive': info}

        def block(node, number, label='', size=drive['size']):
            return {
                'Device': raw('/dev/' + node), 'Drive': ('o', f'{ROOT}/drives/{name}'), 'Size': ('t', size),
                'DeviceNumber': ('t', number), 'IdLabel': ('s', label), 'ReadOnly': ('b', drive.get('readonly', False)),
                'HintSystem': ('b', drive.get('system', False)), 'HintIgnore': ('b', False),
                'CryptoBackingDevice': ('o', '/')}
        whole = block(name, 900 + 16 * index)
        whole['Device'] = raw(drive.get('path', device))
        result[f'{ROOT}/block_devices/{name}'] = {NAME + '.Block': whole}
        volumes = drive.get('volumes', {})
        path = f'{ROOT}/block_devices/{name}'
        if formatted.get(path) == state_path.stat().st_mtime_ns:
            volumes = {labels[path]: drive['format']}
        for part, (label, mount) in enumerate(volumes.items(), 1):
            node = f'{name}{part}'
            path = f'{ROOT}/block_devices/{node}'
            number = os.stat(mount).st_dev if mount == drive.get('format') else 900 + 16 * index + part
            result[path] = {
                NAME + '.Block': block(node, number, label),
                NAME + '.Partition': {'Table': ('o', f'{ROOT}/block_devices/{name}')},
                NAME + '.Filesystem': {'MountPoints': ('aay', [] if is_closed(path) else [os.fsencode(mount) + b'\0'])}}
    for path, (image, folder, mounted) in loops.items():
        result[path] = {
            NAME + '.Block': {'Device': raw('/dev/' + Path(path).name), 'Drive': ('o', '/'), 'Size': ('t', 1 << 20),
                              'ReadOnly': ('b', True), 'HintIgnore': ('b', False), 'DeviceNumber': ('t', 1800)},
            NAME + '.Loop': {'BackingFile': raw(image)}}
        if folder:
            result[path][NAME + '.Filesystem'] = {'MountPoints': ('aay', [os.fsencode(folder) + b'\0'] if mounted else [])}
    return {path: {name: {key: value if isinstance(value, GLib.Variant) else GLib.Variant(*value)
                          for key, value in fields.items()} for name, fields in found.items()}
            for path, found in result.items()}


def call(bus, sender, path, interface, method, arguments, invocation):
    def fail(kind, text):
        invocation.return_dbus_error(f'{NAME}.Error.{kind}', text)
    try:
        now = state()
        if method != 'GetManagedObjects':
            with log_path.open('a') as log:
                log.write(f'{method} {Path(path).name}\n')
        if method == 'GetManagedObjects':
            found = objects()
            for each in found:
                export(each)
            invocation.return_value(GLib.Variant('(a{oa{sa{sv}}})', (found,)))
        elif method == 'OpenDevice':
            if now.get('deny'):
                return fail('NotAuthorizedDismissed', 'Not authorized to perform operation')
            if path not in objects():
                return fail('Failed', 'No such object')
            names = [f'{ROOT}/block_devices/' + Path(d.get('device', f'/dev/sd{chr(118 + i)}')).name
                     for i, d in enumerate(now['drives'])]
            index = names.index(path)
            if any(p.startswith(path) and p != path and fields.get(NAME + '.Filesystem') and
                   len(fields[NAME + '.Filesystem']['MountPoints']) for p, fields in objects().items()):
                return fail('Failed', 'Error opening device: Device or resource busy')
            fd = os.open(now['drives'][index]['file'], os.O_RDWR if arguments[0] == 'rw' else os.O_RDONLY)
            fds = Gio.UnixFDList.new()
            handle = fds.append(fd)
            os.close(fd)
            invocation.return_value_with_unix_fd_list(GLib.Variant('(h)', (handle,)), fds)
        elif method in ('Format', 'CreatePartitionAndFormat'):
            if now.get('deny'):
                return fail('NotAuthorized', 'Not authorized to perform operation')
            if method == 'Format':
                time.sleep(now.get('slow', 0))
                tables[path] = arguments[0]
                return invocation.return_value(None)
            if now.get('fails'):
                return fail('Failed', 'Error creating file system')
            formatted[path] = state_path.stat().st_mtime_ns
            closed[path + '1'] = formatted[path]
            labels[path] = arguments[6].get('label', '')
            others = ' '.join(sorted(key for key in arguments[6] if key != 'label'))
            with log_path.with_name(log_path.name + '.formats').open('a') as log:
                log.write(f'{Path(path).name} {tables.get(path)} {arguments[2]} {arguments[1]} {arguments[5]} '
                          f'[{labels[path]}] {others}'.rstrip() + '\n')
            export(path + '1')
            invocation.return_value(GLib.Variant('(o)', (path + '1',)))
        elif method == 'LoopSetup':
            fds = invocation.get_message().get_unix_fd_list()
            fd = fds.get(arguments[0])
            image = os.readlink(f'/proc/self/fd/{fd}')
            os.close(fd)
            made = f'{ROOT}/block_devices/loop{next(numbers)}'
            loops[made] = [image, now.get('images', {}).get(image), False]
            export(made)
            invocation.return_value(GLib.Variant('(o)', (made,)))
        elif method == 'Mount':
            if path in loops:
                loops[path][2] = True
                return invocation.return_value(GLib.Variant('(s)', (loops[path][1],)))
            closed.pop(path, None)
            mounts = objects()[path][NAME + '.Filesystem']['MountPoints']
            invocation.return_value(GLib.Variant('(s)', (os.fsdecode(bytes(mounts[0]).rstrip(b'\0')),)))
        elif method == 'Unmount':
            if now.get('busy'):
                return fail('DeviceBusy', 'target is busy')
            loops.pop(path, None)       # as if set to clear itself
            closed[path] = state_path.stat().st_mtime_ns
            invocation.return_value(None)
        else:
            if method == 'Delete':
                loops.pop(path, None)
            invocation.return_value(None)
    except (OSError, ValueError, KeyError) as error:
        fail('Failed', str(error))


def export(path):
    if path in exported:
        return
    exported.add(path)
    wanted = {ROOT: ['org.freedesktop.DBus.ObjectManager'], ROOT + '/Manager': [NAME + '.Manager']}.get(
        path, [NAME + '.Block', NAME + '.PartitionTable', NAME + '.Filesystem', NAME + '.Loop'] if '/block_devices/' in path else [])
    for interface in wanted:
        connection.register_object(path, interfaces[interface], call, None, None)


connection = Gio.bus_get_sync(Gio.BusType.SYSTEM)
export(ROOT)
export(ROOT + '/Manager')
Gio.bus_own_name_on_connection(connection, NAME, Gio.BusNameOwnerFlags.NONE, lambda *_: print('ready', flush=True), None)
GLib.MainLoop().run()
