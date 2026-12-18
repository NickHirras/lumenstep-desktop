# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared status and actions for the network and power indicators."""
from gi.repository import Gtk


def connection_detail(data):
    # Connectivity is NetworkManager's most recent assessment. Never initiate
    # a check or infer internet access from a local address.
    state = {'Full': 'Internet access', 'Portal': 'Sign-in required',
             'Limited': 'Limited connectivity', 'None': 'No internet access'}.get(data.get('internet'))
    return ' · '.join(filter(None, (state, data.get('ip'))))


NETWORK_SETTINGS = 'Network Settings…'


def network_rows(rows, data):
    result = list(rows)
    if result:
        result.append(dict(separator=True))
    detail = connection_detail(data)
    if detail:
        result.append(dict(title=detail, disabled=True, status=True))
    result.append(dict(id='network-settings', title=NETWORK_SETTINGS))
    return result


def network_footer(menu, settings):
    # DbusmenuGtk owns the imported rows, including lazy submenus and toggles.
    # Keep our footer outside that tree and reuse it across openings.
    if not hasattr(menu, 'network_footer'):
        rule = Gtk.SeparatorMenuItem()
        info = Gtk.MenuItem()
        info.set_sensitive(False)
        action = Gtk.MenuItem(label=NETWORK_SETTINGS)
        action.connect('activate', lambda _: settings.show())
        menu.network_footer = rule, info, action
    rule, info, action = menu.network_footer
    detail = connection_detail(settings.data)
    info.set_label(detail)
    for widget in menu.network_footer:
        if not widget.get_parent():
            menu.append(widget)
        menu.reorder_child(widget, -1)
    rule.set_no_show_all(True)
    rule.set_visible(len(menu.get_children()) > 3)
    info.set_no_show_all(True)
    info.set_visible(bool(detail))
