# SPDX-License-Identifier: GPL-2.0-or-later
"""Present compositor and session prompts through the AppKit helper.

The service retains ownership of the sockets, timers, and recovery data. A
reply is valid only for a particular presentation, even if the same app
hangs again or a different window takes its place in the switcher.
"""
from collections import Counter
from dataclasses import asdict

from gi.repository import Gdk, Gtk

from native_controls import artwork
from arrangements import group_icon
from session_restore import MAX_PROMPT_ICONS, PROMPT_ICON_SIZE
from switcher import clean_window_subtitle, short_tile_label
from unresponsive import ICON_SIZE
from force_quit import ICON_SIZE as FORCE_QUIT_ICON_SIZE


class NativeDialogs:
    def __init__(self, layers):
        self.layers = layers
        self.desktop = layers.desktop
        self.serial = 0
        self.visible = {}
        self.tiles = None
        self.on_confirm = None

    def show(self, name, **fields):
        appearance = self.desktop.settings.appearance
        p = appearance.effective_palette()
        self.serial += 1
        self.visible[name] = self.serial
        self.layers.send('dialog', name=name, serial=self.serial, font=appearance.state['font_family'],
                         surface=(*p['card_bg'], .96), border=(*p['card_border'], .8),
                         ink=(*p['fg_primary'], 1), muted=(*p['fg_secondary'], 1),
                         accent=(*p['accent'], 1), dark=int(p.get('scheme') == 'dark'), **fields)

    def hide(self, name):
        if self.visible.pop(name, None) is not None:
            self.layers.send('dialog', name=name, hide=True)
        if name == 'switcher':
            self.tiles = None

    def switcher(self, s):
        # Selection-only updates do not need to re-encode or send the icons.
        layout = s.layout
        props = dict(output=s.output_name, selected=s.selected, scroll=s.target_scroll,
                     width=layout.canvas_w, height=layout.canvas_h, layout=asdict(layout),
                     animate=Gtk.Settings.get_default().get_property('gtk-enable-animations'))
        scale = self.layers.scales.get(s.output_name, 1)
        signature = (s.output_name, scale, layout, s.windows, s.resolver.settings_icon_ink())
        if self.tiles != signature:
            self.tiles = signature
            apps = [s.resolver.display_name(w.get('app_id', ''), w.get('title', ''), w.get('instance', ''))
                    for w in s.windows]
            counts = Counter(apps)
            tiles = []
            for i, (app, w) in enumerate(zip(apps, s.windows)):
                app_id, title = w.get('app_id', ''), w.get('title', '')
                subtitle = clean_window_subtitle(app, title, app_id)
                tag = short_tile_label(subtitle, title, f'#{i + 1}') if counts[app] > 1 else ''
                icon = s.resolver.icon_surface(app_id, app, layout.icon_size, scale, w.get('instance', ''))
                if w.get('group'):
                    icon = group_icon(s.resolver, w['group'], layout.icon_size, scale)
                    app = ' + '.join(s.resolver.display_name(m['app'], '') for m in w['group'])
                    subtitle, tag = 'Down to choose a window', ''
                tiles.append(dict(title=app, subtitle=subtitle, tag=tag, image=artwork(icon),
                                  minimized=bool(w.get('minimized')), focused=bool(w.get('focused')),
                                  hung=bool(w.get('unresponsive'))))
            props['tiles'] = tiles
        s.scroll = s.target_scroll
        self.show('switcher', **props)

    def prompt(self, overlay, left, top):
        p, layout = overlay.prompt, overlay.layout
        icon = overlay.resolver.icon_surface(p.app_id, p.app_name, ICON_SIZE, self.layers.scales.get(p.output, 1))
        self.show('force', output=p.output, left=left, top=top, width=layout.surface_w,
                  height=layout.surface_h, layout=asdict(layout), image=artwork(icon),
                  confirm=p.reason == 'force_quit')

    def offer_logout(self, title, body, primary, *, terminal_jobs=None, terminal_jobs_more=0):
        if 'logout' not in self.visible:
            window = next((w for w in self.desktop.switcher.live_windows if w.get('focused')), {})
            jobs = list(terminal_jobs or ())[:3]
            more = max(0, int(terminal_jobs_more or 0))
            height = 218
            extra = {}
            if jobs:
                if len(jobs) == 1 and more == 0:
                    height = 280
                else:
                    height = 218 + 26 + 36 * len(jobs) + (24 if more else 0) + 18
                extra['terminalJobs'] = jobs
                if more:
                    extra['terminalJobsMore'] = more
            self.show('logout', width=460, height=height, title=title, body=body, primary=primary,
                      output=window.get('output') or '', **extra)

    def confirm_loss(self, title, body, primary, on_confirm):
        """Ask before something is gone for good. Only the red button itself says yes."""
        self.on_confirm = on_confirm
        window = next((w for w in self.desktop.switcher.live_windows if w.get('focused')), {})
        self.show('confirm', width=460, height=218, title=title, body=body, primary=primary, danger=1,
                  output=window.get('output') or '')

    def offer_force_quit(self, controller):
        window = next((w for w in getattr(getattr(self.desktop, 'switcher', None), 'live_windows', ()) or () if w.get('focused')), {})
        output = window.get('output') or next(iter(self.layers.sizes), '')
        out_w, out_h = 1440, 900
        if output and output in self.layers.sizes:
            out_w = int(self.layers.sizes[output][0] or 1440)
            out_h = int(self.layers.sizes[output][1] or 900)
        scale = self.layers.scales.get(output, 1)
        resolver = getattr(getattr(self.desktop, 'switcher', None), 'resolver', None)

        rows = []
        for entry in controller.entries:
            img = ''
            if resolver is not None and (entry.app_id or entry.kind == 'app'):
                icon = resolver.icon_surface(entry.app_id, entry.name, FORCE_QUIT_ICON_SIZE, scale, entry.instance)
                img = artwork(icon)
            rows.append(dict(
                key=entry.key,
                name=entry.name,
                detail=entry.detail_text(),
                memory=entry.memory_text,
                unresponsive=1 if entry.unresponsive else 0,
                paused=1 if entry.paused else 0,
                kind=entry.kind,
                image=img,
            ))

        low_mem = controller.mode == 'low_memory'
        title = 'Running Low on Memory' if low_mem else 'Force Quit Applications'
        subtitle = (
            'Force quit an app you aren\u2019t using to free memory.'
            if low_mem
            else 'Choose an app that is not responding or using too much memory.'
        )

        confirm = None
        if controller.confirm_target is not None:
            t = controller.confirm_target
            cimg = ''
            if resolver is not None and (t.app_id or t.kind == 'app'):
                cicon = resolver.icon_surface(t.app_id, t.name, ICON_SIZE, scale, t.instance)
                cimg = artwork(cicon)
            confirm = dict(
                name=t.name,
                heading=f'Force quit {t.name}?',
                body=f'Unsaved changes in {t.name} will be lost.',
                detail=t.confirm_detail(),
                image=cimg,
            )

        width = max(320, min(480, out_w - 32))
        # Fixed list height across live 2s refreshes; compact card height for inline confirmation.
        height = 224 if confirm is not None else max(300, min(416, out_h - 64))
        has_activity = int(hasattr(self.desktop, 'open_activity') and 'Activity Monitor' in getattr(self.layers, 'programs', {}))

        payload = dict(
            output=output,
            width=width,
            height=height,
            title=title,
            subtitle=subtitle,
            lowMemory=1 if low_mem else 0,
            memorySummary=controller.memory_status.summary_text(),
            rows=rows,
            selected=int(controller.selected_index),
            status=controller.status_text,
            hasActivity=has_activity,
        )
        if confirm is not None:
            payload['confirm'] = confirm
        self.show('forceQuit', **payload)

    def offer_capture_resume(self, title, body, *, primary='Stop & Save', secondary='Keep Paused', tertiary=None):
        window = next((w for w in getattr(getattr(self.desktop, 'switcher', None), 'live_windows', ()) or () if w.get('focused')), {})
        output = window.get('output') or next(iter(self.layers.sizes), '')
        extra = {}
        width = 460
        if tertiary:
            extra['tertiary'] = tertiary
            width = 500
        self.show(
            'captureResume',
            width=width,
            height=236,
            title=title,
            body=body,
            primary=primary,
            secondary=secondary,
            output=output,
            **extra,
        )

    def offer_restore(
        self,
        title,
        body,
        apps,
        *,
        primary='Restore',
        secondary='Start Fresh',
        recap=None,
        can_brief=False,
    ):
        display = Gdk.Display.get_default()
        mon_scale = display.get_monitor(0).get_scale_factor() if display and display.get_n_monitors() else 1
        scale = max(self.layers.scales.values(), default=max(1, mon_scale))
        limit = MAX_PROMPT_ICONS if len(apps) <= MAX_PROMPT_ICONS else MAX_PROMPT_ICONS - 1
        more = max(0, len(apps) - limit)
        resolver = self.desktop.switcher.resolver
        items = [
            dict(
                label=label,
                count=int(count),
                image=artwork(resolver.icon_surface(app_id, label, PROMPT_ICON_SIZE, scale)),
            )
            for _, app_id, label, count in apps[:limit]
        ]
        recap_rows = []
        if isinstance(recap, dict) and not recap.get('empty', True):
            if recap.get('schedule'):
                recap_rows.append({'heading': "Today's Schedule", 'lines': list(recap['schedule'][:3])})
            if recap.get('unfinished'):
                recap_rows.append({'heading': 'Unfinished Work', 'lines': [' \u00b7 '.join(recap['unfinished'])]})
            if recap.get('scenes'):
                recap_rows.append({'heading': 'Saved Scenes', 'lines': [', '.join(recap['scenes'][:3])]})

        extra_height = 0
        if recap_rows:
            extra_height = 16
            for sec in recap_rows:
                extra_height += 18 + 18 * len(sec['lines']) + 6

        output = next(iter(self.layers.sizes), '')
        extra_fields = {}
        if recap_rows:
            extra_fields['recapRows'] = recap_rows
        if can_brief:
            extra_fields['canBrief'] = 1
            extra_fields['briefLabel'] = 'Brief Me\u2026'
        self.show(
            'restore',
            width=460,
            height=278 + extra_height,
            title=title,
            body=body,
            primary=primary,
            secondary=secondary,
            items=items,
            more=more,
            output=output,
            **extra_fields,
        )

    def dispatch(self, message):
        name, action = message.get('name'), message.get('action')
        if name == 'overview':
            # Typing and dragging can span several model refreshes within one opening.
            overview = self.desktop.switcher.overview
            serial = int(message.get('serial') or 0)
            if overview.is_open and overview._open_serial <= serial <= self.visible.get(name, -1):
                overview.dispatch_native(message)
            return
        if name not in self.visible or message.get('serial') != self.visible[name]:
            return
        if name == 'switcher':
            s = self.desktop.switcher
            index = message.get('index')
            if action == 'cancel':
                s.send_command('cancel')
            elif type(index) is int:
                if action in ('commit', 'close') and 0 <= index < len(s.windows):
                    s.send_command(f'{action} {index}')
                elif action == 'step' and index in (-1, 1):
                    s.send_command(f'step {index}')
        elif name == 'forceQuit':
            fq = getattr(self.desktop, 'force_quit', None)
            if fq is not None:
                idx = message.get('index')
                fq.handle_action(str(action or ''), int(idx) if isinstance(idx, int) else 0)
        elif name == 'force':
            overlay = self.desktop.unresponsive
            if action == 'primary':
                overlay._activate_primary()
            elif action == 'cancel':
                overlay._activate_secondary()
        elif name == 'logout' and action in ('primary', 'cancel'):
            self.hide(name)
            self.desktop.leaving.answer(action == 'primary')
        elif name == 'logout' and action == 'terminal_show':
            self.hide(name)
            idx = message.get('index')
            self.desktop.leaving.show_terminal_job(idx if type(idx) is int else -1)
        elif name == 'confirm' and action in ('primary', 'cancel'):
            self.hide(name)
            confirmed, self.on_confirm = self.on_confirm, None
            if action == 'primary' and confirmed:
                confirmed()
        elif name == 'captureResume' and action in ('primary', 'cancel', 'brief'):
            self.hide(name)
            self.desktop.capture.answer_resume_prompt(action)
        elif name == 'restore' and action in ('primary', 'cancel', 'brief'):
            self.hide(name)
            if action == 'brief':
                self.desktop.workspace.answer_prompt(True, brief_me=True)
            else:
                self.desktop.workspace.answer_prompt(action == 'primary')
