# SPDX-License-Identifier: GPL-2.0-or-later
"""The interactive user's command surface. Never dispatch agent tools or shell text."""
import json
from pathlib import Path

from console_events import Subscriptions
from capture_cli import SeatServer, REPLY_LIMIT
import console_image


def applications(desktop, argv):
    launcher = desktop.launcher
    apps = {key: info.get_display_name() for key, info in launcher.catalog.apps.items()}
    if argv[0] == 'apps':
        query = ' '.join(argv[1:]).casefold()
        rows = [{'id': key, 'name': name} for key, name in apps.items()
                if query in name.casefold() or query in key.casefold()]
        rows.sort(key=lambda row: row['name'].casefold())
        return dict(apps=rows, lines=[f"{r['name']}   {r['id']}" for r in rows] or ['No matching apps.'])
    if len(argv) < 2:
        raise ValueError('Choose an app from /apps.')
    keys = []
    for arg in argv[1:]:
        query = arg.removeprefix('@')
        matches = [query] if query in apps else [k for k, v in apps.items() if v.casefold() == query.casefold()]
        if len(matches) != 1:
            raise ValueError(f'Choose an exact application name or ID from /apps for {arg}.')
        keys.append(matches[0])
    for key in dict.fromkeys(keys):
        launcher.activate_app(key)
    return dict(apps=keys, lines=[f'Opening {apps[k]}' for k in dict.fromkeys(keys)])


def assistant(broker, argv):
    verb, *args = argv
    if verb == 'ask':
        prompt = ' '.join(args).strip()
        if not prompt:
            raise ValueError('Enter a question to review in Assistant.')
        broker.show(prompt=prompt, new_thread=True)
        return dict(lines=['Draft opened in Assistant. Review it there before sending.'])
    if not args:
        broker.show()
        return dict(lines=['Opening Assistant'])
    threads = broker.ui_state_payload()['threads']
    searching = args[:1] == ['search']
    if searching:
        query = ' '.join(args[1:]).strip().casefold()
        if not query:
            raise ValueError('Use assistant search TEXT.')
        # Return the same metadata as list. Ignore drafts, tool output and reasoning.
        threads = [t for t in threads if query in t['title'].casefold() or any(
            m.get('role') in ('user', 'assistant') and query in str(m.get('text') or '').casefold()
            for m in t.get('messages', ()))]
    if args == ['list'] or searching:
        rows = [{k: t.get(k) for k in ('id', 'title', 'provider', 'model', 'effort', 'running')}
                for t in threads]
        return dict(threads=rows, lines=[f"{t['id']}   {t['title']} · {t['provider']}" for t in rows]
                    or ['No matching conversations.' if searching else 'No conversations yet.'])
    if len(args) == 2 and args[0] in ('open', 'read'):
        thread = next((t for t in threads if t['id'] == args[1]), None)
        if thread:
            if args[0] == 'open':
                broker.show(thread_id=thread['id'])
                return dict(lines=['Opening the conversation in Assistant'])
            rows = [{'role': m.get('role'), 'text': str(m.get('text') or '')[-2000:]}
                    for m in thread['messages'][-6:]]
            return dict(messages=rows, running=thread['running'],
                        lines=[f"{m['role']}   {m['text']}" for m in rows] or ['No messages yet.'])
    raise ValueError('Use assistant list, then assistant open ID or assistant read ID.')


def window_apps(windows):
    """Which processes have a window, and whether each answered the desktop. No titles.

    The compositor asks a window when it is clicked or told to close, and marks one that stays silent. One
    window that does not answer is enough for its process.
    """
    responding = {}
    for window in windows:
        pid = window.get('pid')
        if isinstance(pid, int) and pid > 1:
            responding[pid] = responding.get(pid, True) and window.get('unresponsive') is not True
    return {'windows': [{'pid': pid, 'responding': answers} for pid, answers in responding.items()]}


def paused_unit(name):
    """The unit Activity Monitor paused, or '' for a process it stopped by itself."""
    import re
    if name == '-':
        return ''
    if not re.fullmatch(r'[A-Za-z0-9:_.@\\-]{1,240}\.(scope|service)', name):
        raise ValueError('Invalid command arguments.')
    return name


class ConsoleServer(SeatServer):
    schedule_source = None
    paused = None       # see paused_apps, made when Activity Monitor first pauses something

    def __init__(self, desktop, programs, glib):
        self.desktop = desktop
        self.programs = programs
        self.events = Subscriptions(self)
        self.local_plans = {}
        super().__init__(glib, 'console')
        from console_automation import Scheduler
        self.scheduler = Scheduler(desktop)
        self._watch_schedules()

    def _watch_schedules(self):
        """Look at the schedules every 2 seconds, for as long as there are any.

        A console asks for the status just before it arms one, so a request is what
        starts this again. Without schedules an idle desktop is left alone.
        """
        self.quiet_ticks = 0
        if self.schedule_source is None:
            self.schedule_source = self.glib.timeout_add_seconds(2, self._schedule_tick)

    def _schedule_tick(self):
        self.scheduler.tick()
        self.quiet_ticks = self.quiet_ticks + 1 if self.scheduler.idle else 0
        if self.quiet_ticks < 5:
            return True
        self.schedule_source = None
        return False

    def shutdown(self):
        if self.schedule_source is not None:
            self.glib.source_remove(self.schedule_source)
        super().shutdown()

    def _close(self, peer):
        cancel = self.local_plans.pop(peer, None)
        if cancel:
            cancel.set()
        self.events.remove(peer)
        super()._close(peer)

    def _receive(self, fd, condition, peer):
        def done(result=None, error=None):
            if peer not in self.clients:
                return
            if self.desktop.capture.locked() or self.desktop.file_manager._session_modal_blocking():
                error = 'Unlock the desktop or finish the session dialog first.'
            reply = {'error': error} if error else {'result': result}
            if len(json.dumps(reply).encode()) > REPLY_LIMIT:
                reply = {'error': 'Too many results. Narrow your search or open the app.'}
            self._reply(peer, **reply)

        try:
            if peer in self.waiters:
                raise EOFError
            argv, image = console_image.receive(peer)
            if not isinstance(argv, list) or not 1 <= len(argv) <= 64 or not all(
                    isinstance(v, str) and '\0' not in v for v in argv):
                raise ValueError('Invalid command arguments.')
            if argv[0] not in ('_window_apps', '_app_paused', '_app_resumed'):  # Activity Monitor never asks for a schedule.
                self._watch_schedules()
            if self.desktop.capture.locked() or self.desktop.file_manager._session_modal_blocking():
                raise ValueError('Unlock the desktop or finish the session dialog first.')
            if image is not None:
                done(self.desktop.assistant.send_prompt(argv[2], argv[4], console_revision=argv[3],
                                                        console_image=image))
            elif argv[0] == '_selection':
                import console_selection_context_service
                self.waiters.add(peer)
                console_selection_context_service.dispatch(self.desktop, peer, argv[1:], done)
            elif argv[0] == '_local_plan' and len(argv) == 3:
                import threading
                import console_inference
                self.waiters.add(peer)
                cancelled = self.local_plans[peer] = threading.Event()

                def draft():
                    try:
                        text = console_inference.propose(argv[1], argv[2], cancelled.is_set)
                        self.glib.idle_add(done, text)
                    except (OSError, ValueError, RuntimeError) as exc:
                        self.glib.idle_add(done, None, str(exc))

                threading.Thread(target=draft, daemon=True).start()
            elif argv == ['_window_apps']:
                self.waiters.add(peer)
                self.desktop.switcher.snapshot_session(lambda windows: done(
                    window_apps(windows or []), None if windows is not None else 'The desktop did not answer.'))
            elif argv[0] in ('_app_paused', '_app_resumed') and len(argv) >= 2:
                unit, pids = paused_unit(argv[1]), [int(v) for v in argv[2:] if v.isdigit()]
                if self.paused is None:
                    import paused_apps
                    self.paused = paused_apps.PausedApps(self.desktop.switcher)
                if argv[0] == '_app_resumed':
                    done(self.paused.resumed(unit, pids) or {})
                else:
                    self.waiters.add(peer)
                    self.paused.pause(unit, pids, lambda: done({}))
            elif argv[0] == '_subscribe' and len(argv) == 2:
                self.events.add(peer, argv[1])
            elif (argv[0] in ('windows', 'workspace', 'scene', 'undo', '_plan_scene') or
                  (len(argv) == 3 and argv[:2] == ['_plan', 'undo'] and argv[2].startswith('scene-'))):
                import console_scenes
                self.waiters.add(peer)
                console_scenes.dispatch(self.desktop, argv, done)
            else:
                done(self.handle(argv))
        except EOFError:
            self._close(peer)
        except (ValueError, OSError, RuntimeError) as exc:
            done(error=str(exc) or 'Invalid command.')
        except Exception as exc:
            # Do not log arguments, which can contain private paths or draft text.
            done(error=f'Desktop command failed ({type(exc).__name__}).')
        return peer in self.clients

    def handle(self, argv):
        import console_services
        d = self.desktop
        if argv == ['_summon_target']:
            return d.summon.target() if getattr(d, 'summon', None) and not d.notifications.private() else {}
        if argv[0] == '_models':
            import console_models_service
            return console_models_service.handle(d, argv[1:])
        if argv[0] == '_inbox':
            import console_inbox_service
            return console_inbox_service.handle(d, argv[1:])
        if argv[0] == '_today':
            import console_today_service
            return console_today_service.handle(d, argv[1:])
        if argv == ['_model_status'] or (len(argv) == 2 and argv[0] == '_model_unload'):
            import local_models
            return local_models.monitor(argv[1] if len(argv) == 2 else None)
        if argv[0] in console_services.COMMAND_HELP:
            return console_services.handle(d, argv)
        if argv[0] in ('open', 'apps'):
            return applications(d, argv)
        if argv[0] == '_plan':
            import console_plan_guard
            return console_plan_guard.handle(d, self.programs, argv[1:])
        if argv[0] == '_find':
            import console_recall
            return console_recall.handle(d, argv[1:])
        if argv[0] == '_chat':
            return d.assistant.console_request(argv[1:])
        if argv[0] in ('assistant', 'ask'):
            return assistant(d.assistant, argv)
        if argv[0] == 'widgets':
            import console_widgets
            return console_widgets.handle(d, argv[1:])
        if argv == ['clipboard']:
            d.clipboard.show()
            return dict(lines=['Opening Clipboard History'])
        if argv == ['capture']:
            d.capture.show_dialog()
            return dict(lines=['Opening Screenshots & Recording'])
        if len(argv) == 2 and argv[0] in ('files', 'edit'):
            path = Path(argv[1])
            if not path.is_absolute():
                raise ValueError('Expected an absolute path.')
            if argv[0] == 'files' and 'Files' in self.programs:
                d.file_manager.dispatch_files([path.as_uri()], action=None if path.is_dir() else 'select')
            elif argv[0] == 'edit' and 'Editor' in self.programs and path.is_file():
                d.open('Editor', args=[str(path)])
            else:
                raise ValueError('The app or file is unavailable.')
            return dict(path=str(path), lines=[f'Opening {path}'])
        raise ValueError('Unknown command. Use lumen help.')
