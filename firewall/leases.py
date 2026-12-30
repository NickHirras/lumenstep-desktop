# SPDX-License-Identifier: GPL-2.0-or-later
"""In packet-test's disposable namespace only. Check network changes without NetworkManager."""
import socket
import time

from engine import Network, Nft, new_rule, render_table, render_scopes, LEASE_SECONDS


def exercise(delivered):
    nft = Nft()
    home = Network('83c29caf-44a8-4450-97e5-80be6a03ce43', 'House', 'cable', socket.if_nametoindex('cable'))
    public = Network('a7af8895-8392-4cc0-9e86-5c0c388560a8', 'House', 'cable', home.index)
    grant = new_rule(dict(port=3000, proto='udp', scope='home', action='allow',
                          direction='in'), 0, 0)
    config = dict(rules=[grant], profiles={home.uuid: 'home'})
    nft.apply(render_table(config, [home], 0))
    assert delivered()
    nft.apply(render_scopes(config, [public], refresh=True))
    assert not delivered(), 'identical display name on a different saved connection'
    nft.apply(render_scopes(config, [home], refresh=True))
    assert delivered()
    time.sleep(LEASE_SECONDS + 1)
    assert not delivered(), 'stale network lease'
    nft.apply(f'delete table inet handle {nft.read().handle}\n')
    print('network switch and abandoned lease passed', flush=True)
