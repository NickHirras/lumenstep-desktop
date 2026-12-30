# SPDX-License-Identifier: GPL-2.0-or-later
"""Assistant, desktop widgets and desktop tools, each behind a door until it is asked for. See doors.py."""
import json
import os
from pathlib import Path

from doors import Door, runtime_dir
import screen_time


def _data():
    override = os.environ.get('XDG_DATA_HOME')
    return Path(override) if override else Path.home() / '.local/share'


def _state():
    override = os.environ.get('XDG_STATE_HOME')
    return Path(override) if override else Path.home() / '.local/state'


def has_personal_reminders(path):
    """Whether any Personal App has an active scheduled reminder waiting while closed."""
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
        return bool(isinstance(data, dict) and data.get('reminders'))
    except (OSError, ValueError):
        return False


def has_schedule(threads):
    """Whether a conversation sends or drafts something by itself, which needs Assistant from the first minute."""
    try:
        return b'"schedule"' in threads.read_bytes()
    except OSError:
        return False


def has_widgets(folder):
    try:
        return bool(json.loads((folder / 'registry.json').read_text(encoding='utf-8')).get('widgets'))
    except (OSError, ValueError, AttributeError):
        return False


class WidgetDoor(Door):
    """Screen Time counts from the first day, so that much runs without the service."""
    def __init__(self, alone, *args, **kwargs):
        self.alone = alone
        super().__init__(*args, **kwargs)

    def tell(self, name, *args, remember=False):
        if self.service is None and name == 'on_lock_changed' and args[0]:
            self.alone.tracker.pause()
        super().tell(name, *args, remember=remember)

    def shutdown(self):
        if self.service is None:
            self.alone.hand_over().pause()
        super().shutdown()


def doors(desktop, root, out, theme, personal):
    run = runtime_dir()
    alone = screen_time.Alone(
        desktop.switcher, Path.home() / screen_time.SCREEN_TIME_STORE_REL if personal else None,
        locked=(run / 'locked').exists)

    def tools(server):
        from lumen_mcp import MCPController
        return MCPController(desktop, personal=personal, on_change=desktop._desktop_tools_changed, server=server)

    def assistant(server):
        from assistant_broker import AssistantBroker
        return AssistantBroker(desktop, root=root, out_dir=out, theme=theme, personal=personal, server=server,
                               on_change=lambda: desktop.settings.publish() if desktop.settings.channel else None)

    def widgets(server):
        from widgets import WidgetBroker
        return WidgetBroker(desktop, root=root, out_dir=out, theme=theme, personal=personal, server=server,
                            screen_time=alone.hand_over())

    def personal_reminders(server):
        from personal_reminders import PersonalRemindersService
        return PersonalRemindersService(desktop, server=server, store_path=reminders_file)

    threads = _data() / 'lumenstep/assistant/threads.json'
    placed = Path(os.environ.get('LUMEN_WIDGETS_DIR') or _data() / 'lumenstep/widgets')
    reminders_file = _state() / 'lumenstep/personal-app-reminders.json'
    asks = ('show-widgets', 'show-widgets-create', 'toggle-widgets-peek', 'import-widget-path', 'drain-widget-requests')
    # A program that finds no widget service leaves its request in the runtime folder of the account.
    queues = {run, Path(os.environ.get('XDG_RUNTIME_DIR') or run)}
    return {
        'mcp': Door('lumen_mcp', tools, run / 'lumen-mcp.sock', backlog=16),
        'assistant': Door('assistant_broker', assistant, run / 'lumen-assistant.sock', asked_by=[out / 'show-assistant'],
                          needed=personal and has_schedule(threads)),
        'widgets': WidgetDoor(alone, 'widgets', widgets, run / 'lumen-widgets.sock',
                              asked_by=[*(out / name for name in asks), run / 'lumen-widget-drag.json',
                                        *(folder / 'lumen-widgets-pending.jsonl' for folder in queues)],
                              needed=personal and has_widgets(placed)),
        'personal_reminders': Door('personal_reminders', personal_reminders, run / 'lumen-personal-reminders.sock',
                                   asked_by=[reminders_file],
                                   needed=personal and has_personal_reminders(reminders_file)),
    }
