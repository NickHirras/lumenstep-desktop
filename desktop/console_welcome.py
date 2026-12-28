# SPDX-License-Identifier: GPL-2.0-or-later
"""Greet an SSH login with the console artwork and a snapshot of this machine.

Runs before the first prompt, so it prints one settled frame, reads only local
state and leaves out anything it cannot read.
"""
import curses
import os
from pathlib import Path
import platform
import shutil
import socket
import subprocess
import sys

from console_art import LOGO_WIDTH, WIDE_COLUMNS, Palette
from console_pixels import WEAVE, Painter, Tint, sgr, true_color, woven

COLUMN = 46
METER = 12


class Ink(Palette):
    """The console palette as SGR sequences, without starting curses."""
    def __init__(self, rich):
        self.variant = 'system'
        self.rich, self.true = rich, true_color()
        self.pairs = {}
        self.styles = dict.fromkeys(('text', 'muted', 'rule'), 0)
        self.styles.update(dict.fromkeys(('accent', 'title', 'error', 'good', 'warning'), curses.A_BOLD))
        self.adapt(None, None)

    def pair(self, fg, bg=-1):
        # Stay below A_BOLD, which the base class adds to a pair.
        return fg+1 | bg+1 << 9

    def sgr(self, style):
        if isinstance(style, Tint):
            return sgr(style.fg, style.bg, style.bold, style.turned, self.true) if self.rich else '\033[0m'
        codes = ['1'] if style & curses.A_BOLD else []
        fg, bg = style & 511, style >> 9 & 511
        if self.rich and fg:
            codes.append(f'38;5;{fg-1}')
        if self.rich and bg:
            codes.append(f'48;5;{bg-1}')
        return '\033[0' + ''.join(';' + c for c in codes) + 'm'


class Canvas:
    def __init__(self, ink, width):
        self.ink, self.width, self.rows = ink, width, {}

    def put(self, y, x, text, style='text'):
        if isinstance(style, str):
            style = self.ink.styles[style]
        for i, ch in enumerate(text):
            if 0 <= x+i < self.width:
                self.rows.setdefault(y, {})[x+i] = ch if ch.isprintable() else ' ', style

    def render(self):
        lines = []
        for y in range(max(self.rows, default=-1) + 1):
            row, line, last = self.rows.get(y, {}), '', self.ink.sgr(0)
            for x in range(max(row, default=-1) + 1):
                ch, style = row.get(x, (' ', 0))
                if self.ink.rich and not self.ink.true and isinstance(style, Tint) and woven(
                        (style.fg, style.bg, style.bold, style.turned)):
                    # The picture in 256 colors, woven as the console weaves it.
                    if last != 'woven':
                        part = ['\033[0m']
                        cell, last = Painter.woven(part, WEAVE), 'woven'
                    cell(x, y, ch, style.fg, style.bg)
                    line += ''.join(part)
                    part.clear()
                    continue
                code = self.ink.sgr(style)
                if code != last:
                    line += code
                    last = code
                line += ch
            lines.append(line + ('' if last == self.ink.sgr(0) else '\033[0m'))
        return '\n'.join(lines) + '\n'


def read(path):
    try:
        return Path(path).read_text(errors='replace').strip()
    except OSError:
        return ''


def output(*command):
    try:
        return subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, text=True, errors='replace',
                              timeout=.5).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ''


def duration(seconds):
    minutes = int(seconds) // 60
    days, hours = minutes // 1440, minutes // 60 % 24
    if days:
        return f'{days} d {hours} h'
    return f'{hours} h {minutes % 60} min' if hours else f'{minutes} min'


def temperature(root='/sys/class/hwmon'):
    for sensor in sorted(Path(root).glob('hwmon*')):
        if read(sensor / 'name') in ('k10temp', 'coretemp', 'zenpower', 'cpu_thermal'):
            value = read(sensor / 'temp1_input')
            if value.isdecimal():
                return round(int(value) / 1000)
    return None


def memory(text):
    fields = dict(line.split(':', 1) for line in text.splitlines() if ':' in line)
    try:
        total, free = (int(fields[k].split()[0]) * 1024 for k in ('MemTotal', 'MemAvailable'))
    except (KeyError, IndexError, ValueError):
        return None
    return (total-free, total) if total else None


def reading(folder, *names):
    """Return the first positive reading. Some drivers report a discharge as negative."""
    for name in names:
        value = read(folder / name).removeprefix('-')
        if value.isdecimal() and int(value):
            return int(value)
    return 0


def battery(root='/sys/class/power_supply'):
    """Return the level and the status, with the live draw or the charge limit."""
    for supply in sorted(Path(root).glob('BAT*')):
        level = read(supply / 'capacity')
        if not level.isdecimal():
            continue
        level, state, note = min(100, int(level)), read(supply / 'status').lower(), ''
        if state in ('charging', 'discharging'):
            # Microwatts, or microamperes times microvolts.
            watts = reading(supply, 'power_now', 'power_avg') / 10**6 or (
                reading(supply, 'current_now', 'current_avg') * reading(supply, 'voltage_now') / 10**12)
            note = f'{watts:.1f} W' if watts >= .05 else ''
        elif state == 'not charging':
            limit = reading(supply, 'charge_control_end_threshold', 'charge_stop_threshold')
            # Charging resumes only a few points below the limit.
            if limit < 100 and limit - 5 <= level:
                note = f'{limit}% limit' if limit else ''
        return level, ', '.join(filter(None, (state, note)))
    return None


def usage(pair, unit):
    used, total = (n / unit for n in pair)
    return f'{used:.1f} of {total:.0f}' if total < 100 else f'{used:.0f} of {total:.0f}'


def facts():
    """Return (label, fraction or None, value, needs attention) rows."""
    rows = []
    address = os.getenv('SSH_CONNECTION', '').split()
    rows.append(('host', None, socket.gethostname() + (f' · {address[2]}' if len(address) == 4 else ''), False))
    up = read('/proc/uptime').split()
    if up:
        rows.append(('uptime', None, duration(float(up[0])), False))
    rows.append(('kernel', None, platform.release(), False))
    cores = os.cpu_count() or 1
    load, heat = os.getloadavg()[0], temperature()
    rows.append(('load', load/cores, f'{load:.1f} of {cores}' + (f' · {heat} °C' if heat else ''), load >= cores))
    ram = memory(read('/proc/meminfo'))
    if ram:
        rows.append(('memory', ram[0]/ram[1], usage(ram, 2**30) + ' GiB', ram[0]/ram[1] >= .9))
    # Match df: exclude root's reserve from the space a user can fill.
    disk = shutil.disk_usage('/')
    size = disk.used + disk.free
    if size:
        rows.append(('disk', disk.used/size, usage((disk.used, size), 10**9) + ' GB', disk.used/size >= .9))
    cell = battery()
    if cell:
        level, state = cell
        rows.append(('battery', level/100, f'{level}%' + (f' ({state})' if state else ''),
                     level <= 15 and state.startswith('discharging')))
    return rows


def notices():
    found = []
    failed = [line.split()[0] for line in
              output('systemctl', '--failed', '--plain', '--no-legend', '--no-pager').splitlines() if line.strip()]
    if failed:
        names = ', '.join(failed[:2]) + (f' and {len(failed)-2} more' if len(failed) > 2 else '')
        found.append((f'Failed: {names}', 'systemctl --failed'))
    if Path('/run/reboot-required').exists():
        found.append(('Restart to finish updating', 'sudo reboot'))
    firmware = next((line.strip() for line in read('/run/motd.d/85-fwupd').splitlines() if line.strip()), '')
    if firmware:
        found.append((firmware.rstrip('.'), 'fwupdmgr get-upgrades'))
    return found


def versions():
    installed = output('dpkg-query', '-W', '-f=${Version}', 'lumenstep-session').split('-')[0]
    try:
        system = platform.freedesktop_os_release()
    except OSError:
        system = {}
    if system.get('ID') == 'lumenstep' and Path('/usr/lib/os-release.distrib').is_file():
        distrib = {}
        for line in read('/usr/lib/os-release.distrib').splitlines():
            line = line.strip()
            if line and not line.startswith('#') and '=' in line:
                k, _, v = line.partition('=')
                distrib[k.strip()] = v.strip().strip('"').strip("'")
        if distrib:
            system = distrib
    base = f"{system.get('NAME', 'Linux').split()[0]} {system.get('DEBIAN_VERSION_FULL') or system.get('VERSION_ID', '')}"
    return f'LumenStep {installed}'.strip(), base.strip()


def compose(ink, columns, rows, alerts, name, base, console=True):
    # Leave the last column free so a full row never wraps.
    width = min(columns-1, WIDE_COLUMNS)
    canvas = Canvas(ink, width)
    put, y = canvas.put, 1
    if width >= LOGO_WIDTH + 6:
        rows_of_art = 8 if width >= 90 else 6
        ink.banner(put, 2, width+2, None, rows_of_art)
        y = rows_of_art+2
    put(y, 2, '✦', 'accent')
    put(y, 4, name, 'title')
    put(y, 5+len(name), f'on {base}', 'muted')
    y += 1
    for x in range(2, width-2):
        put(y, x, '─', ink.ink((x-2) / max(1, width-5)))
    y += 2

    def fact(row, x, label, fraction, value, alert):
        put(row, x, label, 'muted')
        x += 9
        if fraction is not None:
            filled = min(METER, max(0, round(fraction*METER)))
            for i in range(METER):
                put(row, x+i, '━' if i < filled else '─',
                    'rule' if i >= filled else 'error' if alert else ink.ink(i/(METER-1)))
            x += METER+2
        put(row, x, value, 'error' if alert else 'text')

    if width >= 2 + 2*COLUMN:
        plain = [r for r in rows if r[1] is None]
        meters = [r for r in rows if r[1] is not None]
        for x, group in ((2, plain), (2+COLUMN, meters)):
            for i, row in enumerate(group):
                fact(y+i, x, *row)
        y += max(len(plain), len(meters))
    else:
        for row in rows:
            fact(y, 2, *row)
            y += 1
    if alerts:
        y += 1
        for text, command in alerts:
            put(y, 2, '!', 'warning')
            put(y, 4, text)
            if 6 + len(text) + len(command) < width:
                put(y, 6+len(text), command, 'accent')
            y += 1
    if console:
        y += 1
        put(y, 2, 'lumen', 'accent')
        put(y, 9, 'Open the console', 'muted')
    return canvas.render()


def main():
    term = os.getenv('TERM', '')
    rich = 'NO_COLOR' not in os.environ and ('256color' in term or 'direct' in term
                                             or os.getenv('COLORTERM') in ('truecolor', '24bit'))
    columns = shutil.get_terminal_size().columns
    sys.stdout.write(compose(Ink(rich), columns, facts(), notices(), *versions(),
                             console=bool(shutil.which('lumen'))) + '\n')


if __name__ == '__main__':
    main()
