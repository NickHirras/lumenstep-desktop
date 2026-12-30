"""The approved changes of wording, each as one exact rule over the frozen sampler's lines.

`apply` turns what the reference printed into what the live program has to print, character for character.
Exact.m hands over the reference's own unrounded values, and each rule first checks that the reference's text
is that value written the old way, so a rule can't match something else. Nothing is matched within a tolerance.
"""
import math
import re
from collections import Counter

# Below this a process's watts are too small to measure (LAPowerNoiseWatts).
NOISE = 0.1
UNITS = ('cpuPercent is a share of all cores. cpuCorePercent counts one core in full use as 100. powerWatts is an '
         'estimate; below powerWattsBelow it is too small to measure.')
# Every rule. The recordings must give each something to do, or it has proved nothing.
RULES = ('cpu of one core', 'cpu of one core, services', 'watts below noise', 'estimated power', 'uptime',
         'battery on the strip', 'charging on the strip', 'battery row', 'report processes', 'report battery',
         'fan setting', 'graphics time', 'json')


def percent(value):
    return f'{value:.1f}%'


def percent_of_fan(setting):
    return f'{min(100, max(0, setting)):.0f}%'


def engine_time(seconds):
    """As the reference writes a process's time on a graphics card."""
    if seconds < 60:
        return f'{seconds:.1f}s'
    total = math.floor(seconds + .5)
    hours, minutes = total // 3600, total % 3600 // 60
    return f'{hours}h {minutes}m' if hours else f'{minutes}m {total % 60:02}s'


class Wording:
    def __init__(self):
        self.used = Counter()

    def read(self, lines):
        """Takes the hook's lines out of the reference's."""
        self.values, self.fans, self.engines, kept = {}, [], {}, []
        for line in lines:
            if not line.startswith('exact '):
                kept.append(line)
            elif line.startswith('exact cores '):
                self.cores = max(1, int(line.split()[2]))
            elif line.startswith('exact battery '):
                _, _, has, watts, charge, *status = line.split(' ', 5)
                status = status[0] if status else ''
                self.battery = dict(has=has == '1', watts=float(watts), charge=float(charge), status=status)
            elif line.startswith('exact fan '):
                rpm, setting, label = line[10:].split(' ', 2)
                if math.isfinite(float(setting)) and math.isfinite(float(rpm)):
                    self.fans.append((label, float(rpm), float(setting)))
            elif line.startswith('exact engine '):
                self.engines[line.split()[2]] = float(line.split()[3])
            else:
                tag, cpu, watts = line[6:].split('\t')
                self.values[tag] = float(cpu), float(watts)
        return kept

    def expect(self, text, old, new, rule, line):
        """`text` with its one `old` made `new`."""
        if old not in text:
            raise SystemExit(f'FAIL: the rule "{rule}" found no {old!r} in the reference\'s line: {line[:300]}')
        self.used[rule] += 1
        return text.replace(old, new, 1)

    def watts(self, text, watts, line):
        """A process's power as text: its watts, and in a detail its impact."""
        if math.isfinite(watts) and watts < NOISE and text.lstrip().startswith('~'):
            return self.expect(text, f'~{watts:.1f} W', '<0.1 W', 'watts below noise', line)
        return text

    def watts_name(self, otherwise):
        battery = self.battery
        if not battery['has'] or not battery['watts'] > 0:
            return otherwise
        if not battery['status']:
            return 'Battery power'
        return 'Charging at' if battery['status'].lower() == 'charging' else otherwise

    def process(self, tag, kind, value, line):
        """The lines of one process or group: what follows its tag."""
        cpu, watts = self.values[tag.replace('tree row', 'process')]
        core = percent(cpu * self.cores)
        if kind == 'row cpu':
            return [f'{tag} row cpu: {self.expect(value, percent(cpu), core, "cpu of one core", line)}']
        if kind == 'row power':
            return [f'{tag} row power: {self.watts(value, watts, line)}']
        if kind in ('pane CPU', 'pane Total CPU'):
            self.expect(value, percent(cpu), core, 'cpu of one core', line)
            return [f'{tag} pane CPU of one core: {core}', f'{tag} pane CPU of all cores: {value}']
        if kind == 'pane Power':
            self.used['estimated power'] += 1
            return [f'{tag} pane Estimated power: {self.watts(value, watts, line)}']
        if kind in ('label', 'copy'):
            end = ', memory ' if kind == 'label' else ', RSS '
            value = self.expect(value, f', CPU {percent(cpu)}{end}', f', CPU {core} of one core{end}',
                                'cpu of one core', line)
            mark, becomes = ((', Power ', ', estimated power ') if kind == 'label'
                             else (' · Power ', ' · Estimated power '))
            head, found, tail = value.partition(mark)
            if found:
                self.used['estimated power'] += 1
                value = head + becomes + self.watts(tail, watts, line)
        return [f'{tag} {kind}: {value}']

    def set_to(self, text, form, line):
        """What each fan is set to, where `form` is how a fan's words were."""
        for label, rpm, setting in self.fans:
            share = percent_of_fan(setting)
            old = form.format(label=label, rpm=math.floor(max(0, rpm) + .5), share=share)
            text = self.expect(text, old, old.replace(f'({share})', f'(set to {share})'), 'fan setting', line)
        return text

    def report(self, text):
        """The text report, which is one line here with its newlines written out."""
        rows = self.set_to(text, '  [Fan] {label}: {rpm} RPM ({share})', text).split('\\n')
        battery = self.battery
        for at, row in enumerate(rows):
            found = re.fullmatch(r'Top (\d+) Processes \(by CPU\):', row)
            if found:
                rows[at] = f'Top {found[1]} Processes (by CPU, where 100% is one core; power is an estimate):'
                self.used['report processes'] += 1
                continue
            found = re.fullmatch(r'( *(\d+)  .{12,}?  )([ \d]{2,}\d\.\d)%  ( *(?:~[\d.]+ W|<0\.1 W|—|\d[\d.]*))(  .*)', row)
            if found:
                head, pid, cpu_text, power, tail = found.groups()
                cpu, watts = self.values[f'process {int(pid)}']
                if cpu_text != f'{cpu:5.1f}':
                    raise SystemExit(f'FAIL: the reference\'s report says {cpu_text!r} where it read {cpu}: {row}')
                self.used['report processes'] += 1
                rows[at] = f'{head}{cpu * self.cores:5.1f}%  {self.watts(power, watts, row)}{tail}'
                continue
            found = re.fullmatch(r'  Battery: (.*) (\d+)% \| Power (.*) \| Remaining (.*)', row)
            if found:
                status, charge, power, left = found.groups()
                status = 'status unknown' if status == '—' else status
                charge = f'{charge}% charged' if math.isfinite(battery['charge']) else 'charge unknown'
                until = 'Time to full' if battery['status'].lower() == 'charging' and left != '—' else 'Time left'
                rows[at] = f'  Battery: {status}, {charge} | Power {power} | {until} {left}'
                self.used['report battery'] += 1
        return '\\n'.join(rows)

    def json(self, text):
        rows = text.split('\\n')
        charging = self.battery['status'].lower() == 'charging'
        for at, row in enumerate(rows):
            if row.startswith('  "uptimeSeconds": '):
                rows[at] = f'{row}\\n  "processUnits": "{UNITS}",'
            elif row.startswith('  "power": {'):
                remaining = re.search(r'"timeRemainingSeconds": ([^,]*), ', row)
                until = 'null' if remaining[1] == 'null' else '"full"' if charging else '"empty"'
                rows[at] = self.expect(row, remaining[0], f'"timeRemainingUntil": {until}, {remaining[0]}', 'json', row)
            found = re.match(r'    \{"pid": (\d+), ', row)
            if found:
                cpu, watts = self.values[f'process {found[1]}']
                old = re.search(r'"cpuPercent": ([^,]*), ', row)
                if old[1] != f'{cpu:.2f}':
                    raise SystemExit(f'FAIL: the reference\'s JSON says {old[1]} where it read {cpu}')
                row = self.expect(row, old[0], f'{old[0]}"cpuCorePercent": {cpu * self.cores:.2f}, ', 'json', row)
                if math.isfinite(watts) and watts < NOISE:
                    row = self.expect(row, f'"powerWatts": {watts:.2f}, ', '"powerWatts": null, ',
                                      'watts below noise', row)
                    row = self.expect(row, '"powerScore": ', f'"powerWattsBelow": {NOISE:.2f}, "powerScore": ',
                                      'json', row)
                rows[at] = row
        return '\\n'.join(rows)

    def apply(self, lines):
        out, strips = [], {}
        process = re.compile(r'((?:process|tree row|grouped row) \d+) (row cpu|row power|pane CPU|pane Total CPU|'
                             r'pane Power|label|copy): (.*)')
        for line in lines:
            found = re.fullmatch(r'process (\d+) pane GPU driver: .*', line)
            if found and found[1] in self.engines:
                old = engine_time(self.engines[found[1]])
                out.append(self.expect(line, f' · {old}', f' · GPU time {old}', 'graphics time', line))
                continue
            found = re.fullmatch(r'(fan \S+: (.*?)   .* RPM(?: · Idle)? · )(\d+%)', line)
            if found:
                shares = {percent_of_fan(setting) for label, _, setting in self.fans if label == found[2]}
                if found[3] not in shares:
                    raise SystemExit(f'FAIL: the reference says {found[3]} where the fan is set to {shares}: {line}')
                out.append(f'{found[1]}Set to {found[3]}')
                self.used['fan setting'] += 1
                continue
            if line.startswith('resources spoken '):
                line = self.set_to(line, '{label} {rpm} RPM ({share})', line)
            found = process.fullmatch(line)
            if found:
                out += self.process(*found.groups(), line)
                continue
            if line.startswith('service '):
                found = re.fullmatch(r'(service (.*?)) (row|label): (.*)', line)
                if found:
                    tag, identity, kind, value = found.groups()
                    cpu = self.values[f'service {identity}'][0]
                    old, core = percent(cpu), percent(cpu * self.cores)
                    if kind == 'row':
                        cells = value.split(' | ')
                        if cells[3] != '—':
                            cells[3] = self.expect(cells[3], old, core, 'cpu of one core, services', line)
                            value = ' | '.join(cells)
                    elif f', CPU {old}, memory ' in value:
                        value = self.expect(value, f', CPU {old}, memory ', f', CPU {core} of one core, memory ',
                                            'cpu of one core, services', line)
                    line = f'{tag} {kind}: {value}'
            elif line.startswith('footer: '):
                line, count = re.subn(r'( threads   ·   )(?=.*   ·   Every )', r'\1Uptime ', line)
                self.used['uptime'] += count
            elif line.startswith('overview strip '):
                head, text = line.split(': ', 1)
                text, rest = text.split('   level ', 1)
                unit = head[-1]
                new = text
                if re.fullmatch(r'\d+% · [\d.]+ W( · Low)?', text):
                    new = f'Battery {text}'
                    self.used['battery on the strip'] += 1
                elif re.fullmatch(r'Power [\d.]+ W', text):
                    new = f'{self.watts_name("Power")} {text[6:]}'
                    self.used['charging on the strip'] += new != text
                if new != text:
                    strips[unit] = text, new
                line = f'{head}: {new}   level {rest}'
            elif line.startswith('overview spoken '):
                unit = line[16]
                if unit in strips:
                    old, new = strips[unit]
                    at = line.rfind(old)
                    line = line[:at] + new + line[at + len(old):]
            elif re.match(r'power [CF] Battery: ', line):
                head, value = line.split(': ', 1)
                value, rest = value.split('   level ', 1)
                value, charged = re.subn(r'^(\d+%)', r'\1 charged', value)
                until = 'to full' if self.battery['status'].lower() == 'charging' else 'left'
                value, timed = re.subn(r'( · (?:\d+h \d\dm|\d+m))$', rf'\1 {until}', value)
                self.used['battery row'] += bool(charged or timed)
                line = f'{head}: {value}   level {rest}'
            elif re.match(r'power [CF] (Charging at|Power draw): ', line):
                head, value = line.split(': ', 1)
                line = f'{head[:8]}{self.watts_name("Power draw")}: {value}'
            elif line.startswith('footer report '):
                head, value = line.split(': ', 1)
                line = f'{head}: {self.report(value)}'
            elif line.startswith('json report: '):
                line = f'json report: {self.json(line[13:])}'
            out.append(line)
        return out
