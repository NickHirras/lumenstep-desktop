# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Folio in native Settings against a disposable shell."""
from pathlib import Path
import sys
import unittest

if __name__ != '__main__':
    raise unittest.SkipTest('run by desktop/folio-ui-test')
import testenv
testenv.isolate(integration=True)

import art
from folio import Store
from settings_ui_driver import OUT, Driver, appearance, page

packs = Store(Path('/tmp/folios')).list()
for pack in packs:
    for side in ('light', 'dark'):
        variant = pack[side]
        name = variant['wallpaper']
        variant['preview'] = f'/tmp/{name}.png'
        art.wallpaper(448, 280, name).write_to_png(variant['preview'])


def push(**changes):
    data = dict(page=4, folios=packs, folioRevision=1, mode='light', wallpaper=packs[0]['light']['preview'],
                accent='9C4059', fonts=['Inter', 'Google Sans Flex'], folioActive=packs[0]['id'])
    return d.push({}, **dict(data, **changes))


appearance('light')
d = Driver()
try:
    assert ['folio.list', ''] in push(folios=[], folioRevision=0), d.last
    push()
    d.goto('folio')
    assert page() == 'Appearance'
    d.resize(970, 1000)
    d.shot('folio-light')
    assert 'Customize…' in d.names(), d.names()
    assert d.click('folio.apply') == [['folio.apply', packs[0]['id']]], d.last
    assert not d.click('folio.edit')
    d.key('ctrl+a')
    d.type('Summer light')
    push()
    d.shot('folio-edit')
    assert 'Summer light' in d.typed(), d.typed()
    for _ in range(22):
        d.key('Tab')
        if 'Save Folio' in d.focus():
            break
    d.focused('Save Folio')
    saved, = d.press('space')
    assert saved[0] == 'folio.save' and saved[1]['name'] == 'Summer light', saved
    assert 'preview' not in saved[1]['light'] and 'id' not in saved[1]
    assert saved[1]['dark']['accent'] == packs[0]['dark']['accent']
    saved_pack = Store(Path('/tmp/folios')).save(saved[1])
    assert saved_pack['name'] == 'Summer light'
    push(folioRevision=2, folioDraft=packs[1], folioImport='/tmp/salt.lumenfolio')
    d.goto('folio')
    d.shot('folio-install')
    assert d.click('folio.install') == [['folio.install', '/tmp/salt.lumenfolio']], d.last
    appearance('dark')
    push(folioRevision=3, folioSelected=packs[1]['id'], mode='dark')
    d.shot('folio-dark')
    assert d.click('folio.apply') == [['folio.apply', packs[1]['id']]], d.last
    d.resize(400, 800)
    d.goto('folio')
    d.shot('folio-compact')
finally:
    d.close()
