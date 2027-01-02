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
         installed_id=QWEN, samples=SAMPLES, large=False, recommend=True, speed=0, hf=None, queued=(), **kw):
    cap = (31 if large else 16) << 30
    rec = 'gemma4-26b' if (large and recommend) else installed_id
    starters = local_models._starter_ids(rec)
    models = []
    for key, name, size in (
        (QWEN, NAME, '2.50 GB'), ('qwen3-0.6b', 'Qwen 3 · 0.6B', '0.64 GB'),
        ('qwen3-1.7b', 'Qwen 3 · 1.7B', '1.83 GB'), (GEMMA, 'Gemma 3 · 1B', '0.81 GB'),
        ('gemma3-4b', 'Gemma 3 · 4B', '2.49 GB'),
    ):
        spec = local_models.CATALOG[key]
        is_inst = (installed and key == installed_id) or (multiple and key == GEMMA)
        is_part = paused and key == QWEN
        is_q = key in queued
        is_act = kw.get('active') == key
        bms = samples if is_inst and key == installed_id else []
        is_starter = key in starters
        models.append(dict(
            id=key, name=name,
            detail='ggml-org · Gemma terms' if key.startswith('gemma') else 'Qwen · Apache 2.0',
            size=size, installed=is_inst, partial=is_part, queued=is_q,
            **local_models._guidance(spec, key == rec, cap, 8),
            benchmarks=bms,
            topSpeed=local_models._top_speed(bms),
            capabilities=local_models._capabilities(spec),
            contextTokens=16384 if key == QWEN else 4096,
            starter=is_starter,
            extraStarter=(not is_starter and not is_inst and not is_part and not is_act and not is_q),
            terms=TERMS if key.startswith('gemma') else '',
        ))
    for key in (('gemma4-26b', 'gemma4-12b') if large else ()) + ('smolvlm-500m',):
        vision = local_models.CATALOG[key]
        is_starter = key in starters
        row = dict(
            id=key, name=vision.name, detail='ggml-org · Apache 2.0',
            size=f'{vision.total_size / 1e9:.2f} GB', installed=False, terms='',
            **local_models._guidance(vision, key == 'gemma4-26b' and recommend, cap, 8,
                                     speed=speed if key == 'gemma4-26b' else 0),
            benchmarks=[], topSpeed='', capabilities=local_models._capabilities(vision),
            contextTokens=16384 if key == 'gemma4-26b' else (8192 if key == 'gemma4-12b' else 4096),
            starter=is_starter, extraStarter=not is_starter, queued=key in queued,
        )
        models.append(row)
    models.sort(key=lambda row: (not row['installed'], not row['recommended'], not row['starter']))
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
    hf_data = hf if hf is not None else dict(busy=False, query='', error='', searched=False, results=[])
    d.push({}, assistant=assistant, localModels=info, hfBrowser=hf_data, **(extra or {}))


def commands(messages):
    return [m for m in messages if m[0] != 'assistant.refresh']


def click(d, name):
    d.messages(0.1)
    box = d.node(name).get_extents(Atspi.CoordType.SCREEN)
    assert box.width > 0 and box.height > 0
    d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.2',
          'mousedown', '1', 'sleep', '.15', 'mouseup', '1', 'sleep', '.3')
    d.last = commands(d.messages())
    return d.last


def action(d, command, key=QWEN):
    assert commands(d.press('space')) == [['assistant.model', [command, key]]], d.last


def sample_hf():
    return dict(
        busy=False, query='', error='', searched=True,
        results=[
            dict(
                repoId='unsloth/Qwen3-30B-A3B-GGUF',
                name='Qwen3 30B A3B',
                owner='unsloth',
                architecture='qwen3moe',
                license='apache-2.0',
                licenseLink='',
                licenseReview=False,
                compatible=True,
                reason='',
                vision=False,
                tools=True,
                sha='d5b1d57b' + '0' * 32,
                defaultQuant='q4_k_m',
                quants=[
                    dict(id='q4_k_m', label='Q4_K_M', sizeText='18.56 GB', recommended=True,
                         fits=True, fitLabel='Fits',
                         performance='~24 tokens/s', fitDetail='Context up to 16K tokens · Est. memory 19.8 GB',
                         modelId='hf-unsloth--qwen3-30b-a3b-gguf--q4_k_m'),
                    dict(id='q8_0', label='Q8_0', sizeText='32.40 GB', recommended=False,
                         fits=False, fitLabel='Too large',
                         fitDetail='Too large for this computer · Est. memory 33.8 GB',
                         modelId='hf-unsloth--qwen3-30b-a3b-gguf--q8_0'),
                ],
            ),
            dict(
                repoId='example/Gemma-Vision-GGUF',
                name='Gemma Vision',
                owner='example',
                architecture='gemma4',
                license='gemma',
                licenseLink='https://ai.google.dev/gemma/terms',
                licenseReview=True,
                compatible=True,
                reason='',
                vision=True,
                tools=True,
                sha='12345678' + '0' * 32,
                defaultQuant='q4_0',
                quants=[
                    dict(id='q4_0', label='Q4_0', sizeText='5.20 GB', recommended=True,
                         fits=True, fitLabel='Fast · Fits VRAM',
                         performance='Fits in graphics memory', fitDetail='Context up to 32K tokens · Est. memory 6.4 GB',
                         modelId='hf-example--gemma-vision-gguf--q4_0'),
                ],
            ),
        ],
    )


def check(d):
    d.resize(980, 1070)
    push(d, extra=dict(page=17))
    assert page() == 'Actions & AI'
    assert 'Sign In…' not in d.names()
    click(d, 'Local AI')
    # Other Model Services moved off On This Device onto Connections.
    assert 'Connect Ollama' not in d.names(), d.names()
    assert 'Connect Ollama or Other Local Services…' in d.names(), d.names()
    assert 'Browse Hugging Face…' in d.names() and 'Import GGUF File…' in d.names(), d.names()
    # Only the compact starter set shows at rest; Gemma 3 · 1B is folded under More starter models.
    assert 'Download Gemma 3 · 1B' not in d.names(), d.names()
    assert any(n.startswith('More starter models') for n in d.names()), d.names()
    d.shot('models')

    # Jump to Connections via link and verify Other Model Services works there, then Alt+Left back.
    click(d, 'Connect Ollama or Other Local Services…')
    assert 'Connect Ollama' in d.names(), d.names()
    d.shot('connections-services')
    d.goto('ollama')
    d.focused('Connect Ollama')
    action(d, 'connect', 'ollama')
    push(d, connected=True)
    d.focused('Disconnect Ollama')
    d.key('Tab')
    action(d, 'connect', 'ollama')
    d.key('shift+Tab')
    action(d, 'disconnect', 'ollama')
    # Search opens Local AI directly.
    d.goto('browse hugging face')
    assert 'Browse Hugging Face…' in d.names(), d.names()

    # Browse Hugging Face sub-view: initial search, filters, quant selector, license review, direct download.
    assert click(d, 'Browse Hugging Face…') == [['assistant.hfSearch', '']], d.last
    push(d, hf=sample_hf())
    assert 'Qwen3 30B A3B' in d.names() and 'Gemma Vision' in d.names(), d.names()
    assert d.frame('hf.quant.unsloth/Qwen3-30B-A3B-GGUF')[2] == d.frame('hf.quant.example/Gemma-Vision-GGUF')[2]
    d.shot('hf-browse')
    click(d, 'Vision')
    assert 'Gemma Vision' in d.names() and 'Qwen3 30B A3B' not in d.names(), d.names()
    click(d, 'Tools')
    assert 'Qwen3 30B A3B' in d.names() and 'Gemma Vision' in d.names(), d.names()
    click(d, 'All Compatible')
    click(d, 'Fits This Computer')
    # Switch Qwen3 quant from Q4_K_M to Q8_0 (Too large).
    d.click('hf.quant.unsloth/Qwen3-30B-A3B-GGUF')
    d.press('Down', 'Return')
    assert 'Too large for this computer · Est. memory 33.8 GB' in d.names(), d.names()
    d.shot('hf-warning')
    d.click('hf.quant.unsloth/Qwen3-30B-A3B-GGUF')
    d.press('Up', 'Return')
    assert click(d, 'Download Qwen3 30B A3B') == [['assistant.hfInstall', ['unsloth/Qwen3-30B-A3B-GGUF', 'q4_k_m']]], d.last
    # The selected file owns its progress and action, even as the catalog refreshes.
    model = sample_hf()['results'][0]['quants'][0]['modelId']
    item = dict(id=model, name='Qwen3 30B A3B')
    push(d, hf=sample_hf(), models=[item], active=model, progress=.47)
    assert 'Downloading · 47%' in d.names(), d.names()
    d.shot('hf-progress')
    assert click(d, 'Cancel Qwen3 30B A3B') == [['assistant.model', ['cancel', model]]]
    push(d, hf=sample_hf(), models=[dict(item, queued=True)])
    assert 'Queued' in d.names() and 'Cancel Qwen3 30B A3B' in d.names()
    push(d, hf=sample_hf(), models=[dict(item, installed=True)])
    assert click(d, 'Optimize Qwen3 30B A3B') == [['assistant.model', ['optimize', model]]]
    push(d, hf=sample_hf(), models=[dict(item, installed=True, benchmarks=SAMPLES)])
    assert click(d, 'Open in Assistant Qwen3 30B A3B') == [['assistant.model', ['open', model]]]
    long_names = sample_hf()
    long_names['results'][0]['quants'][0]['label'] = 'Qwen3-30B-A3B-DenseOnly-Long-Variant-Name-Q4_K_M'
    push(d, hf=long_names)
    assert d.frame('hf.quant.unsloth/Qwen3-30B-A3B-GGUF')[2] == d.frame('hf.quant.example/Gemma-Vision-GGUF')[2]
    d.resize(520, 1120)
    d.shot('hf-narrow')
    d.resize(980, 1070)
    push(d, hf=sample_hf())
    # License-reviewed repo asks for explicit agreement.
    assert click(d, 'Download Gemma Vision') == [], d.last
    assert 'Agree and Download' in d.names(), d.names()
    assert commands(d.press('Escape')) == []
    assert click(d, 'Download Gemma Vision') == []
    assert commands(d.press('Tab', 'space')) == [['assistant.hfInstall', ['example/Gemma-Vision-GGUF', 'q4_0']]], d.last
    appearance('dark')
    d.shot('hf-browse-dark')
    appearance('light')
    click(d, '‹ On-Device Models')
    assert 'Browse Hugging Face…' in d.names(), d.names()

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
    assert any('Recommended · Text, images & tools · 16K context · Allow about 16.5 GB of memory. Leaves room for other apps on this computer.' in n for n in d.names()), d.names()
    assert click(d, 'Download Gemma 4 · 26B A4B') == [['assistant.model', ['install', 'gemma4-26b']]]
    push(d, performance='performance')
    d.goto('default assistant')
    d.focused('Default Assistant, On This Device')
    assert commands(d.press('space', 'Down', 'Return')) == [['assistant.defaultProvider', 'claude']], d.last
    d.goto('gguf')
    d.focused('Download ' + NAME)
    action(d, 'install')
    # Queueing: Download buttons remain enabled while another download runs.
    push(d, active=QWEN, progress=0.47, status='Downloading Qwen 3 · 4B…')
    d.focused('Cancel ' + NAME)
    assert d.enabled('Download Qwen 3 · 0.6B')
    d.shot('progress')
    action(d, 'cancel')
    push(d, paused=True, status='Download stopped. Choose Resume to continue.')
    d.focused('Resume ' + NAME)
    action(d, 'install')
    # Installed & unmeasured -> Optimize primary button.
    push(d, installed=True, samples=[])
    d.focused('Optimize ' + NAME)
    d.shot('calibration')
    action(d, 'optimize')
    push(d, installed=True, samples=[], active=QWEN)
    action(d, 'cancel')
    # Installed & measured -> Open in Assistant primary button; raw MiB benchmarks folded under Processor details.
    push(d, installed=True, loaded=NAME, device='Radeon RX 6500M', busy=True)
    assert not d.enabled('Unload Now')
    assert 'Open in Assistant ' + NAME in d.names(), d.names()
    assert not any('MiB' in n for n in d.names()), d.names()
    d.shot('installed-clean')
    click(d, 'Processor details')
    assert any('VRAM 2976 MiB' in n for n in d.names()), d.names()
    d.shot('installed-details')
    assert click(d, 'Open in Assistant ' + NAME) == [['assistant.model', ['open', QWEN]]], d.last
    click(d, 'Processor details')
    push(d, installed=True, loaded=NAME, device='Intel NPU · OpenVINO')
    d.goto('openvino')
    click(d, 'Processor details')
    assert any('GPU 0 · Vulkan' in n for n in d.names()), d.names()
    d.shot('intel-npu')
    labels = ('Hexagon NPU (experimental)', 'Adreno OpenCL (experimental)')
    samples = [SAMPLES[0].replace('GPU 0 · Vulkan', labels[0]), labels[1] + ' · Test failed', *SAMPLES]
    push(d, installed=True, installed_id='qwen3-0.6b', samples=samples,
         loaded='Qwen 3 · 0.6B', device=labels[0])
    d.shot('snapdragon')
    assert click(d, 'Unload Now') == [['assistant.model', ['unload', 'sample']]], d.last
    push(d, installed=True, samples=[])
    d.goto('gguf')
    d.key('Tab')
    d.focused('Remove ' + NAME)
    assert commands(d.press('space', 'Escape')) == []
    assert commands(d.press('space', 'Tab', 'space')) == [['assistant.model', ['remove', QWEN]]], d.last
    # Expand More starter models to reach Gemma 3 · 1B and its terms review sheet.
    push(d, installed=False)
    click(d, 'More starter models (3)')
    assert 'Download Gemma 3 · 1B' in d.names(), d.names()
    assert click(d, 'Download Gemma 3 · 1B') == []
    assert 'Agree and Download' in d.names()
    d.shot('gemma-terms')
    assert commands(d.press('Escape')) == []
    assert click(d, 'Download Gemma 3 · 1B') == []
    assert commands(d.press('Tab', 'space')) == [['assistant.model', ['install', GEMMA]]], d.last
    click(d, 'More starter models (3)')
    push(d, installed=True, ryzen=False, samples=[])
    d.xdo('mousemove', '--window', d.window, '500', '500', 'click', '--repeat', '8', '--delay', '25', '5', 'sleep', '.2')
    d.shot('ryzen-download')
    assert click(d, 'Download Ryzen AI · ' + NAME) == [['assistant.model', ['install', RYZEN]]], d.last
    push(d, installed=True, ryzen=False, active=RYZEN, progress=.35, samples=[])
    d.xdo('mousemove', '--window', d.window, '500', '500', 'click', '--repeat', '8', '--delay', '25', '5', 'sleep', '.2')
    assert click(d, 'Cancel Ryzen AI · ' + NAME) == [['assistant.model', ['cancel', RYZEN]]], d.last
    push(d, installed=True, ryzen=True, loaded=NAME, device='Ryzen AI · NPU', samples=[])
    d.xdo('mousemove', '--window', d.window, '500', '500', 'click', '--repeat', '8', '--delay', '25', '5', 'sleep', '.2')
    assert 'Default Local Model' not in d.names()
    assert click(d, 'Remove Ryzen AI · ' + NAME) == []
    assert commands(d.press('Escape')) == []
    assert click(d, 'Remove Ryzen AI · ' + NAME) == []
    assert commands(d.press('Tab', 'space')) == [['assistant.model', ['remove', RYZEN]]]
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
    assert not d.enabled('Open in Assistant ' + NAME) and d.enabled('Remove ' + NAME)
    assert 'Download Gemma 3 · 1B' not in d.names()
    # With nothing installed there is one thing to do, and every search for models leads to it.
    push(d, available=False)
    for words in ('gguf', 'local model performance'):
        d.goto(words)
        d.focused('Open in Store')
    action(d, 'runtime', '')
    assert not [name for name in d.names() if name.startswith('Download ')], d.names()
    assert 'Local Model Performance' not in d.names() and 'Connect Ollama' not in d.names()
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
    assert 'Open in Assistant ' + NAME not in d.names() and 'Connect Ollama' not in d.names()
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
