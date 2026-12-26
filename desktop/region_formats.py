#!/usr/bin/python3 -IB
# SPDX-License-Identifier: GPL-2.0-or-later
"""The formats of a place: dates, the clock, numbers, paper, units and money.

  region-formats apply --zone Europe/Berlin    Give this computer the formats of the zone's country.
  region-formats apply --country DE            The same, for a country by its two-letter code.
  region-formats show                          What is in effect, and the country it belongs to.
  region-formats show --country DE             What a country would get. Changes nothing.
  region-formats make --country DE             Make this computer able to use a country's formats.

The language is left alone. Only the formats change: LC_TIME, LC_NUMERIC,
LC_PAPER, LC_MEASUREMENT, LC_MONETARY, LC_TELEPHONE and LC_ADDRESS in the
system's locale file, each from desktop/formats.tsv. See desktop/formats.py
for how that table is decided.

`apply` needs root and no network. It turns the locales it needs on in
/etc/locale.gen, has Debian's locale-gen make the ones that are missing from
the data the `locales` package installed, and has update-locale write the
file. Nothing is written before every locale it needs can be used, and
running it again with the same place changes nothing. It takes effect at the
next sign-in. --root names a system mounted elsewhere, entered with chroot.

`make` does the first half of that and stops: the locales exist afterwards
and the computer's own formats are as they were. It is for a person who
chooses formats for their own account in System Settings
(account_formats.py), where no password is asked: polkit lets someone at the
computer run exactly `make --country XX` as root
(org.lumenstep.formats.policy), so it takes a country and nothing else.

Exit status: 0 the formats are the place's; 1 it failed, and the message says
what was left as it was; 2 it was asked wrongly; 3 the place is not known, so
nothing was changed.

Needs only the standard library, and no other file of the desktop but the two
tables beside it.
"""
from __future__ import annotations

import argparse
import fcntl
import os
from pathlib import Path
import re
import subprocess
import sys

HERE = Path(__file__).resolve().parent
TABLE = HERE / 'formats.tsv'
PLACES = HERE / 'places.tsv'
ZONEINFO = 'usr/share/zoneinfo'
SUPPORTED = 'usr/share/i18n/SUPPORTED'
LOCALE_GEN = 'etc/locale.gen'
# Debian 13 keeps the file at the first path and links the second to it.
LOCALE_FILES = ('etc/locale.conf', 'etc/default/locale')
LANGUAGE = 'en_US.UTF-8'

# The table's columns after the country, and the variables each one sets.
COLUMNS = (('LC_TIME',), ('LC_NUMERIC',), ('LC_PAPER',), ('LC_MEASUREMENT',), ('LC_MONETARY',),
           ('LC_TELEPHONE', 'LC_ADDRESS'))
VARIABLES = tuple(name for column in COLUMNS for name in column)
# The language's own way with dates and numbers, kept when the language is not English.
WORDS = ('LC_TIME', 'LC_NUMERIC')

DONE, FAILED, MISUSED, UNKNOWN = 0, 1, 2, 3
_COUNTRY = re.compile(r'[A-Z]{2}')
_ZONE = re.compile(r'[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+){0,2}')
_LOCALE = re.compile(r'[A-Za-z]{2,3}_[A-Z]{2}(?:\.UTF-8)?(?:@[a-z]+)?')


class FormatsError(Exception):
    """A change that did not happen. The message says what was left as it was."""


def table(path: Path = TABLE) -> dict[str, tuple[str, ...]]:
    """{'DE': ('en_GB.UTF-8', 'en_US.UTF-8', 'de_DE.UTF-8', ...)}: one locale or '-' per column."""
    rows = {}
    for line in Path(path).read_text(encoding='utf-8').splitlines():
        fields = line.split('\t')
        if line.startswith('#') or len(fields) != len(COLUMNS) + 1:
            continue
        if _COUNTRY.fullmatch(fields[0]) and all(field == '-' or _LOCALE.fullmatch(field) for field in fields[1:]):
            rows[fields[0]] = tuple(fields[1:])
    return rows


def english(language: str) -> bool:
    """Whether the table's choices for dates and numbers, which are English, suit a language."""
    return re.split(r'[_.@]', language, maxsplit=1)[0] in ('en', 'C', 'POSIX', '')


def settings(country: str, language: str = LANGUAGE, rows: dict | None = None) -> dict[str, str] | None:
    """What each variable becomes for a country, or None for one the table does not have.

    A column marked '-' follows the language. So do dates and numbers when
    the language is not English: the table's choices for them are English.
    """
    row = (table() if rows is None else rows).get(country)
    if row is None:
        return None
    found = {}
    for names, locale in zip(COLUMNS, row):
        for name in names:
            found[name] = language if locale == '-' or (name in WORDS and not english(language)) else locale
    return found


def country_of_zone(zone: str, places: Path = PLACES, root: Path = Path('/')) -> str | None:
    """The country a time zone belongs to: 'DE' for 'Europe/Berlin'. None when nothing says.

    The table of towns answers first, then tzdata's own table. A zone given
    under an older or a newer name than they use is the zone it links to.
    """
    if not isinstance(zone, str) or not _ZONE.fullmatch(zone):
        return None
    zoneinfo = Path(root) / ZONEINFO
    links: dict[str, str] = {}

    def same(name):
        return os.path.realpath(zoneinfo / links.get(name, name))

    counted: dict[str, dict[str, int]] = {}
    try:
        for line in Path(places).read_text(encoding='utf-8').splitlines():
            fields = line.split('\t')
            if len(fields) == 5 and not line.startswith('#'):
                towns = counted.setdefault(fields[4], {})
                towns[fields[3]] = towns.get(fields[3], 0) + 1
    except (OSError, ValueError):
        pass
    try:
        for line in (zoneinfo / 'zone.tab').read_text(encoding='utf-8').splitlines():
            fields = line.split('\t')
            if len(fields) >= 3 and not line.startswith('#'):
                counted.setdefault(fields[2], {fields[0]: 1})
    except (OSError, ValueError):
        pass
    if zone not in counted:
        # Debian keeps the files of the older names in a package of their own. tzdata's list has them all.
        try:
            for line in (zoneinfo / 'tzdata.zi').read_text(encoding='utf-8').splitlines():
                fields = line.split()
                if len(fields) == 3 and fields[0] == 'L':
                    links[fields[2]] = fields[1]
        except (OSError, ValueError):
            pass
        target = same(zone)
        zone = next((name for name in counted if same(name) == target), zone)
    towns = counted.get(zone)
    # Two countries share a few zones. The one with more towns there is the likelier.
    return max(sorted(towns), key=towns.get) if towns else None


def read_locale_file(root: Path = Path('/')) -> dict[str, str]:
    """The system's locale variables as configured, whoever wrote them."""
    for name in LOCALE_FILES:
        try:
            lines = (Path(root) / name).read_text(encoding='utf-8').splitlines()
        except (OSError, ValueError):
            continue
        found = {}
        for line in lines:
            key, mark, value = line.strip().partition('=')
            if mark and re.fullmatch(r'[A-Z_]+', key):
                found[key] = value.strip().strip('"\'')
        return found
    return {}


def in_effect(root: Path = Path('/'), rows: dict | None = None) -> list[str]:
    """The countries whose formats the system has now, the likeliest first.

    Several can share one set, as a territory does with its country, and none
    may match what someone chose by hand. The likeliest is the one the money
    is named after: the United States for en_US.
    """
    configured = read_locale_file(root)
    language = configured.get('LANG') or LANGUAGE
    return matching({name: configured.get(name) or language for name in VARIABLES}, language, rows)


def matching(now: dict[str, str], language: str = LANGUAGE, rows: dict | None = None) -> list[str]:
    """The countries that give exactly these variables, the likeliest first."""
    rows = table() if rows is None else rows
    named = re.split(r'[.@]', now.get('LC_MONETARY', ''))[0].rpartition('_')[2]
    return sorted((country for country in rows if settings(country, language, rows) == now),
                  key=lambda country: (country != named, country))


def _gen_line(locale: str, supported: str) -> str | None:
    """The line of /etc/locale.gen that makes a locale: 'en_IN UTF-8' for 'en_IN.UTF-8'."""
    for line in supported.splitlines():
        name, _, charset = line.strip().partition(' ')
        if charset == 'UTF-8' and locale in (name, f'{name}.UTF-8'):
            return f'{name} UTF-8'
    return None


def unusable(locales: list[str], root: Path = Path('/'), run=subprocess.run) -> list[str]:
    """Those of the locales that this system cannot use yet."""
    listed = run(_inside(root, ['locale', '-a']), capture_output=True, text=True, check=False)
    usable = {name.lower() for name in listed.stdout.split()}
    return [name for name in locales if name.replace('UTF-8', 'utf8').lower() not in usable]


def _inside(root: Path, command: list[str]) -> list[str]:
    env = ['/usr/bin/env', '-i', 'PATH=/usr/sbin:/usr/bin:/sbin:/bin', 'LC_ALL=C.UTF-8']
    return (env if Path(root) == Path('/') else ['/usr/sbin/chroot', str(root), *env]) + command


def make(country: str, root: Path = Path('/'), run=subprocess.run, rows: dict | None = None) -> dict[str, str]:
    """Make the system at `root` able to use a country's formats. Returns what the variables would be.

    Raises LookupError for a country the table does not have and FormatsError
    when a locale could not be made. The formats in effect are not touched.
    """
    root = Path(root)
    language = read_locale_file(root).get('LANG') or LANGUAGE
    wanted = settings(country, language, rows)
    if wanted is None:
        raise LookupError(country)
    needed = sorted(set(wanted.values()) - {language, 'C', 'C.UTF-8', 'POSIX'})
    try:
        supported = (root / SUPPORTED).read_text(encoding='utf-8')
        with open(root / LOCALE_GEN, 'r+', encoding='utf-8') as file:
            fcntl.flock(file, fcntl.LOCK_EX)            # one run at a time makes locales
            if missing := unusable(needed, root, run):
                lines = file.read().splitlines()
                for name in missing:
                    line = _gen_line(name, supported)
                    if line is None:
                        raise FormatsError(f'This system has no data for {name}. The formats were not changed.')
                    if line in lines:
                        continue
                    commented = [index for index, text in enumerate(lines) if text.lstrip('# ').strip() == line]
                    if commented:
                        lines[commented[0]] = line
                    else:
                        lines.append(line)
                file.seek(0)
                file.truncate()
                file.write('\n'.join(lines) + '\n')
                file.flush()
                os.fsync(file.fileno())
                made = run(_inside(root, ['locale-gen', '--keep-existing']), capture_output=True, text=True, check=False)
                if still := unusable(missing, root, run):
                    raise FormatsError(f"Could not make {', '.join(still)}. The formats were not changed.\n"
                                       + (made.stderr or made.stdout).strip())
    except OSError as error:
        raise FormatsError(f'{error.filename or LOCALE_GEN}: {error.strerror}. Changing the formats needs an '
                           'administrator and the locales package. They were not changed.') from None
    return wanted


def apply(country: str, root: Path = Path('/'), run=subprocess.run, rows: dict | None = None) -> dict[str, str]:
    """Give the system at `root` a country's formats. Returns what the variables are now.

    Raises LookupError for a country the table does not have and FormatsError
    when the system could not be changed. Either way the formats in effect
    are the ones from before.
    """
    root = Path(root)
    wanted = make(country, root, run, rows)
    if {name: read_locale_file(root).get(name) for name in VARIABLES} != wanted:
        written = run(_inside(root, ['update-locale', *(f'{name}={wanted[name]}' for name in VARIABLES)]),
                      capture_output=True, text=True, check=False)
        if written.returncode:
            raise FormatsError('The formats were not changed.\n' + (written.stderr or written.stdout).strip())
    return wanted


def main(arguments: list[str] | None = None) -> int:
    given = sys.argv[1:] if arguments is None else list(arguments)
    if given[:1] == ['make']:
        # Run as root for anyone at the computer, so only the one form is taken.
        if len(given) != 3 or given[1] != '--country' or not _COUNTRY.fullmatch(given[2]):
            print('region-formats: make takes --country and a two-letter code, and nothing else', file=sys.stderr)
            return MISUSED
        try:
            make(given[2])
        except LookupError:
            print(f'region-formats: no formats are known for {given[2]}. Nothing was changed.', file=sys.stderr)
            return UNKNOWN
        except (FormatsError, OSError) as failure:
            print(f'region-formats: {failure}', file=sys.stderr)
            return FAILED
        return DONE
    parser = argparse.ArgumentParser(prog='region-formats', description=__doc__.split('\n\n')[0])
    parser.add_argument('action', choices=('apply', 'show'))
    place = parser.add_mutually_exclusive_group()
    place.add_argument('--zone', help='a time zone by its tzdata name, such as Europe/Berlin')
    place.add_argument('--country', help='a country by its two-letter code, such as DE')
    parser.add_argument('--root', default='/', type=Path, help='a system mounted elsewhere')
    try:
        options = parser.parse_args(arguments)
    except SystemExit as stopped:
        return MISUSED if stopped.code else DONE
    root = options.root
    try:
        rows = table()
    except OSError as error:
        print(f'region-formats: {error.filename}: {error.strerror}. Nothing was changed.', file=sys.stderr)
        return FAILED
    if options.action == 'show' and not (options.zone or options.country):
        configured = read_locale_file(root)
        language = configured.get('LANG') or LANGUAGE
        countries = in_effect(root, rows)
        try:
            here = country_of_zone(os.readlink(root / 'etc/localtime').rpartition('zoneinfo/')[2], root=root)
        except OSError:
            here = None
        print(f"COUNTRY={here if here in countries else countries[0] if countries else ''}")
        print(f'LANG={language}')
        for name in VARIABLES:
            print(f'{name}={configured.get(name) or language}')
        return DONE
    if options.action == 'apply' and not (options.zone or options.country):
        print('region-formats: say which place with --zone or --country', file=sys.stderr)
        return MISUSED
    country = options.country.upper() if options.country else country_of_zone(options.zone, root=root)
    language = read_locale_file(root).get('LANG') or LANGUAGE
    wanted = settings(country, language, rows) if country and _COUNTRY.fullmatch(country) else None
    if wanted is None:
        print(f'region-formats: no formats are known for {options.zone or options.country}. Nothing was changed.',
              file=sys.stderr)
        return UNKNOWN
    if options.action == 'apply':
        try:
            wanted = apply(country, root, rows=rows)
        except FormatsError as failure:
            print(f'region-formats: {failure}', file=sys.stderr)
            return FAILED
    print(f'COUNTRY={country}')
    print(f'LANG={language}')
    for name in VARIABLES:
        print(f'{name}={wanted[name]}')
    return DONE


if __name__ == '__main__':
    sys.exit(main())
