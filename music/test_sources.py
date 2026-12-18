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
import hashlib
import subprocess
from urllib.parse import parse_qs, urlsplit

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
    def do_POST(self):
        login = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if (self.path != '/Users/AuthenticateByName' or login != dict(Username='Rowan', Pw='demo-password')
                or not self.headers.get('Authorization', '').startswith('MediaBrowser ')):
            self.send_error(401)
            return
        self.reply(dict(User=dict(Id='listener'), AccessToken='fixture-token'))

    def reply(self, record):
        data = json.dumps(record).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def library(self, route):
        params = parse_qs(urlsplit(self.path).query)
        auth = self.headers.get('Authorization', '')
        if route.startswith('/rest/'):
            salt = params['s'][0]
            digest = hashlib.md5(('demo-password'+salt).encode()).hexdigest()
            if params['t'] != [digest] or params['u'] != ['Rowan']:
                self.send_error(401)
                return
            if route == '/rest/search3.view':
                rows = [dict(id='harbor', title='Harbor Lights', artist='Rowan Stone',
                             album='Distant Shores', duration=42),
                        dict(id='pulse', title='Signal Fire', artist='The Crossing',
                             album='Open Water', duration=42)]
                if params.get('query'):
                    rows = [r for r in rows if params['query'][0].lower() in r['title'].lower()]
                return self.reply({'subsonic-response': dict(status='ok', searchResult3=dict(song=rows))})
        elif route.startswith('/api/'):
            if auth != 'Bearer fixture-token':
                self.send_error(401)
                return
            book = dict(id='b1', media=dict(metadata=dict(title='Along the Coast', authorName='Rowan Stone'),
                        tracks=[dict(index=1, contentUrl='https://example.invalid/untrusted')],
                        audioFiles=[dict(index=2, ino='772', duration=42), dict(index=1, ino='771', duration=42)],
                        chapters=[dict(start=0, title='The lighthouse'), dict(start=42, title='Homecoming')]))
            if route == '/api/libraries':
                return self.reply(dict(libraries=[dict(id='books', name='Seaside', mediaType='book')]))
            if route == '/api/libraries/books/items':
                return self.reply(dict(results=[book]))
            if route == '/api/libraries/books/search':
                return self.reply(dict(book=[dict(libraryItem=book)]))
            if route == '/api/items/b1':
                return self.reply(book)
        else:
            if 'Token="fixture-token"' not in auth:
                self.send_error(401)
                return
            if route == '/Items':
                return self.reply(dict(Items=[dict(Id='track1', Name='Smoke Signals', Artists=['River'],
                                                   RunTimeTicks=420000000)]))
        if route not in ('/rest/stream.view', '/Audio/track1/stream', '/api/items/b1/file/771/download',
                         '/api/items/b1/file/772/download'):
            self.send_error(404)
            return
        start = int(self.headers['Range'][6:-1])
        self.send_response(206)
        self.send_header('Content-Length', str(len(audio)-start))
        self.send_header('Content-Range', f'bytes {start}-{len(audio)-1}/{len(audio)}')
        self.end_headers()
        try:
            self.wfile.write(audio[start:])
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, *_):
        pass

    def do_GET(self):
        route = self.path.split('?')[0]
        if route.startswith(("/api/", "/rest/", "/Audio/", "/Items")):
            return self.library(route)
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
    def test_libraries(self):
        for service in ('Navidrome', 'Jellyfin', 'Audiobookshelf'):
            books = service == 'Audiobookshelf'
            login = dict(service=service, address=base, user='Rowan', device='fixture',
                         secret='fixture-token' if books else 'demo-password')
            with self.assertRaises(ValueError):
                sources.LibraryServer(dict(login, secret='bad')).browse('', {}, 0)
            server = sources.LibraryServer(login)
            if service == 'Jellyfin':
                self.assertNotIn('secret', server.account)
                server = sources.LibraryServer(server.account)
            item = server.browse('', {}, 0)[0]
            if books:
                volume = server.browse('Coast', item, 0)[0]
                self.assertEqual(volume, server.browse('', item, 0)[0])
                item = server.browse('', volume, 0)[0]
                self.assertEqual(item['chapters'][1]['start'], 42)
                self.assertEqual(item['parts'][0]['ino'], '771')
            elif service == 'Navidrome':
                self.assertEqual(len(server.browse('Harbor', {}, 0)), 1)
            self.assertNotIn(login['secret'], json.dumps(item))
            with server.stream(item, item['parts'][0] if books else None) as stream:
                self.assertEqual(stream.read(4), b'RIFF')
                stream.seek(2076)
                self.assertEqual(stream.read(320), audio[2076:2396])
            request = dict(action='decode', account=server.account, item=item, directory='/tmp',
                           speed=1, start=68 if books else 26)
            result = subprocess.run([sys.executable, '-I', sources.__file__], input=json.dumps(request).encode(),
                                    stdout=subprocess.PIPE, timeout=8, check=True)
            self.assertTrue(result.stdout.endswith(b'!') and len(result.stdout) > 96000)
        for address in ('http://example.test', 'https://u:p@example.test', base+'?key=x', base+'#frag'):
            with self.assertRaises(ValueError):
                sources.LibraryServer(dict(login, address=address))
        with self.assertRaises(ValueError):
            server.open('/redirect')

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
