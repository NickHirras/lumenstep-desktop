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
/etc/locale.gen, has localedef make the ones that are missing from the data
the `locales` package installed, the way Debian's locale-gen does, and has
update-locale write the file. Nothing is written before every locale it needs
can be used, and running it again with the same place changes nothing. It
takes effect at the next sign-in. --root names a system mounted elsewhere,
entered with chroot.

The list, the archive of locales and the locale file are each whole at every
moment: the next one is written beside it and put in its place in one step,
so a run that is stopped anywhere leaves the old one (`_replace`,
`_add_to_archive`, `_write`). Run as a program, it first puts back what its
caller could have set to stop it half-way (`_steady`).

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
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import re
import resource
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
TABLE = HERE / 'formats.tsv'
PLACES = HERE / 'places.tsv'
ZONEINFO = 'usr/share/zoneinfo'
SUPPORTED = 'usr/share/i18n/SUPPORTED'
LOCALE_GEN = 'etc/locale.gen'
ARCHIVE = 'usr/lib/locale/locale-archive'
SOURCES = 'usr/share/i18n/locales'
OWN_SOURCES = 'usr/local/share/i18n'
# Only root can open it, so no other account can make a run wait.
LOCK = 'run/lumenstep-formats.lock'
# How long a run waits for another one, and for each tool. A locale takes a few seconds to make.
LOCK_SECONDS = 60
TOOL_SECONDS = 60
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
            return _variables(Path(root) / name)
        except (OSError, ValueError):
            continue
    return {}


def _variables(path: Path) -> dict[str, str]:
    found = {}
    for line in path.read_text(encoding='utf-8').splitlines():
        key, mark, value = line.strip().partition('=')
        if mark and re.fullmatch(r'[A-Z_]+', key):
            found[key] = value.strip().strip('"\'')
    return found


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
    usable = {name.lower() for name in _tool(run, root, ['locale', '-a']).stdout.split()}
    return [name for name in locales if name.replace('UTF-8', 'utf8').lower() not in usable]


def _inside(root: Path, command: list[str], also: tuple[str, ...] = ()) -> list[str]:
    env = ['/usr/bin/env', '-i', 'PATH=/usr/sbin:/usr/bin:/sbin:/bin', *also, 'LC_ALL=C.UTF-8']
    return (env if Path(root) == Path('/') else ['/usr/sbin/chroot', str(root), *env]) + command


def _tool(run, root: Path, command: list[str], also: tuple[str, ...] = ()):
    """One of the system's tools, with nothing of the caller's and a limit on its time.

    Its input is a pipe that is closed at once. A system the installer has
    just copied may have no /dev/null yet.
    """
    return run(_inside(root, command, also), input='', capture_output=True, text=True, check=False,
               timeout=TOOL_SECONDS)


def _steady() -> None:
    """Put back what a caller can set to stop a run half-way.

    `make` is root's for anyone at the computer, and a program keeps the
    limits, timers, signal settings, files and terminal of whoever started
    it. A limit on the size of a file or on processor time, an alarm, a key
    on the terminal or a hangup would end a run, or one of its tools, between
    two steps. None of them can after this, and the tools started from here
    inherit it. Nothing here fails a run: a limit this account may not lift
    stays, and the files are still replaced whole (`_replace`).
    """
    for number in range(3):                     # a closed one would be given to the next file opened
        try:
            os.fstat(number)
        except OSError:
            try:
                os.open(os.devnull, os.O_RDWR)
            except OSError:
                os.open('/', os.O_RDONLY)       # no devices here: anything that keeps the number taken
    os.umask(0o022)
    unlimited = resource.RLIM_INFINITY

    def below(value, least):
        return value != unlimited and (least == unlimited or value < least)

    for name, least in (('RLIMIT_FSIZE', unlimited), ('RLIMIT_CPU', unlimited), ('RLIMIT_AS', unlimited),
                        ('RLIMIT_DATA', unlimited), ('RLIMIT_NPROC', unlimited), ('RLIMIT_STACK', 8 << 20),
                        ('RLIMIT_NOFILE', 1024)):
        which = getattr(resource, name)
        try:
            soft, hard = resource.getrlimit(which)
            if below(soft, least):
                try:
                    resource.setrlimit(which, (least, least if below(hard, least) else hard))
                except (ValueError, OSError):
                    resource.setrlimit(which, (hard, hard))
        except (ValueError, OSError):
            pass
    try:
        resource.setrlimit(resource.RLIMIT_CORE, (0, resource.getrlimit(resource.RLIMIT_CORE)[1]))
    except (ValueError, OSError):
        pass
    for timer in (signal.ITIMER_REAL, signal.ITIMER_VIRTUAL, signal.ITIMER_PROF):
        signal.setitimer(timer, 0)
    # What a terminal, a hangup, a closed pipe, a timer or a limit sends. An administrator can still end a run.
    for name in ('SIGINT', 'SIGQUIT', 'SIGHUP', 'SIGTSTP', 'SIGTTIN', 'SIGTTOU', 'SIGPIPE', 'SIGALRM', 'SIGVTALRM',
                 'SIGPROF', 'SIGUSR1', 'SIGUSR2', 'SIGXCPU', 'SIGXFSZ', 'SIGIO'):
        signal.signal(getattr(signal, name), signal.SIG_IGN)
    signal.signal(signal.SIGCHLD, signal.SIG_DFL)           # ignored, how a tool ended would be lost
    signal.pthread_sigmask(signal.SIG_SETMASK, ())


def _wait(take) -> None:
    """Take a lock, waiting a bounded while for whoever has it."""
    deadline = time.monotonic() + LOCK_SECONDS
    while True:
        try:
            return take()
        except (BlockingIOError, PermissionError):
            if time.monotonic() >= deadline:
                raise FormatsError('Another change of the formats did not finish. They were not changed.') from None
            time.sleep(0.2)


@contextmanager
def _one_run(root: Path):
    """One run at a time changes a system's locales.

    The lock is a file only root can open. On one that anyone can read, such
    as /etc/locale.gen, any account could hold a lock and keep every run
    waiting.
    """
    path = root / LOCK
    path.parent.mkdir(parents=True, exist_ok=True)
    held = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        found = os.fstat(held)
        if not stat.S_ISREG(found.st_mode) or found.st_uid != os.geteuid() or found.st_mode & 0o077:
            raise FormatsError(f'{path} is not this program’s own. The formats were not changed.')
        _wait(lambda: fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB))
        # What a run that was stopped left beside the files it meant to replace.
        for name in (LOCALE_GEN, LOCALE_FILES[0]):
            _beside(root / name)
        for left in (root / ARCHIVE).parent.glob('.lumenstep-*'):
            shutil.rmtree(left, ignore_errors=True)
        yield
    finally:
        os.close(held)


def _beside(path: Path) -> Path:
    """Where a file's next contents are written: in its folder, so putting them in place is one step."""
    beside = path.with_name(f'.{path.name}.lumenstep')
    beside.unlink(missing_ok=True)
    return beside


def _put(beside: Path, path: Path, like: os.stat_result | None) -> None:
    """Put a finished file in another's place, with that one's owner and mode, and have it on the drive."""
    held = os.open(beside, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        if like and (like.st_uid, like.st_gid) != (os.fstat(held).st_uid, os.fstat(held).st_gid):
            os.fchown(held, like.st_uid, like.st_gid)
        os.fchmod(held, stat.S_IMODE(like.st_mode) if like else 0o644)
        os.fsync(held)
    finally:
        os.close(held)
    os.replace(beside, path)
    folder = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        os.fsync(folder)
    finally:
        os.close(folder)


def _replace(path: Path, data: bytes) -> None:
    """Give a file new contents in one step, so it is whole at every moment.

    Written where it lies, a file is empty or cut short for as long as the
    writing takes, and stays so when the run is stopped or the drive is full.
    """
    like = os.stat(path)
    beside = _beside(path)
    try:
        held = os.open(beside, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
        with os.fdopen(held, 'wb') as file:
            file.write(data)
        _put(beside, path, like)
    except BaseException:
        beside.unlink(missing_ok=True)
        raise


def _turn_on(root: Path, locales: list[str], supported: str) -> list[str]:
    """Turn these locales on in /etc/locale.gen, so a later locale-gen keeps them. Returns their lines."""
    path = root / LOCALE_GEN
    text = path.read_text(encoding='utf-8')
    lines = text.splitlines()
    wanted = []
    for name in locales:
        line = _gen_line(name, supported)
        if line is None:
            raise FormatsError(f'This system has no data for {name}. The formats were not changed.')
        wanted.append(line)
        if line in lines:
            continue
        commented = [index for index, text_ in enumerate(lines) if text_.lstrip('# ').strip() == line]
        if commented:
            lines[commented[0]] = line
        else:
            lines.append(line)
    changed = '\n'.join(lines) + '\n'
    if changed != text:
        _replace(path, changed.encode('utf-8'))
    return wanted


@contextmanager
def _archive_held(archive: Path):
    """The archive of locales, locked the way localedef locks it. Gives the open file, or None for no archive yet."""
    try:
        held = os.open(archive, os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC)
    except FileNotFoundError:
        yield None
        return
    try:
        _wait(lambda: fcntl.lockf(held, fcntl.LOCK_EX | fcntl.LOCK_NB))
        yield held
    finally:
        os.close(held)


def _add_to_archive(root: Path, lines: list[str], run) -> str:
    """Make the locales of these lines of /etc/locale.gen. Returns what the tool said.

    This is the loop of Debian's locale-gen, on a copy of the archive that
    takes the archive's place only when it is whole. localedef changes the
    archive where it lies, first the data and then three tables, and one that
    is stopped between them leaves an archive nobody should read: every
    account's language is in that one file. Programs that are running keep
    the archive they opened.
    """
    archive = root / ARCHIVE
    folder = archive.parent
    folder.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix='.lumenstep-', dir=folder))
    prefix = f'--prefix=/{work.relative_to(root)}'
    copy = work / ARCHIVE
    own = root / OWN_SOURCES / 'locales'
    also = (f'I18NPATH=/{OWN_SOURCES}/',) if own.is_dir() else ()
    said = []

    def listed() -> set[str]:
        if not copy.is_file():
            return set()
        found = _tool(run, root, ['localedef', '--list-archive', prefix])
        if found.returncode:
            raise FormatsError('The locales of this system could not be read. The formats were not changed.\n'
                               + (found.stderr or found.stdout).strip())
        return set(found.stdout.split())

    try:
        copy.parent.mkdir(parents=True)
        with _archive_held(archive) as held:
            like = None
            if held is not None:
                like = os.fstat(held)
                # Closing any other opening of the archive would let go of the lock, so the copy is read from this one.
                with open(held, 'rb', closefd=False) as source, open(copy, 'wb') as target:
                    shutil.copyfileobj(source, target, 1 << 20)
            before = listed()
            for line in lines:
                name, charset = line.split()
                plain = re.sub(r'\.[^@]*', '', name)                    # de_DE.UTF-8@euro is made from de_DE@euro
                if (own / name).exists():
                    source = f'/{OWN_SOURCES}/locales/{name}'
                elif (root / SOURCES / name).exists():
                    source = name
                else:
                    source = f'/{OWN_SOURCES}/locales/{plain}' if (own / plain).exists() else plain
                made = _tool(run, root, ['localedef', prefix, '-i', source, '-c', '-f', charset,
                                         '-A', '/usr/share/locale/locale.alias', name], also)
                said.append((made.stderr or made.stdout).strip())
            after = listed()
            # Everything that could be used before still can. Otherwise the archive stays as it is.
            if after > before:
                _put(copy, archive, like)
            elif not after >= before:
                raise FormatsError('Making the locales lost some this system had, so they were left as they were. '
                                   'The formats were not changed.')
    finally:
        shutil.rmtree(work, ignore_errors=True)
    return '\n'.join(filter(None, said))


def make(country: str, root: Path = Path('/'), run=subprocess.run, rows: dict | None = None) -> dict[str, str]:
    """Make the system at `root` able to use a country's formats. Returns what the variables would be.

    Raises LookupError for a country the table does not have and FormatsError
    when a locale could not be made. The formats in effect are not touched,
    and the list and the archive of locales are whole whenever it ends.
    """
    root = Path(root)
    language = read_locale_file(root).get('LANG') or LANGUAGE
    wanted = settings(country, language, rows)
    if wanted is None:
        raise LookupError(country)
    needed = sorted(set(wanted.values()) - {language, 'C', 'C.UTF-8', 'POSIX'})
    try:
        if not unusable(needed, root, run):
            return wanted
        supported = (root / SUPPORTED).read_text(encoding='utf-8')
        with _one_run(root):
            if missing := unusable(needed, root, run):          # another run may have made them meanwhile
                said = _add_to_archive(root, _turn_on(root, missing, supported), run)
                if still := unusable(missing, root, run):
                    raise FormatsError(f"Could not make {', '.join(still)}. The formats were not changed.\n{said}".rstrip())
    except subprocess.TimeoutExpired as late:
        raise FormatsError(f'{_named(late.cmd)} did not finish. The formats were not changed.') from None
    except OSError as error:
        raise FormatsError(f'{error.filename or LOCALE_GEN}: {error.strerror}. Changing the formats needs an '
                           'administrator and the locales package. They were not changed.') from None
    return wanted


def _named(command) -> str:
    """The tool of a command line made by `_inside`."""
    return command[command.index('LC_ALL=C.UTF-8') + 1] if 'LC_ALL=C.UTF-8' in command else str(command[0])


def _write(root: Path, wanted: dict[str, str], run) -> None:
    """Have update-locale write the variables, on a copy that takes the locale file's place when it is whole.

    update-locale empties the file it is given and then writes it. A file
    that is reached through a link is written where it lies, as before.
    """
    path = root / LOCALE_FILES[0]
    pairs = [f'{name}={wanted[name]}' for name in VARIABLES]
    refused = 'The formats were not changed.\n'
    if path.is_symlink():
        written = _tool(run, root, ['update-locale', *pairs])
        if written.returncode:
            raise FormatsError(refused + (written.stderr or written.stdout).strip())
        return
    beside = _beside(path)
    try:
        like = None
        if path.exists():
            like = os.stat(path)
            shutil.copyfile(path, beside)
        written = _tool(run, root, ['update-locale', f'--locale-file=/{beside.relative_to(root)}', *pairs])
        if written.returncode or {name: _variables(beside).get(name) for name in VARIABLES} != wanted:
            raise FormatsError(refused + (written.stderr or written.stdout).strip())
        _put(beside, path, like)
    finally:
        beside.unlink(missing_ok=True)


def apply(country: str, root: Path = Path('/'), run=subprocess.run, rows: dict | None = None) -> dict[str, str]:
    """Give the system at `root` a country's formats. Returns what the variables are now.

    Raises LookupError for a country the table does not have and FormatsError
    when the system could not be changed. Either way the formats in effect
    are the ones from before.
    """
    root = Path(root)
    wanted = make(country, root, run, rows)
    if {name: read_locale_file(root).get(name) for name in VARIABLES} != wanted:
        try:
            with _one_run(root):
                _write(root, wanted, run)
        except subprocess.TimeoutExpired as late:
            raise FormatsError(f'{_named(late.cmd)} did not finish. The formats were not changed.') from None
        except OSError as error:
            raise FormatsError(f'{error.filename or LOCALE_FILES[0]}: {error.strerror}. Changing the formats needs an '
                               'administrator. They were not changed.') from None
    return wanted


def main(arguments: list[str] | None = None) -> int:
    given = sys.argv[1:] if arguments is None else list(arguments)
    if given[:1] == ['make']:
        # Run as root for anyone at the computer, so only the one form is taken.
        if len(given) != 3 or given[1] != '--country' or not _COUNTRY.fullmatch(given[2]):
            print('region-formats: make takes --country and a two-letter code, and nothing else', file=sys.stderr)
            return MISUSED
        if arguments is None:
            _steady()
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
        if arguments is None:
            _steady()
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
