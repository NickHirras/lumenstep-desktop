# SPDX-License-Identifier: GPL-2.0-or-later
"""Reduce motion lasts across sign-out, and the compositor and the shell agree on it."""
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

DESKTOP = Path(__file__).resolve().parent
sys.path.insert(0, str(DESKTOP))
import testenv
testenv.isolate()

import activities
import dictation
import motion
import privacy

ROOT = DESKTOP.parent


class Account:
    """A made-up account laid out as a real login: the session's own directory
    sits inside the runtime directory that logind gives the person."""

    def __init__(self, case):
        self.root = Path(tempfile.mkdtemp())
        case.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.home = self.root / 'home'
        self.defaults = self.home / 'GNUstep/Defaults/NSGlobalDomain.plist'
        self.defaults.parent.mkdir(parents=True)
        self.runtime = self.root / 'run/user/1000'
        self.env = {}

    def sign_in(self):
        """What login/lumenstep-session does before it starts the compositor."""
        self.runtime.mkdir(parents=True, exist_ok=True)
        session = Path(tempfile.mkdtemp(prefix='lumenstep.', dir=self.runtime))
        self.env = {'HOME': str(self.home), 'XDG_RUNTIME_DIR': str(self.runtime), 'LUMEN_RUN': str(session),
                    'PATH': os.environ.get('PATH', '')}
        subprocess.run([sys.executable, '-IB', str(DESKTOP / 'motion.py')], env=self.env, check=True)

    def sign_out(self, lingering=False):
        """The session removes its directory. logind empties the rest unless the person is still signed in elsewhere."""
        shutil.rmtree(self.env['LUMEN_RUN'])
        if not lingering:
            shutil.rmtree(self.runtime)

    def choose(self, on):
        """What the Reduce motion switch does: save the default, then tell the shell service."""
        data = plistlib.loads(self.defaults.read_bytes()) if self.defaults.exists() else {}
        self.defaults.write_bytes(plistlib.dumps(dict(data, LumenReducedMotion=on)))
        motion.follow(on, self.env)

    def followers(self):
        """Every reader in the session, in the session's environment."""
        compositor = (Path(self.env['XDG_RUNTIME_DIR']) / 'lumen-reduced-motion').exists()
        return [compositor, motion.reduced(self.env), activities.is_reduced_motion(self.env),
                dictation.is_reduced_motion(self.env), privacy.is_reduced_motion(self.env)]


class MotionTests(unittest.TestCase):
    def test_reduce_motion_survives_signing_out_and_in(self):
        account = Account(self)
        account.sign_in()
        self.assertEqual(account.followers(), [False] * 5)
        account.choose(True)
        self.assertEqual(account.followers(), [True] * 5)
        self.assertFalse((Path(account.env['LUMEN_RUN']) / motion.FLAG).exists(),
                         'the compositor does not look in the directory of one session')
        account.sign_out()
        self.assertFalse(account.runtime.exists())
        account.sign_in()
        self.assertEqual(account.followers(), [True] * 5)

        account.choose(False)
        self.assertEqual(account.followers(), [False] * 5)
        account.sign_out()
        account.sign_in()
        self.assertEqual(account.followers(), [False] * 5)

    def test_sign_in_follows_the_account_not_a_runtime_directory_that_stayed(self):
        account = Account(self)
        account.sign_in()
        account.choose(True)
        account.sign_out(lingering=True)
        # Turned off from another session of the same person while this one was away.
        account.defaults.write_bytes(plistlib.dumps({'LumenReducedMotion': False}))
        account.sign_in()
        self.assertEqual(account.followers(), [False] * 5)

    def test_the_choice_is_read_as_appkit_reads_it(self):
        account = Account(self)
        self.assertFalse(motion.chosen(account.home))
        for stored, expected in ((True, True), (False, False), ('YES', True), ('yes', True), ('true', True),
                                 ('1', True), (1, True), ('NO', False), ('0', False), (0, False), ('', False),
                                 ([], False), (None, False)):
            data = {'LumenTextScale': '1.25'}
            if stored is not None:
                data['LumenReducedMotion'] = stored
            for form in (plistlib.FMT_XML, plistlib.FMT_BINARY):
                account.defaults.write_bytes(plistlib.dumps(data, fmt=form))
                self.assertIs(motion.chosen(account.home), expected, (stored, form))
        for damaged in (b'', b'{ LumenReducedMotion = YES; }', plistlib.dumps(['LumenReducedMotion'])):
            account.defaults.write_bytes(damaged)
            self.assertFalse(motion.chosen(account.home), damaged)

    def test_a_session_can_require_reduced_motion(self):
        account = Account(self)
        account.sign_in()
        for value, expected in (('YES', True), ('1', True), ('true', True), ('', False), ('no', False)):
            env = dict(account.env, LUMEN_REDUCED_MOTION=value)
            self.assertIs(motion.reduced(env), expected, value)
        # With no runtime directory there is nowhere to keep the flag, and nothing fails.
        motion.follow(True, {})
        self.assertFalse(motion.reduced({}))

    def test_the_compositor_looks_where_the_flag_is_kept(self):
        account = Account(self)
        account.sign_in()
        self.assertEqual(motion.flag(account.env), account.runtime / 'lumen-reduced-motion')
        for name in ('window-spring.h', 'workspaces-ipc.h', 'dock.patch'):
            source = (DESKTOP / name).read_text()
            lookups = re.findall(r'getenv\("(\w+)"\);(?:(?!getenv).)*?"%s/lumen-reduced-motion"', source, re.S)
            self.assertEqual(lookups, ['XDG_RUNTIME_DIR'], name)

    @unittest.skipUnless((ROOT / 'login/lumenstep-session').is_file(), 'this container mounts only desktop/')
    def test_the_session_restores_it_before_the_compositor_starts(self):
        script = (ROOT / 'login/lumenstep-session').read_text()
        restore = script.index('"$root/desktop/motion.py"')
        self.assertLess(script.index('export LUMEN_INSTALLED=1'), restore)
        self.assertLess(restore, script.index('"$compositor" \\'))
        # The packaged session carries the module, and one writer keeps the flag.
        self.assertIn(',motion.py,', (ROOT / 'login/package').read_text())
        self.assertNotIn('lumen-reduced-motion', (DESKTOP / 'LumenSettings.m').read_text())
        self.assertNotIn('lumen-reduced-motion', (DESKTOP / 'settings.py').read_text())


if __name__ == '__main__':
    unittest.main()
