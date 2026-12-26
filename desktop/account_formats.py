# SPDX-License-Identifier: GPL-2.0-or-later
"""The formats a person chose for their own account, under Formats in System Settings.

One decision, the country, and no password: the choice is the account's, not
the computer's. Until someone makes it, the account has the formats the
installer gave the computer (region_formats.py). The language is never changed.

The choice is one small file in the account's settings folder,
`lumenstep-formats.conf`: COUNTRY and the locale name of each LC_ variable,
from the same table the installer reads (formats.tsv). Three things follow it:

- The panel, the clock, widgets and LumenStep's apps read the file
  (clock_format.py, kit/LumenFormats.h) and change as soon as it is written.
- Apps written for other desktops read the LC_ variables when they start.
  `export` puts the names into this session's environment, so they are right
  the next time such an app is opened, and `enter_session` does it at sign-in.
- Those apps need the C library's own data for each name. `prepare` has the
  computer make it: polkit lets a person at the computer run
  `region-formats make --country XX` without a password
  (org.lumenstep.formats.policy), which adds locales and changes nothing
  else. A name the computer still cannot use is not exported, so no app is
  started with a locale that fails. Such apps then keep the formats they had.

A Preview session writes nothing to a home folder. Its choice is a file that
goes with the session, named to everything the session starts in
LUMEN_FORMATS_FILE, so its apps follow it the same way.

Tests name stand-ins: LUMEN_FORMATS_FILE for the account's file,
LUMEN_FORMATS_HELPER for the program run in place of pkexec and the helper,
and LUMEN_FORMATS_LOCALES for a file that lists the locales the computer can
use, in place of asking `locale -a`.
"""
from __future__ import annotations

from functools import lru_cache
import os
from pathlib import Path
import subprocess
import threading

import clock_format
import region_formats

VARIABLES = region_formats.VARIABLES
HELPER = ('/usr/bin/pkexec', '/usr/lib/lumenstep/desktop/region_formats.py')
# Making a locale takes a few seconds each, and a country needs four at most. The helper gives up by
# itself well before this (region_formats.LOCK_SECONDS and TOOL_SECONDS).
HELPER_SECONDS = 180
_NO_DATA_NEEDED = {'C', 'C.UTF-8', 'POSIX'}


def language() -> str:
    """The language of the session. Formats never change it."""
    return os.environ.get('LANG') or region_formats.read_locale_file().get('LANG') or region_formats.LANGUAGE


def names() -> dict[str, str]:
    """The locale each variable has for this account now."""
    return {name: clock_format.locale_name(name) or language() for name in VARIABLES}


@lru_cache(maxsize=1)
def _rows() -> dict:
    """The installer's table. It is part of the desktop and does not change under a running session."""
    return region_formats.table()


@lru_cache(maxsize=8)
def _owner(now: tuple, speaks: str, zone: str) -> str:
    found = region_formats.matching(dict(now), speaks, _rows())
    here = region_formats.country_of_zone(zone) if zone else None
    return here if here in found else found[0] if found else ''


def country(zone: str = '') -> str:
    """The country whose formats the account has: 'GB'. '' when they are no country's.

    It is the one chosen. Before any choice it is the country the computer's
    formats belong to, and of several that share them, the one the time zone is in.
    """
    chosen = clock_format.account_formats().get('COUNTRY', '')
    if chosen in _rows():
        return chosen
    return _owner(tuple(sorted(names().items())), language(), zone or '')


def choose(code: str) -> dict[str, str]:
    """Make a country's formats the account's. Returns the locale of each variable.

    Raises LookupError for a country the table does not have.
    """
    wanted = region_formats.settings(code, language(), _rows()) if isinstance(code, str) else None
    if wanted is None:
        raise LookupError(code)
    clock_format.write_account_formats({'COUNTRY': code, **wanted})
    return wanted


def unusable(locales) -> list[str]:
    """Those of the locales the C library has no data for on this computer."""
    locales = sorted(set(locales) - _NO_DATA_NEEDED)
    listed = os.environ.get('LUMEN_FORMATS_LOCALES', '')
    if not listed:
        try:
            return region_formats.unusable(locales)
        except (OSError, subprocess.SubprocessError):
            return locales
    try:
        usable = {name.replace('UTF-8', 'utf8').lower() for name in Path(listed).read_text(encoding='utf-8').split()}
    except (OSError, ValueError):
        usable = set()
    return [name for name in locales if name.replace('UTF-8', 'utf8').lower() not in usable]


def prepare(code: str, *, installed: bool = False, popen=subprocess.Popen) -> bool:
    """Have the computer make what a country's formats need. True when every app can use them.

    May take a while, so call it off the main loop, and always comes back:
    after HELPER_SECONDS the answer is that the computer could not. Nothing
    is asked of the computer when it already has the data, or outside an
    installed session.
    """
    wanted = region_formats.settings(code, language(), _rows())
    if wanted is None:
        return False
    needed = set(wanted.values())
    if not unusable(needed):
        return True
    stand_in = os.environ.get('LUMEN_FORMATS_HELPER', '')
    program = [stand_in] if stand_in else list(HELPER) if installed else None
    if program is None:
        return False
    try:
        helper = popen([*program, 'make', '--country', code], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        return False
    try:
        helper.wait(HELPER_SECONDS)
    except subprocess.TimeoutExpired:
        # The helper is root's by then, so this account cannot end it and must not wait for it. It is
        # asked to stop, left to end in its own time, and the answer is that the computer could not.
        try:
            helper.kill()
        except OSError:
            pass
        threading.Thread(target=helper.wait, daemon=True).start()
        return False
    return not unusable(needed)


def export(wanted: dict[str, str], *, installed: bool = False, environ=None, run=subprocess.run) -> list[str]:
    """Give the apps this session opens from now on the names they can use.

    Returns the variables that were left as they were because the computer
    has no data for their locale.
    """
    environ = os.environ if environ is None else environ
    missing = set(unusable(wanted.values()))
    kept, changed = [], []
    for name in VARIABLES:
        value = wanted.get(name)
        if not value:
            continue
        if value in missing:
            kept.append(name)
        elif environ.get(name) != value:
            environ[name] = value
            changed.append(f'{name}={value}')
    # Apps the session bus or systemd starts take their environment from there.
    if changed and installed and environ.get('DBUS_SESSION_BUS_ADDRESS'):
        try:
            run(['dbus-update-activation-environment', '--systemd', *changed], stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=False)
        except (OSError, subprocess.SubprocessError):
            pass
    return kept


def enter_session(*, personal: bool = True, installed: bool = False, runtime: Path | None = None) -> list[str]:
    """At the start of a session: the account's choice, for every app it will open."""
    if not personal and runtime is not None and not os.environ.get('LUMEN_FORMATS_FILE'):
        os.environ['LUMEN_FORMATS_FILE'] = str(Path(runtime) / clock_format.ACCOUNT_FILE)
    chosen = clock_format.account_formats()
    wanted = {name: chosen[name] for name in VARIABLES if chosen.get(name)}
    return export(wanted, installed=installed) if wanted else []
