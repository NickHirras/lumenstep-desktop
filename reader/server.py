# SPDX-License-Identifier: GPL-3.0-or-later
"""Disposable loopback feeds, including delayed and transient failures."""
import http.server
import os
import sys
import time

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
