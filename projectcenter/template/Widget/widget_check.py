#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Check Resources/widget.json and source.py, then export the widget.

Problems print as file:line: error: so that the Issues panel can open them.
Messages go to stderr, the stream that ProjectCenter reads during a build.
"""
import binascii
import json
import os
import re
import struct
import sys
import zlib
from json.decoder import scanstring
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent
OUT = ROOT / 'build'
MANIFEST = 'Resources/widget.json'
SOURCE = 'Resources/source.py'
TYPES = ('column', 'row', 'grid', 'stack', 'spacer', 'text', 'number', 'countdown',
         'symbol', 'image', 'progress', 'gauge', 'sparkline', 'list',
         'clockFace', 'calendarGrid', 'button', 'switch', 'toggle', 'textInput', 'carousel', 'dropTarget')


def say(message):
    print(message, file=sys.stderr, flush=True)


def report(file, line, message):
    say(f'{file}:{line}: error: {" ".join(str(message).split())}')


def load_widgets():
    """The desktop's validator: installed, in a test container or in a checkout."""
    places = [Path('/usr/lib/lumenstep/desktop'), Path('/desktop')]
    places += [parent / 'desktop' for parent in ROOT.parents]
    for place in places:
        if not (place / 'widgets.py').is_file() or not (place / 'lumen_mcp.py').is_file():
            continue
        sys.path.insert(0, str(place))
        try:
            import widgets
            return widgets
        except ImportError as error:
            say(f'widget_check: cannot load {place}/widgets.py: {error}')
            sys.path.pop(0)
    return None


def key_lines(text):
    """Map paths such as view.children[1].text to line numbers in valid JSON."""
    lines = {}
    decoder = json.JSONDecoder()
    space = re.compile(r'[ \t\r\n]*')

    def skip(at):
        return space.match(text, at).end()

    def value(at, path):
        at = skip(at)
        lines.setdefault(path, text.count('\n', 0, at) + 1)
        if text[at] == '{':
            at = skip(at + 1)
            while text[at] != '}':
                start = at
                key, at = scanstring(text, at + 1)
                child = f'{path}.{key}' if path else key
                lines[child] = text.count('\n', 0, start) + 1
                at = value(skip(at) + 1, child)  # Past the colon.
                at = skip(at)
                if text[at] == ',':
                    at = skip(at + 1)
            return at + 1
        if text[at] == '[':
            at, index = skip(at + 1), 0
            while text[at] != ']':
                at = skip(value(at, f'{path}[{index}]'))
                index += 1
                if text[at] == ',':
                    at = skip(at + 1)
            return at + 1
        return decoder.raw_decode(text, at)[1]

    value(0, '')
    return lines


def line_for(lines, path):
    """The line of a key, or of its nearest parent that the file contains."""
    while path:
        if path in lines:
            return lines[path]
        path = re.sub(r'(\.[^.\[\]]*|\[\d+\]|^[^.\[\]]+)$', '', path)
    return 1


def basic_errors(bundle):
    """Structure only, for machines without the desktop's validator."""
    errors = []

    def need(good, path, message):
        if not good:
            errors.append({'path': path, 'error': message, 'fix': ''})

    if not isinstance(bundle, dict):
        need(False, '', 'Widget manifest must be a JSON object.')
        return errors
    need(bundle.get('widget') == 1, 'widget', 'Set "widget": 1.')
    need(isinstance(bundle.get('name'), str) and bundle['name'].strip(), 'name', 'Set a "name".')
    sizes = bundle.get('sizes')
    need(isinstance(sizes, list) and sizes and all(s in ('small', 'medium', 'large', 'wide') for s in sizes),
         'sizes', 'Use "small", "medium", "large" or "wide".')
    need(isinstance(bundle.get('sample'), dict), 'sample', 'Add a "sample" object.')
    need(isinstance(bundle.get('empty'), str) and bundle['empty'].strip(), 'empty', 'Add an "empty" message.')

    def node(item, path):
        if not isinstance(item, dict) or item.get('type') not in TYPES:
            need(False, f'{path}.type', 'View node needs a known "type".')
        elif item['type'] == 'carousel':
            pages = item.get('pages')
            need(isinstance(pages, list) and pages, f'{path}.pages', 'Add at least one carousel page.')
            for p_idx, page in enumerate(pages if isinstance(pages, list) else []):
                if isinstance(page, dict):
                    node(page.get('view'), f'{path}.pages[{p_idx}].view')
                else:
                    need(False, f'{path}.pages[{p_idx}]', 'Carousel page must be an object with "title" and "view".')
        elif item['type'] in ('column', 'row', 'grid', 'stack'):
            children = item.get('children')
            need(isinstance(children, list) and children, f'{path}.children', 'Add at least one child.')
            for index, child in enumerate(children if isinstance(children, list) else []):
                node(child, f'{path}.children[{index}]')

    node(bundle.get('view'), 'view')
    return errors


def placeholder_png(path):
    """A small gray image for machines that cannot draw the contact sheet."""
    width, height = 480, 270
    rows = (b'\x00' + b'\xdd' * width) * height

    def chunk(kind, data):
        return (struct.pack('>I', len(data)) + kind + data +
                struct.pack('>I', binascii.crc32(kind + data)))

    path.write_bytes(b'\x89PNG\r\n\x1a\n' +
                     chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 0, 0, 0, 0)) +
                     chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


def shareable(bundle):
    """Leave out local paths and approvals, as the desktop's export does."""
    def strip(value):
        if isinstance(value, str) and value.strip().startswith(('/', '~')):
            return ''
        if isinstance(value, list):
            return [strip(item) for item in value]
        if isinstance(value, dict):
            return {key: strip(item) for key, item in value.items()}
        return value

    bundle = json.loads(json.dumps(bundle))
    grants = bundle.get('grants')
    if isinstance(grants, dict):
        grants.pop('cross_taint_owner_approved', None)
        if 'paths' in grants:
            grants['paths'] = [item for item in strip(grants['paths'] or []) if item]
    for spec in (bundle.get('settings') or {}).values():
        if 'default' in spec:
            spec['default'] = strip(spec['default'])
    return bundle


def main():
    name = sys.argv[1] if len(sys.argv) > 1 else ROOT.name
    export = OUT / f'{name}.lumenwidget'
    sheet = OUT / 'contact-sheet.png'
    summary = OUT / 'widget-report.json'
    # A failed check must not leave an older export to send by mistake.
    for stale in (export, sheet, summary):
        stale.unlink(missing_ok=True)

    failed = False
    try:
        text = (ROOT / MANIFEST).read_text(encoding='utf-8')
        bundle = json.loads(text)
    except json.JSONDecodeError as error:
        report(MANIFEST, error.lineno, f'{error.msg} (column {error.colno})')
        failed = True
    except (OSError, UnicodeError) as error:
        report(MANIFEST, 1, error)
        failed = True

    source = None
    if (ROOT / SOURCE).is_file():
        try:
            source = (ROOT / SOURCE).read_text(encoding='utf-8')
            compile(source, SOURCE, 'exec')
        except SyntaxError as error:
            report(SOURCE, error.lineno or 1, error.msg)
            failed = True
        except (OSError, UnicodeError, ValueError) as error:
            report(SOURCE, 1, error)
            failed = True
    if failed:
        return 1

    lines = key_lines(text)
    config = bundle.get('source') if isinstance(bundle, dict) else None
    if source is None and isinstance(config, dict) and config.get('type') == 'python':
        report(MANIFEST, line_for(lines, 'source'), f'{SOURCE} is missing.')
        return 1

    widgets = load_widgets()
    try:
        result = widgets.validate_widget_bundle(bundle, source_code=source) if widgets else None
        errors = result['errors'] if result else basic_errors(bundle)
    except Exception as error:  # A value of the wrong type can stop the layout.
        report(MANIFEST, line_for(lines, 'view'), f'The widget could not be laid out: {error}')
        return 1
    seen = set()
    for error in errors:
        message = error['error']
        # The empty layout is built from "name" and "empty", not from "view".
        path = 'empty' if message.startswith('[dark_2x_empty') else error['path']
        line = line_for(lines, path)
        key = (line, re.sub(r'^\[[^\]]*\] ', '', message))
        if key not in seen:
            seen.add(key)
            report(MANIFEST, line, f'{message} {error.get("fix", "")}')
    if errors:
        return 1

    OUT.mkdir(exist_ok=True)
    drawn = bool(widgets and widgets.cairo)
    if drawn:
        widgets.validate_widget_bundle(bundle, source_code=source, contact_sheet_path=sheet)
    else:
        placeholder_png(sheet)
    archive = {'format': 'lumenwidget/1', 'bundle': shareable(bundle), 'source_py': source}
    export.write_text(json.dumps(archive, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')
    export.chmod(0o600)

    if result:
        cells = sum(1 for cell in result['cells'] if cell['passed'])
        status = f'{cells}/{result["cell_count"]} Layout & Contrast Cells Verified'
        say(f'Verified {cells}/{result["cell_count"]} widget cells and exported '
              f'build/{export.name} ({result["elapsed_ms"]:.0f} ms)')
    else:
        status = 'Structure checked only. Layout and contrast were not verified'
        say(f'Checked structure and exported build/{export.name}. '
              'Layout and contrast were not verified: widgets.py was not found.')
    if not drawn:
        status += ' · Contact sheet unavailable'
    summary.write_text(json.dumps({'status': status}) + '\n', encoding='utf-8')
    return 0


if __name__ == '__main__':
    sys.exit(main())
