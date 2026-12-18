# SPDX-License-Identifier: GPL-2.0-or-later
"""Isolated directory and audio fixtures. No external traffic or user library."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import io
import json
import os
import sys
import time
import unittest
import wave

import sources

base = os.environ['LUMEN_LISTEN_FIXTURES']
feed = f'''<rss xmlns:itunes="urn:itunes" xmlns:podcast="urn:podcast"><channel>
<title>Night School</title><itunes:author>Amelia West</itunes:author>
<item><title>In the observatory</title><guid>first</guid><itunes:duration>00:00:42</itunes:duration>
<pubDate>Tue, 18 Mar 2025 18:00:00 GMT</pubDate>
<description>Meet the &lt;b&gt;astronomers&lt;/b&gt;.</description>
<podcast:chapters url="{base}/chapters"/><podcast:transcript url="{base}/text"/>
<enclosure type="audio/wav" url="{base}/audio"/></item>
<item><title>Mapping the sky</title><guid>second</guid><itunes:duration>42</itunes:duration>
<enclosure type="audio/wav" url="{base}/audio"/></item></channel></rss>'''.encode()


class Server(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        route = self.path.split('?')[0]
        if route == '/slow':
            time.sleep(20)
            return
        if route == '/redirect':
            self.send_response(302)
            self.send_header('Location', 'file:///no-access')
            self.end_headers()
            return
        data = {
            '/search': json.dumps({'results': [dict(feedUrl=base+'/feed', collectionName='Night School',
                                                    artistName='Amelia West')]}).encode(),
            '/json/stations/search': json.dumps([
                dict(name='Midnight Jazz', country='France', tags='jazz', codec='WAV', url=base+'/audio'),
                dict(name='Green Room', country='Ireland', tags='folk', url=base+'/audio2'),
                dict(name='Out of range', url=base+'/invalid')]).encode(),
            '/feed': feed, '/chapters': b'{"chapters":[{"startTime":15,"title":"Moonrise"}]}',
            '/text': b'Welcome to Night School.', '/audio': audio, '/audio2': audio,
            '/invalid': b'not audio or xml',
        }[route]
        self.send_response(200)
        if route == '/audio' and self.headers.get('Icy-MetaData') == '1':
            self.send_header('icy-metaint', '8192')
            title = b"StreamTitle='A summer evening';".ljust(32, b'\0')
            data = b''.join(data[i:i+8192] + (b'\x02'+title if i == 0 else b'\x00')
                            for i in range(0,len(data),8192))
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass


class Test(unittest.TestCase):
    def test_channels(self):
        show, first, second = sources.feed(base+'/feed')
        self.assertEqual(show['id'], sources.directory('shows', 'night')[0]['id'])
        self.assertNotEqual(first['id'], second['id'])
        self.assertEqual(first['duration'], 42)
        self.assertEqual(first['notes'], 'Meet the astronomers.')
        self.assertIn('0:15  Moonrise', sources.run(dict(action='details', item=first)))
        self.assertEqual(len(sources.directory('radio', 'tag:jazz')), 3)
        opml = Path('/tmp/shows.opml')
        opml.write_text(f'<opml><body><outline><outline xmlUrl="{base}/feed"/><outline xmlUrl="{base}/feed"/></outline></body></opml>')
        self.assertEqual([x['id'] for x in sources.opml(opml)], [show['id']])

    def test_refused(self):
        for url in (base+'/redirect', 'file:///etc/hosts', 'http://127.0.0.1:1', 'http://[::1]:1'):
            with self.assertRaises((ValueError, OSError)):
                sources.fetch(url)
        with self.assertRaises(ValueError):
            sources.read(base+'/feed', 10)


if __name__ == '__main__':
    data = io.BytesIO()
    with wave.open(str(next(Path(os.environ['LUMEN_MUSIC_LIBRARY']).glob('*/01*.wav')))) as src:
        with wave.open(data, 'wb') as out:
            out.setparams(src.getparams())
            out.writeframes(src.readframes(src.getnframes())*3)
    audio = data.getvalue()
    server = ThreadingHTTPServer(('127.0.0.1', int(base.rsplit(':',1)[1])), Server)
    import threading
    threading.Thread(target=server.serve_forever, daemon=True).start()
    tests = unittest.main(exit=False)
    if not tests.result.wasSuccessful():
        sys.exit(1)
    Path('/tmp/listen-ready').touch()
    while True:
        time.sleep(30)
