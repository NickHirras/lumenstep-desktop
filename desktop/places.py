#!/usr/bin/python3 -IB
# SPDX-License-Identifier: GPL-2.0-or-later
"""Write desktop/places.tsv: the towns people can name to set their clock.

  python3 desktop/places.py           Refresh the table.
  python3 desktop/places.py --check   Fail when the table is out of date.

The towns come from Debian's libgweather-4-common (Locations.xml, the list
GNOME uses), and each carries the time zone libgweather gives it. tzdata's own
zone table fills in the zones that list has no town for, so every zone can be
reached. One line per town, tab separated:

  town, state or province, country, country code, time zone

The table is kept in the repository so that builds and tests need neither
package. Run this on Debian with libgweather-4-common and tzdata installed
when either changes.
"""
import sys
import unicodedata
import xml.etree.ElementTree as ElementTree
from pathlib import Path

LOCATIONS = Path('/usr/share/libgweather-4/Locations.xml')
ZONES = Path('/usr/share/zoneinfo/zone.tab')
COUNTRIES = Path('/usr/share/zoneinfo/iso3166.tab')
TABLE = Path(__file__).with_name('places.tsv')

HEADER = '''\
# SPDX-License-Identifier: GPL-2.0-or-later
# Towns and their time zones. Written by desktop/places.py from libgweather's
# Locations.xml (GPL-2.0-or-later, the GNOME Project) and tzdata's zone table
# (public domain). Do not edit: change the script and run it again.
# town	state or province	country	country code	time zone
'''


def fold(text):
    plain = unicodedata.normalize('NFD', text)
    return ''.join(c for c in plain if not unicodedata.combining(c)).casefold()


def name_of(element):
    for tag in ('_name', 'name'):
        found = element.find(tag)
        if found is not None and found.text:
            return ' '.join(found.text.split())
    return ''


def hint(element):
    found = element.find('tz-hint')
    return found.text.strip() if found is not None and found.text else ''


def towns(locations):
    """Every city with the zone of the nearest level that names one."""
    def within(element, state, country, code, zone):
        for child in element:
            if child.tag == 'country':
                found = child.find('iso-code')
                within(child, '', name_of(child), found.text.strip() if found is not None else '',
                       hint(child) or zone)
            elif child.tag == 'state':
                within(child, name_of(child), country, code, hint(child) or zone)
            elif child.tag == 'region':
                within(child, state, country, code, zone)
            elif child.tag == 'city':
                town, where = name_of(child), hint(child) or zone
                if town and country and code and where:
                    yield_rows.append((town, state, country, code, where))
    yield_rows = []
    within(ElementTree.parse(locations).getroot(), '', '', '', '')
    return yield_rows


def table(locations=LOCATIONS, zones=ZONES, countries=COUNTRIES):
    rows = set(towns(locations))
    known = {zone for *_, zone in rows}
    named = {code: country for _town, _state, country, code, _zone in rows}
    for line in countries.read_text(encoding='utf-8').splitlines():
        if line and not line.startswith('#'):
            code, country = line.split('\t')[:2]
            named.setdefault(code, country)
    taken = {(fold(town), code) for town, _state, _country, code, _zone in rows}
    for line in zones.read_text(encoding='utf-8').splitlines():
        if not line or line.startswith('#'):
            continue
        code, _where, zone = line.split('\t')[:3]
        town = zone.rsplit('/', 1)[-1].replace('_', ' ')
        # A zone no town leads to gets the town tzdata names it after. So does
        # a zone's own town when the list above lacks it.
        if zone not in known or (fold(town), code) not in taken:
            rows.add((town, '', named.get(code, ''), code, zone))
    # Only zones this system can set. A name with a tab or newline has no place here.
    usable = {zone for zone in {row[4] for row in rows} if (zones.parent / zone).is_file()}
    rows = {row for row in rows if row[4] in usable and row[2] and not any('\t' in f or '\n' in f for f in row)}
    ordered = sorted(rows, key=lambda row: (fold(row[0]), fold(row[2]), fold(row[1]), row[4]))
    return HEADER + ''.join('\t'.join(row) + '\n' for row in ordered)


def main():
    text = table()
    if sys.argv[1:] == ['--check']:
        if TABLE.read_text(encoding='utf-8') != text:
            sys.exit(f'{TABLE} is out of date. Run python3 desktop/places.py')
        return
    if sys.argv[1:]:
        sys.exit(__doc__)
    TABLE.write_text(text, encoding='utf-8')
    print(f'Wrote {TABLE} ({text.count(chr(10)) - HEADER.count(chr(10))} towns)')


if __name__ == '__main__':
    main()
