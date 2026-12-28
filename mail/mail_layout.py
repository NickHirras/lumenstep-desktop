#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""One message in, static, selectable HTML layouts out. No mailbox credentials.

The supervisor can retrieve HTTPS pictures only on explicit request. All CSS,
font, image decoding and document layout run in a separate offline namespace.
Each frame has a JSON header line followed by counted PDF bytes on a private pipe.
"""
import base64
from html.parser import HTMLParser
import json
import os
import re
import resource
import subprocess
import sys
from urllib.parse import unquote, urlsplit

MAX_INPUT = 6 << 20
MAX_PDF = 12 << 20
# A single translucent gray pixel. It occupies the original image's box.
PLACEHOLDER = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPombVFAQAFiwH76lMoaQAAAABJRU5ErkJggg=='


class PictureList(HTMLParser):
    def __init__(self):
        super().__init__()
        self.urls = {}

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == 'img':
            if any(re.fullmatch(r'[01](?:px)?', (attrs.get(k) or '').strip()) for k in ('width', 'height')):
                return
            value = attrs.get('src')
        elif tag in ('table', 'body', 'td', 'tr'):
            value = attrs.get('background')
        else:
            return
        value = (value or '').strip()
        if value.lower().startswith('https://') and len(value) <= 4096 and len(self.urls) < 64:
            self.urls[value] = None


def supervise(data, emit=None):
    pictures = PictureList()
    pictures.feed(data['markup'])
    pictures.close()
    images = {}
    if data.get('pictures') is True and pictures.urls:
        sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
        from mail_pictures import fetch_pictures
        def preview(snapshot):
            try:
                frame = layout(data, snapshot, len(pictures.urls), pending=True)
            except (ValueError, subprocess.SubprocessError):
                return  # An image-only message may need its pictures first.
            emit(*frame)

        options = {'preview': preview} if emit else {}
        images = fetch_pictures(list(pictures.urls), **options)
    return layout(data, images, len(pictures.urls))


def layout(data, images, remote, pending=False):
    payload = {'scale': data.get('scale', 1), 'markup': data['markup'], 'inline': data.get('inline', {}), 'requested': data.get('pictures') is True,
               'pending': pending,
               'images': {url: base64.b64encode(blob).decode() for url, blob in images.items()}}
    args = ['/usr/bin/bwrap', '--unshare-all', '--die-with-parent', '--new-session',
            '--ro-bind', '/usr', '/usr', '--symlink', 'usr/lib', '/lib',
            '--symlink', 'usr/lib64', '/lib64', '--ro-bind', '/etc/fonts', '/etc/fonts',
            '--ro-bind-try', '/var/cache/fontconfig', '/var/cache/fontconfig',
            '--ro-bind', os.path.realpath(__file__), '/layout.py',
            '--dev', '/dev', '--tmpfs', '/tmp', '--chdir', '/tmp',
            '--clearenv', '--setenv', 'HOME', '/tmp', '--setenv', 'LANG', 'C.UTF-8',
            '--', '/usr/bin/python3', '-IB', '/layout.py', '--offline']
    done = subprocess.run(args, input=json.dumps(payload, ensure_ascii=False).encode(),
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=9, check=True)
    header, pdf = done.stdout.split(b'\n', 1)
    if not pdf.startswith(b'%PDF-') or len(pdf) > MAX_PDF:
        raise ValueError('Document unavailable')
    return dict(remote=remote, loaded=int(header)), pdf


def raster(blob):
    """Allow only bounded raster pictures. Flatten animation and discard metadata."""
    from io import BytesIO
    from PIL import Image, ImageOps
    raw = base64.b64decode(blob, validate=True)
    with Image.open(BytesIO(raw), formats=['PNG', 'JPEG', 'GIF', 'WEBP']) as im:
        if im.width * im.height > 8_000_000 or max(im.size) > 8192:
            raise ValueError('Oversized picture')
        # A phone stores a portrait photo on its side, with a note that says so.
        im = ImageOps.exif_transpose(im)
        im.thumbnail((1600, 2400))
        result = BytesIO()
        im = im.convert('RGBA' if im.has_transparency_data else 'RGB')
        im.info.clear()
        im.save(result, 'PNG', compress_level=1)
        return result.getvalue()


def render(data):
    import html5lib
    import math
    import tinycss2
    import weasyprint
    tree = html5lib.parse(data['markup'], namespaceHTMLElements=False)
    pictures, loaded, failed = {}, set(), set()
    remaining = 24 << 20

    def picture(src):
        nonlocal remaining
        src = src.strip()
        if src in pictures:
            return pictures[src]
        if not src or src in failed or len(pictures) >= 72 or remaining <= 0:
            return None
        cid = src.lower().startswith('cid:')
        embedded = src.lower().startswith('data:image/')
        if cid:
            blob = data['inline'].get(unquote(src[4:]).strip('<>'))
        elif embedded:
            blob = src.partition(',')[2]
        else:
            blob = data['images'].get(src)
        if not blob:
            return None
        try:
            raw = raster(blob)
            remaining -= len(raw)
            if remaining < 0:
                return None
        except Exception:
            failed.add(src)
            return None
        if not cid and not embedded:
            loaded.add(src)
        pictures[src] = raw
        return raw

    def safe_link(url):
        try:
            u = urlsplit(url)
            return (len(url) <= 4096 and u.scheme in ('https', 'http') and u.hostname
                    and u.username is None and not re.search(r'[\s\\\x00-\x1f]', url))
        except ValueError:
            return False

    def styles(css):
        # Email often wraps desktop styles in @media screen. Omit imports,
        # named pages, custom fonts and print-only rules.
        rules = tinycss2.parse_stylesheet(css, skip_comments=True, skip_whitespace=True)
        out = []
        for rule in rules:
            if rule.type == 'qualified-rule':
                out.append(rule.serialize())
            elif rule.type == 'at-rule' and rule.lower_at_keyword == 'media' and rule.content:
                media = tinycss2.serialize(rule.prelude).strip().lower()
                if media in ('screen', 'all', 'only screen'):
                    out.append(styles(tinycss2.serialize(rule.content)))
        return '\n'.join(out)

    blocked = {'script', 'iframe', 'frame', 'embed', 'object', 'svg', 'math', 'audio', 'video',
               'link', 'base', 'meta', 'title', 'input', 'button', 'select', 'textarea', 'template'}
    for i, parent in enumerate(tree.iter()):
        if i > 12000:
            raise ValueError('Complex document')
        for el in list(parent):
            tag = el.tag
            if not isinstance(tag, str) or tag in blocked or tag.startswith('{'):
                parent.remove(el)
                continue
            if tag == 'style':
                el.text = styles(el.text or '').replace('</', '<\\/')
            for attr in list(el.attrib):
                if attr.startswith('on') or attr in ('srcset', 'rel', 'ping', 'download', 'action'):
                    del el.attrib[attr]
            if 'href' in el.attrib and (tag != 'a' or not safe_link(el.attrib['href'])):
                del el.attrib['href']
            if tag == 'img':
                src = el.attrib.get('src', '').strip()
                if not picture(src):
                    if data.get('pending') and src.lower().startswith('https://'):
                        # Keep the sender's geometry for fixed-size charts.
                        # Don't flash broken-image labels while loading.
                        if all(re.fullmatch(r'[1-9][0-9]{0,3}', el.get(k, '')) for k in ('width', 'height')):
                            el.set('src', 'data:image/png;base64,' + PLACEHOLDER)
                            continue
                    alt = ' '.join(el.attrib.get('alt', '').split())[:96]
                    el.tag = 'span'
                    el.attrib.clear()
                    # Keep fallback labels readable inside narrow table columns.
                    el.set('style', 'font: 12px/1.25 sans-serif; overflow-wrap: normal')
                    el.text = alt
    # Image-only newsletters still need a way to request the artwork.
    body = tree.find('body')
    if body is not None and not ''.join(body.itertext()).strip() and not pictures:
        candidates = PictureList()
        candidates.feed(data['markup'])
        if candidates.urls and not data.get('pending'):
            body.text = ('Pictures are unavailable.' if data.get('requested') else
                         'This message contains only remote pictures. You can enable them in Reading Settings.')
    # Re-serialize to keep the parser's wrappers and selector matching in sync.
    markup = html5lib.serialize(tree, omit_optional_tags=False, quote_attr_values='always')

    def provide(url):
        raw = picture(url)
        if not raw:
            raise ValueError('No resource')
        if hasattr(weasyprint.urls, 'URLFetcherResponse'):
            return weasyprint.urls.URLFetcherResponse(url, raw, {'Content-Type': 'image/png'})
        return {'string': raw, 'mime_type': 'image/png'}

    provide._fail_on_errors = False
    document = weasyprint.HTML(string=markup, media_type='screen', url_fetcher=provide)
    measure = round(660 / max(1, min(2, data.get("scale", 1))))
    css = weasyprint.CSS(string="""
        @page { size: 660px 27000px !important; margin: 0 !important; }
        html { background: white; color: #202631; font: 16px/1.45 'Liberation Sans', sans-serif; }
        body { margin: 16px; overflow-wrap: anywhere; }
        img { max-width: 100%; }
        pre { white-space: pre-wrap; }
        * { position: static !important; page-break-before: auto !important;
            page-break-after: auto !important; -weasy-link: none !important; }
        a[href] { -weasy-link: attr(href) !important; }
    """.replace("660px", f"{measure}px"))
    doc = document.render(stylesheets=[css], presentational_hints=True)
    if len(doc.pages) != 1:
        raise ValueError('Long message')
    page = doc.pages[0]
    # Trim the single continuous canvas to the contents, expanding it for
    # fixed-width newsletter tables. No paper margins or page breaks.
    right, bottom, border = measure, 0, 0
    for box in page._page_box.descendants():
        if box is page._page_box:
            continue
        if box.element_tag not in ('html', 'body', None):
            border = max(border, box.position_y + box.border_height())
        if getattr(box, 'text', None) or getattr(box, 'replacement', None):
            right = max(right, box.position_x + box.width)
            bottom = max(bottom, box.position_y + box.height)
    if right > 1500 or not 0 < bottom <= 27000:
        raise ValueError('Invalid dimensions')
    page.width = math.ceil(right)
    page.height = math.ceil(max(bottom, min(border, bottom + 100))) + 18
    pdf = doc.write_pdf()
    if len(pdf) > MAX_PDF:
        raise ValueError('Large output')
    return len(loaded), pdf


def send_frame(meta, pdf, partial=True):
    header = dict(meta, size=len(pdf), partial=partial)
    sys.stdout.buffer.write(json.dumps(header).encode() + b'\n' + pdf)
    sys.stdout.buffer.flush()


def main():
    offline = sys.argv[1:] == ['--offline']
    if offline:
        resource.setrlimit(resource.RLIMIT_AS, (768 << 20,) * 2)
        resource.setrlimit(resource.RLIMIT_CPU, (6, 7))
        resource.setrlimit(resource.RLIMIT_FSIZE, (16 << 20,) * 2)
    data = json.loads(sys.stdin.buffer.read((24 << 20) if offline else MAX_INPUT))
    if offline:
        header, pdf = render(data)
        sys.stdout.buffer.write(json.dumps(header).encode() + b'\n' + pdf)
    else:
        send_frame(*supervise(data, emit=send_frame), partial=False)


if __name__ == '__main__':
    try:
        main()
    except Exception:
        # Never log message contents, addresses or resource URLs.
        sys.exit(1)
