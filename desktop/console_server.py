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


class ConsoleServer(SeatServer):
    def __init__(self, desktop, programs, glib):
        self.desktop = desktop
        self.programs = programs
        self.events = Subscriptions(self)
        super().__init__(glib, 'console')
        from console_automation import Scheduler
        self.scheduler = Scheduler(desktop)
        self.schedule_source = glib.timeout_add_seconds(2, self.scheduler.tick)

    def shutdown(self):
        self.glib.source_remove(self.schedule_source)
        super().shutdown()

    def _close(self, peer):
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
            if self.desktop.capture.locked() or self.desktop.file_manager._session_modal_blocking():
                raise ValueError('Unlock the desktop or finish the session dialog first.')
            if image is not None:
                done(self.desktop.assistant.send_prompt(argv[2], argv[4], console_revision=argv[3],
                                                        console_image=image))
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
        if argv[0] in console_services.COMMAND_HELP:
            return console_services.handle(d, argv)
        if argv[0] in ('open', 'apps'):
            return applications(d, argv)
        if argv[0] == '_plan':
            import console_plan_guard
            return console_plan_guard.handle(d, self.programs, argv[1:])
        if argv[0] == '_chat':
            return d.assistant.console_request(argv[1:])
        if argv[0] in ('assistant', 'ask'):
            return assistant(d.assistant, argv)
        if argv[0] == 'widgets':
            wb = getattr(d, 'widgets', None)
            if wb is None:
                raise RuntimeError('Desktop Widgets service is unavailable.')
            sub = argv[1:]
            if not sub or sub == ['browse']:
                wb.show_browser()
                return dict(lines=['Opening Browse Widgets'])
            if sub == ['list']:
                snap = wb.snapshot_for_ui()
                rows = snap.get('widgets') or []
                lines = [f"{r['widget_id']}   {r['name']} ({r['size']}) · ({r['x']}, {r['y']})" for r in rows]
                return dict(widgets=rows, lines=lines or ['No widgets placed on the desktop.'])
            if sub == ['peek']:
                wb.toggle_quick_peek()
                return dict(lines=['Toggled Widgets Quick Peek'])
            if sub[0] == 'create':
                prompt = ' '.join(sub[1:]).strip()
                if prompt:
                    res = wb.generate_studio_draft(prompt, refine=False)
                    wb.show_studio(mode='create')
                    return dict(draft=res.get('bundle'), lines=[res.get('summary') or 'Opened Create My Widget draft.'])
                wb.show_studio(mode='create')
                return dict(lines=['Opening Create My Widget Studio'])
            if len(sub) == 2 and sub[0] == 'remove':
                res = wb.remove_widget(sub[1])
                if not res.get('ok'):
                    raise ValueError(str(res.get('error') or 'Could not remove widget.'))
                return dict(removed=sub[1], lines=[f"Removed widget {sub[1]}"])
            raise ValueError('Use widgets list, browse, create [PROMPT], peek or remove ID.')
        if argv == ['clipboard']:
            d.clipboard.show()
            return dict(lines=['Opening Clipboard History'])
        if argv == ['capture']:
            d.capture.show_dialog()
            return dict(lines=['Opening Screenshot & Recording'])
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
