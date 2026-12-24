#!/usr/bin/python3 -B
# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the words the installer shows.

The installer is for people who have never heard of a partition. This rejects
storage and startup jargon in the English copy, a key the code asks for that
has no words, words no code asks for, words about the USB drive that have no
second entry for a disc, and a translation whose blanks differ from the
English ones. Run by installer/app/unit-test.
"""
import re
import sys
from pathlib import Path

APP = Path(__file__).resolve().parent
# Whole words, any case. People see drives, files, starting up and restarting.
JARGON = (
    'partition', 'partitions', 'partitioned', 'partitioning', 'mount', 'mounts', 'mounted', 'mounting', 'unmount',
    'filesystem', 'filesystems', 'file system', 'file systems', 'bootloader', 'boot loader', 'boot', 'reboot',
    'root', 'swap', 'EFI', 'UEFI', 'ESP', 'BIOS', 'GRUB', 'kernel', 'Btrfs', 'subvolume', 'subvolumes',
    'initramfs', 'Calamares', 'sudo', 'terminal', 'command line', 'disk', 'disks', 'volume', 'volumes',
)
ENTRY = re.compile(r'"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')
# Keys the code builds from a name it holds: a page, a stop, a step or a stage.
BUILT = re.compile(r'welcome\.step[1-3]\.(title|detail)|installing\.(prepare|copy|settings|startup|finish)'
                   r'|language\.(name|locale)')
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
    english, problems = table(APP / 'English.lproj/Localizable.strings')
    for key, value in english.items():
        for word in JARGON:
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
        if 'USB' in value and not key.endswith(DISC) and key + DISC not in english \
                and not key.startswith('stop.usb.') and key != 'drive.usb':
            problems.append(f'"{key}" names the USB drive. Add "{key}{DISC}", or say it another way.')

    literals = set()
    for source in sorted([*APP.glob('*.m'), *APP.glob('*.inc'), *APP.glob('*.h')]):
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
        if key.endswith(DISC):
            base = english.get(key[:-len(DISC)])
            if base is None:
                problems.append(f'"{key}" stands in for a key that is not there')
            elif blanks(base) != blanks(english[key]):
                problems.append(f'"{key}" must keep the blanks {blanks(base)} in order')
            elif 'USB' in english[key] or 'USB' not in base:
                problems.append(f'"{key}" is for a disc, in place of words about a USB drive')
            continue
        named = key in literals or BUILT.fullmatch(key) or any(
            key.endswith(suffix) and key[:-len(suffix)] in literals for suffix in SUFFIXES)
        if not named:
            problems.append(f'Nothing asks for "{key}". Remove it, or use it.')

    for folder in sorted(APP.glob('*.lproj')):
        if folder.name == 'English.lproj':
            continue
        other, found = table(folder / 'Localizable.strings')
        problems += found
        for key, value in other.items():
            if key not in english:
                problems.append(f'{folder.name}: "{key}" is not in the English copy')
            elif blanks(value) != blanks(english[key]):
                problems.append(f'{folder.name}: "{key}" must keep the blanks {blanks(english[key])} in order')
        for key in ('language.name', 'language.locale'):
            if key not in other:
                problems.append(f'{folder.name}: "{key}" is missing, so the language is never offered')

    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        sys.exit(1)
    print(f'Installer copy passed ({len(english)} entries)')


main()
