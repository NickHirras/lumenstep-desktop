# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the native System Settings -> About page across brands, themes and compact widths."""
import json
import os
import socket
import subprocess
import sys
import time

APP, THEME, OUT = sys.argv[1:4]


def sample_about(brand_id, badge, accent, vendor, model, model_num, cpu, gpus, memory,
                 disks, storage_pct, storage_summary, bios, fw_mode, fw_date,
                 chassis='Laptop', chassis_kind='laptop', serial='', can_reveal=True,
                 battery='96% health · 48 cycles · Li-poly', panel_date='Week 14, 2024',
                 ec_fw='1.70', tpm='TPM 2.0', hostname='workstation',
                 displays=None):
    hero_specs = ' · '.join(filter(None, (cpu.split(' (')[0], memory.split(' ·')[0], disks[0].split(' · ')[-1] if disks else '')))
    about = dict(
        brand=dict(id=brand_id, badge=badge, vendor=vendor, accent=accent),
        model=model,
        vendor=vendor,
        modelNumber=model_num,
        sku='',
        motherboard=f'{vendor} {model_num}' if model_num else '',
        chassis=chassis,
        chassisKind=chassis_kind,
        serial=serial,
        serialProtected=bool(not serial and can_reveal),
        canRevealSerial=can_reveal,
        bios=bios,
        firmwareMode=fw_mode,
        firmwareDate=fw_date,
        ecFirmware=ec_fw,
        manufactureDate='',
        panelDate=panel_date,
        tpm=tpm,
        cpu=cpu,
        architecture='x86_64',
        gpus=gpus,
        memory=memory,
        battery=battery,
        displays=displays or ['Built-in Display (eDP-1) · 2880 × 1800 @ 60 Hz'],
        disks=disks,
        storage=dict(percent=storage_pct, summary=storage_summary),
        desktop='LumenStep 0.7.1',
        os='Debian GNU/Linux 13 (trixie)',
        kernel='Linux 6.12.22-amd64',
        windowing='Wayland (native)',
        renderer='AppKit (native)',
        hostname=hostname,
        uptime='3 hours, 18 minutes',
        heroSpecs=hero_specs,
        heroSubtitle=' · '.join(filter(None, (vendor, chassis, hostname))),
        heroOs='LumenStep 0.7.1 · Debian GNU/Linux 13 (trixie)',
        busy=False,
    )
    about['copyText'] = f'{model}\nCPU: {cpu}\nMemory: {memory}\nOS: Debian GNU/Linux 13 (trixie)'
    return about


PROFILES = {
    'thinkpad': sample_about(
        'lenovo-thinkpad', 'LENOVO · THINKPAD', 'E2231A', 'Lenovo', 'ThinkPad Z16 Gen 1', '21D4000LUS',
        'AMD Ryzen 9 PRO 6950H (8 cores, 16 threads, up to 4.94 GHz)',
        ['AMD Radeon RX 6500M · 4 GB VRAM (amdgpu)', 'AMD Radeon 680M · 512 MB VRAM (amdgpu)'],
        '32 GB LPDDR5 · 6400 MT/s (4 × 8 GB, Micron Technology)',
        ['WD PC SN810 SDCQNRZ-2T00-1001 · 2.05 TB (NVMe SSD)'],
        47, '936 GB used of 1.98 TB · 944 GB available',
        'LENOVO · N3GET81W (1.81)', 'UEFI · Secure Boot on', 'August 13, 2026',
        chassis='Notebook', hostname='z16',
        displays=['Built-in Display (eDP-1) · 3840 × 2400 @ 60 Hz'],
    ),
    'framework': sample_about(
        'framework', 'FRAMEWORK', 'F15A24', 'Framework', 'Laptop 13 (AMD Ryzen 7040 Series)', 'A7',
        'AMD Ryzen 7 7840U (8 cores, 16 threads, up to 5.13 GHz)',
        ['AMD Radeon 780M · 512 MB VRAM (amdgpu)'],
        '32 GB DDR5 · 5600 MT/s (2 × 16 GB, Crucial)',
        ['Solidigm P44 Pro · 1 TB (NVMe SSD)'],
        62, '620 GB used of 1 TB · 380 GB available',
        'INSYDE · 03.05', 'UEFI · Secure Boot on', 'March 29, 2025',
        serial='FRANMDCP07420001', can_reveal=False, hostname='frame13',
        displays=['BOE Display (eDP-1) · 2256 × 1504 @ 60 Hz'],
    ),
    'dell': sample_about(
        'dell', 'DELL', '007DB8', 'Dell', 'XPS 13 9340', '0C41',
        'Intel Core Ultra 7 155H (16 cores, 22 threads, up to 4.80 GHz)',
        ['Intel Arc Graphics (xe)'],
        '32 GB LPDDR5X · 7467 MT/s',
        ['KIOXIA XG8 · 1 TB (NVMe SSD)'],
        88, '880 GB used of 1 TB · 120 GB available',
        'Dell Inc. · 1.11.0', 'UEFI · Secure Boot on', 'January 15, 2026',
        hostname='xps13',
    ),
    'hp': sample_about(
        'hp', 'HP', '0096D6', 'HP', 'HP EliteBook 840 G11', '8C21',
        'Intel Core Ultra 7 165U (12 cores, 14 threads, up to 4.90 GHz)',
        ['Intel Graphics (i915)'],
        '16 GB DDR5 · 5600 MT/s (2 × 8 GB)',
        ['Samsung PM9B1 · 512 GB (NVMe SSD)'],
        34, '174 GB used of 512 GB · 338 GB available',
        'HP · W70 Ver. 01.05.00', 'UEFI · Secure Boot on', 'February 20, 2026',
        hostname='elite840',
    ),
    'apple': sample_about(
        'apple', 'APPLE', '6E6E73', 'Apple', 'MacBook Pro', 'MacBookPro16,1',
        'Intel Core i9-9980HK (8 cores, 16 threads, up to 5.00 GHz)',
        ['AMD Radeon Pro 5500M · 4 GB VRAM (amdgpu)'],
        '32 GB DDR4 · 2667 MT/s',
        ['APPLE SSD AP1024N · 1 TB (NVMe SSD)'],
        55, '550 GB used of 1 TB · 450 GB available',
        'Apple Inc. · 2022.100.22.0.0', 'UEFI', 'October 11, 2025',
        hostname='mbp16',
    ),
    'generic': sample_about(
        'generic', 'LUMENSTEP', '', '', 'Custom Workstation', '',
        'AMD Ryzen 9 7950X (16 cores, 32 threads, up to 5.70 GHz)',
        ['AMD Radeon RX 7900 XT · 20 GB VRAM (amdgpu)'],
        '64 GB DDR5 · 6000 MT/s (2 × 32 GB)',
        ['Samsung 990 PRO · 2 TB (NVMe SSD)'],
        29, '580 GB used of 2 TB · 1.42 TB available',
        'American Megatrends · F24', 'UEFI · Secure Boot off', 'May 4, 2026',
        chassis='Desktop', chassis_kind='desktop', battery='', panel_date='', ec_fw='',
        hostname='tower',
        displays=['Dell U2723QE (DP-1) · 3840 × 2160 @ 60 Hz'],
    ),
}


def state(profile_name, **extra):
    payload = dict(accounts=0, personal=1, seat=1, manager=0, inputs={}, note='', page=14,
                   about=PROFILES[profile_name])
    payload.update(extra)
    return payload


class Driver:
    def __init__(self):
        self.mine, theirs = socket.socketpair()
        env = dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=OUT)
        self.process = subprocess.Popen([APP + '/LumenSettings', '-GSTheme', THEME, '-GSSuppressAppIcon', 'YES'],
                                        stdin=theirs, env=env)
        theirs.close()
        self.mine.settimeout(.2)
        self.buffer = b''
        self.window = None

    def send(self, payload):
        self.mine.sendall(json.dumps(payload).encode() + b'\n')

    def messages(self, wait=.6):
        found = []
        end = time.time() + wait
        while time.time() < end:
            try:
                chunk = self.mine.recv(65536)
            except socket.timeout:
                continue
            if not chunk:
                raise AssertionError('Settings closed its channel unexpectedly')
            self.buffer += chunk
            while b'\n' in self.buffer:
                line, self.buffer = self.buffer.split(b'\n', 1)
                found.append(json.loads(line))
        return found

    def xdo(self, *args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def find(self):
        self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', '^System Settings$').split()[0]
        self.xdo('windowfocus', self.window, 'sleep', '.4')

    def key(self, name):
        self.xdo('key', '--clearmodifiers', name)
        time.sleep(.25)

    def type(self, text):
        self.xdo('type', '--delay', '35', '--clearmodifiers', text)
        time.sleep(.2)

    def shot(self, name):
        time.sleep(.45)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

    def appearance(self, mode, accent='4263EB', tint='0'):
        with open(os.environ['XDG_RUNTIME_DIR'] + '/lumen-appearance', 'w') as f:
            f.write(f'{mode} {accent} {tint}\n')
        time.sleep(1.0)


def expect(messages, key):
    for m in messages:
        if m[0] == key:
            return m
    raise AssertionError(f'{key} not in {messages}')


def main():
    d = Driver()
    try:
        d.find()
        d.xdo('windowmove', d.window, '20', '20', 'windowsize', d.window, '900', '980', 'sleep', '.5')

        # 1. Lenovo ThinkPad (Light + Dark)
        d.send(state('thinkpad'))
        expect(d.messages(), 'about.refresh')
        d.shot('about-thinkpad-light')

        # Test Copy System Info via search + keyboard (Ctrl+F -> "copy system" -> Return -> Space)
        d.key('ctrl+f')
        d.type('copy system')
        d.key('Return')
        d.key('space')
        d.shot('about-thinkpad-copied')

        # Test search by hardware keyword ("uefi" -> About)
        d.key('ctrl+f')
        d.type('uefi')
        time.sleep(.3)
        page_name = open(f'{OUT}/settings-page').read().strip()
        assert page_name == 'About', f'Expected About from uefi search, got {page_name!r}'
        d.key('Escape')

        # Test Refresh button via search + keyboard
        d.messages(.1)
        d.key('ctrl+f')
        d.type('refresh system')
        d.key('Return')
        d.key('space')
        expect(d.messages(), 'about.refresh')

        # Test Reveal serial request via search + keyboard
        d.messages(.1)
        d.key('ctrl+f')
        d.type('serial number')
        d.key('Return')
        d.key('space')
        expect(d.messages(), 'about.serial')
        d.key('Escape')
        d.key('Escape')

        # ThinkPad Dark mode
        d.appearance('dark')
        d.send(state('thinkpad'))
        d.shot('about-thinkpad-dark')

        # Apple Dark + Light
        d.send(state('apple'))
        d.shot('about-apple-dark')
        d.appearance('light')
        d.send(state('apple'))
        d.shot('about-apple-light')

        # Framework Light
        d.send(state('framework'))
        d.shot('about-framework-light')

        # Dell Light (with high storage warning bar at 88%)
        d.send(state('dell'))
        d.shot('about-dell-light')

        # HP Dark
        d.appearance('dark')
        d.send(state('hp'))
        d.shot('about-hp-dark')

        # Generic / Custom Workstation Light
        d.appearance('light')
        d.send(state('generic'))
        d.shot('about-generic-light')

        # Compact 320px width check (ThinkPad)
        d.send(state('thinkpad'))
        d.xdo('windowsize', d.window, '320', '720', 'sleep', '.5')
        d.shot('about-compact-320')

        print('Verified About page across Lenovo ThinkPad, Framework, Dell, HP, Apple, Generic, light/dark, search, copy, refresh, serial reveal, and compact 320px layout')
    finally:
        d.process.terminate()


main()
