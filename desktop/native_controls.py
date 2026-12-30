# SPDX-License-Identifier: GPL-2.0-or-later
"""Adapt the existing status notifier, capture and Settings services to AppKit."""
import base64
from functools import lru_cache
from io import BytesIO

import cairo
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
from gi.repository import Gdk, GLib, Gtk

import media
from capture import (
    clamp_region_to_outputs,
    draw_private_icon,
    draw_recording_cam_icon,
    draw_recording_mic_icon,
    draw_recording_pause_icon,
    draw_tray_icon,
)


def artwork(surface):
    data = BytesIO()
    surface.write_to_png(data)
    return base64.b64encode(data.getvalue()).decode('ascii')


@lru_cache(maxsize=32)
def camera_icon(state, countdown, phase):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 44, 44)
    surface.set_device_scale(2, 2)
    draw_tray_icon(cairo.Context(surface), 22, 22, state, countdown, phase)
    return artwork(surface)


@lru_cache(maxsize=16)
def recording_mic_icon(level_step, muted):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 44, 44)
    surface.set_device_scale(2, 2)
    draw_recording_mic_icon(cairo.Context(surface), 22, 22, level_step, muted)
    return artwork(surface)


@lru_cache(maxsize=4)
def recording_cam_icon(hidden):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 44, 44)
    surface.set_device_scale(2, 2)
    draw_recording_cam_icon(cairo.Context(surface), 22, 22, hidden)
    return artwork(surface)


@lru_cache(maxsize=1)
def private_icon():
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 44, 44)
    surface.set_device_scale(2, 2)
    draw_private_icon(cairo.Context(surface), 22, 22)
    return artwork(surface)


@lru_cache(maxsize=4)
def recording_pause_icon(paused):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 44, 44)
    surface.set_device_scale(2, 2)
    draw_recording_pause_icon(cairo.Context(surface), 22, 22, paused)
    return artwork(surface)


@lru_cache(maxsize=128)
def themed_icon(name):
    # Preserve full-colour app icons. Symbolic glyphs use the bar's ink and dark-panel status tokens.
    info = Gtk.IconTheme.get_default().lookup_icon_for_scale(
        name, 18, 2, Gtk.IconLookupFlags.FORCE_SIZE)
    if info:
        try:
            white = Gdk.RGBA(1, 1, 1, 1)
            success = Gdk.RGBA(0x73 / 255, 0xDE / 255, 0xAD / 255, 1)
            warning = Gdk.RGBA(0xFF / 255, 0xCB / 255, 0x80 / 255, 1)
            error = Gdk.RGBA(0xFF / 255, 0x9B / 255, 0xA9 / 255, 1)
            pix, _ = info.load_symbolic(white, success, warning, error)
            return artwork(Gdk.cairo_surface_create_from_pixbuf(pix, 2, None))
        except GLib.Error:
            pass
    if name != 'application-x-executable-symbolic':
        return themed_icon('application-x-executable-symbolic')
    return ''


def indicator(key, model):
    if model.pixbuf is not None:
        icon = artwork(Gdk.cairo_surface_create_from_pixbuf(model.pixbuf, 1, None))
    else:
        icon = themed_icon(model.icon)
    return dict(key=key, title=model.title, image=icon, size=18)


def media_sections(data):
    result = []
    for kind, title, empty in (('sink', 'Output', 'No audio output'),
                               ('source', 'Input', 'No microphone'),
                               ('webcam', 'Webcam', 'No camera')):
        group = data.get(kind) or {}
        selected = group.get('selected') or {}
        selected_id = selected.get('id', '')
        ordered = media.sort_devices_for_display(list(group.get('devices', ())), selected_id)
        devices = [dict(id=d['id'], label=d['label'], available=d.get('available', True))
                   for d in ordered]
        result.append(dict(key=kind, title=title, devices=devices, selected=selected_id,
                           label=selected.get('label') or ('Choose device' if devices else empty),
                           instance=selected['index'] if type(selected.get('index')) is int else -1,
                           canTest=bool(group.get('can_test')), testing=bool(group.get('testing')),
                           autoLeveling=bool(group.get('auto_leveling') and group.get('testing')),
                           testStage=str(group.get('test_stage') or ''),
                           available=selected.get('available', True), error=group.get('error', ''),
                           volume=selected.get('volume', 0), mute=bool(selected.get('mute'))))
    return result


def captions_state(desktop):
    captions = getattr(desktop, 'captions', None)
    if getattr(captions, '_is_captions_controller', False) is True:
        return captions.media_control_state()
    data = getattr(getattr(desktop, 'settings', None), 'data', None)
    if isinstance(data, dict) and isinstance(data.get('captions'), dict):
        raw = data['captions']
        enabled = bool(raw.get('enabled'))
        src = raw.get('source') if raw.get('source') in ('system', 'microphone') else 'system'
        src_label = 'Mic' if src == 'microphone' else 'System Audio'
        return {
            'enabled': enabled,
            'source': src,
            'sourceLabel': src_label,
            'subtitle': str(raw.get('subtitle') or (f'On · {src_label}' if enabled else 'Off · Super+Shift+C')),
        }
    return {
        'enabled': False,
        'source': 'system',
        'sourceLabel': 'System Audio',
        'subtitle': 'Off · Super+Shift+C',
    }


class NativePick:
    """One selection. Return only a known window or a bounded logical region."""
    def __init__(self, controls, mode, windows, outputs, done, *, allow_scroll=False, scroll=False):
        self.controls = controls
        self.mode, self.windows, self.outputs, self.done = mode, windows, outputs, done
        self.allow_scroll = bool(allow_scroll and mode == 'window')
        self.scroll = bool(scroll and self.allow_scroll)
        self.pick_point = None
        controls.pick = self
        controls.pick_id += 1
        extra = {}
        if self.allow_scroll:
            extra = {'allowScroll': True, 'scroll': self.scroll}
        controls.layers.send('controlCapture', serial=controls.pick_id, mode=mode,
                             windows=windows if mode == 'window' else [], outputs=outputs, **extra)

    def _finish(self, result):
        controls = self.controls
        if controls.pick is self:
            controls.pick = None
            if controls.desktop.layers is controls.layers:
                controls.layers.send('controlCapture', mode='hide')
            GLib.idle_add(self.done, result)

    def receive(self, message):
        if message.get('serial') != self.controls.pick_id:
            return
        index = message.get('index', -1)
        region = message.get('region', [])
        if self.mode == 'window' and type(index) is int and 0 <= index < len(self.windows):
            if self.allow_scroll and isinstance(message.get('scroll'), bool):
                self.scroll = bool(message['scroll'])
            pt = message.get('point')
            if isinstance(pt, list) and len(pt) == 2 and all(type(v) is int for v in pt):
                self.pick_point = (pt[0], pt[1])
            self._finish(self.windows[index])
        elif self.mode == 'color' and len(region) == 4 and all(type(v) is int for v in region):
            if region[2:] == [1, 1]:
                self.done(tuple(region))  # Hold the transparent surface until readback.
            else:
                self._finish(None)
        elif self.mode == 'selection' and len(region) == 4 and all(type(v) is int for v in region):
            rect = clamp_region_to_outputs(region, self.outputs)
            self._finish(rect if min(rect[2:]) >= 8 else None)
        else:
            self._finish(None)


class NativeControls:
    def __init__(self, layers):
        self.layers = layers
        self.desktop = layers.desktop
        self.output = self.sections = None
        self.serial = self.pick_id = 0
        self.pick = None

    def start_pick(self, mode, windows, outputs, done, *, allow_scroll=False, scroll=False):
        return NativePick(self, mode, windows, outputs, done, allow_scroll=allow_scroll, scroll=scroll)

    def _stop_media_tests(self):
        settings = self.desktop.settings
        settings.stop_microphone()
        stop_out = getattr(settings, 'stop_output', None)
        if callable(stop_out):
            stop_out()

    def reset(self):
        self.output = None
        self._stop_media_tests()
        if self.pick:
            self.pick._finish(None)

    def indicators(self):
        # The tray and Settings share one set of indicators across outputs.
        d = self.desktop
        settings = d.settings
        icons = []
        for key, item in d.tray.items.items():
            if item.indicator:
                icons.append(dict(indicator(key, item.indicator), trayMenu=bool(item.menu_path)))
        clipboard = getattr(d, 'clipboard', None)
        if clipboard and clipboard.indicator_visible() and clipboard.image is not None:
            icons.append(dict(key='clipboard', title=clipboard.indicator_label(),
                              hint=clipboard.indicator_tooltip(), size=20,
                              image=artwork(clipboard.image)))
        capture = d.capture
        cap_state = getattr(capture, 'state', None)
        demo = getattr(capture, 'demo', None)
        if demo and demo.visible():
            icons.append(dict(key='demoMode', title='Private Content Shown · Hide', short='Private Shown',
                              hint='Hide notifications, Assistant and other private content from the shared screen')
                         if demo.shown_to else
                         dict(key='demoMode', title='Demo Mode · Restore Privacy', short='Demo Mode',
                              hint='Restore Privacy without stopping the recording'))
        elif demo and demo.can_show():
            icons.append(dict(key='showPrivate', title='Private content is hidden · Show', text='Private', size=22,
                              hint='Show notifications, Assistant and other private content on the shared screen',
                              image=private_icon()))
        if cap_state == 'recording':
            inputs = getattr(capture, 'inputs', None) or {}
            if 'micAudio' in inputs:
                step, muted, m_cap, m_title = capture.mic_indicator()
                icons.append(dict(key='captureMic', title=m_title, text=m_cap, size=22,
                                  image=recording_mic_icon(step, muted)))
            if 'webcam' in inputs:
                hidden, c_cap, c_title = capture.cam_indicator()
                icons.append(dict(key='captureCam', title=c_title, text=c_cap, size=22,
                                  image=recording_cam_icon(hidden)))
        if cap_state in ('recording', 'paused'):
            paused, p_cap, p_title = capture.pause_indicator()
            icons.append(dict(key='capturePause', title=p_title, text=p_cap, size=22,
                              image=recording_pause_icon(paused)))
        if cap_state in ('countdown', 'recording', 'paused'):
            state, caption, title = capture.indicator()
            icons.append(dict(key='capture', title=title, text=caption, size=22,
                              image=camera_icon(state, capture.countdown_left, False)))
        return icons

    def tick(self):
        if self.output is None:
            return
        if self.output not in self.layers.sizes:
            self.output = None
            self._stop_media_tests()
            return
        sections = media_sections(self.desktop.settings.data)
        captions = captions_state(self.desktop)
        state = (sections, captions)
        if state != self.sections:
            self.sections = state
            self.layers.send('mediaControls', output=self.output, x=self.anchor,
                             serial=self.serial, sections=sections, captions=captions)

    def dispatch(self, message):
        if message['kind'] == 'powerControls':
            self.desktop.settings.power_controls.native(self.layers, message)
            return
        if message['kind'] == 'controlCapture':
            if self.pick:
                self.pick.receive(message)
            return
        if message['kind'] == 'mediaControls':
            self.media_action(message)
            return
        settings = self.desktop.settings
        key = message['key']
        button = message['button']
        if button not in (1, 2, 3, 4, 5):
            return
        if key == 'sound':
            if button == 1:
                self._stop_media_tests()
                self.serial += 1
                self.output = message['output']
                self.anchor = message['x']
                self.sections = None
                self.tick()
                settings.refresh()
            elif button in (4, 5):
                settings.step_output_volume(5 if button == 4 else -5)
        elif key == 'capture':
            if button == 1:
                self.desktop.capture.on_trigger()
        elif key == 'demoMode':
            if button == 1:
                self.desktop.capture.restore_privacy()
        elif key == 'showPrivate':
            if button == 1:
                self.desktop.capture.show_private()
        elif key == 'captureMic':
            if button == 1:
                self.desktop.capture.toggle_recording_mic_mute()
        elif key == 'captureCam':
            if button == 1:
                self.desktop.capture.toggle_recording_webcam()
        elif key == 'capturePause':
            if button == 1:
                self.desktop.capture.toggle_recording_pause()
        elif key == 'clipboard':
            if button == 1:
                self.desktop.clipboard.show()
            elif button == 3:
                settings.show('clipboard')
        elif key == 'battery':
            if button == 1:
                settings.power_controls.native(self.layers, message)
            elif button == 3:
                settings.show(6)
        elif key == 'network':
            if button == 1 and settings.network_applet:
                item = settings.network_applet
                return item.name, item.menu_path
            if button in (1, 3):
                settings.show()
        else:
            item = self.desktop.tray.items.get(key)
            if not item or not item.indicator:
                return
            if button in (4, 5):
                item.send('Scroll', GLib.Variant('(is)', (120 if button == 4 else -120, 'vertical')))
            elif item.menu_path and (button == 3 or (button == 1 and item.only_menu)):
                return item.name, item.menu_path
            else:
                item.activate(button)

    def media_action(self, message):
        if self.output is None or message.get('serial') != self.serial:
            return
        settings = self.desktop.settings
        action = message['action']
        if action == 'toggleCaptions':
            toggle_fn = getattr(settings, 'toggle_captions', None)
            if callable(toggle_fn):
                toggle_fn()
            else:
                captions = getattr(self.desktop, 'captions', None)
                if getattr(captions, '_is_captions_controller', False) is True:
                    captions.toggle()
            self.tick()
            return
        if action in ('dismiss', 'settings', 'playing'):
            self.output = None
            self._stop_media_tests()
            if action == 'playing':
                self.desktop.media_keys.playing.show()
            elif action == 'settings':
                settings.show(1)
            return

        kind, device = message['key'], message['device']
        group = settings.data.get(kind) or {}
        if action == 'device' and kind in ('sink', 'source', 'webcam'):
            if any(d['id'] == device and d.get('available', True) for d in group.get('devices', ())):
                settings.set_media_device(kind, device)
            return

        # A hotplug or default-device change during a drag must never direct
        # the edit to a different microphone or speaker.
        if kind not in ('sink', 'source') or device != (group.get('selected') or {}).get('id'):
            return
        if not device or not group['selected'].get('available', True):
            return
        if action in ('test', 'stopTest', 'autoLevel', 'cancelAutoLevel') and kind in ('sink', 'source'):
            stop_fn = settings.stop_output if kind == 'sink' else settings.stop_microphone
            start_fn = settings.test_output if kind == 'sink' else settings.test_microphone
            raw_idx = group['selected'].get('index')
            expected = raw_idx if type(raw_idx) is int else -1
            if action == 'stopTest':
                stop_fn()
            elif action == 'cancelAutoLevel' and kind == 'source':
                cancel_fn = getattr(settings, 'cancel_auto_level_microphone', stop_fn)
                cancel_fn()
            elif action == 'autoLevel' and kind == 'source':
                if (group.get('can_test') and not group.get('testing')
                        and message.get('value') == expected):
                    auto_fn = getattr(settings, 'auto_level_microphone', start_fn)
                    auto_fn()
            elif (group.get('can_test') and not group.get('testing')
                  and message.get('value') == expected):
                start_fn()
            return
        value = message['value']
        max_vol = media.max_volume_for_kind(kind)
        if action == 'volume' and type(value) is int and 0 <= value <= max_vol:
            settings.set_media_volume(kind, value)
        elif action == 'mute' and type(value) is bool:
            settings.set_media_mute(kind, value)
