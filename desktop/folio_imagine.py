# SPDX-License-Identifier: GPL-2.0-or-later
"""Folio Studio design jobs. Call the synchronous entry points on a worker."""
from concurrent.futures import CancelledError
import base64
import colorsys
import hashlib
import http.client
import json
import os
from pathlib import Path
import random
import re
import shutil
import socket
import tempfile
import threading
import time
from urllib.parse import urlsplit

import folio

OFFLINE = 'offline'
ART_SERVICE = 'offline:images'
COLORS = ('accent', 'surface', 'ink')
FONTS = ('font', 'heading', 'mono')
CROP = ('wallpaper', 'x', 'y', 'zoom')
FINISH = ('warmth', 'translucency', 'treatment', 'tinted')
FONT_CHOICES = ('Google Sans Flex', 'Inter', 'Noto Sans', 'Noto Serif', 'Source Serif 4',
                'GeistMono Nerd Font Mono', 'DejaVu Sans Mono')
SCENES = ('mountains', 'coast', 'dunes', 'forest', 'abstract')
# Reject common private references in text rather than sending them on by accident.
PRIVATE_TEXT = re.compile(
    r"""(?ix)
    (?:[\w+.-]+://|data:[^\s,]+,|-----BEGIN\s|\b(?:sk-|gh[pousr]_|github_pat_|AKIA)\w{8,})
    | (?:^|[\s"'(=])(?:~?/|\.\.?[/\\]|[a-z]:\\)[^\s]
    | \b[\w.-]+[/\\][\w./\\-]+\b
    | \b(?:password|passphrase|api[ _-]?key|token|secret)\s*[:=]
    | [A-Za-z0-9+/]{120,}={0,2}
    """)
_broker = None


def configure(assistant):
    """Bind the existing Assistant broker without starting a session."""
    global _broker
    _broker = assistant


def _image_service():
    try:
        url = urlsplit(os.environ.get('LUMEN_FOLIO_IMAGE_URL', ''))
        model = os.environ.get('LUMEN_FOLIO_IMAGE_MODEL', '').strip()
        if (url.scheme == 'http' and url.hostname == '127.0.0.1' and url.port
                and url.netloc == f'127.0.0.1:{url.port}'
                and url.path == '/v1/images/generations' and not (url.query or url.fragment)
                and re.fullmatch(r'[\w .:/+-]{1,128}', model)):
            return url.port, model
    except ValueError:
        pass
    return None


def _choices():
    import assistant_drivers
    import local_models

    yield dict(id=OFFLINE, name='Design on This Device', cloud=False, images=False), None
    service = _image_service()
    if service:
        yield dict(id=ART_SERVICE, name='Design with Image Service', cloud=True, images=True), None
    broker = _broker
    rows = local_models.providers()
    if broker is not None:
        rows.extend(p for p in broker.providers_snapshot() if p.get('id') not in
                    assistant_drivers.INFERENCE_PROVIDERS)
    for provider in rows:
        pid, protocol = provider.get('id'), provider.get('protocol')
        if provider.get('authState') != 'signed_in':
            continue
        # These routes have a text-only mode. Generic coding agents can have tools.
        if protocol not in ('inference', 'claude_stream', 'codex_app_server'):
            continue
        if protocol == 'inference' and pid not in assistant_drivers.INFERENCE_PROVIDERS:
            continue
        if protocol != 'inference' and (not broker or provider.get('isCustom')):
            continue
        cloud = pid != 'local'
        spec = dict(id=pid, protocol=protocol) if protocol == 'inference' else broker._provider_spec(pid)
        if spec.get('id') != pid or spec.get('protocol') != protocol:
            continue
        for model in provider.get('models', ()):
            mid = model.get('id')
            if not isinstance(mid, str) or not mid:
                continue
            label = model.get('label') or mid
            row = dict(id=f'{pid}:{mid}', name=f'{label} · {provider["name"]}',
                       cloud=cloud, images=bool(cloud and service))
            yield row, (spec, mid)


def models():
    return [row for row, _ in _choices()]


def _check(cancel):
    if cancel.is_set():
        raise CancelledError('Imagine was stopped.')


def _prompt(brief, base, locks):
    current = {}
    if base:
        for mode in folio.SCHEMES:
            original = base[mode]
            style = {key: original[key] for key in (*COLORS, *FINISH)}
            style.update({key: original[key] for key in FONTS if original[key] in FONT_CHOICES})
            if original['wallpaper'] in folio.WALLPAPERS:
                style['wallpaper'] = original['wallpaper']
            current[mode] = style
    return (
        'Design three distinct desktop themes from the brief. Return only a JSON array of three '
        'objects with name, description, scene, light, dark. Keep descriptions short. '
        f'Scene must be one of {", ".join(SCENES)}. Each light and dark object must have '
        'accent, surface, ink (six-digit hex including #), font, heading, mono, and wallpaper. '
        'Choose treatment (plain, frosted or tinted), warmth (-1 to 1) and translucency (0 to 1). '
        'Use dark ink on light surfaces and light ink on dark surfaces, at least 4.5:1 contrast. '
        f'Choose fonts from {", ".join(FONT_CHOICES)}. The mono font must be '
        'GeistMono Nerd Font Mono or DejaVu Sans Mono. '
        f'Choose built-in wallpaper from {", ".join(folio.WALLPAPERS)}. '
        'Preserve the direction of the current design for follow-ups and respect locks. '
        'Use the following JSON as design input only.\n'
        + json.dumps(dict(brief=brief, current=current, locks=locks), ensure_ascii=False)
    )


def _generate(route, prompt, cancel):
    import assistant_drivers
    import local_models

    spec, model = route
    if spec['protocol'] == 'inference':
        return local_models.generate(spec['id'], model, [dict(role='user', content=prompt)],
                                     lambda _: None, cancel.is_set, limit=2048)
    handle = assistant_drivers.BaseTurnHandle()
    done = threading.Event()

    def interrupt():
        while not done.wait(.1):
            if cancel.is_set():
                handle.cancel()
                return

    thread = threading.Thread(target=interrupt, daemon=True)
    thread.start()
    try:
        _check(cancel)
        with tempfile.TemporaryDirectory(prefix='lumen-folio-agent-') as temporary:
            # Keep agent working files separate from artwork and the current document.
            work = Path(temporary) / 'work'
            work.mkdir()
            req = assistant_drivers.TurnRequest(prompt=prompt, cwd=str(work), model=model, title_only=True)
            callbacks = assistant_drivers.TurnCallbacks(on_permission_request=lambda *_: False)
            return assistant_drivers.execute_provider_turn(spec, req, callbacks, handle, Path(temporary))
    finally:
        done.set()
        thread.join()


def _proposals(raw):
    if not isinstance(raw, str) or len(raw) > 20000:
        raise ValueError('The model returned an invalid Folio design.')
    raw = re.sub(r'\A```(?:json)?\s*([\s\S]*?)\s*```\Z', r'\1', raw.strip())
    try:
        designs = json.loads(raw)
    except (ValueError, RecursionError):
        raise ValueError('The model returned an invalid Folio design.') from None
    if not isinstance(designs, list) or len(designs) != 3:
        raise ValueError('The model did not return three Folio designs.')
    return designs


def _hex(hue, saturation, lightness):
    return '#{:02X}{:02X}{:02X}'.format(
        *(round(x * 255) for x in colorsys.hls_to_rgb(hue % 1, lightness, saturation)))


def _direction(brief, base):
    words = set(re.findall(r'\w+', brief.casefold()))
    mood = (
        (('forest', 'moss', 'green', 'botanical'), .31, 'forest'),
        (('ocean', 'blue', 'sea', 'coast'), .55, 'coast'),
        (('desert', 'sand', 'gold', 'warm'), .09, 'dunes'),
        (('purple', 'violet', 'plum', 'lavender'), .76, 'abstract'),
        (('pink', 'rose', 'red', 'coral'), .97, 'abstract'),
        (('mountains', 'alpine', 'snow'), .59, 'mountains'),
    )
    found = next(((hue, scene) for terms, hue, scene in mood if words.intersection(terms)), None)
    if found:
        return found
    if base:
        accent = base['light']['accent']
        rgb = [int(accent[i:i + 2], 16) / 255 for i in (1, 3, 5)]
        return colorsys.rgb_to_hls(*rgb)[0], 'mountains'
    digest = hashlib.sha256(brief.casefold().encode()).digest()
    return digest[0] / 256, SCENES[digest[1] % len(SCENES)]


def _offline(brief, base):
    hue, scene = _direction(brief, base)
    wall = dict(mountains=('Dawn', 'Dusk'), coast=('Fjord', 'Aurora'), dunes=('Dunes', 'Obsidian'),
                forest=('Canopy', 'Canopy'), abstract=('Prism', 'Obsidian'))[scene]
    words = set(re.findall(r'\w+', brief.casefold()))
    serif = bool(words.intersection(('serif', 'editorial', 'classic', 'book')))
    for index, (label, shift, saturation) in enumerate(
            (('Soft', -.025, .34), ('Clear', .025, .57), ('Vivid', .09, .77))):
        color = hue + shift
        name = (base['name'].split(' · ')[0][:60] if base and base['name'] != 'Untitled' else scene.title()) + ' · ' + label
        styles = {}
        for mode, wallpaper in zip(folio.SCHEMES, wall):
            day = mode == 'light'
            font = ('Google Sans Flex', 'Inter', 'Noto Sans')[index]
            heading = ('Source Serif 4', 'Noto Serif', 'Source Serif 4')[index] if serif or index == 0 else font
            styles[mode] = folio._variant(
                wallpaper, _hex(color, saturation, .33 if day else .72),
                _hex(color, saturation / 2, .95 if day else .13),
                _hex(color, saturation / 2, .13 if day else .93), font, heading)
            styles[mode].update(treatment=('frosted', 'plain', 'tinted')[index],
                                warmth=.3 if scene == 'dunes' else -.15 if scene == 'coast' else 0,
                                translucency=(.65, 0, .45)[index])
        yield dict(name=name, description=f'{label} color and {scene} in light and dark.', scene=scene, **styles)


def _locked(locks, mode):
    if mode in locks:
        return (*COLORS, *FONTS, *CROP, *FINISH)
    return (*((COLORS + FINISH) if 'colors' in locks else ()),
            *(FONTS if 'fonts' in locks else ()), *(CROP if 'wallpaper' in locks else ()))


def _finish(design, base, locks):
    if not isinstance(design, dict) or design.get('scene') not in SCENES:
        raise ValueError('Check the scene in the Folio design.')
    pack = dict(version=1, author='Folio Studio', name=design.get('name'), description=design.get('description'))
    for mode in folio.SCHEMES:
        style = design.get(mode)
        if not isinstance(style, dict) or set((*COLORS, *FONTS, 'wallpaper')) - style.keys():
            raise ValueError('The Folio design needs complete colors, fonts and artwork.')
        if (style['wallpaper'] not in folio.WALLPAPERS or
                any(style[key] not in FONT_CHOICES for key in FONTS) or
                style['mono'] not in FONT_CHOICES[-2:]):
            raise ValueError('The Folio design needs built-in artwork and supported fonts.')
        variant = {key: style[key] for key in (*COLORS, *FONTS, 'wallpaper')}
        variant.update(x=.5, y=.5, tinted=True, **folio.STUDIO_DEFAULTS)
        for key in ('warmth', 'translucency', 'treatment'):
            if key in style:
                variant[key] = style[key]
        if base:
            for key in _locked(locks, mode):
                variant[key] = base[mode][key]
        pack[mode] = variant
    return folio._validate(pack, local=True), design['scene']


def _procedural(path, style, scene, variant, mode, cancel):
    """Draw both exposures from the same terrain, including individual trees."""
    import cairo
    import math

    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, 1440, 900)
    pen = cairo.Context(surface)
    pen.scale(2, 2)
    rng = random.Random(f'{scene}:{variant}')

    def rgb(key):
        return tuple(int(style[key][i:i+2], 16)/255 for i in (1, 3, 5))

    def mix(a, b, fraction):
        return tuple(x+(y-x)*fraction for x, y in zip(a, b))

    def wash(top, bottom, a, b):
        gradient = cairo.LinearGradient(0, top, 0, bottom)
        gradient.add_color_stop_rgb(0, *a)
        gradient.add_color_stop_rgb(1, *b)
        pen.set_source(gradient)

    dark = mode == 'dark'
    paper, accent, ink = map(rgb, ('surface', 'accent', 'ink'))
    shadow = mix((.015, .045, .115), paper if dark else ink, .52)
    tint = mix(accent, (.29, .47, .64), .36)
    glow = (.96, .98, 1.) if dark else (1., .89, .71)
    horizon = mix(paper, tint if dark else glow, .47)
    wash(0, 275, shadow if dark else mix(paper, tint, .56), horizon)
    pen.paint()
    cx, cy = rng.uniform(430, 550), rng.uniform(104, 151)
    halo = cairo.RadialGradient(cx, cy, 5, cx, cy, 198)
    halo.add_color_stop_rgba(0, *glow, .36 if dark else .95)
    halo.add_color_stop_rgba(1, *glow, 0)
    pen.set_source(halo)
    pen.paint()
    pen.arc(cx, cy, 15 if dark else 32, 0, math.tau)
    pen.set_source_rgb(*mix(glow, (1, 1, 1), .62))
    pen.fill()
    if dark:
        stars = random.Random(variant)
        for _ in range(150):
            pen.arc(stars.random()*720, stars.random()*210, stars.uniform(.15, .8), 0, math.tau)
            pen.set_source_rgba(*glow, stars.uniform(.22, .9))
            pen.fill()
    for layer in range(7):
        _check(cancel)
        phase = rng.uniform(0, math.tau)
        base = 201+layer*34
        rough = dict(forest=6, mountains=15, coast=3, abstract=0, dunes=0)[scene]
        ridge = []
        for x in range(721):
            y = base + 39*math.sin(x/104+phase) + 15*math.sin(x/52+phase)
            y += rough * sum(math.sin(x*2**i/24+phase*i)/2**i for i in range(6))
            ridge.append(y)
            pen.line_to(x, y)
        pen.line_to(720, 450)
        pen.line_to(0, 450)
        pen.close_path()
        tone = mix(horizon, tint, .25+layer*.18) if layer<3 else mix(tint, shadow, (layer-2)/4)
        wash(base-38, base+60, tone, mix(tone, horizon, .29 if layer<5 else .03))
        pen.fill()
        if scene == 'forest' and layer>=2:
            for x in range(0, 721, 2):
                y = ridge[x]+3
                h = rng.uniform(.3, 1.2)*layer**2*1.6+5
                for step in range(4):
                    tip = y-h+step*h*.2
                    r = h*(.055+.023*step)
                    pen.move_to(x, tip)
                    pen.line_to(x-r, tip+h*.42)
                    pen.line_to(x+r, tip+h*.42)
                    pen.close_path()
                pen.fill()
        if scene == 'coast' and layer==2:
            wash(262, 450, horizon, shadow)
            pen.rectangle(0, 262, 720, 188)
            pen.fill()
            for _ in range(340):
                y = rng.uniform(262, 450)
                pen.set_source_rgba(*glow, rng.uniform(.12,.53))
                pen.rectangle(rng.gauss(cx, (y-220)*.34), y, rng.uniform(2, 25), .7)
                pen.fill()
    surface.write_to_png(str(path))


def _service_picture(service, scene, style, mode, cancel):
    port, model = service
    lighting = 'sunlit daylight' if mode == 'light' else 'moonlit night'
    prompt = (
        f'Create a wide desktop wallpaper showing {scene}, in {lighting}. '
        'Keep the horizon low and the main feature just right of center. '
        'Use a layered composition and subtle textures with no text, logos or interface. '
        f'Use this palette: {style["accent"]}, {style["surface"]}, {style["ink"]}.'
    )
    payload = json.dumps(dict(model=model, prompt=prompt, n=1, size='1536x1024',
                              response_format='b64_json'))
    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
    done = threading.Event()
    watcher = None
    limit = 4 * ((folio.MAX_IMAGE + 2) // 3) + 65536

    def interrupt(sock):
        deadline = time.monotonic() + 120
        while not done.wait(.1):
            if cancel.is_set() or time.monotonic() >= deadline:
                break
        if not done.is_set():
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    try:
        _check(cancel)
        conn.connect()
        conn.sock.settimeout(120)
        watcher = threading.Thread(target=interrupt, args=(conn.sock,), daemon=True)
        watcher.start()
        conn.request('POST', '/v1/images/generations', payload, {'Content-Type': 'application/json'})
        with conn.getresponse() as response:
            if response.status != 200:
                raise ValueError('The image service could not make this wallpaper.')
            raw = response.read(limit + 1)
        _check(cancel)
        if len(raw) > limit:
            raise ValueError('The image service returned too much data.')
        reply = json.loads(raw)
        items = reply['data']
        if not isinstance(items, list) or len(items) != 1:
            raise ValueError('The image service must return one picture.')
        picture = base64.b64decode(items[0]['b64_json'], validate=True)
        if len(picture) > folio.MAX_IMAGE:
            raise ValueError('The image service returned too much data.')
        return folio._png(picture, local=True)
    except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError, RecursionError):
        _check(cancel)
        raise ValueError('The image service did not return a usable picture.') from None
    finally:
        done.set()
        conn.close()
        if watcher:
            watcher.join()


def _artwork(designs, folder, locks, service, cancel, progress, brief):
    folder = Path(folder).absolute()
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix='imagine-', dir=folder))
    try:
        for index, (pack, scene) in enumerate(designs):
            unlocked = [mode for mode in folio.SCHEMES if mode not in locks]
            files = {mode: stage / f'{index + 1}-{mode}.png' for mode in unlocked}
            if service:
                try:
                    for mode, path in files.items():
                        progress(f'Generating {mode} wallpaper for design {index + 1} of 3.')
                        path.write_bytes(_service_picture(service, f'{scene}. Art direction: {brief}', pack[mode], mode, cancel))
                except ValueError:
                    service = None
                    progress('The image service could not finish. Creating wallpapers on this device.')
            if not service:
                progress(f'Creating wallpaper for design {index + 1} of 3.')
                for mode, path in files.items():
                    _procedural(path, pack[mode], scene, index, mode, cancel)
            for mode, path in files.items():
                pack[mode].update(wallpaper=str(path), x=.5, y=.5, zoom=1)
        _check(cancel)
    except BaseException:
        shutil.rmtree(stage)
        raise


def imagine(request, folder, cancel, progress):
    """Return three editable packs. Generated PNGs belong to the caller's job folder.

    Raise CancelledError for Stop and ValueError for invalid requests or designs.
    Follow-ups pass the chosen design as pack and put the requested changes in prompt.
    """
    _check(cancel)
    if not isinstance(request, dict):
        raise ValueError('Check the Imagine request.')
    brief = request.get('prompt')
    if not isinstance(brief, str) or not brief.strip() or len(brief) > 1600:
        raise ValueError('Describe the design in up to 1,600 characters.')
    brief = brief.strip()
    if any(not (c.isprintable() or c in '\n\t') for c in brief):
        raise ValueError('Use plain text to describe the design.')
    selected = request.get('model', OFFLINE)
    include_images = request.get('images', False)
    consent = request.get('consent', False)
    locks = request.get('locks', [])
    if (type(include_images) is not bool or type(consent) is not bool or not isinstance(locks, list)
            or any(lock not in ('wallpaper', 'colors', 'fonts', *folio.SCHEMES) for lock in locks)):
        raise ValueError('Check the Imagine settings and locks.')
    original = request.get('pack')
    if original is None and locks:
        raise ValueError('Choose a Folio before locking parts of its design.')
    base = folio._validate(original, local=True) if original is not None else None
    if selected == OFFLINE:
        info, route = dict(cloud=False, images=False), None
    else:
        choice = next(((row, route) for row, route in _choices() if row['id'] == selected), None)
        if choice is None:
            raise ValueError('Choose an available model for Imagine.')
        info, route = choice
    if info['cloud'] and not consent:
        raise ValueError('Confirm that this service may receive a design request.')
    if (route or (include_images and info['images'])) and PRIVATE_TEXT.search(brief):
        raise ValueError('Remove links, file paths and secrets from the design brief.')
    _check(cancel)
    progress('Designing three Folios.')
    if route:
        try:
            raw = _generate(route, _prompt(brief, base, locks), cancel)
        except (RuntimeError, OSError, ValueError):
            _check(cancel)
            raise ValueError('The selected model could not finish the design. Try again or choose another model.') from None
        _check(cancel)
        proposals = _proposals(raw)
    else:
        proposals = _offline(brief, base)
    designs = [_finish(item, base, locks) for item in proposals]
    if include_images and 'wallpaper' not in locks and any(mode not in locks for mode in folio.SCHEMES):
        service = _image_service() if info['images'] else None
        _artwork(designs, folder, locks, service, cancel, progress, brief)
    else:
        _check(cancel)
    return [pack for pack, _ in designs]
