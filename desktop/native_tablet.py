# SPDX-License-Identifier: GPL-2.0-or-later
"""Policy for the native tablet navigation surface."""
import dock_place

ACTIONS = ('previous', 'next', 'home', 'overview')


def output_for(desktop, outputs):
    osk = getattr(desktop, 'osk', None)
    lock = getattr(desktop, 'lock_path', None)
    if osk is None or osk.as_tablet() is not True or (lock is not None and lock.exists()):
        return ''
    prefs = getattr(desktop, 'preferences', None)
    # A desktop-style dodging Dock owns the bottom edge for hover and reveal.
    if (getattr(prefs, 'tablet_dock', None) == 'desktop'
            and getattr(prefs, 'dodge', False) and dock_place.position(desktop) == 'bottom'):
        return ''
    return next((name for name in outputs
                 if dock_place.tablet_policy(desktop, name) is not None), '')


class NativeTablet:
    def __init__(self, layers):
        self.desktop = layers.desktop
        self.layers = layers
        self.output = ''

    def sync(self):
        output = output_for(self.desktop, self.layers.sizes)
        if output != self.output:
            self.output = output
            self.layers.send('tabletHandle', output=output)

    def dispatch(self, message):
        output = message.get('output')
        action = message.get('action')
        if (output and output == self.output == output_for(self.desktop, self.layers.sizes)
                and action in (*ACTIONS, 'preview') and not getattr(getattr(self.desktop, 'tile_pairs', None), '_drag', None)):
            if action == 'preview':
                self.desktop.tablet_gesture(action, output, message.get('serial'))
            else:
                self.desktop.tablet_gesture(action, output)
