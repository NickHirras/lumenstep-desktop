# SPDX-License-Identifier: GPL-2.0-or-later
"""No sentence a person reads says "keyring". To them it is their saved passwords.

Comments, documentation for developers, log lines, paths such as ~/.local/share/keyrings and the
developer's own command-line tool keep the real name. APT's signing keys are a different thing,
and the Store calls them signing keys. This reads the sources and runs none of them.
"""
import ast
import os
from pathlib import Path
import re
import subprocess
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

ROOT = Path(__file__).resolve().parents[1]
# The word on its own. Inside a path or a name it is what a developer or the system calls the thing.
WORD = re.compile(r'(?<![\w/.~_-])keyrings?(?![\w/._-])', re.I)
# What these print goes to the session log or to a developer's terminal.
LOGS = {'log', 'print', 'SystemExit'}
DEVELOPER = {'google/accounts.py'}      # ./lumen accounts, the developer's tool on the host
NATIVE = re.compile(r'@"((?:[^"\\]|\\.)*)"')


def spoken(text):
    """A sentence or a label, not a list of names a program matches against."""
    return ' ' in text and (text[:1].isupper() or re.search(r'[.,:;!?…]', text)) and WORD.search(text)


def tracked(*patterns):
    listed = subprocess.run(['git', 'ls-files', '--', *patterns], cwd=ROOT, capture_output=True, text=True, check=True)
    return [name for name in listed.stdout.splitlines() if '/test' not in '/' + name and '-test' not in name]


def sentences(source):
    """Every text a Python module can show: its strings, less its docstrings and what it logs."""
    tree = ast.parse(source)
    quiet = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            first = node.body[0] if node.body else None
            if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant):
                quiet.add(first.value)
        elif isinstance(node, ast.Call):
            name = getattr(node.func, 'id', None) or getattr(node.func, 'attr', None)
            if name in LOGS:
                quiet.update(ast.walk(node))
    return [node.value for node in ast.walk(tree)
            if isinstance(node, ast.Constant) and isinstance(node.value, str) and node not in quiet]


class SavedPasswords(unittest.TestCase):
    def test_python_says_saved_passwords(self):
        found = []
        for name in tracked('desktop/*.py', 'google/*.py', 'welcome', 'first-start', 'installer', 'store/*.py'):
            if name in DEVELOPER or not name.endswith('.py'):
                continue
            for text in sentences((ROOT / name).read_text(encoding='utf-8')):
                if spoken(text):
                    found.append((name, text[:120]))
        self.assertEqual(found, [], 'say "saved passwords" to a person')

    def test_native_apps_say_saved_passwords(self):
        found = []
        for name in tracked('*.m', '*.h', '*.inc', '*.strings'):
            text = (ROOT / name).read_text(encoding='utf-8', errors='replace')
            text = re.sub(r'//[^\n]*|/\*.*?\*/', '', text, flags=re.S) if not name.endswith('.strings') else text
            for literal in NATIVE.findall(text) if not name.endswith('.strings') else text.splitlines():
                if spoken(literal):
                    found.append((name, literal[:120]))
        self.assertEqual(found, [], 'say "saved passwords", or "signing key" for APT\'s keys')

    def test_the_rule_reads_what_it_should(self):
        self.assertTrue(spoken('It is kept in your keyring, not in the widget.'))
        self.assertTrue(spoken('SSH, GPG and Keyring secrets'))
        self.assertFalse(spoken('outside ~/.ssh, ~/.gnupg, ~/.local/share/keyrings and CLI auth.'))
        self.assertFalse(spoken('Install gnome-keyring to continue.'))
        self.assertFalse(spoken('credentials secrets passwords keyrings id_rsa'))
        said = sentences('"""the keyring"""\nlog("the keyring")\nA = "in your keyring"\nraise Notice(f"{x} keyring is locked")\n')
        self.assertEqual(said, ['in your keyring', ' keyring is locked'])


if __name__ == '__main__':
    unittest.main()
