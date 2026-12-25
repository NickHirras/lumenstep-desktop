# SPDX-License-Identifier: GPL-2.0-or-later
"""Run as an unprivileged user with only the installed console on sys.path."""
import importlib
import json
from pathlib import Path
import runpy
import subprocess
import sys
import unittest

required = {'python3', 'python3-gi', 'python3-gi-cairo', 'gir1.2-gtk-3.0', 'gir1.2-gtklayershell-0.1',
            'gir1.2-poppler-0.18', 'python3-pil', 'python3-defusedxml', 'tesseract-ocr', 'tesseract-ocr-eng'}
missing = required - {dep.split()[0] for dep in sys.argv[1].split(',') if dep.strip()}
if missing:
    sys.exit('Missing shell Depends: ' + ', '.join(sorted(missing)))
if 'lumenstep-virtual-machines' in sys.argv[1] or 'qemu-system-' in sys.argv[1]:
    sys.exit('Virtual Machines must stay optional for the shell and console.')

import gi
gi.require_version('GtkLayerShell', '0.1')
gi.require_version('Poppler', '0.18')
directory = Path('/usr/lib/lumenstep/desktop')
sys.path.insert(0, str(directory))
modules = sorted(directory.glob('console_*.py'))
for path in modules:
    assert Path(importlib.import_module(path.stem).__file__) == path, path
# These are normally imported on first attachment, after startup.
from PIL import Image, features
from capture import extract_ocr_text
from lumen_mcp import is_protected_credential_path
import console_cli

def run(*args, code=0):
    result = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
    assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
    assert '\x1b' not in result.stdout, args
    return result.stdout

assert features.check('jpg') and features.check('zlib'), 'Pillow lacks JPEG or PNG support'
assert 'eng' in run('tesseract', '--list-langs').splitlines()
help_text = run('lumen', '--help')
assert help_text == run('lumen', 'help')
assert all(name in help_text for name in console_cli.HELP)
for name in console_cli.HELP:
    assert console_cli.usage([name])['lines'][0].startswith(f'lumen {name}')
assert 'console-test' in run('lumen', 'help', 'dev')
assert 'lumen-capture' in run('lumen', 'capture', 'inspect', '--help')
assert set(run('lumen', 'complete', '').splitlines()) == set(console_cli.HELP)
assert json.loads(run('lumen', 'dev', 'list', '--json'))['checkout'] is None
assert json.loads(run('lumen', 'commands', 'list', '--json'))['commands'] == sys.argv[2:]
assert json.loads(run('lumen', 'status', '--json', code=1))['error']
assert json.loads(run('lumen', 'not-a-command', '--json', code=2))['error']
run('bash', '--noprofile', '--norc', '-ec', """
    source /usr/share/bash-completion/completions/lumen
    [[ $(complete -p lumen) == *'-F _lumen_complete lumen' ]]
    COMP_WORDS=(lumen windows ti)
    COMP_CWORD=2
    _lumen_complete
    [[ ${COMPREPLY[*]} == tile ]]
""")
case = runpy.run_path('/tmp/check/test_console_cli.py')['CommandTests']
if not unittest.TextTestRunner().run(case('test_compact_terminal_paste_and_exit')).wasSuccessful():
    sys.exit(1)
print(f'Passed installed console checks ({len(modules)} modules, dependencies, help, CLI, Bash completion, PTY)')
