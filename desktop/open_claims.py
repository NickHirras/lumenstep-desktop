# SPDX-License-Identifier: GPL-2.0-or-later
"""Keep lumen-open's hidden entry in step with the apps on this computer.

Firefox and GTK apps ask the system which app opens a file. For a kind that
no app opens, the answer is a hidden entry of lumen-open, which says so and
leads to the Store. lumen-open writes that entry itself (`--claims`); this
asks it to write again whenever an app is installed or removed, so a kind
leaves the entry as soon as a real app opens it. The session names the folder
in LUMEN_OPEN_CLAIMS and lists it last in XDG_DATA_DIRS. See open/README.md.
"""
import os
import subprocess

from gi.repository import Gio, GLib

OPENER = '/usr/lib/lumenstep/bin/lumen-open'
# The entry's name (LMOpenerDesktopID in kit/LumenOpen.h). It is left out of every list of apps a person chooses from.
ENTRY = 'org.lumenstep.open.desktop'


class Claims:
    def __init__(self, folder=None, opener=None, spawn=subprocess.Popen, delay=500):
        self.folder = folder if folder is not None else os.environ.get('LUMEN_OPEN_CLAIMS', '')
        self.opener = opener or os.environ.get('LUMEN_OPEN') or OPENER
        self.spawn = spawn
        self.delay = delay
        self.pending = 0
        self.running = None

    def refresh(self, *_args):
        """Rewrite the entry soon. A burst of changes, as one install makes, is one rewrite."""
        if not self.folder or self.pending or not os.access(self.opener, os.X_OK):
            return
        self.pending = GLib.timeout_add(self.delay, self._write)

    def _write(self):
        # Writing the entry is itself a change to the apps. lumen-open leaves
        # the files alone when nothing differs, so that ends after one round.
        if self._running():
            return GLib.SOURCE_CONTINUE
        self.pending = 0
        # GIO stops watching the folders of apps once it has reported a change,
        # until it is next asked about them. Ask before the entry is written, so
        # that a change during the writing is reported as well.
        Gio.AppInfo.get_default_for_type('inode/directory', False)
        try:
            self.running = self.spawn([self.opener, '--claims', self.folder], stdin=subprocess.DEVNULL,
                                      stdout=subprocess.DEVNULL, start_new_session=True)
        except OSError:
            self.running = None
        else:
            GLib.timeout_add(self.delay, self._running)
        return GLib.SOURCE_REMOVE

    def _running(self):
        """Still writing? Asked until it has finished, which also lets it go."""
        return self.running is not None and self.running.poll() is None


if __name__ == '__main__':
    # What the shell does, alone: for tests that install and remove an app.
    claims = Claims()
    monitor = Gio.AppInfoMonitor.get()
    monitor.connect('changed', claims.refresh)
    claims.refresh()
    GLib.MainLoop().run()
