# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Folio in native Settings against a disposable shell."""
from pathlib import Path
import sys
import time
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
    pack['builtin'] = True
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
    assert d.said()['footerHeight'] == 0
    d.shot('folio-light')
    push(notePage=4, note='Could not load this wallpaper.')
    feedback = d.said()
    assert feedback['strip'] == 'Could not load this wallpaper.' and feedback['footerHeight'] > 0, feedback
    d.shot('folio-feedback')
    push()
    assert d.said()['footerHeight'] == 0
    d.goto('terminal colors')
    d.shot('folio-terminal')
    assert not d.press('space')
    assert d.press('Home', 'Down', 'Return') == [['terminalColors', 1]], d.last
    assert not d.press('Tab', 'space')
    assert d.press('End', 'Return') == [['folio.reveal', 'off']], d.last
    d.goto('folio')
    def menu(pack, index, capture=None):
        assert not d.click('folio.more.' + pack['id'])
        if capture:
            d.shot(capture)
        return d.press('Home', *(['Down'] * index), 'Return')

    def activation(pack):
        x, y, _, _ = d.frame('folio.tile.' + pack['id'])
        return [['folio.apply', dict(id=pack['id'], x=x, y=y-16)]]

    assert d.click('folio.tile.afterglow') == activation(packs[0]), d.last
    assert not d.press('Right')
    assert d.press('Return') == activation(packs[1]), d.last
    before = d.frame('folio.tile.salt-air')
    push(folioUndo=True, folioActive='salt-air')
    assert d.frame('folio.tile.salt-air') == before
    d.shot('folio-undo')
    assert d.click('folio.undo') == [['folio.undo', '']], d.last
    push()
    assert not d.click('folio.create')
    assert not d.click('folio.cancel')
    assert not menu(packs[0], 1, 'folio-actions-builtin')
    assert 'Share Names Only…' in d.names(), d.names()
    assert not d.click('folio.permission')
    assert 'Choose Font Files…' in d.names(), d.names()
    d.shot('folio-share-fonts')
    assert not d.click('folio.cancel')
    assert not menu(packs[0], 1)
    assert 'Share Names Only…' in d.names()
    assert not d.click('folio.permission')
    assert not d.click('folio.export')
    font = '/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf'
    notices = '/usr/share/doc/fonts-dejavu-core/copyright'
    path = '/tmp/Book.lumenfolio'
    for title, filename in [('Choose Font Files', font), ('Choose Font Licenses and Copyright Notices', notices),
                            ('Share Folio', path)]:
        panel = d.xdo('search', '--onlyvisible', '--name', '^' + title + '$').split()[-1]
        d.xdo('windowfocus', panel)
        d.key('ctrl+a')
        d.type(filename)
        d.key('Return')
        time.sleep(1)
    assert d.messages() == [['folio.share', dict(id=packs[0]['id'], confirmed=True, path=path,
                                                  fonts=[font], license=notices)]]
    assert not menu(packs[0], 0)
    d.key('ctrl+a')
    d.type('Summer light')
    push()
    d.shot('folio-edit')
    assert 'Summer light' in d.typed(), d.typed()
    assert not d.click('folio.field.ink')
    d.key('ctrl+a')
    d.type('#FFF7F1')
    assert any('Below 4.5' in label for label in d.names()), d.names()
    d.key('ctrl+a')
    d.type('#37224F')
    assert any('Meets 4.5' in label for label in d.names()), d.names()
    assert not d.click('folio.well.accent')
    picker = d.xdo('search', '--onlyvisible', '--name', '^Colors$').split()[-1]
    d.xdo('windowfocus', picker, 'mousemove', '--window', picker, '115', '166', 'click', '1')
    d.xdo('windowfocus', d.window)
    assert not d.click('folio.sample.dark')
    assert not d.click('folio.sample.light')
    assert not d.click('folio.section', -d.frame('folio.section')[2] // 5)
    assert not d.click('folio.sample.light', -50)
    assert not d.click('exact.folio.zoom')
    d.key('ctrl+a')
    d.type('145')
    assert not d.press('Return')
    d.shot('folio-crop')
    assert not d.click('folio.section')
    assert not d.click('exact.folio.warmth')
    d.key('ctrl+a')
    d.key('minus', '3', '5')
    assert not d.press('Return')
    d.shot('folio-material')
    for _ in range(22):
        d.key('Tab')
        if 'Save Folio' in d.focus():
            break
    d.focused('Save Folio')
    saved, = d.press('space')
    assert saved[0] == 'folio.save' and saved[1]['name'] == 'Summer light', saved
    assert 'preview' not in saved[1]['light'] and 'id' not in saved[1]
    assert saved[1]['dark']['accent'] == packs[0]['dark']['accent']
    assert saved[1]['light']['ink'] == '#37224F'
    assert saved[1]['light']['accent'] != packs[0]['light']['accent']
    assert saved[1]['light']['warmth'] == -.35
    assert saved[1]['light']['zoom'] == 1.45
    assert saved[1]['light']['x'] < .5
    saved_pack = Store(Path('/tmp/folios')).save(saved[1])
    assert saved_pack['name'] == 'Summer light'
    for side in ('light', 'dark'):
        face = saved_pack[side]
        face['preview'] = f"/tmp/{face['wallpaper']}.png"
    packs.append(saved_pack)
    push(folioRevision=2, folioSelected=saved_pack['id'])
    assert not menu(saved_pack, 2, 'folio-actions-saved')
    duplicate, = d.click('folio.save')
    assert duplicate[1]['source'] == saved_pack['id'] and 'id' not in duplicate[1]
    assert not d.click('folio.cancel')
    assert not menu(saved_pack, 0)
    d.key('ctrl+a')
    d.type('Rosemary')
    changed, = d.click('folio.save')
    assert changed[1]['id'] == saved_pack['id'] and changed[1]['name'] == 'Rosemary'
    assert not d.click('folio.cancel')
    push(folioRevision=3, folioSelected=saved_pack['id'], folioActive=saved_pack['id'])
    assert not menu(saved_pack, 0)
    assert 'Save & Apply' in d.names(), d.names()
    d.resize(390, 1160)
    d.shot('folio-studio-compact')
    d.resize(970, 1000)
    assert not d.click('folio.cancel')
    push(folioRevision=4, folioSelected=saved_pack['id'])
    assert menu(saved_pack, 4) == [['folio.delete', saved_pack['id']]]
    push(folioRevision=5, folioDraft=packs[1], folioImport='/tmp/salt.lumenfolio')
    d.goto('folio')
    d.shot('folio-install')
    assert d.click('folio.install') == [['folio.install', '/tmp/salt.lumenfolio']], d.last
    appearance('dark')
    push(folioRevision=6, folioSelected=packs[1]['id'], mode='dark', folioScheme='dark')
    d.shot('folio-dark')
    assert d.click('folio.tile.salt-air') == activation(packs[1]), d.last
    d.resize(400, 800)
    d.goto('folio')
    d.shot('folio-compact')
finally:
    d.close()
