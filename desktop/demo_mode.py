# SPDX-License-Identifier: GPL-2.0-or-later
"""Preferences and the one-use presentation exception owned by local Capture."""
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


_ASSISTANT_APPS = frozenset({'lumenassistant', 'org.lumenstep.assistant'})
_PRIVATE_TITLE_RE = re.compile(r'\(private\)|private browsing|incognito|inprivate', re.I)
_PRIVATE_APP_RE = re.compile(r'keepass|bitwarden|1password|pinentry|gcr-prompter|seahorse|polkit', re.I)


def private_window(app_id, title):
    """Exclude private sessions, credential prompts and Assistant from title disclosure."""
    return (not app_id or app_id.casefold() in _ASSISTANT_APPS
            or _PRIVATE_APP_RE.search(app_id) or _PRIVATE_TITLE_RE.search(title))


class DemoMode:
    def __init__(self, capture, path=None):
        self.capture = capture
        self.path = path
        self.selected = frozenset()
        self.review = None
        self.confirmed = frozenset()
        self.owner = None
        self.verified_until = 0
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

    def blocked(self):
        c = self.capture
        d = c.desktop
        alerts = d.notifications
        return (c.stopped or c.locked() or getattr(c.cli, 'owner', None) is not None
                or not d.layers or d.layers.recovering or not d.layers.sizes
                or any(width < 800 for width, _ in d.layers.sizes.values())
                or not d.privacy or d.privacy._stopped or alerts.external_sharing())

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
        if self.owner and not self.valid():
            self.revoke()
        elif not self.owner and (self.review or self.confirmed) and self.blocked():
            self.revoke()
        if self.verified_until:
            return self.confirmed
        return frozenset()
