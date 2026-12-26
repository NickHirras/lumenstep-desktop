# SPDX-License-Identifier: GPL-2.0-or-later
"""Network folders published to Files, without a session bus or any mounts."""
import os
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from drives import volumes


class NetworkFolders(unittest.TestCase):
    def test_session_exports_only(self):
        fuse = Path('/runtime/gvfs')

        def mount(name, scheme, path, hidden=False, removable=True):
            root = SimpleNamespace(get_path=lambda: path, has_uri_scheme=lambda s: scheme == s)
            return SimpleNamespace(get_root=lambda: root, get_name=lambda: name,
                                   is_shadowed=lambda: hidden, can_unmount=lambda: removable)

        mounts = [
            mount('Photos', 'smb', '/runtime/gvfs/smb-share:server=office,share=photos'),
            mount('Photos', 'sftp', '/runtime/gvfs/sftp:host=studio'),
            mount('Trash', 'davs', '/runtime/gvfs/dav:host=work'),
            mount('Browser', 'smb', None),
            mount('Shadow', 'ftp', '/runtime/gvfs/ftp:host=old', hidden=True),
            mount('Elsewhere', 'sftp', '/other/gvfs/sftp:host=studio'),
            mount('Account', 'google-drive', '/runtime/gvfs/google-drive:host=work'),
            mount('Fixed', 'smb', '/runtime/gvfs/smb-share:server=locked', removable=False),
        ]
        self.assertEqual(volumes(mounts, {'Photos'}, fuse), {
            'Photos (2)': dict(path=mounts[0].get_root().get_path(), action='unmount', network='smb'),
            'Photos (3)': dict(path=mounts[1].get_root().get_path(), action='unmount', network='sftp'),
            'Trash (2)': dict(path=mounts[2].get_root().get_path(), action='unmount', network='davs'),
        })
