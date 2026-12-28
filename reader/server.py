# SPDX-License-Identifier: GPL-3.0-or-later
"""Disposable loopback feeds, including delayed and transient failures."""
import http.server
import os
import sys
import time
import zlib

os.chdir('/work/reader/fixtures')


class Handler(http.server.SimpleHTTPRequestHandler):
    attempts = 0

    def end_headers(self):
        self.send_header("ETag", '"lumen-test-v1"')
        super().end_headers()

    def do_GET(self):
        if self.headers.get("If-None-Match") == '"lumen-test-v1"':
            self.send_response(304)
            self.end_headers()
            return
        pages = {'/site': '<!DOCTYPE html><html><head><link rel=stylesheet href=a.css><LINK href="/sample-rss20.xml" type="application/rss+xml" rel="alternate">',
                 '/plain-site': '<html><head><title>Hello</title></head><body>No feed</body></html>',
                 '/loop': '<html><link rel="alternate" type="application/atom+xml" href="/loop">'}
        if self.path in pages or self.path == '/bomb':
            body = pages.get(self.path, '').encode()
            self.send_response(200)
            if self.path == '/bomb':
                squeeze = zlib.compressobj(9, zlib.DEFLATED, 31)
                body = b''.join(squeeze.compress(b' ' * 1048576) for _ in range(200)) + squeeze.flush()
                self.send_header('Content-Encoding', 'gzip')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path.startswith('/slow'):
            time.sleep(4)
            self.path = '/sample-atom10.xml'
        if self.path == '/retry':
            Handler.attempts += 1
            if Handler.attempts == 1:
                self.send_error(503)
                return
            self.path = '/sample-rss20.xml'
        super().do_GET()


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
