#!/usr/bin/python3 -IB
# SPDX-License-Identifier: GPL-2.0-or-later
"""Write desktop/formats.tsv: the formats each country starts with.

  python3 desktop/formats.py           Refresh the table.
  python3 desktop/formats.py --check   Fail when the table is out of date.
  python3 desktop/formats.py --why     Also say how each country was decided.

LumenStep speaks English everywhere for now, so the language stays en_US and
only the formats follow the place. One line per country in desktop/places.tsv,
tab separated, each a locale of Debian's glibc or "-" for the language's own:

  country code, dates and times, numbers, paper, units, money, telephone and address

How a line is decided:

- A country with an English locale of its own (en_GB, en_IN, en_AU) uses it
  for everything. Day and month names stay English, and toolkits that go by
  the locale's name get the place right.
- Any other country takes dates and times from the English locale that writes
  them its way: one of VEHICLES. What its way is comes from CLDR through ICU:
  the order of day, month and year, then the 12 or 24 hour clock, then the
  first day of the week. Paper, units, money, telephone and address come from
  the country's own locale, in its main language.
- Numbers are always written the English way, 1,234.56. A decimal comma among
  English words reads as a thousands separator and breaks numbers pasted from
  anywhere else. So numbers follow the country's English locale where that
  keeps the point (India's grouping, 12,34,567.89), and the language otherwise.
- A country glibc has no locale for takes paper and units from an English
  locale that agrees with CLDR and leaves the rest to the language. ALIKE
  names the country it shares paper, units and money with, where there is one.

The table is kept in the repository so that builds and tests need none of
this. Run it on Debian 13 with locales and libicu76 installed when either
changes. Nothing on this machine is changed: the locales are compiled into a
temporary folder.
"""
import ctypes
import datetime
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))      # clock_format, which -I leaves out
PLACES = HERE / 'places.tsv'
TABLE = HERE / 'formats.tsv'
SUPPORTED = Path('/usr/share/i18n/SUPPORTED')
LANGUAGE = 'en_US.UTF-8'
UNITED_STATES, WORLD = 'en_US.UTF-8', 'en_GB.UTF-8'

HEADER = '''\
# SPDX-License-Identifier: GPL-2.0-or-later
# The formats each country starts with, while the language stays English.
# Written by desktop/formats.py from CLDR (through ICU) and the locales of
# Debian's glibc. Do not edit: change the script and run it again.
# "-" follows the language. desktop/region_formats.py applies a line.
# country code	dates and times	numbers	paper	units	money	telephone and address
'''

# English locales that write dates and times each way, best known first. A
# country without an English locale of its own gets the first that fits best:
#   en_GB  25/12/26, 14:05, Monday        en_IL  25/12/26, 14:05, Sunday
#   en_US  12/25/2026, 2:05 PM, Sunday    en_IN  25/12/26, 2:05 PM, Sunday
#   en_DK  2026-12-25, 14:05, Monday      en_CA  2026-12-25, 2:05 PM, Sunday
# glibc has no English locale that starts the week on Saturday, or on Monday
# with a 12 hour clock. en_DK is the one that puts the year first on a 24 hour
# clock. CLDR reads the same name as day first, so Qt and ICU show 25/12/2026
# there: --why says so for each country it touches.
VEHICLES = ('en_GB', 'en_US', 'en_DK', 'en_CA', 'en_IN', 'en_IL')

# Territories glibc has no locale for, and the country whose paper, units and
# money they share: the same currency, or a local issue of it. The United
# States territories are here because CLDR gives them A4 and metric units.
ALIKE = {
    # the euro
    'BL': 'FR', 'GF': 'FR', 'GP': 'FR', 'MC': 'FR', 'MF': 'FR', 'MQ': 'FR', 'PM': 'FR', 'RE': 'FR', 'TF': 'FR',
    'YT': 'FR', 'AX': 'FI', 'SM': 'IT', 'VA': 'IT', 'XK': 'DE',
    # sterling and its local issues
    'FK': 'GB', 'GG': 'GB', 'GI': 'GB', 'GS': 'GB', 'IM': 'GB', 'JE': 'GB', 'SH': 'GB',
    # the United States dollar
    'AS': 'US', 'GU': 'US', 'MP': 'US', 'UM': 'US', 'VI': 'US',
    # the Australian and New Zealand dollars, the Norwegian crown
    'CC': 'AU', 'CX': 'AU', 'KI': 'AU', 'NF': 'AU', 'NR': 'AU', 'TV': 'AU',
    'CK': 'NZ', 'PN': 'NZ', 'TK': 'NZ', 'SJ': 'NO',
}

DAYS = ('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday')


class Icu:
    """The few questions asked of CLDR, through the C library ICU ships."""

    def __init__(self):
        for version in range(90, 60, -1):
            try:
                self.common = ctypes.CDLL(f'libicuuc.so.{version}')
                self.i18n = ctypes.CDLL(f'libicui18n.so.{version}')
            except OSError:
                continue
            self.version = version
            return
        sys.exit('ICU is not installed: apt install libicu76')

    def call(self, library, name, restype, *arguments):
        function = getattr(library, f'{name}_{self.version}')
        function.restype = restype
        error = ctypes.c_int(0)
        result = function(*arguments, ctypes.byref(error))
        if error.value > 0:
            raise OSError(f'{name}: ICU error {error.value}')
        return result

    def likely(self, locale):
        """A locale with what CLDR takes for granted spelled out: "zh_Hant_TW" for "zh_TW"."""
        buffer = ctypes.create_string_buffer(160)
        self.call(self.common, 'uloc_addLikelySubtags', ctypes.c_int, locale.encode(), buffer, 160)
        return buffer.value.decode()

    def language(self, country):
        """The language most people of a country use, as CLDR has it: "de" for "DE"."""
        return self.likely(f'und_{country}').split('_')[0]

    def available(self):
        """The locales CLDR has dates for, as opposed to ones that would borrow another's."""
        count = getattr(self.common, f'uloc_countAvailable_{self.version}')()
        name = getattr(self.common, f'uloc_getAvailable_{self.version}')
        name.restype = ctypes.c_char_p
        return {name(index).decode() for index in range(count)}

    def order(self, locale):
        """"DMY", "MDY" or "YMD": how a locale such as "de_DE" writes a short date."""
        name = locale.encode()
        void = ctypes.c_void_p
        # UDAT_NONE for the time, UDAT_SHORT for the date.
        dates = void(self.call(self.i18n, 'udat_open', void, -1, 3, name, None, -1, None, 0))
        pattern = (ctypes.c_uint16 * 80)()
        length = self.call(self.i18n, 'udat_toPattern', ctypes.c_int, dates, 0, pattern, 80)
        getattr(self.i18n, f'udat_close_{self.version}')(dates)
        letters = re.sub(r"'[^']*'", '', ''.join(map(chr, pattern[:length])))
        return ''.join(sorted('dMy', key=lambda letter: letters.replace('L', 'M').find(letter))).upper()

    def habits(self, country):
        """(hours, first day, paper height, US units): what CLDR records for a country, whatever the language."""
        name = f'en_{country}'.encode()
        void = ctypes.c_void_p
        generator = void(self.call(self.i18n, 'udatpg_open', void, name))
        cycle = self.call(self.i18n, 'udatpg_getDefaultHourCycle', ctypes.c_int, generator)
        getattr(self.i18n, f'udatpg_close_{self.version}')(generator)
        calendar = void(self.call(self.i18n, 'ucal_open', void, None, 0, name, 1))
        first = self.call(self.i18n, 'ucal_getAttribute', ctypes.c_int, calendar, 1)     # UCAL_FIRST_DAY_OF_WEEK
        getattr(self.i18n, f'ucal_close_{self.version}')(calendar)
        height, width = ctypes.c_int(0), ctypes.c_int(0)
        self.call(self.i18n, 'ulocdata_getPaperSize', None, name, ctypes.byref(height), ctypes.byref(width))
        units = self.call(self.i18n, 'ulocdata_getMeasurementSystem', ctypes.c_int, name)
        return 12 if cycle in (0, 1) else 24, DAYS[first - 1], height.value, units == 1


def supported():
    """glibc's UTF-8 locales by country: {"DE": {"de": "de_DE.UTF-8"}}. Variants are left out."""
    found = {}
    for line in SUPPORTED.read_text(encoding='utf-8').splitlines():
        name, _, charset = line.partition(' ')
        match = re.fullmatch(r'([a-z]{2,3})_([A-Z]{2})(\.UTF-8)?', name)
        if match and charset == 'UTF-8':
            found.setdefault(match[2], {})[match[1]] = f'{match[1]}_{match[2]}.UTF-8'
    return found


def compiled(names, folder):
    """What glibc's own locales say, compiled where only this script looks."""
    def one(name):
        source = name.split('.')[0]
        made = subprocess.run(['localedef', '-c', '-i', source, '-f', 'UTF-8', f'{folder}/{name}'],
                              capture_output=True, text=True)
        if not (Path(folder) / name).is_dir():
            sys.exit(f'{name} did not compile: {made.stderr.strip()}')
        keys = ('d_fmt', 't_fmt', 'first_weekday', 'week-1stday', 'decimal_point', 'height', 'measurement', 'day')
        out = subprocess.run(['locale', *keys], env={'LOCPATH': str(folder), 'LC_ALL': name, 'PATH': os.environ['PATH']},
                             capture_output=True, text=True, check=True).stdout.splitlines()
        value = dict(zip(keys, out))
        date = re.sub(r'%[-_0^#EO]', '%', value['d_fmt'])
        order = ''.join(sorted('dmy', key=lambda letter: date.lower().find('%' + letter))).upper()
        if not re.fullmatch(r'(%[dmyY][-/. ]?){3}', date):
            order = ''                              # a sentence, not a short date
        year, month, day = (int(value['week-1stday'][a:b]) for a, b in ((0, 4), (4, 6), (6, 8)))
        sunday_based = (datetime.date(year, month, day).weekday() + 1) % 7      # 0 for a Sunday
        return name, dict(order=order, t_fmt=value['t_fmt'], hours=12 if re.search(r'%[rIlpP]', value['t_fmt']) else 24,
                          first=DAYS[(sunday_based + int(value['first_weekday']) - 1) % 7],
                          point=value['decimal_point'], height=int(value['height']),
                          us_units=value['measurement'] == '2', english=value['day'].startswith('Sunday;'))
    with ThreadPoolExecutor(max_workers=6) as pool:
        return dict(pool.map(one, sorted(names)))


def countries():
    codes = set()
    for line in PLACES.read_text(encoding='utf-8').splitlines():
        fields = line.split('\t')
        if len(fields) == 5 and not line.startswith('#'):
            codes.add(fields[3])
    return sorted(codes)


def decide(why=None):
    icu, glibc = Icu(), supported()
    codes, known = countries(), icu.available()
    language = {code: icu.language(code) for code in codes}
    native = {}
    for code in codes:
        locales = glibc.get(code, {})
        native[code] = locales.get('en') or locales.get(language[code]) or (locales[min(locales)] if locales else None)
    with tempfile.TemporaryDirectory() as folder:
        said = compiled({f'{name}.UTF-8' for name in VEHICLES} | {name for name in native.values() if name}, folder)
    for name in VEHICLES:
        if not (said[f'{name}.UTF-8']['english'] and said[f'{name}.UTF-8']['order']):
            sys.exit(f'{name} no longer writes a short date in English')

    def vehicle(order, hours, first):
        def fit(name):
            has = said[f'{name}.UTF-8']
            return (has['order'] == order) * 4 + (has['hours'] == hours) * 2 + (has['first'] == first)
        return max(VEHICLES, key=lambda name: (fit(name), -VEHICLES.index(name))) + '.UTF-8'

    def written(code):
        """How the country writes a short date: in English where CLDR has that, else in its own languages."""
        names = [f'en_{code}', f'{language[code]}_{code}', *(f'{other}_{code}' for other in sorted(glibc.get(code, {})))]
        return icu.order(next((name for name in names if name in known or icu.likely(name) in known), 'en_001'))

    import clock_format
    rows = []
    for code in codes:
        own = glibc.get(code, {}).get('en')
        order, (hours, first, height, us_units) = written(code), icu.habits(code)
        notes = []
        if own:
            row = (code, own, own if said[own]['point'] == '.' else LANGUAGE, own, own, own, own)
            if (hours == 24) != clock_format.prefers_24h(own, lambda name: said[name]['t_fmt']):
                sys.exit(f"{own} keeps a {said[own]['hours']} hour clock in glibc and {hours} in CLDR, and the "
                         "desktop's own clock would not follow CLDR: see desktop/clock_format.py")
        else:
            alike = ALIKE.get(code, '')
            regional = native[code]
            shared = regional or glibc.get(alike, {}).get('en') or native.get(alike)
            # With no locale to ask: an English one that has the paper, and one that has the units.
            paper = shared or (UNITED_STATES if height == 279 else WORLD)
            units = shared or (UNITED_STATES if us_units else WORLD)
            row = (code, vehicle(order, hours, first), LANGUAGE, paper, units, shared or '-', regional or '-')
            if icu.order(row[1].split('.')[0]) != said[row[1]]['order']:
                notes.append(f"Qt and ICU read {row[1].split('.')[0]} as {icu.order(row[1].split('.')[0])}")
        rows.append(row)
        if why is not None:
            time = said[row[1]]
            if (time['order'], time['hours'], time['first']) != (order, hours, first):
                notes.append(f"dates and times are {time['order'] or 'a sentence'} {time['hours']}h {time['first']}")
            for label, column, wanted, key in (('paper', 3, height, 'height'), ('units', 4, us_units, 'us_units')):
                if said[row[column]][key] != wanted:
                    notes.append(f'{label} is {said[row[column]][key]} where CLDR has {wanted}')
            why.append(f"{code}  {language[code]:<4}{order} {hours}h {first:<9} {'Letter' if height == 279 else 'A4':<6} "
                       f"{'US units' if us_units else 'metric':<8}  {'  '.join(row[1:])}"
                       + (f"    ! {'; '.join(notes)}" if notes else ''))
    return HEADER + ''.join('\t'.join(row) + '\n' for row in rows)


def main(arguments):
    why = [] if '--why' in arguments else None
    text = decide(why)
    if why:
        print('\n'.join(why))
    if '--check' in arguments:
        if not TABLE.is_file() or TABLE.read_text(encoding='utf-8') != text:
            sys.exit(f'{TABLE} is out of date. Run python3 desktop/formats.py')
        return
    TABLE.write_text(text, encoding='utf-8')
    print(f'{TABLE}: {text.count(chr(10)) - HEADER.count(chr(10))} countries')


if __name__ == '__main__':
    main(sys.argv[1:])
