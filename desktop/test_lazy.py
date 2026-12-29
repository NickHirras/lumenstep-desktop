#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Modules that are read when first used."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

HERE = Path(__file__).resolve().parent


class LazyTest(unittest.TestCase):
    def run_with(self, big, code):
        """Each case is a Python of its own, since a module is read once."""
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / 'big.py').write_text(textwrap.dedent(big))
            (Path(folder) / 'other.py').write_text('import big\ndef use(): return big.answer\n')
            done = subprocess.run(
                [sys.executable, '-B', '-c', f'import sys; sys.path[:0] = [{str(HERE)!r}, {folder!r}]\n'
                 'import lazy; lazy.later("big")\n' + textwrap.dedent(code)],
                capture_output=True, text=True, timeout=30)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout.split()

    def test_two_files_import_it_and_only_a_use_reads_it(self):
        self.assertEqual(self.run_with('print("read")\nanswer = 42\n', '''
            import big, other
            print("imported", lazy.was_read("big"))
            print(other.use(), big.answer, lazy.was_read("big"))
        '''), ['imported', 'False', 'read', '42', '42', 'True'])

    def test_taking_a_name_or_setting_one_reads_it(self):
        self.assertEqual(self.run_with('print("read")\nanswer = 1\n', 'from big import answer\nprint(answer)'), ['read', '1'])
        self.assertEqual(self.run_with('answer = 1\n', 'import big\nbig.answer = 5\nfrom big import answer\nprint(answer)'), ['5'])

    def test_a_missing_module_fails_at_the_import(self):
        self.assertEqual(self.run_with('', '''
            lazy.later("no_such_module")
            try:
                import no_such_module
            except ImportError:
                print("missing")
        '''), ['missing'])

    def test_a_failure_shows_and_the_next_use_tries_again(self):
        self.assertEqual(self.run_with('import sys\nif not hasattr(sys, "ready"): raise OSError\nanswer = 7\n', '''
            import big
            try:
                big.answer
            except OSError:
                print("failed")
            sys.ready = True
            print(big.answer)
        '''), ['failed', '7'])

    def test_threads_wait_for_the_whole_module(self):
        self.assertEqual(self.run_with('import time\nfirst = 1\ntime.sleep(.2)\nanswer = 9\n', '''
            import big, threading
            seen = []
            threads = [threading.Thread(target=lambda: seen.append(big.answer)) for _ in range(6)]
            for t in threads: t.start()
            for t in threads: t.join()
            print(seen.count(9))
        '''), ['6'])

    def test_what_waits_for_it_is_told_once_with_the_last_word(self):
        self.assertEqual(self.run_with('answer = 3\n', '''
            import big
            for n in (1, 2):
                lazy.when_read("big", lambda n=n: print("told", n))
            big.answer
            lazy.when_read("big", lambda: print("now"))
        '''), ['told', '2', 'now'])


if __name__ == '__main__':
    unittest.main()
