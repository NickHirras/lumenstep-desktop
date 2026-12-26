#!/usr/bin/python3 -B
# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the words an app shows, for an app that keeps them in a string catalog.

    kit/copy-lint.py APP [--name NAME] [--jargon WORD ...] [--built REGEX]
                         [--disc [--disc-exempt KEY ...]] [--offered KEY ...]

APP holds English.lproj/Localizable.strings and the sources that ask for its
keys. This rejects jargon in the English copy, a key the code asks for that
has no words, words no code asks for, and a translation whose blanks differ
from the English ones. The words every app avoids are below. An app adds its
own with --jargon, and names the keys it builds at run time with --built.

--disc is for an app that runs from the LumenStep USB drive: words about the
USB drive need a second entry for a disc. --offered names the keys every
translation must carry to be offered at all.
"""
import argparse
import re
import sys
from pathlib import Path

# Whole words, any case. People see drives, files, starting up and restarting.
JARGON = (
    'partition', 'partitions', 'partitioned', 'partitioning', 'mount', 'mounts', 'mounted', 'mounting', 'unmount',
    'filesystem', 'filesystems', 'file system', 'file systems', 'bootloader', 'boot loader', 'boot', 'reboot',
    'root', 'swap', 'EFI', 'UEFI', 'ESP', 'BIOS', 'GRUB', 'kernel', 'Btrfs', 'subvolume', 'subvolumes',
    'initramfs', 'Calamares', 'sudo', 'terminal', 'command line', 'disk', 'disks', 'volume', 'volumes',
    'keyring', 'keyrings',      # to a person these are their saved passwords
)
ENTRY = re.compile(r'"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')
SUFFIXES = ('.title', '.message', '.next')
# Words for a start from a disc, beside the key they stand in for.
DISC = '.disc'


def table(path):
    text = re.sub(r'/\*.*?\*/', '', path.read_text(encoding='utf-8'), flags=re.S)
    entries = ENTRY.findall(text)
    left = ENTRY.sub('', text).strip()
    problems = [f'{path}: cannot read: {left.splitlines()[0]}'] if left else []
    keys = [key for key, _ in entries]
    problems += [f'{path}: "{key}" appears twice' for key in sorted(set(keys)) if keys.count(key) > 1]
    return dict(entries), problems


def blanks(value):
    return re.findall(r'%[@dlu%]', value)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('app', type=Path)
    parser.add_argument('--name', help='what to call the copy in the result')
    parser.add_argument('--jargon', nargs='*', default=[], help='more words this app must not show')
    parser.add_argument('--built', help='a pattern for keys the code builds from a name it holds')
    parser.add_argument('--disc', action='store_true', help='words about the USB drive need an entry for a disc')
    parser.add_argument('--disc-exempt', nargs='*', default=[], help='keys, or prefixes ending in a period, that may name USB')
    parser.add_argument('--offered', nargs='*', default=[], help='keys every translation must carry')
    options = parser.parse_args()
    app = options.app.resolve()
    built = re.compile(options.built) if options.built else None

    def exempt(key):
        return any(key == entry or (entry.endswith('.') and key.startswith(entry)) for entry in options.disc_exempt)

    english, problems = table(app / 'English.lproj/Localizable.strings')
    for key, value in english.items():
        for word in (*JARGON, *options.jargon):
            if re.search(rf'(?<![A-Za-z]){re.escape(word)}(?![A-Za-z])', value, flags=re.I):
                problems.append(f'"{key}" says "{word}". Say what it means to the person reading.')
        if value != value.strip() or '  ' in value:
            problems.append(f'"{key}" has stray spaces')
        if '...' in value:
            problems.append(f'"{key}" uses three periods. Use the ellipsis character.')
        if not value:
            problems.append(f'"{key}" is empty')
        # The page that asks for one or the other names both. A drive to
        # install on may itself be connected by USB.
        if options.disc and 'USB' in value and not key.endswith(DISC) and key + DISC not in english \
                and not exempt(key):
            problems.append(f'"{key}" names the USB drive. Add "{key}{DISC}", or say it another way.')

    literals = set()
    for source in sorted([*app.glob('*.m'), *app.glob('*.inc'), *app.glob('*.h')]):
        if source.name == 'tests.m':
            continue
        literals.update(re.findall(r'@"((?:[^"\\]|\\.)*)"', source.read_text(encoding='utf-8')))
    spaces = {key.split('.')[0] for key in english}
    for literal in sorted(literals):
        if not re.fullmatch(r'[a-z]+(\.[A-Za-z0-9]+)+', literal) or literal.split('.')[0] not in spaces:
            continue
        if literal not in english and not any(key.startswith(literal + '.') for key in english):
            problems.append(f'The code asks for "{literal}", which has no words')
    for key in english:
        if options.disc and key.endswith(DISC):
            base = english.get(key[:-len(DISC)])
            if base is None:
                problems.append(f'"{key}" stands in for a key that is not there')
            elif blanks(base) != blanks(english[key]):
                problems.append(f'"{key}" must keep the blanks {blanks(base)} in order')
            elif 'USB' in english[key] or 'USB' not in base:
                problems.append(f'"{key}" is for a disc, in place of words about a USB drive')
            continue
        named = key in literals or (built and built.fullmatch(key)) or any(
            key.endswith(suffix) and key[:-len(suffix)] in literals for suffix in SUFFIXES)
        if not named:
            problems.append(f'Nothing asks for "{key}". Remove it, or use it.')

    for folder in sorted(app.glob('*.lproj')):
        if folder.name == 'English.lproj':
            continue
        other, found = table(folder / 'Localizable.strings')
        problems += found
        for key, value in other.items():
            if key not in english:
                problems.append(f'{folder.name}: "{key}" is not in the English copy')
            elif blanks(value) != blanks(english[key]):
                problems.append(f'{folder.name}: "{key}" must keep the blanks {blanks(english[key])} in order')
        for key in options.offered:
            if key not in other:
                problems.append(f'{folder.name}: "{key}" is missing, so the language is never offered')

    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        sys.exit(1)
    print(f'{options.name or app.parent.name.capitalize()} copy passed ({len(english)} entries)')


main()
