# SPDX-License-Identifier: GPL-2.0-or-later
"""Manage only the calling user's local profile through AccountsService."""
import base64
import io
import os
from pathlib import Path
import tempfile

from gi.repository import Gio, GLib
from backgrounds import ERRORS, render

SERVICE = 'org.freedesktop.Accounts'
USER = SERVICE + '.User'


def change(action, value):
    if action not in ('read', 'name', 'email', 'photo', 'remove') or not isinstance(value, str):
        raise ValueError('Unknown profile request.')
    if action in ('name', 'email'):
        value = value.strip()
        if len(value) > 100 or not value.isprintable() or any(c in value for c in ':,'):
            raise ValueError('Use up to 100 characters without commas or colons.')
        if action == 'name' and not value:
            raise ValueError('Enter a display name.')
        if action == 'email' and value and (' ' in value or value.count('@') != 1 or value.startswith('@') or value.endswith('@')):
            raise ValueError('Enter an email address or leave it blank.')
    if action == "photo" and (not Path(value).is_absolute() or Path(value).suffix.lower() not in (".png", ".jpg", ".jpeg")):
        raise ValueError("Choose a PNG or JPEG picture.")
    bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)

    def call(path, interface, method, arg, signature='(s)'):
        return bus.call_sync(SERVICE, path, interface, method, GLib.Variant(signature, (arg,)),
                             None, Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION,
                             60000, None).unpack()

    path, = call('/org/freedesktop/Accounts', SERVICE, 'FindUserById', os.getuid(), '(x)')
    if action == 'photo':
        with tempfile.NamedTemporaryFile(suffix='.png') as photo:
            try:
                render(value, 256, 256).write_to_png(photo.name)
            except ERRORS:
                raise ValueError('Could not open that picture. Try a different PNG or JPEG.')
            call(path, USER, 'SetIconFile', photo.name)
    elif action != 'read':
        call(path, USER, {'name': 'SetRealName', 'email': 'SetEmail', 'remove': 'SetIconFile'}[action],
             '' if action == 'remove' else value)
    info, = call(path, 'org.freedesktop.DBus.Properties', 'GetAll', USER)
    picture = ''
    if info.get('IconFile'):
        try:
            data = io.BytesIO()
            render(info['IconFile'], 256, 256).write_to_png(data)
            picture = base64.b64encode(data.getvalue()).decode('ascii')
        except ERRORS:
            pass
    # Until a picture is set, the service reports the ~/.face a new account is
    # given from /etc/skel. Nobody chose it, and the sign-in screen does not show it.
    icon = info.get('IconFile') or ''
    stock = bool(icon) and Path(icon) == Path(info.get('HomeDirectory') or Path.home()) / '.face'
    return dict(login=info['UserName'], name=info.get('RealName', ''), email=info.get('Email', ''),
                admin=info.get('AccountType') == 1, photo=picture, removable=bool(icon), stock=stock,
                # The account signs in without a password. The sheet that changes it then says so.
                passwordless=info.get('PasswordMode') == 2)
