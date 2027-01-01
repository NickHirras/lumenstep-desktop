#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Every module that the packaged desktop imports, and every helper it starts, is where it looks.

login/package names the files one by one. A module that is missing there works in every preview
and test, and then keeps the installed desktop from starting. A helper program lies in /opt/lumen
there and in /usr/lib/lumenstep/opt/lumen once installed. This reads the sources only.
"""
import ast
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

ROOT = Path(__file__).resolve().parent.parent


def packaged():
    """The Python files that login/package puts in the desktop folder."""
    found = set()
    for line in (ROOT / 'login/package').read_text(encoding='utf-8').splitlines():
        if not re.match(r'\s*(cp|install) ', line) or '"$root/desktop' not in line:
            continue
        for word in re.findall(r'(?:^|\s)(desktop/\S+)', line):
            braces = re.fullmatch(r'(.*)\{(.*)\}(.*)', word)
            names = [braces[1] + name + braces[3] for name in braces[2].split(',')] if braces else [word]
            for name in names:
                found.update(path.name for path in ROOT.glob(name) if path.suffix == '.py')
    return found


def in_image():
    """The Python files that desktop/Containerfile puts beside the lumen command, for tests of an installed one."""
    found = set()
    for line in (ROOT / 'desktop/Containerfile').read_text(encoding='utf-8').splitlines():
        words = line.split()
        if words[:1] == ['COPY'] and words[-1].startswith('/usr/lib/lumenstep/desktop/'):
            for word in words[1:-1]:
                if word.startswith('desktop/'):
                    found.update(path.name for path in ROOT.glob(word) if path.suffix == '.py')
    return found


def words_of(path):
    """What a build file says, without its comments."""
    return set(re.sub(r'^\s*#.*$', '', (ROOT / path).read_text(encoding='utf-8'), flags=re.M).replace('\\', ' ').split())


def imported(path):
    for node in ast.walk(ast.parse(path.read_text(encoding='utf-8'))):
        if isinstance(node, ast.Import):
            yield from (alias.name.split('.')[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and not node.level and node.module:
            yield node.module.split('.')[0]


class PackagedModules(unittest.TestCase):
    def test_the_mac_image_has_what_the_desktop_recommends_of_its_own(self):
        """It is built without recommendations, so what is missing there is missing on every Mac."""
        wanted = set()
        for line in (ROOT / 'login/recommends').read_text(encoding='utf-8').splitlines():
            if line.startswith('desktop='):
                wanted.update(re.findall(r'lumenstep-[a-z-]+', line))
        self.assertIn('lumenstep-inference', wanted)
        self.assertEqual(wanted - words_of('mac/rootfs/Containerfile'), set())

    def test_every_import_is_packaged(self):
        files = packaged()
        self.assertIn('shell.py', files)
        self.assertGreater(len(files), 100)
        missing = {f'{name} imports {module}' for name in files for module in imported(ROOT / 'desktop' / name)
                   if (ROOT / 'desktop' / f'{module}.py').exists() and f'{module}.py' not in files}
        self.assertEqual(sorted(missing), [])

    def test_the_image_has_what_the_lumen_command_needs_to_start(self):
        files, wanted, missing = in_image(), ['console_cli.py'], []
        self.assertIn('console_cli.py', files)
        for name in wanted:  # Grows as it goes.
            if name not in files:
                missing.append(name)
                continue
            # Only what is imported at the top. The image leaves out some of what a command imports as it runs.
            for node in ast.parse((ROOT / 'desktop' / name).read_text(encoding='utf-8')).body:
                modules = [alias.name for alias in node.names] if isinstance(node, ast.Import) else \
                    [node.module] if isinstance(node, ast.ImportFrom) else []
                wanted += [f'{module}.py' for module in modules
                           if (ROOT / 'desktop' / f'{module}.py').exists() and f'{module}.py' not in wanted]
        self.assertGreater(len(wanted), 10)
        self.assertEqual(missing, [])

    def test_every_helper_is_looked_for_where_it_is_installed(self):
        # The copies into "$root/opt/lumen/", with one or more names each.
        helpers = set()
        for line in (ROOT / 'login/package').read_text(encoding='utf-8').splitlines():
            if line.startswith('cp ') and line.endswith('"$root/opt/lumen/"'):
                for word in re.findall(r'/opt/lumen/(\S+)', line.rsplit(' ', 1)[0]):
                    helpers.update(word.strip('{}').split(','))
        self.assertIn('lumen-vkbd', helpers)
        lost = []
        for name in packaged():
            text = (ROOT / 'desktop' / name).read_text(encoding='utf-8')
            for helper in helpers:
                if re.search(rf"['\"]/opt/lumen/{re.escape(helper)}['\"]", text) \
                        and not re.search(rf"(/usr/lib/lumenstep/|['\"])opt/lumen/{re.escape(helper)}['\"]", text):
                    lost.append(f'{name} looks for {helper}')
        self.assertEqual(sorted(lost), [])

    def test_personal_apps_wrappers_use_wayland_and_runtime_conf(self):
        pkg = (ROOT / 'login/package').read_text(encoding='utf-8')
        for wrapper, binary in (
            ('lumen-app-builder', '/usr/lib/lumenstep/opt/LumenAppBuilder.app/LumenAppBuilder'),
            ('lumen-app-host', '/usr/lib/lumenstep/opt/LumenAppHost.app/LumenAppHost'),
        ):
            self.assertIn(f'"$dest/usr/bin/{wrapper}"', pkg)
            self.assertIn(binary, pkg)
        self.assertEqual(pkg.count('export GNUSTEP_CONFIG_FILE=/usr/lib/lumenstep/runtime.conf'), 2)
        self.assertEqual(pkg.count('-GSBackend libgnustep-wayland'), 2)
        self.assertEqual(pkg.count('-GSTheme /usr/lib/lumenstep/work/build/Lumen.theme'), 2)


if __name__ == '__main__':
    unittest.main()
