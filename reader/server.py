# SPDX-License-Identifier: GPL-3.0-or-later
"""Disposable loopback feeds, discovery APIs, and transient failures."""
import http.server
import json
import os
import sys
import time
import urllib.parse
import xml.sax.saxutils
import zlib

os.chdir('/work/reader/fixtures')


class Handler(http.server.SimpleHTTPRequestHandler):
    attempts = 0

    def end_headers(self):
        self.send_header("ETag", '"lumen-test-v1"')
        super().end_headers()

    def send_bytes(self, code, content_type, body):
        self.send_response(code)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        params = urllib.parse.parse_qs(parsed.query)
        port = self.server.server_port

        if path == '/api/feedly/v3/search/feeds':
            q = (params.get('query') or [''])[0]
            payload = {
                'results': [
                    {
                        'feedId': f'feed/http://127.0.0.1:{port}/sample-rss20.xml',
                        'title': f'Live Match for {q}',
                        'description': 'Active engineering feed returned by loopback Feedly mock',
                        'website': f'http://127.0.0.1:{port}/site',
                        'subscribers': 4200,
                        'velocity': 3.5,
                    },
                    {
                        'feedId': f'feed/http://127.0.0.1:{port}/sample-atom10.xml',
                        'title': 'Dormant Feed',
                        'description': 'Inactive feed ranked after active matches',
                        'website': f'http://127.0.0.1:{port}/',
                        'subscribers': 99000,
                        'velocity': 0,
                    },
                    {
                        'feedId': 'feed/javascript:alert(1)',
                        'title': 'Bad JS Feed',
                        'description': 'Must be rejected',
                        'subscribers': 100000,
                        'velocity': 10,
                    },
                    {
                        'feedId': 'feed/file:///etc/passwd',
                        'title': 'Bad File Feed',
                        'description': 'Must be rejected',
                        'subscribers': 100000,
                        'velocity': 10,
                    },
                ]
            }
            self.send_bytes(200, 'application/json; charset=utf-8', json.dumps(payload).encode('utf-8'))
            return

        if path == '/api/feedly-fail/v3/search/feeds':
            self.send_bytes(429, 'application/json', b'{"errorMessage":"rate limited"}')
            return

        if path == '/api/feedly-slow/v3/search/feeds':
            time.sleep(4)
            self.send_bytes(200, 'application/json', b'{"results":[]}')
            return

        if path == '/feedle/rss/' or path == '/feedle/rss':
            q = (params.get('query') or ['topic'])[0]
            esc = xml.sax.saxutils.escape(q)
            xml_body = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<rss version="2.0"><channel>'
                f'<title>Feedle: {esc}</title>'
                f'<link>http://127.0.0.1:{port}/feedle/rss/?query={urllib.parse.quote(q, safe="")}</link>'
                '<description>Mock Feedle topic stream</description>'
                f'<item><title>Note about {esc}</title>'
                f'<guid>feedle-{esc}-1</guid>'
                f'<link>http://127.0.0.1:{port}/posts/1</link>'
                '<description>Topic match body</description></item>'
                '</channel></rss>'
            ).encode('utf-8')
            self.send_bytes(200, 'application/rss+xml; charset=utf-8', xml_body)
            return

        if path == '/multi-site':
            html = (
                '<!DOCTYPE html><html><head><title>Multi</title>'
                '<link rel="alternate" type="application/rss+xml" title="Main Feed" href="/sample-rss20.xml">'
                '<link rel="alternate" type="application/atom+xml" title="Design Dispatch" href="/sample-atom10.xml">'
                '<link rel="alternate" type="application/rss+xml" title="Main Feed Dup" href="/sample-rss20.xml">'
                '</head><body>Multiple feeds</body></html>'
            ).encode('utf-8')
            self.send_bytes(200, 'text/html; charset=utf-8', html)
            return

        if path == '/yt-handle':
            html = (
                '<!DOCTYPE html><html><head><title>Channel</title></head>'
                '<body><script>var yt = {"channelId":"UC_TEST_12345"};</script></body></html>'
            ).encode('utf-8')
            self.send_bytes(200, 'text/html; charset=utf-8', html)
            return

        if path == '/blog-no-link/':
            html = b'<!DOCTYPE html><html><head><title>No Link Blog</title></head><body>Hello</body></html>'
            self.send_bytes(200, 'text/html; charset=utf-8', html)
            return

        if path == '/blog-no-link/feed':
            with open('sample-rss20.xml', 'rb') as f:
                self.send_bytes(200, 'application/rss+xml; charset=utf-8', f.read())
            return

        if self.headers.get("If-None-Match") == '"lumen-test-v1"':
            self.send_response(304)
            self.end_headers()
            return
        pages = {
            '/site': '<!DOCTYPE html><html><head><link rel=stylesheet href=a.css><LINK href="/sample-rss20.xml" type="application/rss+xml" rel="alternate">',
            '/plain-site': '<html><head><title>Hello</title></head><body>No feed</body></html>',
            '/loop': '<html><link rel="alternate" type="application/atom+xml" href="/loop">',
        }
        if path in pages or path == '/bomb':
            body = pages.get(path, '').encode()
            self.send_response(200)
            if path == '/bomb':
                squeeze = zlib.compressobj(9, zlib.DEFLATED, 31)
                body = b''.join(squeeze.compress(b' ' * 1048576) for _ in range(200)) + squeeze.flush()
                self.send_header('Content-Encoding', 'gzip')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path.startswith('/slow'):
            time.sleep(4)
            self.path = '/sample-atom10.xml'
        if path == '/retry':
            Handler.attempts += 1
            if Handler.attempts == 1:
                self.send_error(503)
                return
            self.path = '/sample-rss20.xml'
        super().do_GET()


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
