# SPDX-License-Identifier: GPL-2.0-or-later
"""What a shared or recorded screen may show: Demo Mode, reviewed before a recording, and the switch in the panel."""
import json
import os
from pathlib import Path
import re
import tempfile
import time
import uuid


# Stable IDs also identify the native Settings controls. Review only these
# known descriptions, never arbitrary strings from a preference file.
CHOICES = {
    'history': 'Notification history and message previews',
    'banners': 'Incoming notification banners and app names',
    'dashboards': 'Live Lumen dashboards and system details',
    'titles': 'Window titles in Lumen, including document names',
    'assistant': 'Assistant conversations, drafts and attachments',
    'widgets': 'Personal desktop widgets and their live contents',
}
# The switch in the panel shows what Demo Mode can, and what a reader finds in the same places.
EVERYTHING = frozenset(CHOICES) | {'activities', 'digest', 'search'}


_ASSISTANT_APPS = frozenset({'lumenassistant', 'org.lumenstep.assistant'})
_PRIVATE_TITLE_RE = re.compile(r'\(private\)|private browsing|incognito|inprivate', re.I)
_PRIVATE_APP_RE = re.compile(r'keepass|bitwarden|1password|pinentry|gcr-prompter|seahorse|polkit', re.I)


def private_window(app_id, title):
    """Exclude private sessions, credential prompts and Assistant from title disclosure."""
    return (not app_id or app_id.casefold() in _ASSISTANT_APPS
            or _PRIVATE_APP_RE.search(app_id) or _PRIVATE_TITLE_RE.search(title))


def _our_child(pid):
    """Capture and Casting run their own recorders, which are already counted by name."""
    try:
        return int(Path(f'/proc/{pid}/stat').read_text().rpartition(')')[2].split()[1]) == os.getpid()
    except (OSError, ValueError, IndexError):
        return False


class DemoMode:
    def __init__(self, capture, path=None):
        self.capture = capture
        self.path = path
        self.selected = frozenset()
        self.review = None
        self.confirmed = frozenset()
        self.owner = None
        self.verified_until = 0
        self.shown_to = frozenset()  # Who saw the screen when private content was shown.
        if path:
            try:
                data = json.loads(path.read_text())
                if isinstance(data, dict):
                    self.selected = frozenset(k for k in CHOICES if data.get(k) is True)
            except (OSError, ValueError):
                pass

    def configure(self, key, enabled):
        if key not in CHOICES or type(enabled) not in (bool, int) or enabled not in (0, 1):
            raise ValueError('Invalid Demo Mode preference.')
        selected = self.selected | {key} if enabled else self.selected - {key}
        if self.path:
            self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile('w', dir=self.path.parent, delete=False) as f:
                try:
                    json.dump({k: k in selected for k in CHOICES}, f)
                    f.close()
                    os.replace(f.name, self.path)
                finally:
                    Path(f.name).unlink(missing_ok=True)
        self.selected = selected
        self.review = None

    def _no_way_back(self):
        """Nothing private is shown without a panel that says so and can hide it again."""
        c = self.capture
        d = c.desktop
        privacy = getattr(d, 'privacy', None)
        return (c.stopped or c.locked() or not d.layers or d.layers.recovering or not d.layers.sizes
                or any(width < 800 for width, _ in d.layers.sizes.values())
                or not privacy or privacy._stopped)

    def blocked(self):
        c = self.capture
        return (self._no_way_back() or getattr(c.cli, 'owner', None) is not None
                or c.desktop.notifications.external_sharing())

    def viewers(self):
        """Name everything that shares, presents or records the screen now."""
        c = self.capture
        d = c.desktop
        found = {name for name in ('sharing', 'presenting') if (d.notifications.runtime / name).exists()}
        if c.state in ('recording', 'paused'):
            found.add(c.state)
        for stream in d.privacy.snapshot()['active_streams'] if d.privacy else ():
            if stream.capability == 'screen' and not stream.is_lumen_capture and not _our_child(stream.pid):
                found.add(stream.app_id)
        return frozenset(found)

    def can_show(self):
        return not self.visible() and not self._no_way_back() and bool(self.viewers())

    def show(self):
        """Show private content to whoever sees the screen now. Only the shell's own controls call this."""
        if not self.can_show():
            return False
        self.revoke()
        self.shown_to = self.viewers()
        return True

    def request(self):
        if not self.selected:
            raise ValueError('Choose what to show in Configure… first.')
        if self.blocked():
            if self.capture.desktop.notifications.external_sharing():
                raise ValueError('End screen sharing or presenting before using Demo Mode.')
            raise ValueError('Demo Mode needs a working privacy panel at least 800 pixels wide.')
        token = uuid.uuid4().hex
        self.review = token, self.selected
        return dict(token=token, items=[v for k, v in CHOICES.items() if k in self.selected])

    def confirm(self, token):
        review, self.review = self.review, None
        if review != (token, self.selected) or self.blocked():
            return False
        self.confirmed = self.selected
        return True

    def revoke(self):
        self.shown_to = frozenset()
        self.end_recording()

    def end_recording(self):
        self.review = self.owner = None
        self.confirmed = frozenset()
        self.verified_until = 0

    def started(self):
        if self.confirmed:
            c = self.capture
            self.owner = (c.screencopy_proc, c.ffmpeg_proc)
            c.desktop.privacy.refresh_now()

    def valid(self):
        c = self.capture
        if self.verified_until and self.verified_until <= time.monotonic():
            return False
        if not self.owner or c.state != 'recording' or self.blocked():
            return False
        sc, ff = self.owner
        return (sc is not None and ff is not None
                and sc is c.screencopy_proc and ff is c.ffmpeg_proc
                and sc.poll() is None and ff.poll() is None)

    def observed(self, streams):
        """Require the live helper itself, before pill grouping or suppression."""
        if not self.owner:
            return
        if not self.valid():
            self.revoke()
            return
        pid = self.owner[0].pid
        screens = [s for s in streams if s.capability == 'screen']
        if (len(screens) == 1 and screens[0].pid == pid
                and screens[0].stream_id == f'proc:{pid}:screen'):
            self.verified_until = time.monotonic() + 3
        else:
            self.revoke()

    def visible(self):
        if self.shown_to:
            # One more viewer, a pause or the end of sharing hides everything again.
            viewers = self.viewers()
            if viewers and viewers <= self.shown_to and not self._no_way_back():
                return EVERYTHING
            self.revoke()
        if self.owner and not self.valid():
            self.revoke()
        elif not self.owner and (self.review or self.confirmed) and self.blocked():
            self.revoke()
        if self.verified_until:
            return self.confirmed
        return frozenset()
