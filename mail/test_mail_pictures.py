# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline picture policy tests. Use real HTTP framing over synthetic sockets."""
import base64
import io
import os
import socket
import ssl
import threading
import time
import unittest
from unittest.mock import patch

import mail_pictures as pictures

URL = "https://media.example.org:443/card.png?x=1#fragment"
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8A"
                       "AQUBAScY42YAAAAASUVORK5CYII=")
PUBLIC = "93.184.216.34"


def response(body=PNG, mime="image/png", status=200, extra="", length=None):
    head = (f"HTTP/1.1 {status} Test\r\nContent-Type: {mime}\r\n"
            f"Content-Length: {len(body) if length is None else length}\r\n{extra}\r\n")
    return head.encode() + body


def redirect(where):
    return response(b"", status=302, extra=f"Location: {where}\r\nSet-Cookie: test=private\r\n")


class FakeSocket:
    def __init__(self, session):
        self.session = session

    def __enter__(self):
        return self

    def __exit__(self, *args):
        pass

    def close(self):
        pass

    def settimeout(self, timeout):
        self.session.assertGreater(timeout, 0)
        self.session.assertLessEqual(timeout, 1.5)

    def connect(self, endpoint):
        self.session.connects.append(endpoint)

    def sendall(self, data):
        self.session.requests.append(data)

    def makefile(self, mode):
        data = self.session.responses.pop(0) if self.session.responses else b""
        return io.BytesIO(data)


class PictureTests(unittest.TestCase):
    def setUp(self):
        self.requests, self.connects, self.names = [], [], []
        self.responses = [response()]
        self.addresses = [PUBLIC]
        self.dns = self.enterContext(patch.object(socket, "getaddrinfo", side_effect=self.resolve))
        self.enterContext(patch.object(socket, "socket", side_effect=lambda *args: FakeSocket(self)))
        self.tls = self.enterContext(patch.object(ssl.SSLContext, "wrap_socket", autospec=True,
                                                  side_effect=self.handshake))

    def resolve(self, host, port, **kw):
        self.assertTrue(host.endswith("."))
        self.assertEqual(port, 443)
        return [(socket.AF_INET6 if ":" in ip else socket.AF_INET, socket.SOCK_STREAM,
                 socket.IPPROTO_TCP, "", (ip, 443)) for ip in self.addresses]

    def handshake(self, context, sock, server_hostname):
        self.assertTrue(context.check_hostname)
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        self.assertIsNone(context.keylog_filename)
        self.names.append(server_hostname)
        return sock

    def test_verified_pinned_direct_connection(self):
        with patch.dict(os.environ, {"HTTPS_PROXY": "http://proxy.example.org:3128",
                                     "SSLKEYLOGFILE": "/does/not/exist/test"}):
            self.assertEqual(pictures.fetch_pictures([URL, URL]), {URL: PNG})
        self.assertEqual(self.dns.call_count, 1)
        self.assertEqual(self.connects, [(PUBLIC, 443)])
        self.assertEqual(self.names, ["media.example.org"])
        wire, = self.requests
        self.assertTrue(wire.startswith(b"GET /card.png?x=1 HTTP/1.1\r\n"))
        self.assertIn(b"Host: media.example.org\r\n", wire)
        for header in (b"Authorization:", b"Cookie:", b"Referer:", b"User-Agent:", b"fragment"):
            self.assertNotIn(header, wire)

    def test_unsafe_urls_rejected_before_dns(self):
        bad = ["http://media.example.org/a", "data:image/png,abc", "file:///local/path",
               "https://localhost/a", "https://printer.local/", "https://x.internal/",
               "https://name@media.example.org/a", "https://media.example.org:444/",
               "https://127.1/a", "https://2130706433/", "https://0x7f000001/",
               "https://[::ffff:127.0.0.1]/", "https://[fe80::1%25eth0]/", "https://127%2e0.0.1/",
               "https://host.example.org\\@localhost", "https://example.org/a\r\nCookie:a",
               "https://example.org/" + "a" * 9000, "https://[", None, 5]
        self.assertEqual(pictures.fetch_pictures(bad), {})
        self.dns.assert_not_called()
        self.assertEqual(self.connects, [])

    def test_private_mixed_and_special_dns_results(self):
        for address in ["127.0.0.1", "192.168.1.1", "172.17.1.1", "10.1.0.1", "0.0.0.0",
                        "169.254.169.254", "100.64.0.1", "192.0.2.1", "224.0.0.1", "240.0.0.1",
                        "::", "::1", "fe80::1", "fd00::1", "ff02::1", "::ffff:127.0.0.1",
                        "64:ff9b::a00:1", "2002:a00:1::1", "2001:db8::1", "2001:4860::1%3"]:
            with self.subTest(address=address):
                self.addresses = [PUBLIC, address]
                self.assertEqual(pictures.fetch_pictures([URL]), {})
                self.assertEqual(self.connects, [])

    def test_each_redirect_has_a_new_public_pin_and_no_state(self):
        self.responses = [redirect("/new"), redirect("//img.example.org/picture"), response()]
        self.addresses = ["2606:4700:4700::1111"]
        self.assertEqual(pictures.fetch_pictures([URL]), {URL: PNG})
        self.assertEqual(self.dns.call_count, 3)
        self.assertEqual(self.names, ["media.example.org", "media.example.org", "img.example.org"])
        self.assertEqual(self.connects, [(self.addresses[0], 443)] * 3)
        self.assertFalse(any(b"Cookie:" in req or b"Referer:" in req for req in self.requests))

    def test_rebinding_and_redirect_limits(self):
        self.dns.side_effect = [self.resolve("a.", 443), [(socket.AF_INET, 1, 6, "", ("10.1.0.1", 443))]]
        self.responses = [redirect("/new"), response()]
        self.assertEqual(pictures.fetch_pictures([URL]), {})
        self.assertEqual(self.connects, [(PUBLIC, 443)])
        self.dns.side_effect = self.resolve
        for where in ["http://media.example.org/", "//localhost/", "file:///test"]:
            self.responses = [redirect(where), response()]
            self.assertEqual(pictures.fetch_pictures([URL]), {})
        self.requests.clear()
        self.responses = [redirect("/loop")] * 10
        self.assertEqual(pictures.fetch_pictures([URL]), {})
        self.assertEqual(len(self.requests), pictures.MAX_REDIRECTS + 1)

    def test_certificate_failure_does_not_send(self):
        self.tls.side_effect = ssl.SSLCertVerificationError()
        self.assertEqual(pictures.fetch_pictures([URL]), {})
        self.assertFalse(self.requests)

    def test_mime_signatures_and_truncation(self):
        for item in (response(b"<html>"), response(b"<svg/>", "image/svg+xml"),
                     response(mime="text/html"), response(status=404), response(mime="image/jpeg"),
                     response(length=len(PNG) + 2), response(extra="Content-Encoding: gzip\r\n"),
                     response(extra="Content-Length: 2\r\n"), response(length=pictures.MAX_IMAGE + 2)):
            self.responses = [item]
            self.assertEqual(pictures.fetch_pictures([URL]), {})
        for mime, data in (("image/png", PNG), ("image/gif", b"GIF89a....;"),
                           ("image/jpeg", b"\xff\xd8\xff....\xff\xd9"),
                           ("image/webp", b"RIFF\x08\x00\x00\x00WEBPVP8 ")):
            self.responses = [response(data, mime)]
            self.assertEqual(pictures.fetch_pictures([URL]), {URL: data})

    def test_chunked_body_limit_and_batch_limit(self):
        chunked = (b"HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nTransfer-Encoding: chunked\r\n\r\n"
                   + b"%x\r\n" % len(PNG) + PNG + b"\r\n0\r\n\r\n")
        self.responses = [chunked, chunked]
        with patch.object(pictures, "MAX_IMAGE", len(PNG) - 1):
            self.assertEqual(pictures.fetch_pictures([URL]), {})
        self.assertEqual(pictures.fetch_pictures([URL]), {URL: PNG})
        self.responses = [response()] * 8
        with patch.object(pictures, "MAX_TOTAL", len(PNG) * 2):
            self.assertEqual(len(pictures.fetch_pictures([URL + str(i) for i in range(8)])), 2)
        with patch.object(pictures, "MAX_PICTURES", 3):
            self.assertEqual(len(pictures.fetch_pictures([URL + str(i) for i in range(8)])), 3)

    @patch.object(pictures, "WORKERS", 1)
    def test_only_missing_images_are_retried(self):
        urls = [f"https://media.example.org/day/{day}" for day in range(7)]
        self.responses = [response(status=503), b""] + [response()] * 7
        self.assertEqual(pictures.fetch_pictures(urls), dict.fromkeys(urls, PNG))
        paths = [request.split()[1] for request in self.requests]
        self.assertEqual(paths, [f"/day/{i}".encode() for i in [0, 1, 2, 3, 4, 5, 6, 0, 1]])
        # The five consecutive successful downloads shared one connection.
        self.assertEqual(len(self.connects), 5)

    def test_no_retries_for_denied_or_invalid_content(self):
        for item in (response(status=404), response(status=429),
                     response(status=503, extra="Retry-After: 20\r\n"),
                     response(mime="text/html"), response(b"invalid")):
            self.responses = [item, response()]
            self.assertEqual(pictures.fetch_pictures([URL]), {})
            self.assertEqual(len(self.responses), 1)
        self.responses = [response(status=502)] * 3
        self.assertEqual(pictures.fetch_pictures([URL]), {})
        self.assertEqual(len(self.responses), 1)

    def test_timeout_retries_on_a_fresh_connection(self):
        self.tls.side_effect = [TimeoutError(), FakeSocket(self)]
        self.assertEqual(pictures.fetch_pictures([URL]), {URL: PNG})
        self.assertEqual(self.dns.call_count, 2)

    def test_busy_host_shares_one_lookup_and_recovers_when_it_stalls(self):
        urls = [URL + str(i) for i in range(21)]
        self.responses = [response()] * len(urls)
        release = threading.Event()
        first = threading.Event()

        def lookup(host, port, **kw):
            if not first.is_set():
                first.set()
                release.wait(3)
            return self.resolve(host, port, **kw)

        self.dns.side_effect = lookup
        try:
            with patch.object(pictures, "DNS_WAIT", 0.1), patch.object(pictures, "TIME_LIMIT", 1.5):
                result = pictures.fetch_pictures(urls)
            self.assertEqual(result, dict.fromkeys(urls, PNG))
            self.assertEqual(self.dns.call_count, 2)
            self.assertEqual(len(self.requests), len(urls))
        finally:
            release.set()

    def test_dns_deadline_preserves_completed_results(self):
        release = threading.Event()
        done = threading.Event()

        def slow(host, port, **kw):
            if host.startswith("slow."):
                release.wait(3)
                done.set()
            return self.resolve(host, port, **kw)

        self.dns.side_effect = slow
        start = time.monotonic()
        try:
            with patch.object(pictures, "TIME_LIMIT", 0.25):
                result = pictures.fetch_pictures(["https://slow.example.org/a", URL])
            self.assertLess(time.monotonic() - start, 1.5)
            self.assertEqual(result, {URL: PNG})
        finally:
            release.set()
            done.wait(1)
        self.assertEqual(self.connects, [(PUBLIC, 443)])


if __name__ == "__main__":
    unittest.main()
