# SPDX-License-Identifier: GPL-2.0-or-later
"""Stand-ins for NetworkManager, UPower, power modes and logind on a system bus of the benchmark's own."""
import os
from pathlib import Path
import signal
import subprocess
import time

if os.environ.get('WLR_BACKENDS') != 'headless' or not Path('/run/.containerenv').exists():
    raise SystemExit('Run bash desktop/profile-shell session in the checkout')

runtime = Path(os.environ['XDG_RUNTIME_DIR'])
address = f'unix:path={runtime}/system-bus'
config = runtime / 'system-bus.conf'
config.write_text(f'''<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>system</type><listen>{address}</listen><auth>EXTERNAL</auth>
<policy context="default"><allow user="*"/><allow own="*"/><allow send_type="method_call"/>
<allow send_destination="*"/><allow receive_sender="*"/></policy></busconfig>''')
bus = subprocess.Popen(['dbus-daemon', '--nofork', f'--config-file={config}'])
while not (runtime / 'system-bus').exists():
    time.sleep(.05)
os.environ['DBUS_SYSTEM_BUS_ADDRESS'] = address

mocks = [subprocess.Popen(['python3', '-m', 'dbusmock', '--system', '--template', template])
         for template in ('networkmanager', 'upower', 'power_profiles_daemon', 'logind')]


def call(name, path, method, *values):
    for _ in range(100):
        if subprocess.run(['gdbus', 'call', '--system', '--dest', name, '--object-path', path, '--method',
                           'org.freedesktop.DBus.Mock.' + method, *values]).returncode == 0:
            return
        time.sleep(.1)
    raise SystemExit(f'{name} did not start')


NM = 'org.freedesktop.NetworkManager', '/org/freedesktop/NetworkManager'
call(*NM, 'AddWiFiDevice', 'mock_wifi', 'wlan0', '100')
call(*NM, 'AddAccessPoint', '/org/freedesktop/NetworkManager/Devices/mock_wifi', 'mock_ap', 'Sample Network',
     '00:23:F8:7E:12:BB', '2', '2425', '5400', '82', '0x100')
call(*NM, 'AddWiFiConnection', '/org/freedesktop/NetworkManager/Devices/mock_wifi', 'mock_connection',
     'Sample Network', 'wpa-psk')
call(*NM, 'AddActiveConnection', "['/org/freedesktop/NetworkManager/Devices/mock_wifi']",
     '/org/freedesktop/NetworkManager/Settings/mock_connection', '/org/freedesktop/NetworkManager/AccessPoint/mock_ap',
     'mock_active', '2')
call('org.freedesktop.UPower', '/org/freedesktop/UPower', 'AddDischargingBattery', 'mock_battery', 'Battery', '64.0', '9000')
call('org.freedesktop.login1', '/org/freedesktop/login1', 'AddSession', 'c1', 'seat0', str(os.getuid()), 'sample', 'true')
print(subprocess.run(['nmcli', 'device'], text=True, capture_output=True), flush=True)
(runtime / 'services-ready').touch()
signal.pause()
