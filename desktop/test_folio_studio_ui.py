# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Studio against actual offline designs in a disposable Settings window."""
from pathlib import Path
import threading
import unittest

if __name__ != '__main__':
    raise unittest.SkipTest('run by desktop/folio-ui-test')
import testenv
testenv.isolate(integration=True)

import art
import folio_imagine
from folio import Store
from settings_ui_driver import Driver, appearance

store = Store(Path('/tmp/folios'))
packs = store.list()
for pack in packs:
    pack['builtin'] = True
    for mode in ('light', 'dark'):
        face = pack[mode]
        face['preview'] = '/tmp/' + face['wallpaper'] + '.png'
        art.wallpaper(448, 280, face['wallpaper']).write_to_png(face['preview'])

appearance('light')
d = Driver()
state = dict(page=4, folios=packs, folioRevision=1, mode='light', accent='9C4059',
             wallpaper=packs[0]['light']['preview'], folioActive=packs[0]['id'])


def push(**changes):
    state.update(changes)
    return d.push({}, **state)


try:
    push()
    d.resize(960, 1200)
    d.goto('folio')
    assert d.click('folio.start') == [['folio.models', '']], d.last
    push(studioModels=[dict(id='offline', name='Design on This Device', cloud=False, images=False)])
    d.click('folio.prompt')
    d.type('Misty mountains at sunrise')
    d.click('folio.keep')
    d.click('folio.lock.fonts')
    d.shot('describe')
    (action, request), = d.click('folio.imagine')
    assert action == 'folio.imagine' and request['locks'] == ['fonts'] and 'mountains' in request['prompt'], request
    push(studioBusy='Designing three Folios.')
    d.shot('developing')
    designs = folio_imagine.imagine(request, Path('/tmp/art'), threading.Event(), lambda message: None)
    push(studioResults=designs, studioBusy='', studioRevision=1)
    d.click('folio.idea.1')
    d.shot('ideas')
    d.click('folio.manual')
    (action, pack), = d.click('folio.palettes')
    assert action == 'folio.palettes' and pack['name'] == designs[1]['name']
    palettes = store.palettes(pack)
    push(studioResults=palettes, studioRevision=2)
    d.click('folio.idea.2')
    d.shot('palettes')
    d.click('folio.manual')
    d.click('folio.history')
    d.shot('versions')
    d.click('folio.earlier')
    d.click('folio.later')
    d.click('folio.manual')
    (action, draft), = d.click('folio.try')
    assert action == 'folio.try' and draft['light']['accent'] == palettes[2]['light']['accent']
    push(folioTrying=True)
    panel = d.xdo('search', '--onlyvisible', '--name', '^Try on Desktop$').split()[-1]
    d.xdo('windowfocus', panel, 'key', 'Escape')
    assert d.messages() == [['folio.return', '']], d.last
    push(folioTrying=False)
    d.shot('restored')
    assert d.click('folio.cancel') == [['folio.dismiss', '']], d.last
finally:
    d.close()
