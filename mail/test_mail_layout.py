# SPDX-License-Identifier: GPL-2.0-or-later
"""Round-trip synthetic newsletters through the isolated Mail renderer."""
import base64
from io import BytesIO
import subprocess
import threading
import unittest
from unittest.mock import patch

import gi
gi.require_version("Poppler", "0.18")
from gi.repository import GLib, Poppler
from PIL import Image
from mail_layout import supervise


def picture():
    out = BytesIO()
    Image.new("RGB", (260, 110), "teal").save(out, "PNG")
    return out.getvalue()


URL = "https://photos.example.invalid/banner.png"


class Layout(unittest.TestCase):
    def page(self, data):
        meta, pdf = supervise(data)
        doc = Poppler.Document.new_from_bytes(GLib.Bytes.new(pdf), None)
        self.assertEqual(doc.get_n_pages(), 1)
        page = doc.get_page(0)
        self.assertLess(page.get_size()[1], 800)
        return meta, page

    def test_inline_and_links(self):
        markup = """<style>@import 'https://other.example.invalid/a.css';
                    @media screen { .stats {background:#eef} }</style>
                    <script>bad script</script><table class="stats" width="600"><tr>
                    <td><img src="cid:chart%40report"></td><td><b>Weekly report</b>
                    <a href="https://example.invalid/report">Read more</a>
                    <a href="file:///etc/passwd">local</a>
                    <a href="javascript:void(0)">blocked</a></td></tr></table>
                    <img src="file:///etc/passwd"><img src="cid:missing">"""
        meta, page = self.page(dict(markup=markup, inline={"chart@report": base64.b64encode(picture()).decode()}))
        self.assertEqual(meta, dict(remote=0, loaded=0))
        self.assertIn("Weekly report", page.get_text())
        self.assertNotIn("script", page.get_text())
        self.assertNotIn("https:", page.get_text())
        self.assertEqual(len(page.get_image_mapping()), 1)
        links = page.get_link_mapping()
        self.assertEqual(len(links), 1)
        action = links[0].action
        self.assertEqual(action.uri.uri, "https://example.invalid/report")

    @patch("mail_pictures.fetch_pictures")
    def test_remote_consent(self, fetch):
        data = dict(markup=f'<img src="{URL}"><img width="1" src="{URL}?pixel">')
        meta, page = self.page(data)
        fetch.assert_not_called()
        self.assertEqual(meta, dict(remote=1, loaded=0))
        self.assertFalse(page.get_image_mapping())
        fetch.return_value = {URL: picture()}
        meta, page = self.page(dict(data, pictures=True))
        fetch.assert_called_once_with([URL])
        self.assertEqual(meta, dict(remote=1, loaded=1))
        self.assertEqual(len(page.get_image_mapping()), 1)

    @patch("mail_pictures.WORKERS", 1)
    def test_seven_images_recover_with_no_user_action(self):
        from test_mail_pictures import FakeSocket, response
        # Use synthetic HTTP exchanges, then decode and lay out real images.
        self.responses = [response(status=503), response(status=504)] + [response(picture())] * 7
        self.requests = []
        self.enterContext(patch("mail_pictures._connect", side_effect=lambda *_: FakeSocket(self)))
        markup = '<table><tr>' + ''.join(f'<td><img width="64" alt="Day" src="{URL}?day={i}"></td>'
                                          for i in range(7)) + '</tr></table>'
        meta, page = self.page(dict(markup=markup, pictures=True))
        self.assertEqual(meta, dict(remote=7, loaded=7))
        self.assertEqual(len(page.get_image_mapping()), 7)

    def test_broken_picture_keeps_text(self):
        meta, page = self.page(dict(markup='<div>Report<img alt="Chart" src="cid:x">',
                                    inline={"x": "not an image"}))
        self.assertIn("Report", page.get_text())
        self.assertIn("Chart", page.get_text())
        self.assertFalse(page.get_image_mapping())

    def test_damaged_pictures_and_a_portrait_photo(self):
        # The GIF has no colors and the TIFF is one for more than 4 GB. Either crashes a GNUstep app.
        turned = BytesIO()
        note = Image.Exif()
        note[0x112] = 6
        Image.new("RGB", (260, 110), "teal").save(turned, "JPEG", exif=note)
        damaged = {"gif": b"GIF89a\2\0\2\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\x84Q\0;",
                   "tiff": b"II+\0\x08\0\0\0" + b"\xff" * 64, "photo": turned.getvalue()}
        meta, page = self.page(dict(markup='<p>Report</p><img alt="Chart" src="cid:gif">'
                                           '<img alt="Scan" src="cid:tiff"><img src="cid:photo">',
                                    inline={k: base64.b64encode(v).decode() for k, v in damaged.items()}))
        self.assertIn("Report", page.get_text())
        self.assertIn("Scan", page.get_text())
        areas = [image.area for image in page.get_image_mapping()]
        self.assertTrue(any(a.y2 - a.y1 > a.x2 - a.x1 for a in areas), "The portrait photo lies on its side")

    def test_slow_pictures_do_not_block_reading(self):
        # Hold two downloads until the early PDF is actually readable.
        from mail_pictures import _Batch
        release = threading.Event()
        art = picture()
        def download(batch, url, idle, retry):
            if url.endswith(('0', '1')):
                release.wait(5)
            return art

        frames = []
        def capture(meta, pdf):
            doc = Poppler.Document.new_from_bytes(GLib.Bytes.new(pdf), None)
            page = doc.get_page(0)
            self.assertIn('Weekly report', page.get_text())
            self.assertNotIn('Goal percentage', page.get_text())
            frames.append((meta, page.get_size()))
            release.set()

        markup = '<h2>Weekly report</h2>' + ''.join(
            f'<img width="64" height="64" alt="Goal percentage" src="{URL}?day={i}">' for i in range(7))
        with patch.object(_Batch, 'fetch', download):
            capture(*supervise(dict(markup=markup, pictures=True), emit=capture))
        self.assertEqual([m for m, _ in frames], [dict(remote=7, loaded=i) for i in (5, 7)])
        self.assertEqual(frames[0][1], frames[1][1])

    def test_unreadable_falls_back(self):
        with self.assertRaises(subprocess.CalledProcessError):
            supervise(dict(markup="<html><div hidden>Malformed"))


if __name__ == "__main__":
    unittest.main()
