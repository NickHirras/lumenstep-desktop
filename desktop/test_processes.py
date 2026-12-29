# SPDX-License-Identifier: GPL-2.0-or-later
"""The helper that finds processes gives the same answer as looking through every one."""
import ctypes
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import power
import privacy
import processes


@unittest.skipUnless(shutil.which('gcc'), 'gcc is not installed')
class Finding(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        built = Path(folder.name) / 'processes.so'
        source = Path(__file__).with_name('lumen-processes.c')
        subprocess.run(['gcc', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC', '-o', built, source], check=True)
        cls.find = ctypes.CDLL(str(built)).lumen_processes
        cls.find.argtypes = [ctypes.c_char_p] * 3 + [ctypes.c_int, ctypes.POINTER(ctypes.c_int), ctypes.c_int]

    def setUp(self):
        self.enterContext(patch.object(processes, '_find', self.find))
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def add(self, pid, exe=None, argv=(), comm=''):
        folder = self.root / str(pid)
        folder.mkdir()
        if exe:
            (folder / 'exe').symlink_to(exe)
        (folder / 'cmdline').write_bytes(b''.join(arg.encode() + b'\0' for arg in argv))
        (folder / 'comm').write_text(comm + '\n')

    def recorders(self):
        found = privacy.probe_screen_capture_processes(self.root, resolver=privacy.DesktopAppResolver())
        return sorted(item.pid for item in found)

    def test_screen_recorders_are_the_same_with_and_without_the_helper(self):
        self.add(10, '/usr/bin/bash', ['bash'], 'bash')
        self.add(11, '/usr/bin/wf-recorder', ['wf-recorder', '-f', 'a.mp4'], 'wf-recorder')
        self.add(12, '/opt/WL-Screenrec', ['x'], 'x')
        self.add(13, '/usr/bin/ffmpeg', ['ffmpeg', '-f', 'kmsgrab', '-i', '-'], 'ffmpeg')
        self.add(14, '/usr/bin/ffmpeg', ['ffmpeg', '-i', 'film.mkv'], 'ffmpeg')
        self.add(15, None, ['/usr/bin/kooha'], 'kooha')     # Its exe link is protected.
        self.add(16, None, [], 'kthreadd')
        self.add(17, '/usr/bin/not-wf-recorder', ['wf-recorder'], 'wf-recorder')
        self.add(18, '/opt/lumen/lumen-screencast', ['lumen-screencast', '--h264', '--record'], 'lumen-screencas')
        self.add(19, '/opt/lumen/lumen-screencast', ['lumen-screencast', '--h264'], 'lumen-screencas')   # for a cast
        (self.root / 'self').mkdir()
        self.assertEqual(sorted(processes.running(privacy._SCREEN_CAPTURE_BINS, self.root)), ['11', '12', '15'])
        found = self.recorders()
        self.assertEqual(found, [11, 12, 13, 15, 18])
        with patch.object(processes, '_find', None):
            self.assertEqual(self.recorders(), found)

    def test_titles_are_matched_from_the_start_and_by_owner(self):
        self.add(20, comm='codex')
        self.add(21, comm='node-MainThread')
        self.add(22, comm='my codex')
        titles = (*power.AGENT_COMMANDS, *power.AGENT_RUNTIMES)
        self.assertEqual(sorted(processes.titled(titles, os.getuid(), self.root)), ['20', '21'])
        self.assertEqual(processes.titled(titles, os.getuid() + 1, self.root), [])

    def test_agents_running_now_are_found(self):
        agent = self.root / 'codex'
        shutil.copy(shutil.which('sleep'), agent)
        with subprocess.Popen([agent, '30']) as proc:
            try:
                for find in (self.find, None):
                    with patch.object(processes, '_find', find):
                        self.assertIn('Codex', power.scan_agent_processes())
            finally:
                proc.kill()

    def test_too_many_or_no_folder_means_look_at_every_one(self):
        for pid in range(1000, 1300):
            self.add(pid, '/usr/bin/kooha')
        self.assertIsNone(processes.running({'kooha'}, self.root))
        self.assertIsNone(processes.running({'kooha'}, self.root / 'none'))


if __name__ == '__main__':
    unittest.main()
