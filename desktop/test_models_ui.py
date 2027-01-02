# SPDX-License-Identifier: GPL-2.0-or-later
"""Actions & AI in the native Settings window with a disposable model catalog."""
import unittest

if __name__ != '__main__':
    raise unittest.SkipTest('run with desktop/models-ui-test')
import testenv
testenv.isolate(integration=True)

import local_models
import local_policy
from types import SimpleNamespace
from settings_ui_driver import Atspi, Driver, appearance, page

QWEN = 'qwen3-4b'
NAME = 'Qwen 3 · 4B'
GEMMA = 'gemma3-1b'
RYZEN = 'ryzen-' + QWEN
TERMS = 'https://ai.google.dev/gemma/terms'


SAMPLES = [
    local_policy.describe(SimpleNamespace(label='GPU 0 · Vulkan'),
                          dict(startup=.72, cold_first=.16, warm_first=.09, tokens_per_second=28,
                               ram_mib=834, vram_mib=2976)),
    local_policy.describe(SimpleNamespace(label='CPU'),
                          dict(startup=.54, cold_first=.28, warm_first=.18, tokens_per_second=12,
                               ram_mib=3016)),
]


def push(d, installed=False, paused=False, connected=False, multiple=False, ryzen=None, extra=None,
         installed_id=QWEN, samples=SAMPLES, large=False, recommend=True, speed=0, **kw):
    models = [dict(id=key, name=name, detail='ggml-org · Gemma terms' if key.startswith('gemma') else 'Qwen · Apache 2.0',
                   size=size, installed=(installed and key == installed_id) or (multiple and key == GEMMA), partial=paused and key == QWEN,
                   **local_models._guidance(local_models.CATALOG[key], key == installed_id, 16 << 30, 8),
                   benchmarks=samples if installed and key == installed_id else [],
                   terms=TERMS if key.startswith('gemma') else '') for key, name, size in (
        (QWEN, NAME, '2.50 GB'), ('qwen3-0.6b', 'Qwen 3 · 0.6B', '0.64 GB'),
        ('qwen3-1.7b', 'Qwen 3 · 1.7B', '1.83 GB'), (GEMMA, 'Gemma 3 · 1B', '0.81 GB'),
        ('gemma3-4b', 'Gemma 3 · 4B', '2.49 GB'))]
    # Keep the recommended model first so Shift+Tab reaches Unload Now.
    models.sort(key=lambda model: model['id'] != installed_id)
    for key in (('gemma4-26b', 'gemma4-12b') if large else ()) + ('smolvlm-500m',):
        vision = local_models.CATALOG[key]
        row = dict(id=key, name=vision.name, detail='ggml-org · Apache 2.0',
                   size=f'{vision.total_size / 1e9:.2f} GB', installed=False, terms='',
                   **local_models._guidance(vision, key == 'gemma4-26b' and recommend,
                                             (31 if large else 16) << 30, 8, speed=speed if key == 'gemma4-26b' else 0))
        if row['recommended']:
            models.insert(0, row)
        else:
            models.append(row)
    if large:  # as on a computer with 32 GB
        next(row for row in models if row['id'] == QWEN).update(local_models._guidance(local_models.CATALOG[QWEN], not recommend, 31 << 30, 8))
    if ryzen is not None:
        models.append(dict(id=RYZEN, name='Ryzen AI · ' + NAME, installed=ryzen, companion=True,
                           size='3.30 GB', detail='FastFlowLM · Apache 2.0'))
    services = [dict(id=key, name=name, connected=connected and key == 'ollama',
                     detail=f'127.0.0.1:{port} · May use online services') for key, name, port in (
        ('ollama', 'Ollama', 11434), ('snap-gemma3', 'Gemma 3 (Snap)', 8328), ('snap-qwen3', 'Qwen 3 (Snap)', 8338))]
    info = dict(available=True, allowed=True, models=models, services=services, instance='sample', performance='automatic')
    info.update(kw)
    assistant = dict(providers=[dict(protocol='inference', name='On This Device', id='local'),
                                dict(protocol='claude_stream', name='Claude Code', id='claude')],
                     providerNames=['On This Device', 'Claude Code'])
    d.push({}, assistant=assistant, localModels=info, **(extra or {}))


def commands(messages):
    return [m for m in messages if m[0] != 'assistant.refresh']


def click(d, name):
    d.messages(0.1)
    box = d.node(name).get_extents(Atspi.CoordType.SCREEN)
    assert box.width > 0 and box.height > 0
    d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.2', 'click', '1')
    return commands(d.messages())


def action(d, command, key=QWEN):
    assert commands(d.press('space')) == [['assistant.model', [command, key]]], d.last


def check(d):
    d.resize(980, 1070)
    push(d, extra=dict(page=17))
    assert page() == 'Actions & AI'
    assert 'Sign In…' not in d.names()
    d.shot('models')
    d.goto('local model performance')
    d.focused('Local Model Performance, Automatic')
    assert commands(d.press('space', 'Down', 'Return')) == [['localPerformance', 'performance']], d.last
    push(d, performance='performance')
    d.focused('Local Model Performance, Best Performance')
    d.shot('performance')
    for _ in range(2):
        click(d, 'On-Device Models')
    assert click(d, 'Download Qwen 3 · 0.6B') == [['assistant.model', ['install', 'qwen3-0.6b']]]
    assert click(d, 'Download SmolVLM · 500M (vision)') == [['assistant.model', ['install', 'smolvlm-500m']]]
    # A computer whose memory is too slow to promise a quick reply, and one where Optimize found it slow.
    for name, speed in (('may-be-slow', 0), ('slow', 6)):
        push(d, performance='performance', large=True, recommend=False, speed=speed)
        d.shot(name)
    push(d, performance='performance', large=True)
    for _ in range(2):
        click(d, 'On-Device Models')
    d.shot('large')
    assert 'Recommended · Allow about 16.5 GB of memory. Leaves room for other apps on this computer.' in d.names(), d.names()
    assert click(d, 'Download Gemma 4 · 26B A4B') == [['assistant.model', ['install', 'gemma4-26b']]]
    push(d, performance='performance')
    d.goto('default assistant')
    d.focused('Default Assistant, On This Device')
    assert commands(d.press('space', 'Down', 'Return')) == [['assistant.defaultProvider', 'claude']], d.last
    d.goto('gguf')
    d.focused('Download ' + NAME)
    action(d, 'install')
    push(d, active=QWEN, progress=0.47, status='Downloading Qwen 3 · 4B…')
    d.focused('Cancel ' + NAME)
    assert not d.enabled('Download Qwen 3 · 0.6B')
    d.shot('progress')
    action(d, 'cancel')
    push(d, paused=True, status='Download stopped. Choose Resume to continue.')
    d.focused('Resume ' + NAME)
    action(d, 'install')
    push(d, installed=True)
    d.focused('Optimize ' + NAME)
    d.shot('calibration')
    action(d, 'optimize')
    push(d, installed=True, active=QWEN)
    action(d, 'cancel')
    push(d, installed=True, loaded=NAME, device='Radeon RX 6500M', busy=True)
    assert not d.enabled('Unload Now')
    push(d, installed=True, loaded=NAME, device='Intel NPU · OpenVINO')
    d.goto('openvino')
    d.focused('Optimize ' + NAME)
    d.shot('intel-npu')
    labels = ('Hexagon NPU (experimental)', 'Adreno OpenCL (experimental)')
    samples = [SAMPLES[0].replace('GPU 0 · Vulkan', labels[0]), labels[1] + ' · Test failed', *SAMPLES]
    push(d, installed=True, installed_id='qwen3-0.6b', samples=samples,
         loaded='Qwen 3 · 0.6B', device=labels[0])
    d.goto('hexagon')
    d.focused('Optimize Qwen 3 · 0.6B')
    d.shot('snapdragon')
    d.goto('adreno')
    d.focused('Optimize Qwen 3 · 0.6B')
    d.key('shift+Tab')
    action(d, 'unload', 'sample')
    push(d, installed=True)
    d.goto('gguf')
    d.key('Tab')
    d.focused('Remove ' + NAME)
    assert commands(d.press('space', 'Escape')) == []
    assert commands(d.press('space', 'Tab', 'space')) == [['assistant.model', ['remove', QWEN]]], d.last
    d.goto('gguf')
    d.key('Tab', 'Tab', 'Tab', 'Tab')
    d.focused('Download Gemma 3 · 1B')
    assert commands(d.press('space')) == []
    assert 'Agree and Download' in d.names()
    d.shot('gemma-terms')
    assert commands(d.press('Escape')) == []
    assert commands(d.press('space', 'Tab', 'space')) == [['assistant.model', ['install', GEMMA]]], d.last
    d.goto('ollama')
    d.focused('Connect Ollama')
    action(d, 'connect', 'ollama')
    push(d, connected=True)
    d.focused('Disconnect Ollama')
    d.key('Tab')
    action(d, 'connect', 'ollama')
    d.key('shift+Tab')
    action(d, 'disconnect', 'ollama')
    push(d, installed=True, ryzen=False)
    d.goto('ryzen')
    d.key(*(['Tab'] * 8))
    d.focused('Download Ryzen AI · ' + NAME)
    d.shot('ryzen-download')
    action(d, 'install', RYZEN)
    push(d, installed=True, ryzen=False, active=RYZEN, progress=.35)
    d.focused('Cancel Ryzen AI · ' + NAME)
    action(d, 'cancel', RYZEN)
    push(d, installed=True, ryzen=True, loaded=NAME, device='Ryzen AI · NPU')
    d.focused('Remove Ryzen AI · ' + NAME)
    assert 'Default Local Model' not in d.names()
    assert commands(d.press('space', 'Escape')) == []
    assert commands(d.press('space', 'Tab', 'space')) == [['assistant.model', ['remove', RYZEN]]]
    appearance('dark')
    push(d, installed=True, multiple=True, defaultModel=QWEN, loaded=NAME, device='Radeon RX 6500M')
    d.goto('default local')
    d.focused('Default Local Model, ' + NAME)
    assert commands(d.press('space', 'Down', 'Return')) == [['assistant.defaultModel', GEMMA]], d.last
    push(d, installed=True, multiple=True, defaultModel=GEMMA, loaded=NAME, device='Ryzen AI · NPU', ryzen=True)
    d.focused('Default Local Model, Gemma 3 · 1B')
    d.key('ctrl+f', 'ctrl+a', 'BackSpace')
    d.shot('models-dark')
    d.resize(380, 850)
    d.goto('gguf')
    d.shot('compact')
    push(d, available=False, installed=True)
    assert not d.enabled('Optimize ' + NAME) and d.enabled('Remove ' + NAME)
    assert 'Download Gemma 3 · 1B' not in d.names()
    # With nothing installed there is one thing to do, and every search for models leads to it.
    push(d, available=False)
    for words in ('gguf', 'local model performance'):
        d.goto(words)
        d.focused('Open in Store')
    action(d, 'runtime', '')
    assert not [name for name in d.names() if name.startswith('Download ')], d.names()
    assert 'Local Model Performance' not in d.names() and 'Connect Ollama' in d.names()
    d.shot('not-installed-compact')
    d.resize(980, 850)
    d.shot('not-installed-dark')
    appearance('light')
    push(d, available=False)
    d.shot('not-installed')
    push(d)   # the install finished while the page was open
    assert d.enabled('Download ' + NAME) and 'Open in Store' not in d.names()
    appearance('dark')
    d.resize(380, 850)
    push(d, allowed=False)
    assert 'Optimize ' + NAME not in d.names() and 'Connect Ollama' not in d.names()
    appearance('light')
    d.resize(980, 1180)
    providers = [
        dict(id='org.lumenstep.calendar:new-event', label='New Event…', provider='Calendar', location='local', enabled=True),
        dict(id='org.lumenstep.notes:add-selection', label='Add to Notes…', provider='Notes', location='local', enabled=True),
        dict(id='org.lumenstep.format:title-case', label='Title Case', provider='Format', location='local', enabled=True),
        dict(id='org.lumenstep.format:uppercase', label='Uppercase', provider='Format', location='local', enabled=True),
        dict(id='org.lumenstep.ai:proofread', label='Proofread & Fix Grammar…', provider='Claude Code · Opus', location='online', enabled=True),
        dict(id='org.lumenstep.assistant:ask-selection', label='Ask Assistant about Selection…', provider='Assistant', location='local', enabled=True),
    ]
    ambient = dict(enabled=False, managed=False)
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    d.goto('on-device assistance')
    assert commands(d.press('space')) == [['ambient.enabled', 1]], d.last
    # First opt-in pre-enables the 6 standard local sources while keeping Shared Notes & background off.
    ambient.update(enabled=True, managed=True, documents=True, recording=True, article=True,
                   event=True, contact=True, mail=True, notes=False,
                   notifications=False, meetings=False, writing=False,
                   status='Background indexing complete.', background=False)
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    d.goto('on-device assistance')
    # Individual Selection Services rows stay collapsed at rest.
    assert 'Title Case' not in d.names() and 'Proofread & Fix Grammar…' not in d.names(), d.names()
    d.shot('assistance')
    # Tab reaches Turn All On on the Recall Sources heading, and focus stays on it across toggles.
    assert commands(d.press('Tab', 'space')) == [['ambient.sources', 1]], d.last
    ambient.update(notes=True)
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    d.focused('Turn off all Recall sources')
    assert commands(d.press('space')) == [['ambient.sources', 0]], d.last
    ambient.update(documents=True, recording=True, article=True, event=True, contact=True, mail=True, notes=False)
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    assert click(d, 'Shared notes in Notes') == [['ambient.notes', 1]], d.last
    ambient.update(notes=True)
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    assert click(d, 'Shared notes in Notes') == [['ambient.notes', 0]], d.last
    ambient.update(notes=False)
    # Pause / Resume sits beside Clear Recall Index… and keeps keyboard focus across state changes.
    assert commands(d.click('ambient.pause')) == [['ambient.paused', 1]], d.last
    ambient.update(paused=True)
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    assert commands(d.click('ambient.pause')) == [['ambient.paused', 0]], d.last
    ambient.update(paused=False)
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    d.goto('clear recall index')
    assert commands(d.press('space', 'Escape')) == []
    assert commands(d.press('space', 'Tab', 'space'))[0][0] == 'ambient.clear', d.last
    # Search lands on a collapsible Selection Services category; group switch toggles all items atomically.
    d.goto('title case')
    assert commands(d.press('Tab', 'space')) == [[
        'actions.providers',
        [['org.lumenstep.format:title-case', False], ['org.lumenstep.format:uppercase', False]],
    ]], d.last
    # Expanding reveals clean child rows without repetitive provenance suffixes.
    assert commands(d.click('actions.open.format')) == [], d.last
    assert 'Title Case' in d.names() and 'New Event… (Calendar)' not in d.names(), d.names()
    d.goto('ask assistant about selection')
    assert click(d, 'Title Case') == [['actions.provider', ['org.lumenstep.format:title-case', False]]], d.last
    assert click(d, 'Enable all On-Device Writing & Transcripts') == [['ambient.local_tools', True]], d.last
    providers[2]['enabled'] = False
    ambient.update(writing=True, meetings=True)
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    d.shot('assistance-expanded')
    appearance('dark')
    d.resize(420, 850)
    ambient.update(paused=True, status='Recall index cleared.')
    push(d, extra=dict(ambient=ambient, actionsProviders=providers))
    d.goto('on-device assistance')
    d.shot('assistance-compact')
    print('Passed offline model management, review, focus, services and Preview.')


appearance('light')
driver = Driver(LUMEN_REDUCED_MOTION='YES')
try:
    check(driver)
except AssertionError:
    driver.shot('failure')
    print(driver.names())
    raise
finally:
    driver.close()
