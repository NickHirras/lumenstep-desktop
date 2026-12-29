# SPDX-License-Identifier: GPL-2.0-or-later
"""Install desktop metadata and a private executable into each app's own package."""
from pathlib import Path
import sys
from app_icons import install_icons

# Package, title, category, search keywords, accepted MIME types / URI schemes.
APPS = {
    'files': (
        'Files',
        'System;FileTools;FileManager',
        'folders;documents;directory;archives;zip;tar;7z;compress;extract;ISO;disk image;burn;USB drive;DVD;file history;time machine;earlier versions;backups;restore',
        'inode/directory;application/zip;application/x-tar;application/gzip;'
        'application/x-compressed-tar;application/x-bzip2;application/x-bzip-compressed-tar;'
        'application/x-xz;application/x-xz-compressed-tar;application/zstd;'
        'application/x-zstd-compressed-tar;application/x-7z-compressed;'
        'application/vnd.rar;application/x-rar;application/x-cpio;'
        'application/vnd.efi.iso;application/x-cd-image;application/vnd.efi.img;application/x-raw-disk-image',
    ),
    'calendar': ('Calendar', 'Office;Calendar', 'agenda;events;ics', 'text/calendar'),
    'contacts': ('Contacts', 'Office;ContactManagement', 'address book;vcard;vcf', 'text/vcard;text/x-vcard'),
    'mail': ('Mail', 'Network;Email', 'email;inbox;mailto', 'x-scheme-handler/mailto'),
    'store': (
        'Store', 'Settings;PackageManager', 'software;apps;packages;deb;snap;flatpak;flathub',
        'application/vnd.debian.binary-package;application/vnd.flatpak;application/vnd.flatpak.ref;'
        'application/vnd.flatpak.repo',
    ),
    'editor': ('Editor', 'Utility;TextEditor', 'text;code;markdown;notes;notepad', 'text/plain;text/markdown;text/x-markdown'),
    'controls': ('Controls', 'Development', 'gallery;widgets', ''),
    'preview': ('Preview', 'Graphics;Viewer', 'images;photos;PDF', 'application/pdf;image/jpeg;image/png;image/tiff;image/webp'),
    'reader': ('Reader', 'Network;News', 'RSS;feeds;OPML', 'text/x-opml;text/x-opml+xml'),
    'recorder': ('Recorder', 'AudioVideo;Audio;Recorder;Utility', 'voice;memos;audio;transcript;meeting;whisper;microphone;notes', ''),
    'music': (
        'Listen', 'AudioVideo;Audio;Player', 'music;podcasts;radio;songs;player;audiobooks;m4b;mp3;audio',
        'audio/x-wav;audio/wav;audio/vnd.wave;audio/flac;audio/ogg;audio/x-opus+ogg;audio/x-aiff;'
        'audio/basic;audio/mp4;audio/mpeg;audio/x-m4b;audio/x-mpegurl;audio/x-scpls',
    ),
    'tv': (
        'Watch', 'AudioVideo;Video;TV;Player',
        'video;movies;player;mp4;mkv;IPTV;television;channels;live;M3U;M3U8;XMLTV;EPG;DVR;streams',
        'video/mp4;video/x-matroska;video/webm;video/quicktime;video/vnd.avi;video/x-msvideo;'
        'video/ogg;video/mpeg;video/x-ms-wmv;video/x-flv;video/3gpp;video/3gpp2;'
        'application/vnd.apple.mpegurl;application/x-mpegurl;video/mp2t',
    ),
    'camera': ('Camera', 'Graphics;Photography', 'photos;import', ''),
    'fonts': ('Fonts', 'Utility', 'typefaces', 'font/ttf;font/otf'),
    'activity': ('Activity Monitor', 'System;Monitor', 'processes;CPU', ''),
    'calculator': ('Calculator', 'Utility;Calculator', 'math', ''),
    'notes': ('Notes', 'Office', 'notebook;handwriting;pen;stylus;ink;sketch;drawing;canvas', ''),
    'installer': ('Install LumenStep', 'System', 'install;setup;drive', ''),
    'virtual-machines': ('Virtual Machines', 'System;Emulator', 'VM;QEMU;KVM;ISO;disk image;virtualization',
                         'application/x-cd-image;application/x-iso9660-image;application/x-qemu-disk;application/x-raw-disk-image'),
    'restore': ('Restore LumenStep', 'System;Settings', 'restore;snapshot;saved copy;go back;undo update;recover;rollback;time machine;system copies;backups', ''),
    'welcome': ('Welcome', 'System;Settings', 'get started;first sign-in;set up;picture;accounts;assistant', ''),
    'dictionary': ('Dictionary', 'Office;Dictionary', 'words;definitions', ''),
    'chess': ('Chess', 'Game;BoardGame', 'board game', ''),
    'terminal': ('Terminal', 'System;TerminalEmulator', 'shell;command line', ''),
    'projectcenter': ('ProjectCenter', 'Development;IDE', 'code;projects', ''),
    'interface-builder': ('Interface Builder', 'Development;GUIDesigner', 'interface builder;gorm;ui;layout', ''),
}

WM_CLASSES = {
    'files': 'LumenFiles',
    'calendar': 'LumenCalendar',
    'contacts': 'LumenContacts',
    'mail': 'LumenMail',
    'store': 'LumenStore',
    'editor': 'LumenEditor',
    'controls': 'Gallery',
    'preview': 'LumenPreview',
    'reader': 'LumenReader',
    'recorder': 'LumenRecorder',
    'music': 'LumenListen',
    'tv': 'LumenWatch',
    'camera': 'LumenCamera',
    'fonts': 'LumenFonts',
    'activity': 'LumenActivity',
    'calculator': 'LumenCalculator',
    'notes': 'LumenNotes',
    'installer': 'LumenInstaller',
    'virtual-machines': 'LumenVirtualMachines',
    'restore': 'LumenRestore',
    'welcome': 'LumenWelcome',
    'dictionary': 'LumenDictionary',
    'chess': 'LumenChess',
    'terminal': 'LumenTerminal',
    'projectcenter': 'ProjectCenter',
    'interface-builder': 'InterfaceBuilder',
}

EXEC_FIELD_CODES = {
    'mail': ' %u',
    'files': ' %U',
    'editor': ' %F',
    'preview': ' %F',
    'music': ' %F',
    'tv': ' %U',
    'reader': ' %F',
    'calendar': ' %F',
    'contacts': ' %F',
    'store': ' %f',
    'fonts': ' %f',
}


def install(package, dest):
    title, categories, keywords, types = APPS[package]
    root = '/usr/lib/lumenstep'
    work = root + '/work'
    command = f'{work}/{package}/start-installed'
    if package == 'controls':
        command = (f'{work}/build/Gallery.app/Gallery '
                   '-GSSuppressAppIcon YES -NSInterfaceStyleDefault NSWindows95InterfaceStyle')
    if package in ('preview', 'fonts', 'activity', 'terminal', 'editor', 'store', 'controls'):
        command += ' -GSBackend "$backend"'
    executable = f'{root}/launch/{package}'
    script = dest / executable.lstrip('/')
    script.parent.mkdir(parents=True, exist_ok=True)
    resolve = ''
    if types and package != 'virtual-machines':  # its launcher also handles --show ID
        # Resolve relative paths against the caller's directory before cd "$HOME",
        # while preserving option flags, "--", and URI scheme arguments verbatim.
        resolve = '''_literal=0
for _arg do
    shift
    if [ "$_literal" -eq 0 ]; then
        case "$_arg" in
            --) _literal=1; set -- "$@" "$_arg"; continue ;;
            -*) set -- "$@" "$_arg"; continue ;;
        esac
    fi
    case "$_arg" in
        /*|[A-Za-z][A-Za-z0-9+.-]*:*) set -- "$@" "$_arg" ;;
        *) set -- "$@" "$PWD/$_arg" ;;
    esac
done
'''
    script.write_text(f'''#!/bin/sh
set -eu
# Outside Lumen, use the host desktop's Wayland socket or GNUstep Cairo on X11.
if [ -n "${{WAYLAND_DISPLAY:-}}" ]; then
    backend=libgnustep-wayland
    export LUMEN_NATIVE=1
else
    backend=libgnustep-cairo
    unset LUMEN_NATIVE
fi
export LUMEN_READER_BACKEND=$backend LUMEN_RECORDER_BACKEND=$backend LUMEN_CAMERA_BACKEND=$backend
export LUMEN_MUSIC_BACKEND=$backend LUMEN_TV_BACKEND=$backend LUMEN_CHESS_BACKEND=$backend
export LUMEN_INSTALLED=1 LUMEN_TRASH="${{XDG_DATA_HOME:-$HOME/.local/share}}/Trash/files"
export GNUSTEP_CONFIG_FILE={root}/runtime.conf LUMEN_PERSONAL=1
# A launching app (for example Files) can pass its own bus name through GIO.
export LUMEN_CALLER_PWD="$PWD" LUMEN_APP_ID="org.lumenstep.{package}"
{resolve}cd "$HOME"
exec {command} "$@"
''')
    script.chmod(0o755)
    commands = dest / 'usr/bin'
    commands.mkdir(parents=True, exist_ok=True)
    (commands / ('lumen-' + package)).symlink_to(executable)
    if package == 'music':
        (commands / 'lumen-listen').symlink_to(executable)
    if package == 'tv':
        (commands / 'lumen-watch').symlink_to(executable)
    elif package == 'interface-builder':
        (commands / 'lumen-gorm').symlink_to(executable)
    icon = f'org.lumenstep.{package}'
    install_icons(package, dest)
    entry = dest / 'usr/share/applications' / f'org.lumenstep.{package}.desktop'
    entry.parent.mkdir(parents=True, exist_ok=True)
    args = EXEC_FIELD_CODES.get(package, ' %f' if types else '')
    wm_class = WM_CLASSES.get(package, '')
    terminal_meta = (
        'X-TerminalArgExec=-e\n'
        'X-TerminalArgTitle=-T\n'
        'X-TerminalArgDir=--working-directory=\n'
    ) if package == 'terminal' else ''
    actions = (
        f'\nActions=History;\n\n[Desktop Action History]\nName=Browse File History\nExec={executable} --history\n'
    ) if package == 'files' else ''
    entry.write_text(f'''[Desktop Entry]
Type=Application
Name={title}
Icon={icon}
Categories={categories};
Keywords={keywords};
TryExec={executable}
Exec={executable}{args}
''' + (f'StartupWMClass={wm_class}\n' if wm_class else '')
      + (f'MimeType={types};\n' if types else '')
      + terminal_meta
      + actions)


if __name__ == '__main__':
    if sys.argv[1] in APPS:
        install(sys.argv[1], Path(sys.argv[2]))
