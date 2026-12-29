# SPDX-License-Identifier: GPL-2.0-or-later
"""Open what a person chose in a search, without the desktop waiting for the app.

A running app is asked to show the item, and one that hangs answers late or never. So it is asked on
a thread. The screen says when it takes long, and then why nothing opened. A later choice, or a locked
screen, drops what is still on its way.
"""
from __future__ import annotations

import base64
import json
from pathlib import Path
import subprocess
import threading
from types import SimpleNamespace

from gi.repository import GLib

import doors
import lumen_mcp
import notes_mcp
import recall
import reference_mcp

SAY_AFTER_MS = 600


class Opening:
    def __init__(self, desktop, lock_path: Path | None = None):
        self.desktop = desktop
        self.lock_path = lock_path
        self.busy = 0       # questions that are still out
        self._turn = 0

    def locked(self) -> bool:
        return (self.lock_path or lumen_mcp.default_runtime_dir() / 'locked').exists()

    def word(self, word: str) -> None:
        """Show a word in Dictionary. A running window changes entry in place."""
        if not word:
            return

        def look_up(launch):
            _context, perform = lumen_mcp.asks(getattr(self.desktop, 'mcp', None))
            return reference_mcp.activate_reference_outcome(
                reference_mcp.dictionary_outcome(word), perform=perform, launch=launch, is_locked=self.locked)
        self._start('Dictionary', look_up)

    def shared_note(self, index: recall.RecallIndex, hit: dict) -> None:
        self._start('Notes', lambda _launch: index.open_shared_note(hit))

    def note_draft(self, text: str) -> None:
        """A deliberate local handoff. Notes owns review and the decision to save."""
        title = text.strip().splitlines()[0][:72].rstrip()
        self._start('Notes', lambda _launch: notes_mcp.dispatch(
            'notes_create_draft', {'title': title, 'text': text}, agent=False))

    def note_capture(self, kind, source, *, text=None, png=None):
        """Direct user action. Only the native app reads the clipboard or writes the Inbox."""
        def send(_launch):
            request = dict(action='capture', kind=kind, source=source)
            if text is not None:
                request['text'] = text
            if png is not None:
                request['png'] = base64.b64encode(png).decode('ascii')
            payload = json.dumps(request, ensure_ascii=False).encode()
            if self.locked():
                return
            try:
                result = subprocess.run([notes_mcp.CLI, '--json'], input=payload, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, timeout=15)
                reply = json.loads(result.stdout)
            except subprocess.TimeoutExpired:
                raise RuntimeError('Notes did not respond. Check the Inbox before trying again.')
            except (ValueError, RecursionError, OSError):
                raise RuntimeError('Could not reach Notes. Check that it is installed and try again.')
            if not isinstance(reply, dict) or result.returncode or reply.get('ok') is not True:
                error = reply.get('error') if isinstance(reply, dict) else None
                raise RuntimeError(error[:256] if isinstance(error, str) and error else
                                   'Could not save to Notes. Check the Inbox before trying again.')

        if not self.locked():
            self._start('Notes', send)

    def hit(self, hit: dict) -> None:
        """Open the exact record that a Recall row names."""
        if hit['path'] and not Path(hit['path']).is_file():
            self.desktop.settings.error(f"“{hit['title']}” is no longer there.")
            return
        outcome = recall.outcome_for_hit(hit)
        if outcome['action'] in recall.DEEP_LINKS:
            self._start(hit['app'], lambda launch: recall.activate_deep_link_outcome(
                outcome, desktop=SimpleNamespace(open=lambda app, args=None: launch(app, args),
                                                 mcp=getattr(self.desktop, 'mcp', None)),
                lock_path=self.lock_path or lumen_mcp.default_runtime_dir() / 'locked'))
        elif doors.there(self.desktop, 'assistant'):
            # Shares path checks and running-app navigation with the Assistant chips.
            self._start(hit['app'], lambda _launch: self.desktop.assistant.activate_outcome('', outcome))
        else:
            kind = hit['kind']
            if kind == 'note':
                args = [hit['path']]
            elif kind == 'pdf':
                args = ['-Document', hit['path'], '-Page', str(hit['page'])]
            else:
                args = ['-SelectRecording' if kind == 'recording' else '-SelectArticle', hit['item_id'] or hit['title']]
                if hit['seek_seconds'] is not None:
                    args += ['-SeekSeconds', f"{hit['seek_seconds']:.2f}"]
            self.launch(hit['app'], args)

    def launch(self, app: str, args) -> None:
        try:
            self.desktop.open(app, args=args)
        except (KeyError, OSError):
            self.desktop.settings.error(f'Could not open {app}. Check that it is installed.')

    def _start(self, app: str, job) -> None:
        self._turn += 1
        self.busy += 1
        turn = self._turn

        def current():
            return turn == self._turn and not self.locked()

        def on_main(name, args=None):
            GLib.idle_add(lambda: (current() and self.launch(name, args), False)[1])

        def slow():
            waiting.clear()
            if current():
                self._say(app)
            return False
        waiting = [GLib.timeout_add(SAY_AFTER_MS, slow)]

        def done(error):
            self.busy -= 1
            if waiting:
                GLib.source_remove(waiting.pop())
            if error and current():
                self.desktop.settings.error(error)
            return False

        def work():
            try:
                reply = job(on_main)
                error = reply.get('error') if isinstance(reply, dict) and not reply.get('ok') else ''
            except (OSError, RuntimeError, ValueError) as failure:
                error = str(failure)
            GLib.idle_add(done, error)
        threading.Thread(target=work, name='lumen-open', daemon=True).start()

    def _say(self, app: str) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            from media_keys import OSD_TIMEOUT_MS, OsdState
            layers.show_osd(OsdState(icon='content-loading', title=app, subtitle='Waiting for it to answer…',
                                     muted=True), OSD_TIMEOUT_MS)
