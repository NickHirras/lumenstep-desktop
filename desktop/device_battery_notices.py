# SPDX-License-Identifier: GPL-2.0-or-later
"""When a device's low battery is said, once, and in which words.

docs/hig/README.md, Device batteries: each crossing downward gives one notice,
never repeated until the device has recovered and fallen again. The memory is
the caller's per-device `entry`, which it saves as JSON, so a wake, a new
session or a dismissal brings nothing back. Posting is the caller's.
"""

# docs/hig/tokens.json, power. Whether a reading is low or very low comes with the device.
RECOVER_PERCENT = 25

BUTTONS = {'mouse': 'Mouse Settings', 'keyboard': 'Keyboard Settings',
           'touchpad': 'Touchpad Settings', 'stylus': 'Stylus Settings'}
ICONS = {'mouse': 'input-mouse-symbolic', 'keyboard': 'input-keyboard-symbolic',
         'touchpad': 'input-touchpad-symbolic', 'stylus': 'input-tablet-symbolic',
         'headphones': 'audio-headphones-symbolic', 'speaker': 'audio-speakers-symbolic',
         'controller': 'input-gaming-symbolic', 'bluetooth': 'bluetooth-symbolic'}


def _recovered(device):
    if device.get('charging') is True:
        return True
    if device.get('steps'):
        return device.get('level') == 'good'
    capacity = device.get('capacity')
    return type(capacity) is int and capacity > RECOVER_PERCENT


def decide(entry: dict, device: dict | None) -> str | None:
    """'low' or 'critical' to post that notice, 'withdraw' to take it back, else None.

    `device` is None once it has left. What was noticed is kept then, so that
    coming back at the same level says nothing.
    """
    noticed = entry.get('noticed')
    if noticed not in ('low', 'critical'):
        noticed = ''
    if device is not None and (device.get('held') or device.get('unread')):
        return None
    entry['noticed'] = noticed
    if device is None:
        if not noticed:
            return None
        entry['away'] = True
        return 'withdraw'
    away = entry.pop('away', False)
    if _recovered(device):
        entry['noticed'] = ''
        # The notice of a device that left was taken back then.
        return 'withdraw' if noticed and not away else None
    if device.get('critical') and noticed != 'critical':
        entry['noticed'] = 'critical'
        return 'critical'
    if device.get('low') and not noticed:
        entry['noticed'] = 'low'
        return 'low'
    return None


def text(device: dict, stage: str) -> dict:
    """The words of the notice for `stage`, 'low' or 'critical'."""
    advice = ('Charge it soon.' if device.get('rechargeable')
              else 'Charge it or replace its batteries soon.')
    capacity = device.get('capacity')
    if type(capacity) is int and not device.get('steps'):
        advice = f'{capacity}% left. {advice}'
    level = 'very low' if stage == 'critical' else 'low'
    return {'summary': f'{device["name"]} battery is {level}', 'body': advice,
            'button': BUTTONS.get(device.get('category'), 'Bluetooth Settings'),
            'opens': device.get('opens')}


def key(device_id: str) -> str:
    """The notification key of one device: a later notice takes the earlier one's place."""
    return f'device-battery:{device_id}'
