#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline sandboxed HTML/CSS/SVG -> PDF renderer for Personal Apps.

Reuses the proven Bubblewrap (`--unshare-all`) + WeasyPrint pipeline from Mail
(`mail/mail_layout.py`), tailored for Personal Apps:
  - Allows CSS Flexbox/Grid, custom typography/colors, `@page` print rules,
    inline `<svg>`, and local app images under `assets/` or `data/`.
  - Strictly blocks `<script>`, `<iframe>`, `<object>`, `<embed>`, event
    handlers (`on*`), path traversal, and ALL network requests (`--unshare-all`).
  - Supports two modes:
      * `preview`: responsive screen layout sized to the viewport width and
        trimmed cleanly to content height for `html_preview` in `LumenAppHost`.
      * `print`: paginated document PDF honoring `@page` (default US Letter)
        for `ctx.print_html()` and LumenStep's native `LMPrint` sheet.
"""
from __future__ import annotations

import base64
from io import BytesIO
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from typing import Any

MAX_HTML_BYTES = 2 << 20
MAX_PDF_BYTES = 16 << 20
MAX_IMAGES = 64
MAX_IMAGE_BYTES = 16 << 20


def _bwrap_usable() -> bool:
    bwrap = shutil.which('bwrap')
    if not bwrap:
        return False
    try:
        proc = subprocess.run(
            [bwrap, '--ro-bind', '/', '/', '--unshare-pid', '--proc', '/proc', '--dev', '/dev', '/bin/true'],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
        return proc.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def _raster_image_bytes(raw: bytes) -> tuple[bytes, str]:
    from PIL import Image, ImageOps
    with Image.open(BytesIO(raw), formats=['PNG', 'JPEG', 'GIF', 'WEBP']) as im:
        if im.width * im.height > 12_000_000 or max(im.size) > 8192:
            raise ValueError('Image too large')
        im = ImageOps.exif_transpose(im)
        im.thumbnail((1800, 2400))
        out = BytesIO()
        im = im.convert('RGBA' if im.has_transparency_data else 'RGB')
        im.info.clear()
        im.save(out, 'PNG', compress_level=1)
        return out.getvalue(), 'image/png'


def _sanitize_svg_bytes(raw: bytes) -> bytes:
    from defusedxml import ElementTree

    namespace = '{http://www.w3.org/2000/svg}'
    elements = {
        'svg', 'g', 'defs', 'symbol', 'use', 'title', 'desc', 'path', 'rect',
        'circle', 'ellipse', 'line', 'polyline', 'polygon', 'text', 'tspan',
        'linearGradient', 'radialGradient', 'stop', 'clipPath', 'mask', 'pattern',
    }
    attributes = {
        'id', 'viewBox', 'preserveAspectRatio', 'width', 'height', 'x', 'y',
        'x1', 'y1', 'x2', 'y2', 'cx', 'cy', 'r', 'rx', 'ry', 'fx', 'fy', 'fr',
        'd', 'points', 'transform', 'opacity', 'fill', 'fill-rule', 'fill-opacity',
        'stroke', 'stroke-width', 'stroke-opacity', 'stroke-linecap',
        'stroke-linejoin', 'stroke-miterlimit', 'stroke-dasharray',
        'stroke-dashoffset', 'gradientUnits', 'gradientTransform', 'spreadMethod',
        'offset', 'stop-color', 'stop-opacity', 'clip-path', 'clip-rule',
        'clipPathUnits', 'mask', 'maskUnits', 'maskContentUnits', 'patternUnits',
        'patternContentUnits', 'patternTransform', 'font-family', 'font-size',
        'font-weight', 'font-style', 'text-anchor', 'dominant-baseline', 'dx',
        'dy', 'href', '{http://www.w3.org/1999/xlink}href',
    }
    root = ElementTree.fromstring(raw, forbid_dtd=True)
    if root.tag not in ('svg', namespace + 'svg'):
        raise ValueError('Expected an SVG image.')
    for index, node in enumerate(root.iter()):
        if index >= 16000:
            raise ValueError('SVG image is too complex.')
        for child in list(node):
            if child.tag.removeprefix(namespace) not in elements:
                node.remove(child)
        for name, value in list(node.attrib.items()):
            if (name not in attributes
                    or (name.endswith('href') and not re.fullmatch(r'#[\w.-]+', value))
                    or '\\' in value
                    or (re.search(r'url\s*\(', value, re.I)
                        and not re.fullmatch(r'url\(#[\w.-]+\)', value))):
                del node.attrib[name]
    return ElementTree.tostring(root, encoding='utf-8')


def _safe_app_file(app_root: Path, rel_src: str) -> Path | None:
    clean = str(rel_src or '').strip()
    if not clean or clean.startswith(('http://', 'https://', 'file://', '//')):
        return None
    if clean.startswith('/'):
        return None
    rel = Path(clean)
    if '..' in rel.parts:
        return None
    root = app_root.resolve()
    for base in (root / 'data', root / 'assets', root):
        cand = (base / rel).resolve()
        try:
            cand.relative_to(root)
        except ValueError:
            continue
        if cand.is_file():
            return cand
    return None


def _render_offline(payload: dict[str, Any]) -> bytes:
    import html5lib
    import tinycss2
    import weasyprint

    raw_html = str(payload.get('html') or '')
    if len(raw_html.encode('utf-8')) > MAX_HTML_BYTES:
        raise ValueError('HTML document exceeds size limit.')
    mode = 'print' if payload.get('mode') == 'print' else 'preview'
    width = max(240, min(1400, int(payload.get('width') or 680)))
    dark = bool(payload.get('dark'))
    app_root = Path(str(payload.get('app_root') or '/app')).resolve()

    tree = html5lib.parse(raw_html, namespaceHTMLElements=False)
    image_cache: dict[str, tuple[bytes, str]] = {}
    remaining = MAX_IMAGE_BYTES

    def load_image(src: str) -> tuple[bytes, str] | None:
        nonlocal remaining
        key = str(src or '').strip()
        if not key:
            return None
        if key in image_cache:
            return image_cache[key]
        if len(image_cache) >= MAX_IMAGES or remaining <= 0:
            return None
        try:
            if key.lower().startswith('data:image/svg+xml'):
                if ';base64,' in key.lower():
                    raw = base64.b64decode(key.split(',', 1)[1], validate=False)
                else:
                    from urllib.parse import unquote
                    raw = unquote(key.split(',', 1)[1]).encode('utf-8')
                data = _sanitize_svg_bytes(raw)
                mime = 'image/svg+xml'
            elif key.lower().startswith('data:image/'):
                raw = base64.b64decode(key.split(',', 1)[1], validate=False)
                data, mime = _raster_image_bytes(raw)
            else:
                fp = _safe_app_file(app_root, key)
                if fp is None or fp.stat().st_size > 8 * 1024 * 1024:
                    return None
                raw = fp.read_bytes()
                if fp.suffix.lower() == '.svg':
                    data = _sanitize_svg_bytes(raw)
                    mime = 'image/svg+xml'
                else:
                    data, mime = _raster_image_bytes(raw)
        except Exception:
            return None
        remaining -= len(data)
        if remaining < 0:
            return None
        image_cache[key] = (data, mime)
        return data, mime

    def sanitize_css(css_text: str) -> str:
        rules = tinycss2.parse_stylesheet(css_text, skip_comments=True, skip_whitespace=True)
        out: list[str] = []
        for rule in rules:
            if rule.type == 'qualified-rule':
                ser = rule.serialize()
                if 'url(' in ser.lower():
                    ser = re.sub(r'url\s*\(\s*["\']?\s*https?://[^)]*\)', 'none', ser, flags=re.I)
                out.append(ser)
            elif rule.type == 'at-rule':
                kw = rule.lower_at_keyword
                if kw == 'page' and mode == 'print':
                    out.append(rule.serialize())
                elif kw == 'media' and rule.content:
                    media = tinycss2.serialize(rule.prelude).strip().lower()
                    allowed = ('all', 'print', 'only print') if mode == 'print' else ('all', 'screen', 'only screen')
                    if media in allowed:
                        out.append(sanitize_css(tinycss2.serialize(rule.content)))
        return '\n'.join(out)

    blocked_tags = {
        'script', 'iframe', 'frame', 'frameset', 'embed', 'object',
        'audio', 'video', 'link', 'base', 'meta', 'template', 'noscript',
    }
    for idx, parent in enumerate(tree.iter()):
        if idx > 16000:
            raise ValueError('HTML document is too complex.')
        for el in list(parent):
            tag = el.tag
            if not isinstance(tag, str) or tag.lower() in blocked_tags or tag.startswith('{'):
                parent.remove(el)
                continue
            low_tag = tag.lower()
            if low_tag == 'style':
                el.text = sanitize_css(el.text or '').replace('</', '<\\/')
            for attr in list(el.attrib):
                lattr = attr.lower()
                if lattr.startswith('on') or lattr in ('srcset', 'ping', 'action', 'formaction'):
                    del el.attrib[attr]
            if low_tag == 'img':
                src = el.attrib.get('src', '').strip()
                loaded = load_image(src)
                if loaded:
                    blob, mime = loaded
                    el.set('src', f'data:{mime};base64,{base64.b64encode(blob).decode("ascii")}')
                else:
                    alt = ' '.join((el.attrib.get('alt') or '').split())[:96]
                    el.tag = 'span'
                    el.attrib.clear()
                    el.text = alt

    markup = html5lib.serialize(tree, omit_optional_tags=False, quote_attr_values='always')

    def offline_fetcher(url: str) -> Any:
        if str(url).startswith('data:') and not str(url).lower().startswith('data:image/svg+xml'):
            return weasyprint.default_url_fetcher(url)
        loaded = load_image(url)
        if not loaded:
            raise ValueError('Blocked external resource in offline renderer.')
        blob, mime = loaded
        if hasattr(weasyprint.urls, 'URLFetcherResponse'):
            return weasyprint.urls.URLFetcherResponse(url, blob, {'Content-Type': mime})
        return {'string': blob, 'mime_type': mime}

    offline_fetcher._fail_on_errors = False  # type: ignore[attr-defined]
    media_type = 'print' if mode == 'print' else 'screen'
    document = weasyprint.HTML(string=markup, media_type=media_type, url_fetcher=offline_fetcher)

    if mode == 'print':
        base_css = weasyprint.CSS(string="""
            @page { size: letter; margin: 0.55in; }
            html { color: #202B43; background: #FFFFFF; font: 11pt/1.45 'Inter', 'Liberation Sans', sans-serif; }
            body { margin: 0; overflow-wrap: anywhere; }
            img, svg { max-width: 100%; height: auto; }
            table { border-collapse: collapse; width: 100%; }
        """)
        rendered = document.render(stylesheets=[base_css], presentational_hints=True)
    else:
        # Match Mail's document surface: default to crisp white paper so
        # authored HTML reports/tables stay high-contrast in Dark Mode unless
        # the HTML explicitly sets its own background.
        _ = dark
        base_css = weasyprint.CSS(string=f"""
            @page {{ size: {width}px 18000px !important; margin: 0 !important; }}
            html {{ background: #FFFFFF; color: #202B43; font: 14px/1.5 'Inter', 'Liberation Sans', sans-serif; }}
            body {{ margin: 16px; overflow-wrap: anywhere; }}
            img, svg {{ max-width: 100%; height: auto; }}
            table {{ border-collapse: collapse; }}
            pre {{ white-space: pre-wrap; }}
        """)
        rendered = document.render(stylesheets=[base_css], presentational_hints=True)
        if rendered.pages:
            page = rendered.pages[0]
            right = float(width)
            bottom = 0.0
            border = 0.0
            for box in page._page_box.descendants():
                if box is page._page_box:
                    continue
                if box.element_tag not in ('html', 'body', None):
                    border = max(border, box.position_y + box.border_height())
                if getattr(box, 'text', None) or getattr(box, 'replacement', None):
                    right = max(right, box.position_x + box.width)
                    bottom = max(bottom, box.position_y + box.height)
            page.width = max(width, min(1800, math.ceil(right)))
            page.height = max(120, min(18000, math.ceil(max(bottom, min(border, bottom + 96))) + 24))

    pdf = rendered.write_pdf()
    if len(pdf) > MAX_PDF_BYTES:
        raise ValueError('Rendered PDF exceeds limit.')
    return pdf


def render_html_to_pdf(
    html: str,
    *,
    app_dir: str | Path | None = None,
    width: int = 680,
    mode: str = 'preview',
    dark: bool = False,
) -> bytes:
    """Render HTML to PDF inside an offline bwrap sandbox (or fallback in nested test containers)."""
    payload = {
        'html': str(html or ''),
        'width': int(width or 680),
        'mode': 'print' if mode == 'print' else 'preview',
        'dark': bool(dark),
        'app_root': '/app',
    }
    raw_in = json.dumps(payload, ensure_ascii=False).encode('utf-8')
    script_path = str(Path(__file__).resolve())
    app_path = Path(app_dir).resolve() if app_dir else None

    if _bwrap_usable():
        cmd = [
            shutil.which('bwrap') or '/usr/bin/bwrap',
            '--unshare-all', '--die-with-parent', '--new-session',
            '--ro-bind', '/usr', '/usr',
            '--symlink', 'usr/bin', '/bin',
            '--symlink', 'usr/lib', '/lib',
            '--ro-bind-try', '/lib64', '/lib64',
            '--ro-bind-try', '/usr/lib64', '/usr/lib64',
            '--ro-bind-try', '/etc/fonts', '/etc/fonts',
            '--ro-bind-try', '/var/cache/fontconfig', '/var/cache/fontconfig',
            '--ro-bind', script_path, '/render_html.py',
            '--dev', '/dev', '--tmpfs', '/tmp', '--chdir', '/tmp',
            '--clearenv', '--setenv', 'HOME', '/tmp', '--setenv', 'LANG', 'C.UTF-8',
        ]
        if app_path and app_path.is_dir():
            cmd.extend(['--ro-bind', str(app_path), '/app'])
        else:
            cmd.extend(['--tmpfs', '/app'])
        cmd.extend(['--', '/usr/bin/python3', '-IB', '/render_html.py', '--offline'])
        done = subprocess.run(cmd, input=raw_in, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=12, check=False)
        if done.returncode != 0 or not done.stdout.startswith(b'%PDF-'):
            raise RuntimeError(done.stderr.decode('utf-8', errors='replace').strip() or 'HTML rendering failed.')
        return done.stdout

    if os.environ.get('LUMEN_ALLOW_CONTAINER_SANDBOX_FALLBACK') != '1':
        raise RuntimeError('Bubblewrap (bwrap) is required for offline HTML rendering.')

    payload['app_root'] = str(app_path) if (app_path and app_path.is_dir()) else '/tmp'
    return _render_offline(payload)


def main() -> int:
    if len(sys.argv) == 2 and sys.argv[1] == '--offline':
        try:
            payload = json.loads(sys.stdin.buffer.read().decode('utf-8'))
            pdf = _render_offline(payload)
            sys.stdout.buffer.write(pdf)
            return 0
        except Exception as exc:
            sys.stderr.write(f'{exc}\n')
            return 1
    if len(sys.argv) >= 2 and sys.argv[1] == '--render':
        app_dir = sys.argv[2] if len(sys.argv) > 2 else ''
        width = int(sys.argv[3]) if len(sys.argv) > 3 else 680
        mode = sys.argv[4] if len(sys.argv) > 4 else 'preview'
        dark = (sys.argv[5] == '1') if len(sys.argv) > 5 else False
        try:
            html = sys.stdin.buffer.read().decode('utf-8', errors='replace')
            pdf = render_html_to_pdf(html, app_dir=app_dir or None, width=width, mode=mode, dark=dark)
            sys.stdout.buffer.write(pdf)
            return 0
        except Exception as exc:
            sys.stderr.write(f'{exc}\n')
            return 1
    sys.stderr.write('Usage: lumen_app_html.py --render <app_dir> <width> <preview|print> <0|1>\n')
    return 2


if __name__ == '__main__':
    raise SystemExit(main())
