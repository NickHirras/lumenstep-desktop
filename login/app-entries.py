# SPDX-License-Identifier: GPL-2.0-or-later
"""Install desktop metadata and a private executable into each app's own package."""
from pathlib import Path
import sys
from app_icons import svg

# Package, title, category, search keywords, accepted local files.
APPS = {
    'files': ('Files', 'System;FileTools;FileManager', 'folders;documents', ''),
    'calendar': ('Calendar', 'Office;Calendar', 'agenda;events', ''),
    'contacts': ('Contacts', 'Office;ContactManagement', 'address book', ''),
    'mail': ('Mail', 'Network;Email', 'email;inbox', ''),
    'store': ('Store', 'Settings;PackageManager', 'software;packages', ''),
    'editor': ('Editor', 'Utility;TextEditor', 'text;code;markdown;notes;notepad', 'text/plain;text/markdown;text/x-markdown'),
    'textedit': ('TextEdit', 'Utility;TextEditor', 'write;notes', 'text/plain;application/rtf;text/rtf'),
    'controls': ('Controls', 'Development', 'gallery;widgets', ''),
    'preview': ('Preview', 'Graphics;Viewer', 'images;photos;PDF', 'application/pdf;image/jpeg;image/png;image/tiff'),
    'reader': ('Reader', 'Network;News', 'RSS;feeds', ''),
    'music': ('Music', 'AudioVideo;Audio;Player', 'songs;player', 'audio/x-wav;audio/flac;audio/ogg'),
    'camera': ('Camera', 'Graphics;Photography', 'photos;import', ''),
    'fonts': ('Fonts', 'Utility', 'typefaces', 'font/ttf;font/otf'),
    'activity': ('Activity Monitor', 'System;Monitor', 'processes;CPU', ''),
    'calculator': ('Calculator', 'Utility;Calculator', 'math', ''),
    'dictionary': ('Dictionary', 'Office;Dictionary', 'words;definitions', ''),
    'chess': ('Chess', 'Game;BoardGame', 'board game', ''),
    'terminal': ('Terminal', 'System;TerminalEmulator', 'shell;command line', ''),
    'projectcenter': ('ProjectCenter', 'Development;IDE', 'code;projects', ''),
    'gorm': ('Gorm', 'Development;GUIDesigner', 'interface builder', ''),
}


def install(package, dest):
    title, categories, keywords, types = APPS[package]
    root = '/usr/lib/lumenstep'
    work = root + '/work'
    source = 'gnumail' if package == 'mail' else package
    command = f'{work}/{source}/start-installed'
    if package in ('textedit', 'controls'):
        binary = 'editor/TextEdit.app/TextEdit' if package == 'textedit' else 'Gallery.app/Gallery'
        # Gallery loads its own switchable theme during startup.
        theme = f'-GSTheme {work}/build/Lumen.theme ' if package == 'textedit' else ''
        command = (f'{work}/build/{binary} {theme}'
                   '-GSSuppressAppIcon YES -NSInterfaceStyleDefault NSWindows95InterfaceStyle')
    if package in ('preview', 'fonts', 'activity', 'terminal', 'editor', 'store', 'textedit', 'controls'):
        command += ' -GSBackend "$backend"'
    executable = f'{root}/launch/{package}'
    script = dest / executable.lstrip('/')
    script.parent.mkdir(parents=True, exist_ok=True)
    if package in ('textedit', 'music'):
        command = 'if [ $# -gt 0 ]; then set -- -GSFilePath "$1"; fi\nexec ' + command
    else:
        command = 'exec ' + command
    resolve = '''if [ "$#" -gt 0 ]; then
    case "$1" in /*) ;; *) set -- "$PWD/$1" ;; esac
fi
''' if types and package != 'editor' else ''
    if package == 'editor':
        # Resolve every path before changing directory. Keep spaces and newlines.
        resolve = '''for file do
    shift
    case "$file" in /*) set -- "$@" "$file" ;; *) set -- "$@" "$PWD/$file" ;; esac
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
export LUMEN_READER_BACKEND=$backend LUMEN_CAMERA_BACKEND=$backend
export LUMEN_MUSIC_BACKEND=$backend LUMEN_CHESS_BACKEND=$backend
export LUMEN_INSTALLED=1 LUMEN_TRASH="${{XDG_DATA_HOME:-$HOME/.local/share}}/Trash/files"
export GNUSTEP_CONFIG_FILE={root}/runtime.conf LUMEN_PERSONAL=1
{resolve}cd "$HOME"
{command} "$@"
''')
    script.chmod(0o755)
    commands = dest / 'usr/bin'
    commands.mkdir(parents=True, exist_ok=True)
    (commands / ('lumen-' + package)).symlink_to(executable)
    if package == 'textedit':
        private = dest / 'usr/lib/lumenstep/bin'
        private.mkdir(parents=True, exist_ok=True)
        (private / 'TextEdit').symlink_to(executable)
    icon = f'org.lumenstep.{package}'
    image = dest / 'usr/share/icons/hicolor/scalable/apps' / (icon + '.svg')
    image.parent.mkdir(parents=True, exist_ok=True)
    image.write_text(svg(package))
    entry = dest / 'usr/share/applications' / f'org.lumenstep.{package}.desktop'
    entry.parent.mkdir(parents=True, exist_ok=True)
    args = ' %F' if package == 'editor' else ' %f' if types else ''
    entry.write_text(f'''[Desktop Entry]
Type=Application
Name={title} (LumenStep)
Icon={icon}
Categories={categories};
Keywords={keywords};
TryExec={executable}
Exec={executable}{args}
''' + (f'MimeType={types};\n' if types else ''))


if __name__ == '__main__':
    if sys.argv[1] in APPS:
        install(sys.argv[1], Path(sys.argv[2]))
