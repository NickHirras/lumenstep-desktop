# SPDX-License-Identifier: GPL-2.0-or-later
"""Mailbox service against synthetic IMAP, POP3 and SMTP servers on loopback.

No account, token or network is used.  The servers below speak just enough of
each protocol to check what the client sends and how it treats replies."""
import base64
import contextlib
import hashlib
import io
import json
import os
import re
import shutil
import socket
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
from email import message_from_bytes, policy
from email.message import EmailMessage
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mailbox_service as ms

TOKEN = "ya29.fixture-token-never-leak"
PASSWORD = "hunter2-fixture-password"
ME = "tester@example.invalid"
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")


# ------------------------------------------------------------------- fixtures

def build(subject, sender="Alice <alice@example.invalid>", to=ME, body="Hello there.\n",
          html=None, attachments=(), date="Mon, 02 Jan 2023 10:00:00 +0000", cte=None):
    msg = EmailMessage(policy=policy.SMTP)
    msg["From"], msg["To"], msg["Subject"], msg["Date"] = sender, to, subject, date
    msg["Message-ID"] = f"<{hashlib.md5(subject.encode()).hexdigest()}@example.invalid>"
    if body is not None and html:
        msg.set_content(body, cte=cte) if cte else msg.set_content(body)
        msg.add_alternative(html, subtype="html")
    elif html:
        msg.set_content(html, subtype="html")
    else:
        msg.set_content(body, cte=cte) if cte else msg.set_content(body)
    for name, data in attachments:
        msg.add_attachment(data, maintype="application", subtype="octet-stream", filename=name)
    return msg.as_bytes()


class Msg:
    def __init__(self, uid, raw, flags=(), labels=(), internal="02-Jan-2023 10:00:00 +0000"):
        self.uid, self.raw, self.flags = uid, raw, set(flags)
        self.labels, self.internal = list(labels), internal


class Folder:
    def __init__(self, validity, msgs, readonly=False, attrs=""):
        self.validity, self.msgs, self.readonly, self.attrs = validity, msgs, readonly, attrs


def header_block(raw):
    return raw.split(b"\r\n\r\n", 1)[0] + b"\r\n\r\n"


def encoded_payload(part):
    return part.get_payload().encode("utf-8", "surrogateescape")


def structure(part):
    if part.is_multipart() and part.get_content_maintype() == "multipart":
        kids = "".join(structure(p) for p in part.get_payload())
        begin = part.get_param("start")
        params = f'("START" "{begin}")' if begin else "NIL"
        disp = '("ATTACHMENT" NIL)' if part.get_content_disposition() == "attachment" else "NIL"
        return f'({kids} "{part.get_content_subtype().upper()}" {params} {disp} NIL)'
    kind, sub = part.get_content_maintype().upper(), part.get_content_subtype().upper()
    params = " ".join(f'"{k.upper()}" "{v}"' for k, v in part.get_params()[1:]) or ""
    params = f"({params})" if params else "NIL"
    enc = (part["content-transfer-encoding"] or "7bit").upper()
    size = len(encoded_payload(part)) if not part.is_multipart() else 10
    name = part.get_filename()
    disp = (f'("{part.get_content_disposition().upper()}"'
            + (f' ("FILENAME" "{name}")' if name else "") + ")") if part.get_content_disposition() else "NIL"
    cid = f'"{part["content-id"]}"' if part["content-id"] else "NIL"
    if kind == "TEXT":
        return f'("{kind}" "{sub}" {params} {cid} NIL "{enc}" {size} 1 NIL {disp} NIL)'
    if (kind, sub) == ("MESSAGE", "RFC822"):
        return f'("{kind}" "{sub}" {params} {cid} NIL "{enc}" {size} NIL NIL 1 NIL {disp} NIL)'
    return f'("{kind}" "{sub}" {params} {cid} NIL "{enc}" {size} NIL {disp} NIL)'


def find_part(part, path):
    if not path:
        return part
    node = part
    for index in path.split("."):
        node = node.get_payload()[int(index) - 1] if node.is_multipart() else node
    return node


class Server:
    """Threaded loopback server; subclasses implement serve(conn)."""

    def __init__(self, tls=None, implicit=False, **options):
        self.tls, self.implicit, self.options = tls, implicit, options
        self.log, self.connections = [], 0
        owner = self

        class Handler(socketserver.BaseRequestHandler):
            def handle(self):
                try:
                    sock = self.request
                    if owner.implicit:
                        sock = owner.tls.wrap_socket(sock, server_side=True)
                    owner.connections += 1
                    conn = Conn(sock)
                    try:
                        owner.serve(conn)
                    finally:
                        conn.close()
                except (OSError, ssl.SSLError, ValueError):
                    pass

        class Tcp(socketserver.ThreadingTCPServer):
            daemon_threads = True
            allow_reuse_address = True

        self.srv = Tcp(("127.0.0.1", 0), Handler)
        self.port = self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, args=(0.01,), daemon=True).start()

    def stop(self):
        self.srv.shutdown()
        self.srv.server_close()


class Conn:
    def __init__(self, sock):
        self.sock, self.f = sock, sock.makefile("rb")

    def send(self, data):
        self.sock.sendall(data if isinstance(data, bytes) else data.encode("latin-1"))

    def line(self):
        return self.f.readline().decode("latin-1").rstrip("\r\n")

    def read(self, n):
        return self.f.read(n)

    def starttls(self, ctx):
        self.sock = ctx.wrap_socket(self.sock, server_side=True)
        self.f = self.sock.makefile("rb")

    def close(self):
        self.f.close()
        self.sock.close()


def xoauth_blob(user, token):
    return base64.b64encode(f"user={user}\x01auth=Bearer {token}\x01\x01".encode()).decode()


class ImapServer(Server):
    def __init__(self, folders, caps=None, user=ME, token=TOKEN, password=None, **kw):
        self.folders, self.user, self.token, self.password = folders, user, token, password
        self.caps = caps if caps is not None else \
            "IMAP4rev1 UNSELECT ID AUTH=XOAUTH2 LIST-EXTENDED SPECIAL-USE X-GM-EXT-1"
        self.stores = 0
        super().__init__(**kw)

    def tokens(self, rest, lits):
        out = []
        for m in re.finditer(r'"((?:[^"\\]|\\.)*)"|\x00(\d+)\x00|(\S+)', rest):
            if m.group(2) is not None:
                out.append(lits[int(m.group(2))].decode("utf-8"))
            elif m.group(1) is not None:
                out.append(re.sub(r"\\(.)", r"\1", m.group(1)))
            else:
                out.append(m.group(3))
        return out

    def serve(self, c):
        c.send("* OK fixture IMAP ready\r\n")
        authed, folder = False, None
        while True:
            text = c.line()
            if not text:
                return
            lits = []
            while True:
                m = re.search(r"\{(\d+)\}$", text)
                if not m:
                    break
                c.send("+ go\r\n")
                lits.append(c.read(int(m.group(1))))
                text = text[:m.start()] + f"\x00{len(lits) - 1}\x00" + c.line()
            tag, _, cmd = text.partition(" ")
            verb, _, rest = cmd.partition(" ")
            verb = verb.upper()
            if verb == "UID":
                sub, _, rest = rest.partition(" ")
                verb = "UID " + sub.upper()
            shown = re.sub(r"\x00(\d+)\x00", lambda m: "<literal:%s>" % lits[int(m.group(1))].decode()[:200], rest)
            self.log.append(verb if verb in ("LOGIN", "AUTHENTICATE") else f"{verb} {shown}")
            ok = lambda t="done": c.send(f"{tag} OK {t}\r\n")
            if verb == "CAPABILITY":
                c.send(f"* CAPABILITY {self.caps}\r\n")
                ok()
            elif verb == "STARTTLS":
                ok("go ahead")
                c.starttls(self.tls)
            elif verb == "NOOP":
                ok()
            elif verb == "LOGOUT":
                c.send(f"* BYE bye\r\n{tag} OK done\r\n")
                return
            elif verb == "LOGIN":
                user, password = self.tokens(rest, lits)[:2]
                if self.password and (user, password) == (self.user, self.password):
                    authed = True
                    ok("logged in")
                else:
                    c.send(f"{tag} NO [AUTHENTICATIONFAILED] bad credentials\r\n")
            elif verb == "AUTHENTICATE":
                c.send("+ \r\n")
                blob = c.line()
                if blob == xoauth_blob(self.user, self.token):
                    authed = True
                    ok("authenticated")
                else:
                    c.send("+ " + base64.b64encode(b'{"status":"401"}').decode() + "\r\n")
                    c.line()
                    c.send(f"{tag} NO [AUTHENTICATIONFAILED] invalid\r\n")
            elif not authed:
                c.send(f"{tag} NO login first\r\n")
            elif verb == "LIST":
                for name, f in self.folders.items():
                    c.send(f'* LIST ({f.attrs}) "/" "{name}"\r\n')
                ok()
            elif verb in ("SELECT", "EXAMINE"):
                name = self.tokens(rest, lits)[0]
                folder = self.folders.get(name)
                if not folder or folder.validity is None:
                    c.send(f"{tag} NO no such mailbox\r\n")
                    folder = None
                    continue
                c.send(f"* {len(folder.msgs)} EXISTS\r\n* OK [UIDVALIDITY {folder.validity}] ok\r\n")
                mode = "READ-ONLY" if verb == "EXAMINE" or folder.readonly else "READ-WRITE"
                c.send(f"{tag} OK [{mode}] done\r\n")
            elif verb in ("FETCH", "UID FETCH"):
                self.fetch(c, tag, folder, verb == "UID FETCH", rest)
            elif verb == "UID SEARCH":
                words = self.tokens(rest, lits)
                hits = self._search_folder(folder, words)
                c.send("* SEARCH " + " ".join(map(str, hits)) + "\r\n")
                ok()
            elif verb == "APPEND":
                if self.options.get("refuse_append"):
                    c.send(f"{tag} NO quota\r\n")
                    continue
                words = self.tokens(rest, lits)
                target = self.folders[words[0]]
                target.msgs.append(Msg(900 + len(target.msgs), lits[-1], flags=("\\Seen",)))
                ok()
            elif verb == "UID STORE":
                uid, mode, flags = rest.split(" ", 2)
                self.stores += 1
                if self.options.get("drop_on_store"):
                    return
                msg = next((m for m in folder.msgs if m.uid == int(uid)), None)
                names = set(flags.strip("()").split())
                if msg and not self.options.get("lie_store"):
                    msg.flags = (msg.flags | names) if mode.startswith("+") else (msg.flags - names)
                ok()
            else:
                c.send(f"{tag} BAD unknown\r\n")

    def _search_folder(self, folder, words):
        if len(words) == 2 and words[0].upper() == "X-GM-RAW":
            needle = words[1].lower().encode("utf-8")
            return [m.uid for m in folder.msgs if needle in m.raw.lower()]
        from datetime import datetime
        def parse_imap_d(tok):
            return datetime.strptime(tok, "%d-%b-%Y").date()
        hits = []
        for m in folder.msgs:
            parsed = message_from_bytes(m.raw, policy=policy.default)
            msg_date = datetime.strptime(m.internal[:11], "%d-%b-%Y").date()
            ok = True
            i = 0
            if i + 1 < len(words) and words[i].upper() == "CHARSET":
                i += 2
            while i < len(words) and ok:
                key = words[i].upper()
                i += 1
                if key == "X-GM-RAW" and i < len(words):
                    raw_q = words[i].lower()
                    i += 1
                    ok = raw_q in m.raw.decode("latin-1", "replace").lower()
                elif key == "FROM" and i < len(words):
                    ok = words[i].lower() in (parsed.get("From") or "").lower()
                    i += 1
                elif key == "TO" and i < len(words):
                    ok = words[i].lower() in (parsed.get("To") or "").lower()
                    i += 1
                elif key == "SUBJECT" and i < len(words):
                    ok = words[i].lower() in (parsed.get("Subject") or "").lower()
                    i += 1
                elif key == "TEXT" and i < len(words):
                    ok = words[i].lower() in m.raw.decode("utf-8", "replace").lower()
                    i += 1
                elif key == "HEADER" and i + 1 < len(words):
                    hdr, val = words[i], words[i + 1].lower()
                    i += 2
                    ok = val in (parsed.get(hdr) or "").lower()
                elif key == "UNSEEN":
                    ok = "\\Seen" not in m.flags
                elif key == "SEEN":
                    ok = "\\Seen" in m.flags
                elif key == "FLAGGED":
                    ok = "\\Flagged" in m.flags
                elif key == "SINCE" and i < len(words):
                    ok = msg_date >= parse_imap_d(words[i])
                    i += 1
                elif key == "BEFORE" and i < len(words):
                    ok = msg_date < parse_imap_d(words[i])
                    i += 1
                elif key == "ON" and i < len(words):
                    ok = msg_date == parse_imap_d(words[i])
                    i += 1
            if ok:
                hits.append(m.uid)
        return hits

    def select(self, folder, by_uid, spec):
        out = []
        for part in spec.split(","):
            low, _, high = part.partition(":")
            low, high = int(low), int(high or low)
            for seq, m in enumerate(folder.msgs, 1):
                if low <= (m.uid if by_uid else seq) <= high:
                    out.append((seq, m))
        return out

    def fetch(self, c, tag, folder, by_uid, rest):
        spec, _, items = rest.partition(" ")
        items = items.strip()[1:-1]
        for seq, m in self.select(folder, by_uid, spec):
            out = [b"UID %d" % m.uid] if by_uid or "UID" in items.split() else []
            parsed = message_from_bytes(m.raw)
            if "FLAGS" in items.split():
                out.append(b"FLAGS (" + " ".join(sorted(m.flags)).encode() + b")")
            if "INTERNALDATE" in items.split():
                out.append(b'INTERNALDATE "' + m.internal.encode() + b'"')
            if "RFC822.SIZE" in items:
                out.append(b"RFC822.SIZE %d" % len(m.raw))
            if "BODYSTRUCTURE" in items:
                out.append(b"BODYSTRUCTURE " + structure(parsed).encode("latin-1", "replace"))
            if "X-GM-LABELS" in items:
                out.append(b"X-GM-LABELS (" + " ".join(f'"{x}"' for x in m.labels).encode() + b")")
            for sec, start, size in re.findall(r"BODY\.PEEK\[([^\]]*)\](?:<(\d+)\.(\d+)>)?", items):
                if sec.startswith("HEADER"):
                    wanted = re.search(r"\(([^)]*)\)", sec).group(1).lower().split()
                    lines = [l for l in re.split(rb"\r\n(?![ \t])", header_block(m.raw).strip())
                             if l.split(b":")[0].decode().lower() in wanted]
                    data = b"\r\n".join(lines) + b"\r\n\r\n"
                elif sec == "":
                    data = m.raw
                else:
                    data = encoded_payload(find_part(parsed, "" if sec == "1" and not parsed.is_multipart()
                                                     else sec))
                if size:
                    data = data[int(start):int(start) + int(size)]
                key = f"BODY[{sec}]" + (f"<{start}>" if size else "")
                out.append(key.encode() + b" {%d}\r\n" % len(data) + data)
            c.send(b"* %d FETCH (" % seq + b" ".join(out) + b")\r\n")
        c.send(f"{tag} OK done\r\n")


class PopServer(Server):
    def __init__(self, msgs, user=ME, token=TOKEN, password=None, caps="TOP UIDL USER STLS", **kw):
        self.msgs, self.user, self.token, self.password, self.caps = msgs, user, token, password, caps
        super().__init__(**kw)

    def serve(self, c):
        c.send("+OK fixture POP ready\r\n")
        user = None
        authed = False
        while True:
            line = c.line()
            if not line:
                return
            verb, _, arg = line.partition(" ")
            verb = verb.upper()
            self.log.append(verb if verb in ("PASS", "USER", "AUTH") else line)
            if verb == "CAPA":
                c.send("+OK\r\n" + "".join(w + "\r\n" for w in self.caps.split()) + ".\r\n")
            elif verb == "STLS":
                c.send("+OK go\r\n")
                c.starttls(self.tls)
            elif verb == "QUIT":
                c.send("+OK bye\r\n")
                return
            elif verb == "USER":
                user = arg
                c.send("+OK\r\n")
            elif verb == "PASS":
                authed = bool(self.password) and (user, arg) == (self.user, self.password)
                c.send("+OK in\r\n" if authed else "-ERR bad\r\n")
            elif verb == "AUTH":
                c.send("+ \r\n")
                blob = c.line()
                if blob == xoauth_blob(self.user, self.token):
                    authed = True
                    c.send("+OK in\r\n")
                else:
                    c.send("+ " + base64.b64encode(b'{"status":"401"}').decode() + "\r\n")
                    c.line()
                    c.send("-ERR denied\r\n")
            elif not authed:
                c.send("-ERR login first\r\n")
            elif verb == "UIDL":
                c.send("+OK\r\n" + "".join(f"{i} {u}\r\n" for i, (u, _) in enumerate(self.msgs, 1)) + ".\r\n")
            elif verb == "LIST":
                n = int(arg)
                c.send(f"+OK {n} {len(self.msgs[n - 1][1])}\r\n")
            elif verb in ("TOP", "RETR"):
                n = int(arg.split()[0])
                raw = self.msgs[n - 1][1]
                raw = header_block(raw) if verb == "TOP" else raw
                body = re.sub(rb"(?m)^\.", b"..", raw)
                c.send(b"+OK\r\n" + body + (b"" if body.endswith(b"\r\n") else b"\r\n") + b".\r\n")
            else:
                c.send("-ERR unsupported\r\n")


class SmtpServer(Server):
    def __init__(self, user=ME, token=TOKEN, password=None, refuse=(), **kw):
        self.user, self.token, self.password, self.refuse = user, token, password, set(refuse)
        self.sent = []
        super().__init__(**kw)

    def serve(self, c):
        c.send("220 fixture ESMTP\r\n")
        sender, rcpts, authed = None, [], False
        while True:
            line = c.line()
            if not line:
                return
            verb, _, arg = line.partition(" ")
            verb = verb.upper()
            self.log.append(verb if verb in ("AUTH",) else line)
            if verb == "EHLO":
                auth = "XOAUTH2" if not self.password else "PLAIN"
                extra = "250-STARTTLS\r\n" if self.tls and not self.implicit and not isinstance(c.sock, ssl.SSLSocket) else ""
                c.send(f"250-fixture\r\n{extra}250 AUTH {auth}\r\n")
            elif verb == "STARTTLS":
                c.send("220 go\r\n")
                c.starttls(self.tls)
            elif verb == "AUTH":
                mech, _, blob = arg.partition(" ")
                if mech.upper() == "XOAUTH2" and blob == xoauth_blob(self.user, self.token):
                    authed = True
                    c.send("235 ok\r\n")
                elif mech.upper() == "PLAIN" and self.password and \
                        base64.b64decode(blob) == f"\0{self.user}\0{self.password}".encode():
                    authed = True
                    c.send("235 ok\r\n")
                else:
                    c.send("334 " + base64.b64encode(b'{"status":"401"}').decode() + "\r\n")
                    c.line()
                    c.send("535 denied\r\n")
            elif not authed and verb in ("MAIL", "RCPT", "DATA"):
                c.send("530 auth first\r\n")
            elif verb == "MAIL":
                sender, rcpts = re.search(r"<([^>]*)>", arg).group(1), []
                c.send("250 ok\r\n")
            elif verb == "RCPT":
                addr = re.search(r"<([^>]*)>", arg).group(1)
                if addr in self.refuse:
                    c.send("550 no such user\r\n")
                else:
                    rcpts.append(addr)
                    c.send("250 ok\r\n")
            elif verb == "DATA":
                c.send("354 go\r\n")
                lines = []
                while (row := c.line()) != ".":
                    lines.append(row[1:] if row.startswith("..") else row)
                self.sent.append((sender, list(rcpts), "\r\n".join(lines).encode("latin-1")))
                c.send("250 queued\r\n")
            elif verb == "QUIT":
                c.send("221 bye\r\n")
                return
            else:
                c.send("250 ok\r\n")


def certificate(directory, name="fixture"):
    """Self-signed certificate for localhost/127.0.0.1, or None without openssl."""
    if not shutil.which("openssl"):
        return None
    key, crt = os.path.join(directory, name + ".key"), os.path.join(directory, name + ".crt")
    try:
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                        "-nodes", "-keyout", key, "-out", crt, "-days", "2", "-subj", "/CN=localhost",
                        "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1"],
                       check=True, capture_output=True)
    except (OSError, subprocess.CalledProcessError):
        return None
    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.load_cert_chain(crt, key)
    return server, ssl.create_default_context(cafile=crt)


# -------------------------------------------------------------------- helpers

class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.servers, self.boxes = [], []
        self.addCleanup(self.shutdown)

    def shutdown(self):
        for box in self.boxes:
            box.close()
        for server in self.servers:
            server.stop()

    def serve(self, server):
        self.servers.append(server)
        return server

    def config(self, server, protocol="imap", smtp=None, **extra):
        cfg = {"email": ME, "username": ME, "protocol": protocol, "host": "127.0.0.1",
               "port": server.port, "smtp_host": "127.0.0.1",
               "smtp_port": smtp.port if smtp else 1, "security": "none", "smtp_security": "none",
               "oauth": lambda: TOKEN, "timeout": 5}
        cfg.update(extra)
        return cfg

    def mailbox(self, server, protocol="imap", smtp=None, **extra):
        box = ms.Mailbox(self.config(server, protocol, smtp, **extra), os.path.join(self.tmp, "cache"))
        self.boxes.append(box)
        return box

    def inbox_id(self, box):
        return next(f["id"] for f in box.folders() if f["kind"] == "inbox")

    def assertNoSecrets(self, *replies):
        blob = json.dumps(replies, default=str)
        for secret in (TOKEN, PASSWORD, xoauth_blob(ME, TOKEN)):
            self.assertNotIn(secret, blob)
        for root, _, files in os.walk(self.tmp):
            for name in files:
                data = Path(root, name).read_bytes()
                self.assertNotIn(TOKEN.encode(), data)
                self.assertNotIn(PASSWORD.encode(), data)


def make_inbox(count=5):
    return Folder(7, [Msg(100 + i, build(f"Message {i}", body=f"Body {i}\n"), flags=("\\Seen",) if i % 2 == 0 else ())
                      for i in range(1, count + 1)])


GMAIL_FOLDERS = lambda inbox: {
    "INBOX": inbox,
    "[Gmail]": Folder(None, [], attrs="\\Noselect \\HasChildren"),
    "[Gmail]/Sent Mail": Folder(3, [Msg(1, build("Out", to="bob@example.invalid"))], attrs="\\HasNoChildren \\Sent"),
    "[Gmail]/All Mail": Folder(4, [], attrs="\\HasNoChildren \\All"),
    "[Gmail]/Trash": Folder(5, [], attrs="\\HasNoChildren \\Trash"),
    "[Gmail]/Drafts": Folder(6, [], attrs="\\HasNoChildren \\Drafts"),
    "[Gmail]/Spam": Folder(8, [], attrs="\\HasNoChildren \\Junk"),
    "Projects/&AOk-t&AOk-": Folder(9, [], attrs="\\HasNoChildren"),
}


# ---------------------------------------------------------------- unit tests

class Helpers(unittest.TestCase):
    def test_thread_identity_uses_root_reference_not_subject(self):
        def thread(fields):
            return ms.message_headers(b"Subject: Proofs\r\n" + fields)["thread"]
        root = thread(b"Message-ID: <root@example.invalid>")
        self.assertTrue(root)
        self.assertEqual(root, thread(b"In-Reply-To: <root@example.invalid>"))
        self.assertEqual(root, thread(b"References: <root@example.invalid>\r\n <child@example.invalid>"))
        self.assertNotEqual(root, thread(b"Message-ID: <different@example.invalid>"))
        self.assertIsNone(thread(b""))

    def test_text(self):
        self.assertEqual(ms.imap_utf7("Projects/&AOk-t&AOk-"), "Projects/\xe9t\xe9")
        self.assertEqual(ms.imap_utf7("A&-B"), "A&B")
        self.assertEqual(ms.clean("a\x00b‮c\r\nd"), "abc d")
        self.assertEqual(ms.clean("a\nb", None, True), "a\nb")
        self.assertEqual(ms.decode_words("=?utf-8?B?Y2Fmw6k=?= x"), "caf\xe9 x")
        self.assertEqual(ms.decode_words("=?utf-8?q?caf=C3=A9?=\r\n =?utf-8?q?!?="), "caf\xe9!")
        self.assertEqual(ms.sanitize_name("../../etc/pa\x00sswd"), "passwd")
        self.assertEqual(ms.sanitize_name("..", "x"), "x")
        self.assertEqual(ms.decode_bytes(b"\xe9", "latin-1"), "\xe9")
        self.assertEqual(ms.decode_bytes(b"ok", "rot13"), "ok")

    def test_transfer(self):
        self.assertEqual(ms.decode_transfer(b"aGVsbG8=\r\n", "BASE64"), b"hello")
        self.assertEqual(ms.decode_transfer(b"aGVsbG8gd29y", "base64"), b"hello wor")
        self.assertEqual(ms.decode_transfer(b"aGVsbG8gd2", "base64"), b"hello w")   # truncated part
        self.assertEqual(ms.decode_transfer(b"caf=C3=A9 =\r\nx", "quoted-printable"), b"caf\xc3\xa9 x")
        self.assertEqual(ms.decode_transfer(b"raw", "7bit"), b"raw")

    def test_html(self):
        text = ms.html_to_text(
            "<html><head><title>no</title><style>p{color:red}</style></head><body>"
            "<script>alert(1)</script><p>Hello <b>world</b></p><ul><li>one</li><li>two</li></ul>"
            '<a href="https://example.invalid/x">here</a> <a href="javascript:evil()">bad</a>'
            '<img src="https://track.invalid/p.gif">&amp; done</body></html>')
        self.assertEqual(text, "Hello world\n\n• one\n• two\n\nhere (https://example.invalid/x) bad& done")
        self.assertNotIn("alert", text)
        self.assertNotIn("track.invalid", text)
        self.assertNotIn("color", text)
        self.assertIn("kept", ms.html_to_text("<head><title>x</title><body>kept"))

    def test_html_text_boundaries(self):
        parser = ms.MailHTML()
        text = parser.parse(
            "<h2>Update</h2><p>Hello <b>there <i>again</i></b>.</p>"
            "<blockquote>First<br>Second</blockquote><ul><li>one</li><li>two</li></ul>"
            "<pre>x\n    y</pre><table><tr><td>City</td><td>London</td></tr></table>")
        self.assertFalse(parser.truncated)
        self.assertEqual(text,
                         "Update\n\nHello there again.\n\nFirst\nSecond\n\n• one\n• two\n\nx\n    y\n\nCity London")
        self.assertEqual(ms.html_to_text('<div>First</div>' + '<div>&nbsp;</div>' * 50 + 'Second'),
                         'First\nSecond')

    def test_html_inert_fallback(self):
        markup = (
            '<div hidden>trap</div><p style="DISPLAY: none !important">trap</p>'
            '<style>.trap {color:red}</style><script>alert("trap")</script>'
            '<span style="font-size:0px">trap</span><span style="visibility: hidden">trap</span>'
            '<img src="https://trap.invalid"><iframe src="file:///trap">trap</iframe>'
            '<a onclick="trap()" href="https://example.invalid/path?q=1&amp;p=2"><b>Caf&eacute;</b> ☕</a>')
        for url in ("javascript:trap()", "file:///trap", "https://x@y.invalid", "http://[bad",
                    "https://", "https://bad.invalid:999999", "https://bad\\path", "https://evil&#x202e;host",
                    "data:text/plain,trap", "//example.invalid", "https://x.invalid/" + "a" * 2050):
            markup += f'<a href="{url}"> text</a>'
        text = ms.html_to_text(markup)
        self.assertNotIn("trap", text)
        self.assertEqual(text.count("http"), 1)
        self.assertIn("Café ☕ (https://example.invalid/path?q=1&p=2)", text)
        self.assertEqual(ms.html_to_text('<a href="https://example.invalid/' + 'x' * 200 + '">Report</a>'),
                         'Report')

    def test_html_limits(self):
        for markup in ("<div>" * 5000, "<b>A</b>B" * 10000):
            parser = ms.MailHTML(remaining=12)
            text = parser.parse("hello" + markup)
            self.assertTrue(parser.truncated)
            self.assertLessEqual(len(text), 12)
            self.assertTrue(text.startswith("hello"))

    def test_inline_references(self):
        parser = ms.MailHTML()
        parser.parse("""<head><style>div {background-image:url('cid:banner')}</style></head>
                        <table background="cid:table"><tr><td style="background:url(CID:hero)">
                        <img src="cid:logo%40example.invalid"><img src="cid:logo%40example.invalid">
                        <img src="//cdn.invalid/cid:fake"><img hidden src="cid:hidden"><a href="cid:file">foo</a>
                        <img src="cid:bad%0aid"><img src="cid:"><img src="cid:bad id">
                        </td></tr></table>""")
        self.assertEqual(parser.references, {"banner", "table", "hero", "logo@example.invalid"})

    def test_html_does_not_hide_separate_inline_text(self):
        message = EmailMessage(policy=policy.SMTP)
        message.set_content("<p>Report</p>", subtype="html")
        message.make_mixed()
        footer = EmailMessage(policy=policy.SMTP)
        footer.set_content("List footer")
        message.attach(footer)
        struct, registry = ms.email_structure(message)
        result = ms.render_message(struct, lambda leaf, _: (registry[leaf["path"]], False), formatted=True)
        self.assertNotIn("markup", result)
        self.assertEqual(result["detail"], "Report\n\nList footer")

    def test_empty_alternatives_limit(self):
        message = message_from_bytes(build("Empty", body=""), policy=policy.SMTP)
        for _ in range(ms.MAX_TEXT_FETCHES * 2):
            message.add_alternative("<img>", subtype="html")
        struct, registry = ms.email_structure(message)
        requests = []

        def fetch(leaf, limit):
            requests.append(leaf["path"])
            return registry[leaf["path"]][:limit], False

        result = ms.render_message(struct, fetch, formatted=True)
        self.assertEqual(len(requests), ms.MAX_TEXT_FETCHES)
        self.assertTrue(result["truncated"])
        self.assertNotIn("markup", result)

    def test_structure_parser(self):
        # The nested example from RFC 3501 section 7.4.2.
        raw = ('(((("TEXT" "PLAIN" ("CHARSET" "UTF-8") NIL NIL "7BIT" 1152 23)'
               '("TEXT" "HTML" ("CHARSET" "UTF-8") NIL NIL "QUOTED-PRINTABLE" 2300 40) "ALTERNATIVE")'
               '("IMAGE" "PNG" ("NAME" "logo.png") "<cid1>" NIL "BASE64" 100 NIL ("INLINE" ("FILENAME" "logo.png")) NIL)'
               ' "RELATED")'
               '("APPLICATION" "PDF" ("NAME" "=?utf-8?q?r=C3=A9sum=C3=A9.pdf?=") NIL NIL "BASE64" 4096 NIL '
               '("ATTACHMENT" ("FILENAME*" "utf-8\'\'r%C3%A9sum%C3%A9.pdf")) NIL) "MIXED")')
        tokens = []
        ms.lex(raw.encode(), tokens)
        struct = ms.parse_body(ms.nest(tokens)[0])
        self.assertEqual([x["path"] for x in ms.leaves(struct)], ["1.1.1", "1.1.2", "1.2", "2"])
        texts, attachments = ms.collect(struct)
        self.assertEqual([e["node"]["subtype"] for e in texts], ["plain"])
        self.assertEqual([n["subtype"] for n in texts[0]["fallback"]], ["html"])
        self.assertEqual([ms.leaf_info(a) for a in attachments],
                         [{"part": "2", "name": "r\xe9sum\xe9.pdf", "type": "application/pdf", "size": 4096}])

    def test_structure_limits(self):
        deep = "(" * 20 + '"TEXT" "PLAIN" NIL NIL NIL "7BIT" 1 1' + ")" * 20
        tokens = []
        ms.lex(deep.encode(), tokens)
        with self.assertRaises(ms.MailError):
            ms.parse_body(ms.nest(tokens)[0])

    def test_lexer(self):
        tokens = []
        ms.lex(b'12 FETCH (UID 5 FLAGS (\\Seen $x) BODY[HEADER.FIELDS (FROM TO)]<0> "q\\"uo" NIL)', tokens)
        tree = ms.nest(tokens)
        self.assertEqual(tree[:2], ["12", "FETCH"])
        self.assertEqual(ms.fetch_map(tree)["UID"], "5")
        self.assertEqual(ms.fetch_map(tree)["FLAGS"], ["\\Seen", "$x"])
        self.assertEqual(ms.fetch_map(tree)["HEADER"], b'q"uo')
        with self.assertRaises(ms.MailError):
            ms.nest([ms.CLOSE])
        with self.assertRaises(ms.MailError):
            ms.lex(b'"unterminated', [])

    def test_quoting(self):
        self.assertEqual(ms.quote('a"b\\c'), '"a\\"b\\\\c"')
        self.assertIsInstance(ms.quote("caf\xe9"), ms.Literal)
        self.assertIsInstance(ms.quote("a\r\nb"), ms.Literal)   # CRLF can never terminate a command

    def test_config(self):
        base = {"email": ME, "protocol": "imap", "host": "imap.example.invalid", "port": 993,
                "smtp_host": "smtp.example.invalid", "smtp_port": 587, "oauth": lambda: "t"}
        cfg = ms.check_config(base)
        self.assertEqual((cfg["mail_security"], cfg["smtp_security"], cfg["username"]), ("ssl", "starttls", ME))
        for bad in ({"password": lambda: "p"}, {"port": 0}, {"host": "bad host"}, {"protocol": "smtp"},
                    {"email": "nope"}, {"security": "none"}, {"smtp_security": "none"}, {"security": "tls"}):
            with self.assertRaises(ValueError, msg=bad):
                ms.check_config({**base, **bad})
        with self.assertRaises(ValueError):
            ms.check_config({k: v for k, v in base.items() if k != "oauth"})
        self.assertEqual(ms.check_config({**base, "host": "127.0.0.1", "security": "none"})["mail_security"], "none")

    def test_dates(self):
        self.assertEqual(ms.timestamp("Mon, 02 Jan 2023 10:00:00 +0000"), 1672653600)
        self.assertEqual(ms.timestamp("garbage", b"02-Jan-2023 10:00:00 +0000"), 1672653600)
        self.assertEqual(ms.timestamp(None), 0)
        self.assertEqual(ms.display_time(1672653600, 1672653600 + 60), ms.datetime.fromtimestamp(1672653600).strftime("%H:%M"))
        self.assertRegex(ms.display_time(1672653600, 1800000000), r"^\d{4}-\d\d-\d\d$")

    def test_long_names_arrive_in_pieces(self):
        name = "Übersicht der Rechnungen für das vergangene Geschäftsjahr und die Anlagen.pdf"
        whole = ms.urllib.parse.quote(name)
        pieces = [whole[i:i + 40] for i in range(0, len(whole), 40)]
        items = []
        for index, piece in reversed(list(enumerate(pieces))):
            items += [f"FILENAME*{index}*", ("UTF-8''" if not index else "") + piece]
        self.assertEqual(ms.params_of(items)["filename"], name)
        self.assertEqual(ms.params_of(["NAME*0", "quarterly ", "NAME*1", "report.pdf"])["name"], "quarterly report.pdf")
        self.assertEqual(ms.params_of(["NAME*1", "report.pdf"]).get("name", ""), "")
        self.assertEqual(ms.params_of(["NAME", "plain.pdf", "NAME*0", "other"])["name"], "plain.pdf")

    def test_everybody_an_answer_goes_to(self):
        head = (b"From: Ann <ann@example.invalid>\r\nTo: Me <me@example.invalid>, \"Reed, Bo\" <bo@example.invalid>\r\n"
                b"Cc: cy@example.invalid\r\nReply-To: list@example.invalid\r\nMessage-ID: <1@example.invalid>\r\n")
        self.assertEqual(ms.reply_details(head), dict(
            toAddresses=["me@example.invalid", "bo@example.invalid"], cc="cy@example.invalid",
            replyTo="list@example.invalid", messageId="<1@example.invalid>"))
        # A list cut by the size limit must not leave half an address that is somebody else's.
        crowd = b"To: " + b", ".join(b"person%d@example.invalid" % i for i in range(9000))
        for cut in range(4090, 4120):
            for _, address in ms.message_headers(crowd, limit=cut)["to"]:
                self.assertTrue(address.endswith("@example.invalid"), address)
        self.assertEqual(len(ms.reply_details(crowd)["toAddresses"]), ms.RECIPIENTS_MAX)

    def test_send_validation(self):
        self.assertEqual(ms.check_send(["a@example.invalid, b@example.invalid", "Hi", "Text\r\nmore"]),
                         (["a@example.invalid", "b@example.invalid"], "Hi", "Text\nmore"))
        for bad in (["a@example.invalid\r\nBcc: x@example.invalid", "s", "b"], ["a@example.invalid", "s\r\nBcc: x", "b"],
                    ["a@example.invalid", "s", "   "], ["", "s", "b"], ["a@example.invalid", "s"],
                    ["a@example.invalid", "s", "x" * 32001], ["a@example.invalid", "s", "a\x00b"],
                    ["not an address", "s", "b"], [1, 2, 3]):
            with self.assertRaises(ms.MailError, msg=bad):
                ms.check_send(bad)


# ----------------------------------------------------------------- IMAP tests

class ImapTests(Base):
    def server(self, inbox=None, **kw):
        self.inbox = inbox or make_inbox()
        self.folders = GMAIL_FOLDERS(self.inbox)
        return self.serve(ImapServer(self.folders, **kw))

    def test_folders_and_special_use(self):
        box = self.mailbox(self.server())
        folders = box.folders()
        self.assertEqual([(f["name"], f["kind"]) for f in folders],
                         [("Inbox", "inbox"), ("Sent Mail", "sent"), ("Drafts", "drafts"), ("All Mail", "archive"),
                          ("Trash", "trash"), ("Projects/\xe9t\xe9", "folder"), ("Spam", "folder")])
        self.assertEqual(folders[0], {"id": "INBOX", "name": "Inbox", "kind": "inbox", "readonly": False})
        self.assertEqual(next(f["id"] for f in folders if f["name"].startswith("Projects")), "Projects/&AOk-t&AOk-")
        self.assertNotIn("[Gmail]", [f["id"] for f in folders])        # \Noselect container hidden
        self.assertEqual(box.request("INBOX", {"op": "list"})["total"], 5)

    def test_name_heuristics_without_special_use(self):
        folders = {"INBOX": make_inbox(), "Sent Items": Folder(2, []), "Deleted Items": Folder(3, []),
                   "Archive": Folder(4, []), "Misc": Folder(5, [])}
        box = self.mailbox(self.serve(ImapServer(folders, caps="IMAP4rev1 AUTH=XOAUTH2")))
        self.assertEqual({f["name"]: f["kind"] for f in box.folders()},
                         {"Inbox": "inbox", "Sent Items": "sent", "Deleted Items": "trash",
                          "Archive": "archive", "Misc": "folder"})

    def test_list_is_newest_first_and_headers_only(self):
        server = self.server()
        box = self.mailbox(server)
        reply = box.request("INBOX", {"op": "list", "source": "acct/inbox", "offset": 0, "limit": 100})
        self.assertEqual([r["title"] for r in reply["rows"]], [f"Message {i}" for i in (5, 4, 3, 2, 1)])
        row = reply["rows"][0]
        self.assertEqual((row["source"], row["id"], row["subtitle"], row["address"]),
                         ("acct/inbox", "7:105", "Alice", "alice@example.invalid"))
        self.assertEqual((row["unread"], row["star"], row["restricted"]), (True, False, False))
        self.assertEqual([r["unread"] for r in reply["rows"]], [True, False, True, False, True])
        self.assertEqual((reply["more"], reply["total"]), (False, 5))
        self.assertEqual(reply["status"], "5 messages")
        fetches = [l for l in server.log if "FETCH" in l]
        self.assertEqual(len(fetches), 1)
        self.assertIn("1:5", fetches[0])
        self.assertIn("BODY.PEEK[HEADER.FIELDS (FROM TO SUBJECT DATE MESSAGE-ID REFERENCES IN-REPLY-TO)]<0.4096>", fetches[0])
        self.assertNotIn("BODYSTRUCTURE", fetches[0])
        self.assertTrue(any(l.startswith("EXAMINE") for l in server.log))
        self.assertFalse(any(l.startswith("SELECT") for l in server.log))
        self.assertNoSecrets(reply)

    def test_paging_full_history_is_bounded(self):
        inbox = Folder(7, [Msg(1000 + i, build(f"M{i}", body="x\n")) for i in range(1, 251)])
        server = self.server(inbox)
        box = self.mailbox(server)
        page = box.request("INBOX", {"op": "list", "offset": 0, "limit": 100})
        self.assertEqual((len(page["rows"]), page["more"], page["total"]), (100, True, 250))
        self.assertEqual((page["rows"][0]["title"], page["rows"][-1]["title"]), ("M250", "M151"))
        self.assertEqual(page["status"], "Showing 1–100 of 250 messages")
        second = box.request("INBOX", {"op": "list", "offset": 100, "limit": 100})
        self.assertEqual((second["rows"][0]["title"], second["rows"][-1]["title"], second["more"]), ("M150", "M51", True))
        last = box.request("INBOX", {"op": "list", "offset": 200, "limit": 100})
        self.assertEqual((len(last["rows"]), last["more"], last["rows"][-1]["title"]), (50, False, "M1"))
        beyond = box.request("INBOX", {"op": "list", "offset": 5000})
        self.assertEqual((beyond["rows"], beyond["more"]), ([], False))
        self.assertEqual(len(box.request("INBOX", {"op": "list", "limit": 9999})["rows"]), 200)
        self.assertEqual(len(box.request("INBOX", {"op": "list", "limit": 0})["rows"]), 1)
        self.assertEqual(len(box.request("INBOX", {"op": "list", "limit": "junk", "offset": -4})["rows"]), 100)
        ranges = [re.search(r"FETCH (\d+:\d+)", l).group(1) for l in server.log if l.startswith("FETCH")]
        self.assertEqual(ranges[:3], ["151:250", "51:150", "1:50"])
        for line in (l for l in server.log if "FETCH" in l):
            self.assertNotIn("BODY.PEEK[]", line)
            self.assertNotIn("RFC822 ", line)
            self.assertNotIn("TEXT", line)
        self.assertEqual(sum("LOGIN" in l or "AUTHENTICATE" in l for l in server.log), 1)   # one pooled session
        self.assertEqual(server.connections, 1)

    def test_hundred_thousand_messages(self):
        # Share message bytes to keep this fixture small. Check the actual
        # loopback wire requests, including search for the oldest subject.
        normal = build("Studio news", body="Recent update")
        oldest = build("Original contract", body="First agreement")
        folder = Folder(7, [Msg(i, normal if i > 1 else oldest) for i in range(1, 100001)])
        server = self.server(folder)
        box = self.mailbox(server)
        page = box.request("INBOX", {"op": "list", "limit": 50})
        self.assertEqual((page["total"], len(page["rows"]), page["rows"][0]["id"]), (100000, 50, "7:100000"))
        fetches = [line for line in server.log if "FETCH" in line]
        self.assertEqual(len(fetches), 1)
        self.assertTrue(fetches[0].startswith("FETCH 99951:100000 "))
        self.assertNotIn("BODY.PEEK[]", fetches[0])
        match, = box.request("INBOX", {"op": "list", "q": "Original contract"})["rows"]
        self.assertEqual(match["id"], "7:1")

    def test_search_gmail_and_standard(self):
        inbox = Folder(7, [Msg(1, build("Invoice March", body="pay\n")), Msg(2, build("Lunch", body="caf\xe9 tomorrow\n", cte="quoted-printable")),
                           Msg(3, build("Invoice April", body="pay\n"))])
        server = self.server(inbox)
        box = self.mailbox(server)
        reply = box.request("INBOX", {"op": "list", "q": "invoice"})
        self.assertEqual([r["title"] for r in reply["rows"]], ["Invoice April", "Invoice March"])
        self.assertEqual((reply["total"], reply["status"]), (2, "2 matches"))
        self.assertIn('UID SEARCH X-GM-RAW "invoice"', server.log)
        self.assertEqual(box.request("INBOX", {"op": "list", "q": "invoice", "offset": 1, "limit": 1})["rows"][0]["title"],
                         "Invoice March")
        self.assertEqual(box.request("INBOX", {"op": "list", "q": "zzz"})["status"], "No matching messages")
        injected = box.request("INBOX", {"op": "list", "q": 'x" ) UID STORE 1 +FLAGS (\\Deleted\r\nA1 NOOP'})
        self.assertEqual(injected["rows"], [])
        self.assertEqual(server.stores, 0)
        self.assertFalse(any(l.startswith(("NOOP", "UID STORE")) for l in server.log))

    def test_search_without_gmail_extensions(self):
        inbox = Folder(7, [Msg(1, build("Invoice", body="pay\n")), Msg(2, build("Lunch", body="plans\n"))])
        other = self.serve(ImapServer({"INBOX": inbox}, caps="IMAP4rev1 AUTH=XOAUTH2"))
        box = self.mailbox(other)
        self.assertEqual([r["title"] for r in box.request("INBOX", {"op": "list", "q": "invoice"})["rows"]], ["Invoice"])
        self.assertIn('UID SEARCH TEXT "invoice"', other.log)
        box.request("INBOX", {"op": "list", "q": "caf\xe9"})
        self.assertIn("UID SEARCH CHARSET UTF-8 TEXT <literal:caf\xe9>", other.log)
        self.assertNotIn("labels", box.request("INBOX", {"op": "list"})["rows"][0])

    def test_parse_search_query_and_operators(self):
        from datetime import date
        self.assertEqual(ms.parse_search_query('from:"Apple Developer" subject:review is:unread has:attachment '
                                               'after:2026/11/01 before:2026-12-01 on:2026/03/19 "exact phrase" bare'),
                         [("from", "Apple Developer"), ("subject", "review"), ("is", "unread"),
                          ("has", "attachment"), ("after", date(2026, 11, 1)), ("before", date(2026, 12, 1)),
                          ("on", date(2026, 3, 19)), ("text", "exact phrase"), ("text", "bare")])
        self.assertEqual(ms.parse_search_query("on:2026/02/30 is:unknown from: \"unclosed"),
                         [("text", "on:2026/02/30"), ("text", "is:unknown"), ("text", "unclosed")])
        self.assertEqual(ms.gmail_search_query("invoice"), "invoice")
        self.assertEqual(ms.gmail_search_query("from:apple on:2026/03/19 -spam"),
                         "from:apple after:2026/03/19 before:2026/03/20 -spam")

    def test_search_gmail_structured_and_on_date(self):
        inbox = Folder(7, [Msg(1, build("Holiday review", sender="Apple Developer <developer@insideapple.apple.com>",
                                        body="December schedule\n"))])
        server = self.server(inbox)
        box = self.mailbox(server)
        box.request("INBOX", {"op": "list", "q": 'from:"Apple Developer" after:2026/11/01 before:2026/12/01'})
        self.assertIn('UID SEARCH X-GM-RAW "from:\\"Apple Developer\\" after:2026/11/01 before:2026/12/01"', server.log)
        box.request("INBOX", {"op": "list", "q": "on:2026/03/19"})
        self.assertIn('UID SEARCH X-GM-RAW "after:2026/03/19 before:2026/03/20"', server.log)
        injected = box.request("INBOX", {"op": "list", "q": 'from:"x ) UID STORE 1 +FLAGS (\\Deleted\r\nA1 NOOP"'})
        self.assertEqual(injected["rows"], [])
        self.assertEqual(server.stores, 0)
        self.assertFalse(any(l.startswith(("NOOP", "UID STORE")) for l in server.log))

    def test_search_standard_imap_structured(self):
        m1 = Msg(1, build("Holiday review", sender="Apple Developer <dev@apple.example>",
                          to="Nick <nick@example.invalid>", body="December schedule\n",
                          attachments=[("plan.txt", b"hi")]),
                 flags=(), internal="19-Mar-2026 10:00:00 +0000")
        m2 = Msg(2, build("Lunch café", sender="Maya <maya@example.invalid>",
                          to="Team <team@example.invalid>", body="Meet Friday\n"),
                 flags=("\\Seen", "\\Flagged"), internal="10-Nov-2026 10:00:00 +0000")
        m3 = Msg(3, build("Spring notes", sender="Apple Developer <dev@apple.example>",
                          to="Nick <nick@example.invalid>", body="Archive item\n"),
                 flags=("\\Seen",), internal="02-Nov-2026 10:00:00 +0000")
        inbox = Folder(7, [m1, m2, m3])
        other = self.serve(ImapServer({"INBOX": inbox}, caps="IMAP4rev1 AUTH=XOAUTH2"))
        box = self.mailbox(other)

        r = box.request("INBOX", {"op": "list", "q": 'from:"Apple Developer" is:unread has:attachment on:2026/03/19'})
        self.assertEqual([x["title"] for x in r["rows"]], ["Holiday review"])
        self.assertIn('UID SEARCH FROM "Apple Developer" UNSEEN HEADER Content-Type "multipart/mixed" ON 19-Mar-2026', other.log)

        r = box.request("INBOX", {"op": "list", "q": "is:starred to:team@example.invalid after:2026/11/01 before:2026/12/01"})
        self.assertEqual([x["title"] for x in r["rows"]], ["Lunch café"])
        self.assertIn('UID SEARCH FLAGGED TO "team@example.invalid" SINCE 01-Nov-2026 BEFORE 01-Dec-2026', other.log)

        r = box.request("INBOX", {"op": "list", "q": "subject:spring archive"})
        self.assertEqual([x["title"] for x in r["rows"]], ["Spring notes"])
        self.assertIn('UID SEARCH SUBJECT "spring" TEXT "archive"', other.log)

        r = box.request("INBOX", {"op": "list", "q": "subject:caf\xe9"})
        self.assertEqual([x["title"] for x in r["rows"]], ["Lunch café"])
        self.assertIn("UID SEARCH CHARSET UTF-8 SUBJECT <literal:caf\xe9>", other.log)

    def test_gmail_labels(self):
        inbox = Folder(7, [Msg(1, build("Tagged"), labels=("\\Inbox", "Work/Plans", "&AOk-"))])
        box = self.mailbox(self.server(inbox))
        row = box.request("INBOX", {"op": "list"})["rows"][0]
        self.assertEqual(row["labels"], ["Inbox", "Work/Plans", "\xe9"])

    def test_get_alternative_prefers_plain_and_never_marks_seen(self):
        raw = build("Alt", body="Plain version\n", html="<p>HTML <b>version</b></p>")
        inbox = Folder(7, [Msg(1, raw)])
        server = self.server(inbox)
        box = self.mailbox(server)
        row = box.request("INBOX", {"op": "get", "id": "7:1"})["row"]
        self.assertEqual(row["detail"], "Plain version")
        self.assertEqual((row["html"], row["truncated"], row["attachments"]), (False, False, []))
        self.assertEqual(inbox.msgs[0].flags, set())                  # PEEK only
        self.assertFalse(any("BODY[" in l.replace("BODY.PEEK[", "") for l in server.log))
        fetches = [l for l in server.log if l.startswith("UID FETCH") and "BODY.PEEK[1" in l]
        self.assertEqual(len(fetches), 1)                             # only the plain part was fetched
        self.assertTrue(row["hasHTML"])
        self.assertNotIn("markup", row)
        self.assertNotIn("inlineImages", row)
        self.assertNotIn("BODY.PEEK[2]", " ".join(server.log))
        server.log.clear()
        rich = box.request("INBOX", {"op": "get", "id": "7:1", "format": "html"})["row"]
        self.assertTrue(rich["hasHTML"])
        self.assertEqual(rich["detail"], "HTML version")
        self.assertEqual(rich["markup"].strip(), "<p>HTML <b>version</b></p>")
        self.assertEqual(rich["inlineImages"], {})
        self.assertEqual(rich["version"], row["version"])
        self.assertIn("BODY.PEEK[2]", " ".join(server.log))
        self.assertNotIn("BODY.PEEK[1]", " ".join(server.log))
        self.assertEqual(inbox.msgs[0].flags, set())

    def test_html_alternative_batches_only_its_related_pictures(self):
        markup = ("<h1>Report</h1><img src='cid:logo'><img src='cid:logo'>"
                  "<img src='cid:chart%40example.invalid'><img src='cid:file'><img src='cid:svg'>"
                  "<img src='cid:outside'><img src='https://remote.invalid/photo.png'>")
        message = message_from_bytes(build("Alt", body="Local only", html=markup), policy=policy.SMTP)
        html = message.get_payload(1)
        for cid in ("logo", "unreferenced", "chart@example.invalid"):
            html.add_related(PNG, maintype="image", subtype="png", cid=f"<{cid}>")
        html.add_related(b"<svg/>", maintype="image", subtype="svg+xml", cid="<svg>")
        html.add_related(PNG, maintype="image", subtype="png", cid="<file>",
                         disposition="attachment", filename="attached.png")
        message.add_attachment("Attachment", subtype="html", filename="report.html")
        message.add_attachment(PNG, maintype="image", subtype="png", cid="<outside>", disposition="inline")
        server = self.server(Folder(7, [Msg(1, message.as_bytes())]))
        box = self.mailbox(server)
        plain = box.request("INBOX", {"op": "get", "id": "7:1"})["row"]
        self.assertEqual(plain["detail"], "Local only")
        self.assertNotIn("inlineImages", plain)
        self.assertNotIn("BODY.PEEK[1.2.", " ".join(server.log))
        server.log.clear()
        row = box.request("INBOX", {"op": "get", "id": "7:1", "format": "html"})["row"]
        self.assertEqual(row["detail"], "Report")
        self.assertEqual(row["markup"].strip(), markup)
        self.assertEqual({k: base64.b64decode(v) for k, v in row["inlineImages"].items()},
                         {"logo": PNG, "chart@example.invalid": PNG})
        self.assertEqual([(a["part"], a["name"]) for a in row["attachments"]],
                         [("1.2.6", "attached.png"), ("2", "report.html"), ("3", "attachment")])
        fetches = [re.findall(r"BODY\.PEEK\[([\d.]+)\]", cmd) for cmd in server.log if "BODY.PEEK[1" in cmd]
        self.assertEqual(fetches, [["1.2.1"], ["1.2.2", "1.2.4"]])
        self.assertEqual(server.stores, 0)

    def test_inline_picture_caps_and_invalid_data(self):
        markup = "<p>Report</p>" + "".join(f'<img src="cid:pic{n}">' for n in range(5))
        message = message_from_bytes(build("Test", body=None, html=markup), policy=policy.SMTP)
        for n, data in enumerate((b"<script>", PNG * 10, PNG, PNG, PNG)):
            message.add_related(data, maintype="image", subtype="png", cid=f"<pic{n}>")
        server = self.server(Folder(7, [Msg(1, message.as_bytes())]))
        box = self.mailbox(server)
        for limits in ({"MAX_INLINE_PARTS": 2}, {"INLINE_TOTAL_MAX": 120}):
            server.log.clear()
            with patch.multiple(ms, INLINE_PART_MAX=110, **limits):
                row = box.request("INBOX", {"op": "get", "id": "7:1", "format": "html"})["row"]
            self.assertEqual(row["inlineImages"], {"pic2": base64.b64encode(PNG).decode()})
            self.assertEqual(re.findall(r"BODY\.PEEK\[([\d.]+)\]", " ".join(server.log)), ["1", "2", "4"])

    def test_missing_inline_images_keep_message(self):
        message = message_from_bytes(build("News", body=None, html='<p>News</p><img src="cid:art">'),
                                     policy=policy.SMTP)
        message.add_related(PNG, maintype="image", subtype="png", cid="<art>")
        box = self.mailbox(self.server(Folder(7, [Msg(1, message.as_bytes())])))
        fetch = ms.Imap.fetch

        def refused(conn, spec, items, by_uid=True):
            if "BODY.PEEK[2]" in items:
                raise ms.MailError("No such part")
            return fetch(conn, spec, items, by_uid)

        with patch.object(ms.Imap, "fetch", refused):
            row = box.request("INBOX", {"op": "get", "id": "7:1", "format": "html"})["row"]
        self.assertEqual(row["detail"], "News")
        self.assertEqual(row["inlineImages"], {})
        self.assertIn("cid:art", row["markup"])

    def test_no_toggle_for_html_attachment(self):
        message = message_from_bytes(build("Text only", body="Read me"), policy=policy.SMTP)
        message.add_attachment("<h2>File</h2>", subtype="html", filename="details.html")
        attachment = message_from_bytes(build("File", html="<p>Other document</p>"), policy=policy.SMTP)
        attachment["Content-Disposition"] = "attachment"
        message.attach(attachment)
        server = self.server(Folder(7, [Msg(1, message.as_bytes())]))
        box = self.mailbox(server)
        row = box.request("INBOX", {"op": "get", "id": "7:1", "format": "html"})["row"]
        self.assertFalse(row["hasHTML"])
        self.assertNotIn("markup", row)
        self.assertEqual(row["detail"], "Read me")
        self.assertEqual(row["attachments"][0]["name"], "details.html")
        self.assertEqual(re.findall(r"BODY\.PEEK\[([\d.]+)\]", " ".join(server.log)), ["1"])

    def test_image_only_related_named_root(self):
        message = message_from_bytes(build("Alt", body=None, html='<img src="cid:ad" alt="Concert program">'),
                                     policy=policy.SMTP)
        message.add_related(PNG, maintype="image", subtype="png", cid="<ad>")
        message.get_payload(0)["Content-ID"] = "<main>"
        message.get_payload().reverse()
        message.set_param("start", "<main>")
        server = self.server(Folder(7, [Msg(1, message.as_bytes())]))
        box = self.mailbox(server)
        plain = box.request("INBOX", {"op": "get", "id": "7:1"})["row"]
        self.assertEqual(plain["detail"], "Concert program")
        self.assertNotIn("BODY.PEEK[1]", " ".join(server.log))
        rich = box.request("INBOX", {"op": "get", "id": "7:1", "format": "html"})["row"]
        self.assertEqual(rich["detail"], "Concert program")
        self.assertEqual(rich["inlineImages"], {"ad": base64.b64encode(PNG).decode()})

    def test_empty_html_keeps_plain_fallback(self):
        message = build("Image", body="Plain version",
                        html='<img src="https://trap.invalid" alt="Artwork"><div hidden>trap</div>')
        box = self.mailbox(self.server(Folder(7, [Msg(1, message)])))
        row = box.request("INBOX", {"op": "get", "id": "7:1", "format": "html"})["row"]
        self.assertFalse(row["html"])
        self.assertIn("https://trap.invalid", row["markup"])
        self.assertEqual(row["inlineImages"], {})
        self.assertEqual(row["detail"], "Plain version")

    def test_html_size_cap_does_not_drop_attachments(self):
        raw = build("Long", html="<b>A</b>B" * 40, attachments=[("file.bin", b"x")])
        box = self.mailbox(self.server(Folder(7, [Msg(1, raw)])))
        with patch.object(ms, "TEXT_PART_MAX", 100):
            row = box.request("INBOX", {"op": "get", "id": "7:1", "format": "html"})["row"]
        self.assertTrue(row["truncated"])
        self.assertNotIn("markup", row)
        self.assertIn("A", row["detail"])
        self.assertEqual(row["attachments"][0]["name"], "file.bin")

    def test_get_html_only_and_html_fallback(self):
        html = '<html><body><script>steal()</script><p>Hi <a href="https://example.invalid/a">link</a></p><img src="https://t.invalid/x.gif"></body></html>'
        inbox = Folder(7, [Msg(1, build("Html", body=None, html=html)),
                           Msg(2, build("Empty plain", body=" \n", html="<p>Real content</p>"))])
        box = self.mailbox(self.server(inbox))
        one = box.request("INBOX", {"op": "get", "id": "7:1"})["row"]
        self.assertEqual(one["detail"], "Hi link (https://example.invalid/a)")
        self.assertTrue(one["html"])
        self.assertNotIn("steal", one["detail"])
        two = box.request("INBOX", {"op": "get", "id": "7:2"})["row"]
        self.assertEqual(two["detail"], "Real content")
        self.assertTrue(two["html"])

    def test_get_charsets_and_transfer_encodings(self):
        inbox = Folder(7, [Msg(1, build("Unicode", body="Caf\xe9 ☃ snowman\n", cte="base64")),
                           Msg(2, build("QP", body="Na\xefve caf\xe9\n", cte="quoted-printable"))])
        box = self.mailbox(self.server(inbox))
        self.assertEqual(box.request("INBOX", {"op": "get", "id": "7:1"})["row"]["detail"], "Caf\xe9 ☃ snowman")
        self.assertEqual(box.request("INBOX", {"op": "get", "id": "7:2"})["row"]["detail"], "Na\xefve caf\xe9")

    def test_get_truncates_large_text_and_lists_attachments(self):
        big = "line of text that repeats\n" * 4000
        data = os.urandom(3000)
        inbox = Folder(7, [Msg(1, build("Big", body=big, attachments=[("../../evil\x07.bin", data), ("b.bin", b"x")]))])
        server = self.server(inbox)
        box = self.mailbox(server)
        with patch.object(ms, "TEXT_PART_MAX", 5000):
            row = box.request("INBOX", {"op": "get", "id": "7:1"})["row"]
        self.assertTrue(row["truncated"])
        self.assertLessEqual(len(row["detail"]), 5000)
        self.assertEqual([(a["part"], a["name"], a["type"]) for a in row["attachments"]],
                         [("2", "evil.bin", "application/octet-stream"), ("3", "b.bin", "application/octet-stream")])
        self.assertTrue(any("<0.5000>" in l for l in server.log))
        reply = box.request("INBOX", {"op": "attachment", "id": "7:1", "part": "2"})
        self.assertEqual((base64.b64decode(reply["data"]), reply["name"], reply["size"]), (data, "evil.bin", 3000))

    def test_attachment_chunks_limits_and_validation(self):
        data = os.urandom(9000)
        inbox = Folder(7, [Msg(1, build("File", attachments=[("a.bin", data)]))])
        server = self.server(inbox)
        box = self.mailbox(server)
        with patch.object(ms, "CHUNK", 4000):
            reply = box.request("INBOX", {"op": "attachment", "id": "7:1", "part": "2"})
        self.assertEqual(base64.b64decode(reply["data"]), data)
        self.assertGreaterEqual(len([l for l in server.log if "BODY.PEEK[2]<" in l]), 3)
        with patch.object(ms, "ATTACHMENT_MAX", 1000):
            self.assertIn("larger than 25 MB", box.request("INBOX", {"op": "attachment", "id": "7:1", "part": "2"})["error"])
        for part in ("9", "1.2.3", "../x", "2;", "", None, "0"):
            self.assertIn("error", box.request("INBOX", {"op": "attachment", "id": "7:1", "part": part}), part)
        self.assertIn("error", box.request("INBOX", {"op": "attachment", "id": "7:99", "part": "2"}))
        self.assertIn("error", box.request("INBOX", {"op": "attachment", "id": "6:1", "part": "2"}))

    def test_get_errors(self):
        box = self.mailbox(self.server())
        self.assertIn("no longer exists", box.request("INBOX", {"op": "get", "id": "7:999"})["error"])
        for rid in ("garbage", "7:0", None, "7:1 ", "7:1\r\nA NOOP", ""):
            self.assertIn("error", box.request("INBOX", {"op": "get", "id": rid}), rid)
        self.assertIn("reset", box.request("INBOX", {"op": "get", "id": "99:101"})["error"])

    def test_request_validation(self):
        box = self.mailbox(self.server())
        self.assertIn("error", box.request("INBOX", {"op": "nope"}))
        self.assertIn("error", box.request("INBOX", None))
        self.assertIn("error", box.request("NoSuchFolder", {"op": "list"}))
        self.assertIn("error", box.request('INBOX" NOOP', {"op": "list"}))
        self.assertIn("error", box.request(None, {"op": "list"}))
        self.assertIn("error", box.request("INBOX", {"op": "write", "action": "delete", "id": "7:101", "version": "x"}))
        self.assertIn("error", box.request("INBOX", {"op": "write", "action": "read", "id": "7:101"}))

    def flag(self, box, action, rid="7:101"):
        row = next(r for r in box.request("INBOX", {"op": "list"})["rows"] if r["id"] == rid)
        return box.request("INBOX", {"op": "write", "action": action, "id": rid, "version": row["version"]}), row

    def test_flags_are_verified_and_versioned(self):
        server = self.server(make_inbox())
        box = self.mailbox(server)
        target = self.inbox.msgs[0]
        self.assertEqual(target.flags, set())
        reply, before = self.flag(box, "read", "7:101")
        self.assertEqual((reply["status"], reply["unread"]), ("Marked as read", False))
        self.assertEqual(target.flags, {"\\Seen"})
        self.assertNotEqual(reply["version"], before["version"])
        self.assertTrue(any(l.startswith("SELECT") for l in server.log))
        self.assertEqual(self.flag(box, "star")[0]["star"], True)
        self.assertEqual(target.flags, {"\\Seen", "\\Flagged"})
        self.assertEqual(self.flag(box, "unstar")[0]["status"], "Star removed")
        self.assertEqual(self.flag(box, "unread")[0]["unread"], True)
        self.assertEqual(target.flags, set())
        # the list shows the same version the write returned
        reply, row = self.flag(box, "read")
        self.assertEqual(next(r for r in box.request("INBOX", {"op": "list"})["rows"] if r["id"] == "7:101")["version"],
                         reply["version"])

    def test_stale_version_is_refused_without_writing(self):
        server = self.server(make_inbox())
        box = self.mailbox(server)
        row = next(r for r in box.request("INBOX", {"op": "list"})["rows"] if r["id"] == "7:101")
        self.inbox.msgs[0].flags.add("\\Flagged")                      # changed behind our back
        reply = box.request("INBOX", {"op": "write", "action": "read", "id": "7:101", "version": row["version"]})
        self.assertIn("changed on the server", reply["error"])
        self.assertEqual(server.stores, 0)
        self.assertEqual(self.inbox.msgs[0].flags, {"\\Flagged"})

    def test_unconfirmed_store_is_an_error(self):
        server = self.server(make_inbox(), lie_store=True)
        box = self.mailbox(server)
        reply, _ = self.flag(box, "read")
        self.assertIn("did not confirm", reply["error"])
        self.assertEqual(server.stores, 1)

    def test_read_only_and_reset_folders(self):
        inbox = make_inbox()
        inbox.readonly = True
        server = self.server(inbox)
        box = self.mailbox(server)
        reply, _ = self.flag(box, "read")
        self.assertIn("only allows reading", reply["error"])
        self.assertEqual(server.stores, 0)
        inbox.readonly = False
        row = box.request("INBOX", {"op": "list"})["rows"][0]
        inbox.validity = 8                                             # server renumbered the folder
        reply = box.request("INBOX", {"op": "write", "action": "read", "id": row["id"], "version": row["version"]})
        self.assertIn("reset", reply["error"])
        self.assertEqual(server.stores, 0)

    def test_renumbering_is_reported_once(self):
        inbox = make_inbox()
        box = self.mailbox(self.server(inbox))
        box.request("INBOX", {"op": "list"})
        inbox.validity = 8
        self.assertIn("renumbered", box.request("INBOX", {"op": "list"})["status"])
        self.assertNotIn("renumbered", box.request("INBOX", {"op": "list"})["status"])

    def test_uncertain_write_is_never_replayed(self):
        server = self.server(make_inbox(), drop_on_store=True)
        box = self.mailbox(server)
        reply, _ = self.flag(box, "read")
        self.assertIn("not retried", reply["error"])
        self.assertEqual(server.stores, 1)

    def test_reads_reconnect_once_after_a_dropped_connection(self):
        server = self.server()
        box = self.mailbox(server)
        box.request("INBOX", {"op": "list"})
        box.conn.sock.shutdown(socket.SHUT_RDWR)                       # stale pooled socket
        self.assertEqual(box.request("INBOX", {"op": "list"})["total"], 5)
        self.assertEqual(server.connections, 2)

    def test_a_reply_that_trickles_ends(self):
        class Trickle(ImapServer):
            def fetch(self, c, *rest):
                for _ in range(400):
                    c.send(".")
                    ms.time.sleep(.05)
        box = self.mailbox(self.serve(Trickle(GMAIL_FOLDERS(make_inbox()))))
        box.folders()
        began = ms.time.monotonic()
        with patch.object(ms, "REPLY_SECONDS", .5):
            self.assertIn("error", box.request("INBOX", {"op": "list"}))
        self.assertLess(ms.time.monotonic() - began, 5)

    def test_idle_connection_is_renewed(self):
        server = self.server()
        box = self.mailbox(server)
        box.request("INBOX", {"op": "list"})
        box.conn.last -= ms.IDLE_RECONNECT + 1
        box.request("INBOX", {"op": "list"})
        self.assertEqual(server.connections, 2)

    def test_token_callable_runs_on_each_login(self):
        tokens = iter(["old", TOKEN])
        server = self.server()
        box = self.mailbox(server, oauth=lambda: next(tokens))
        self.assertIn("Sign in again", box.request("INBOX", {"op": "list"})["error"])
        self.assertEqual(box.request("INBOX", {"op": "list"})["total"], 5)

    def test_password_login(self):
        server = self.server(password=PASSWORD, caps="IMAP4rev1")
        box = self.mailbox(server, oauth=None, password=lambda: PASSWORD)
        self.assertEqual(box.request("INBOX", {"op": "list"})["total"], 5)
        bad = self.mailbox(server, oauth=None, password=lambda: "wrong" + PASSWORD)
        reply = bad.request("INBOX", {"op": "list"})
        self.assertIn("rejected the sign-in", reply["error"])
        self.assertNotIn(PASSWORD, json.dumps(reply))
        locked = self.mailbox(self.serve(ImapServer({}, caps="IMAP4rev1 LOGINDISABLED", password=PASSWORD)),
                              oauth=None, password=lambda: PASSWORD)
        self.assertIn("does not allow password", locked.request("INBOX", {"op": "list"})["error"])

    def test_bad_token_and_missing_mechanism(self):
        box = self.mailbox(self.server(), oauth=lambda: "expired-token")
        self.assertIn("rejected the sign-in", box.request("INBOX", {"op": "list"})["error"])
        none = self.mailbox(self.serve(ImapServer({}, caps="IMAP4rev1")))
        self.assertIn("does not accept Google", none.request("INBOX", {"op": "list"})["error"])
        broken = self.mailbox(self.server(), oauth=lambda: 1 / 0)
        self.assertEqual(broken.request("INBOX", {"op": "list"})["error"], "Sign in again in Online Accounts.")
        spaced = self.mailbox(self.server(), oauth=lambda: "to ken\r\nA1 NOOP")
        self.assertEqual(spaced.request("INBOX", {"op": "list"})["error"], "Sign in again in Online Accounts.")

    def test_unreachable_server(self):
        server = self.server()
        box = self.mailbox(server)
        server.stop()
        self.servers.remove(server)
        self.assertIn("Could not connect", box.request("INBOX", {"op": "list"})["error"])

    def test_not_an_imap_server(self):
        box = self.mailbox(self.serve(ImapServer({}, caps="AUTH=XOAUTH2")))
        self.assertIn("does not speak IMAP", box.request("INBOX", {"op": "list"})["error"])

    def test_identity(self):
        server = self.server()
        box = self.mailbox(server)
        info = box.identity()
        self.assertEqual((info["protocol"], info["host"], info["port"], info["account"]),
                         ("imap", "127.0.0.1", server.port, ME))
        self.assertTrue(info["gmail"])
        self.assertIn("AUTH=XOAUTH2", info["capabilities"])
        self.assertEqual(info["server"], "fixture IMAP ready")
        self.assertNoSecrets(info)

    def test_no_secrets_anywhere(self):
        server = self.server(make_inbox())
        smtp = self.serve(SmtpServer())
        box = self.mailbox(server, smtp=smtp)
        out, err = io.StringIO(), io.StringIO()
        with self.assertNoLogs(), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            replies = [box.folders(), box.request("INBOX", {"op": "list"}), box.request("INBOX", {"op": "get", "id": "7:101"}),
                       self.flag(box, "read")[0],
                       box.request("INBOX", {"op": "write", "action": "send", "values": [ME, "s", "b"]}),
                       box.request("Missing", {"op": "list"}), box.identity()]
            bad = self.mailbox(server, oauth=lambda: TOKEN + "x")
            replies.append(bad.request("INBOX", {"op": "list"}))
        self.assertEqual((out.getvalue(), err.getvalue()), ("", ""))
        self.assertNoSecrets(replies)
        # nothing secret is written to the cache directory either
        self.assertTrue(all(oct(os.stat(os.path.join(self.tmp, "cache", n)).st_mode & 0o777) == "0o600"
                            for n in os.listdir(os.path.join(self.tmp, "cache"))))
        self.assertEqual(os.stat(os.path.join(self.tmp, "cache")).st_mode & 0o777, 0o700)

    def test_response_limits(self):
        server = self.server()
        box = self.mailbox(server)
        with patch.object(ms, "MAX_RESPONSE", 300):
            self.assertIn("oversized", box.request("INBOX", {"op": "list"})["error"])
        with patch.object(ms, "MAX_LITERAL", 10):
            self.assertIn("error", self.mailbox(server).request("INBOX", {"op": "list"}))

    def test_send_requires_the_inbox(self):
        smtp = self.serve(SmtpServer())
        box = self.mailbox(self.server(), smtp=smtp)
        reply = box.request("[Gmail]/Sent Mail", {"op": "write", "action": "send", "values": [ME, "s", "b"]})
        self.assertIn("from the Inbox", reply["error"])
        self.assertEqual(smtp.sent, [])


# ------------------------------------------------------------------ POP tests

class PopTests(Base):
    def server(self, count=4, **kw):
        self.msgs = [(f"UID{i:03d}", build(f"Pop {i}", body=f"Pop body {i}\n")) for i in range(1, count + 1)]
        return self.serve(PopServer(self.msgs, **kw))

    def test_folders_and_newest_first_listing_with_cache(self):
        server = self.server()
        box = self.mailbox(server, "pop")
        self.assertEqual(box.folders(), [{"id": "INBOX", "name": "Inbox", "kind": "inbox", "readonly": False}])
        reply = box.request("INBOX", {"op": "list", "limit": 3, "source": "s"})
        self.assertEqual([r["title"] for r in reply["rows"]], ["Pop 4", "Pop 3", "Pop 2"])
        self.assertEqual((reply["more"], reply["total"], reply["rows"][0]["id"], reply["rows"][0]["unread"]),
                         (True, 4, "UID004", True))
        self.assertEqual(sum(l.startswith("TOP") for l in server.log), 3)
        self.assertEqual(box.request("INBOX", {"op": "list", "limit": 3, "source": "s"})["rows"], reply["rows"])
        self.assertEqual(sum(l.startswith("TOP") for l in server.log), 3)           # headers cached on disk
        self.assertEqual([r["title"] for r in box.request("INBOX", {"op": "list", "offset": 3})["rows"]], ["Pop 1"])
        self.assertNotIn("DELE", " ".join(server.log))
        self.assertFalse(any(l.startswith("RETR") for l in server.log))

    def test_search_get_and_attachment(self):
        data = os.urandom(2000)
        server = self.server()
        self.msgs.append(("UID005", build("Report", body="See attached\n", attachments=[("r.bin", data)])))
        box = self.mailbox(server, "pop")
        hits = box.request("INBOX", {"op": "list", "q": "report"})
        self.assertEqual([r["title"] for r in hits["rows"]], ["Report"])
        self.assertEqual(hits["status"], "1 match")
        row = box.request("INBOX", {"op": "get", "id": "UID005"})["row"]
        self.assertEqual((row["detail"], row["attachments"][0]["name"]), ("See attached", "r.bin"))
        reply = box.request("INBOX", {"op": "attachment", "id": "UID005", "part": "2"})
        self.assertEqual(base64.b64decode(reply["data"]), data)
        self.assertIn("error", box.request("INBOX", {"op": "attachment", "id": "UID005", "part": "7"}))
        self.assertIn("error", box.request("INBOX", {"op": "get", "id": "NOPE"}))
        self.assertIn("error", box.request("INBOX", {"op": "get", "id": "UID001\r\nDELE 1"}))
        self.assertFalse(any(l.startswith("DELE") for l in server.log))
        html = ("UID006", build("Html", body=None, html="<p>Only <i>html</i></p>"))
        self.msgs.append(html)
        self.assertEqual(box.request("INBOX", {"op": "get", "id": "UID006"})["row"]["detail"], "Only html")
        rich = box.request("INBOX", {"op": "get", "id": "UID006", "format": "html"})["row"]
        self.assertTrue(rich["hasHTML"])
        self.assertEqual(rich["detail"], "Only html")
        self.assertEqual(rich["markup"].strip(), "<p>Only <i>html</i></p>")
        self.assertFalse(any(l.startswith("DELE") for l in server.log))

    def test_pop_related_images(self):
        server = self.server()
        message = message_from_bytes(build("News", body=None, html='<img src="cid:art">'), policy=policy.SMTP)
        message.add_related(PNG, maintype="image", subtype="png", cid="<art>")
        message.add_related(PNG, maintype="image", subtype="png", cid="<skip>")
        self.msgs.append(("UID005", message.as_bytes()))
        box = self.mailbox(server, "pop")
        rich = box.request("INBOX", {"op": "get", "id": "UID005", "format": "html"})["row"]
        self.assertEqual(rich["markup"].strip(), '<img src="cid:art">')
        self.assertEqual(rich["inlineImages"], {"art": base64.b64encode(PNG).decode()})
        self.assertEqual(sum(line.startswith("RETR ") for line in server.log), 1)
        self.assertFalse(any(l.startswith("DELE") for l in server.log))

    def test_pop_structured_search(self):
        server = self.server(0)
        self.msgs.extend([
            ("UID101", build("Spring review", sender="Apple Developer <dev@apple.example>",
                             to="nick@example.invalid", date="Thu, 19 Mar 2026 12:00:00 +0000")),
            ("UID102", build("December release", sender="Apple Developer <dev@apple.example>",
                             to="nick@example.invalid", date="Tue, 10 Nov 2026 12:00:00 +0000")),
            ("UID103", build("Lunch notes", sender="Maya <maya@example.invalid>",
                             to="team@example.invalid", date="Wed, 11 Nov 2026 12:00:00 +0000")),
        ])
        box = self.mailbox(server, "pop")
        self.assertEqual([r["title"] for r in box.request("INBOX", {"op": "list", "q": "from:apple after:2026/11/01"})["rows"]],
                         ["December release"])
        self.assertEqual([r["title"] for r in box.request("INBOX", {"op": "list", "q": "on:2026/03/19"})["rows"]],
                         ["Spring review"])
        self.assertEqual([r["title"] for r in box.request("INBOX", {"op": "list", "q": "subject:lunch maya"})["rows"]],
                         ["Lunch notes"])
        self.assertEqual(box.request("INBOX", {"op": "list", "q": "has:attachment"})["rows"], [])
        row = box.request("INBOX", {"op": "list"})["rows"][0]
        box.request("INBOX", {"op": "write", "action": "read", "id": row["id"], "version": row["version"]})
        self.assertEqual([r["title"] for r in box.request("INBOX", {"op": "list", "q": "is:unread"})["rows"]],
                         ["December release", "Spring review"])
        self.assertEqual([r["title"] for r in box.request("INBOX", {"op": "list", "q": "is:read"})["rows"]],
                         ["Lunch notes"])

    def test_flags_are_local_and_verified(self):
        server = self.server()
        box = self.mailbox(server, "pop")
        row = box.request("INBOX", {"op": "list"})["rows"][0]
        reply = box.request("INBOX", {"op": "write", "action": "read", "id": row["id"], "version": row["version"]})
        self.assertEqual((reply["unread"], reply["star"]), (False, False))
        self.assertIn("this computer only", reply["status"])
        self.assertFalse(box.request("INBOX", {"op": "list"})["rows"][0]["unread"])
        stale = box.request("INBOX", {"op": "write", "action": "star", "id": row["id"], "version": row["version"]})
        self.assertIn("changed", stale["error"])
        starred = box.request("INBOX", {"op": "write", "action": "star", "id": row["id"], "version": reply["version"]})
        self.assertTrue(starred["star"])
        self.assertTrue(box.request("INBOX", {"op": "list"})["rows"][0]["star"])
        self.assertFalse(any(l.startswith(("DELE", "RETR")) for l in server.log))
        self.assertIn("error", box.request("INBOX", {"op": "write", "action": "read", "id": "UNKNOWN", "version": "x"}))

    def test_state_is_pruned_when_messages_leave_the_server(self):
        server = self.server()
        box = self.mailbox(server, "pop")
        row = box.request("INBOX", {"op": "list"})["rows"][0]
        box.request("INBOX", {"op": "write", "action": "read", "id": row["id"], "version": row["version"]})
        del self.msgs[-1]
        box.request("INBOX", {"op": "list"})
        state = json.loads(Path(self.tmp, "cache", "pop-state.json").read_text())
        self.assertEqual(state, {"seen": [], "star": []})

    def test_logins(self):
        server = self.server(password=PASSWORD)
        ok = self.mailbox(server, "pop", oauth=None, password=lambda: PASSWORD)
        self.assertEqual(ok.request("INBOX", {"op": "list"})["total"], 4)
        bad = self.mailbox(server, "pop", oauth=None, password=lambda: "no")
        self.assertIn("rejected the sign-in", bad.request("INBOX", {"op": "list"})["error"])
        token = self.mailbox(self.server(), "pop")
        self.assertEqual(token.request("INBOX", {"op": "list"})["total"], 4)
        denied = self.mailbox(self.server(), "pop", oauth=lambda: "expired")
        self.assertIn("rejected the sign-in", denied.request("INBOX", {"op": "list"})["error"])
        self.assertNoSecrets(ok.request("INBOX", {"op": "list"}))

    def test_large_message_refused(self):
        server = self.server()
        box = self.mailbox(server, "pop")
        with patch.object(ms, "POP_MESSAGE_MAX", 100):
            self.assertIn("too large", box.request("INBOX", {"op": "get", "id": "UID001"})["error"])

    def test_cache_is_dropped_when_the_account_identity_changes(self):
        server = self.server()
        self.mailbox(server, "pop").request("INBOX", {"op": "list"})
        cache = Path(self.tmp, "cache")
        self.assertTrue((cache / "pop-headers.json").exists())
        again = ms.Mailbox(self.config(server, "pop"), cache)
        self.assertTrue((cache / "pop-headers.json").exists())          # same account keeps its cache
        other = ms.Mailbox(self.config(server, "pop", username="someone@else.invalid"), cache)
        self.assertFalse((cache / "pop-headers.json").exists())
        again.close(), other.close()

    def test_identity(self):
        info = self.mailbox(self.server(), "pop").identity()
        self.assertEqual((info["protocol"], info["server"], info["gmail"]), ("pop", "fixture POP ready", False))


# ----------------------------------------------------------------- SMTP tests

class SmtpTests(Base):
    def setUp(self):
        super().setUp()
        self.imap = self.serve(ImapServer(GMAIL_FOLDERS(make_inbox())))

    def send(self, box, values, folder="INBOX"):
        return box.request(folder, {"op": "write", "action": "send", "values": values})

    def test_probe_and_frozen_attachments(self):
        smtp = self.serve(SmtpServer())
        box = self.mailbox(self.imap, smtp=smtp)
        self.assertEqual(box.request("INBOX", {"op": "smtpReady"}), {"ready": True})
        self.assertFalse(smtp.sent)
        req = dict(op="write", action="send", values=["bob@example.invalid", "Proof", "Hi"])
        for files in [[{"name":"bad", "data":"!"}], [{"name":"a", "data":"YQ=="}]*21]:
            self.assertIn("Nothing was sent", box.request("INBOX", dict(req, files=files))["error"])
        self.assertFalse(smtp.sent)
        files = [dict(name="café.txt", data="YWJj"), dict(name="empty", data="")]
        self.assertIn("Message sent", box.request("INBOX", dict(req, files=files))["status"])
        msg = message_from_bytes(smtp.sent[0][2], policy=policy.default)
        self.assertEqual([(part.get_filename(), part.get_payload(decode=True)) for part in msg.iter_attachments()],
                         [("café.txt", b"abc"), ("empty", b"")])

    def test_send_with_oauth(self):
        smtp = self.serve(SmtpServer())
        box = self.mailbox(self.imap, smtp=smtp)
        reply = self.send(box, ["bob@example.invalid, carol@example.invalid", "Caf\xe9 plans", "Line one\nLine ☃ two"])
        self.assertEqual(reply["status"], "Message sent to bob@example.invalid, carol@example.invalid")
        sender, rcpts, data = smtp.sent[0]
        self.assertEqual((sender, rcpts), (ME, ["bob@example.invalid", "carol@example.invalid"]))
        msg = message_from_bytes(data, policy=policy.default)
        self.assertEqual((msg["From"], msg["Subject"]), (ME, "Caf\xe9 plans"))
        self.assertEqual(msg.get_content().replace("\r\n", "\n").strip(), "Line one\nLine ☃ two")
        self.assertTrue(msg["Message-ID"].endswith("@example.invalid>"))
        self.assertTrue(msg["Date"])
        self.assertNotIn("Bcc", data.decode())
        self.assertTrue(any(l.lower() == "ehlo localhost" for l in smtp.log))      # no real hostname leaked
        self.assertNoSecrets(reply)

    def test_send_with_password(self):
        smtp = self.serve(SmtpServer(password=PASSWORD))
        imap = self.serve(ImapServer(GMAIL_FOLDERS(make_inbox()), password=PASSWORD))
        box = self.mailbox(imap, smtp=smtp, oauth=None, password=lambda: PASSWORD)
        self.assertIn("Message sent", self.send(box, ["bob@example.invalid", "s", "b"])["status"])
        self.assertEqual(len(smtp.sent), 1)

    def test_rejections_send_nothing(self):
        smtp = self.serve(SmtpServer(refuse=["gone@example.invalid"]))
        box = self.mailbox(self.imap, smtp=smtp)
        self.assertIn("refused the message", self.send(box, ["gone@example.invalid", "s", "b"])["error"])
        partial = self.send(box, ["gone@example.invalid, bob@example.invalid", "s", "b"])
        self.assertEqual(partial["status"], "Message sent to bob@example.invalid")
        self.assertEqual(partial["note"], "The server refused gone@example.invalid.")
        self.assertEqual([s[1] for s in smtp.sent], [["bob@example.invalid"]])
        bad = self.mailbox(self.imap, smtp=self.serve(SmtpServer(token="different")))
        reply = self.send(bad, ["bob@example.invalid", "s", "b"])
        self.assertIn("rejected the sign-in", reply["error"])
        self.assertIn("Nothing was sent", reply["error"])
        self.assertEqual(len(smtp.sent), 1)
        for values in (["bad", "s", "b"], ["a@example.invalid", "s\r\nBcc: x@example.invalid", "b"]):
            self.assertIn("error", self.send(box, values))
        self.assertEqual(len(smtp.sent), 1)
        down = self.mailbox(self.imap)                                  # nothing listening on the SMTP port
        self.assertTrue(down.request("INBOX", {"op": "smtpReady"})["offline"])
        self.assertNotIn("offline", bad.request("INBOX", {"op": "smtpReady"}))
        reply = self.send(down, ["bob@example.invalid", "s", "b"])
        self.assertIn("Nothing was sent", reply["error"])
        self.assertTrue(reply["offline"])                               # Mail may wait for the server

    def test_copies_and_blind_copies(self):
        smtp = self.serve(SmtpServer())
        box = self.mailbox(self.imap, smtp=smtp)
        req = dict(op="write", action="send", values=["bob@example.invalid", "s", "b"], cc="carol@example.invalid",
                   bcc="dan@example.invalid, bob@example.invalid", inReplyTo="<first@example.invalid>")
        self.assertEqual(box.request("INBOX", req)["status"],
                         "Message sent to bob@example.invalid, carol@example.invalid, dan@example.invalid")
        _, people, raw = smtp.sent[0]
        self.assertEqual(people, ["bob@example.invalid", "carol@example.invalid", "dan@example.invalid"])
        msg = message_from_bytes(raw, policy=policy.default)
        self.assertEqual((msg["To"], msg["Cc"]), ("bob@example.invalid", "carol@example.invalid"))
        self.assertNotIn(b"dan@", raw)
        self.assertEqual((msg["In-Reply-To"], msg["References"]), ("<first@example.invalid>",) * 2)
        for bad in (dict(cc="x\r\nBcc: evil@example.invalid"), dict(bcc="nobody"),
                    dict(cc=", ".join(f"p{i}@example.invalid" for i in range(20)))):
            self.assertIn("error", box.request("INBOX", dict(req, **bad)))
        box.request("INBOX", dict(req, inReplyTo="<a@b>\r\nX-Evil: yes"))
        self.assertNotIn(b"X-Evil", smtp.sent[-1][2])
        self.assertEqual(len(smtp.sent), 2)

    def test_a_server_that_keeps_no_copy_is_given_one(self):
        def server(**kw):
            return self.serve(ImapServer({"INBOX": make_inbox(), "Sent": Folder(3, [], attrs="\\Sent")},
                                         caps="IMAP4rev1 AUTH=XOAUTH2 LIST-EXTENDED SPECIAL-USE", **kw))
        smtp, imap = self.serve(SmtpServer()), server()
        box = self.mailbox(imap, smtp=smtp)
        req = dict(op="write", action="send", values=["bob@example.invalid", "Kept", "b"], bcc="dan@example.invalid")
        reply = box.request("INBOX", req)
        self.assertNotIn("note", reply)
        (copy,) = imap.folders["Sent"].msgs
        self.assertEqual(copy.flags, {"\\Seen"})
        msg = message_from_bytes(copy.raw, policy=policy.default)
        self.assertEqual((msg["Subject"], msg["Bcc"]), ("Kept", "dan@example.invalid"))
        # A server that files the message by itself, as Exchange does, gets no second one.
        with patch.object(ms.utils, "make_msgid", return_value=msg["Message-ID"]):
            self.assertIn("Message sent", box.request("INBOX", req)["status"])
        self.assertEqual(len(imap.folders["Sent"].msgs), 1)
        # Without room for a copy the message is still sent, and nothing sends it again.
        full = self.mailbox(server(refuse_append=True), smtp=smtp)
        reply = full.request("INBOX", req)
        self.assertIn("Message sent", reply["status"])
        self.assertIn("Sent", reply["note"])
        self.assertNotIn("error", reply)
        self.assertEqual(len(smtp.sent), 3)
        # Gmail keeps its own.
        self.send(self.mailbox(self.imap, smtp=smtp), ["bob@example.invalid", "s", "b"])
        self.assertFalse(any(line.startswith("APPEND") for line in self.imap.log))

    def test_password_with_accents(self):
        word = "pässwörd-ключ"
        smtp = self.serve(SmtpServer(password=word))
        imap = self.serve(ImapServer(GMAIL_FOLDERS(make_inbox()), password=word))
        box = self.mailbox(imap, smtp=smtp, oauth=None, password=lambda: word)
        self.assertIn("Message sent", self.send(box, ["bob@example.invalid", "s", "b"])["status"])
        wrong = self.mailbox(imap, smtp=self.serve(SmtpServer(password="other")), oauth=None, password=lambda: word)
        self.assertIn("rejected the sign-in", self.send(wrong, ["bob@example.invalid", "s", "b"])["error"])

    def test_send_works_with_pop_inbox(self):
        smtp = self.serve(SmtpServer())
        box = self.mailbox(self.serve(PopServer([])), "pop", smtp=smtp)
        self.assertIn("Message sent", self.send(box, ["bob@example.invalid", "s", "b"])["status"])


# ------------------------------------------------------------------ TLS tests

class TlsTests(Base):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        cls.pair = certificate(cls.dir)
        cls.other = certificate(cls.dir, "other")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir, True)

    def setUp(self):
        if not self.pair:
            self.skipTest("openssl is not available")
        super().setUp()
        self.server_ctx, self.trust = self.pair

    def tls_config(self, server, **extra):
        return dict(security="ssl", smtp_security="ssl", ssl_context=self.trust, **extra)

    def test_implicit_tls_with_verified_certificate(self):
        server = self.serve(ImapServer({"INBOX": make_inbox()}, tls=self.server_ctx, implicit=True))
        box = self.mailbox(server, **self.tls_config(server))
        self.assertEqual(box.request("INBOX", {"op": "list"})["total"], 5)
        info = box.identity()
        self.assertTrue(info["tls"]["version"].startswith("TLS"))
        self.assertEqual(len(info["tls"]["fingerprint"]), 64)

    def test_untrusted_certificate_stops_before_credentials(self):
        server = self.serve(ImapServer({"INBOX": make_inbox()}, tls=self.other[0], implicit=True))
        box = self.mailbox(server, **self.tls_config(server))
        reply = box.request("INBOX", {"op": "list"})
        self.assertIn("could not be verified", reply["error"])
        self.assertEqual(server.log, [])                                # no command, no credential reached it
        self.assertNoSecrets(reply)

    def test_hostname_mismatch_is_refused(self):
        server = self.serve(ImapServer({"INBOX": make_inbox()}, tls=self.server_ctx, implicit=True))
        cfg = self.config(server, host="localhost", **self.tls_config(server))
        cfg["host"] = "localhost"
        wrong = ssl.create_default_context(cafile=os.path.join(self.dir, "other.crt"))
        cfg["ssl_context"] = wrong
        box = ms.Mailbox(cfg, os.path.join(self.tmp, "c2"))
        self.assertIn("could not be verified", box.request("INBOX", {"op": "list"})["error"])

    def test_starttls_imap_pop_and_smtp(self):
        imap = self.serve(ImapServer({"INBOX": make_inbox()}, tls=self.server_ctx, caps="IMAP4rev1 STARTTLS AUTH=XOAUTH2"))
        smtp = self.serve(SmtpServer(tls=self.server_ctx))
        box = self.mailbox(imap, smtp=smtp, security="starttls", smtp_security="starttls", ssl_context=self.trust)
        self.assertEqual(box.request("INBOX", {"op": "list"})["total"], 5)
        self.assertLess(imap.log.index("STARTTLS "), imap.log.index("AUTHENTICATE"))
        self.assertIn("Message sent", box.request("INBOX", {"op": "write", "action": "send",
                                                            "values": ["bob@example.invalid", "s", "b"]})["status"])
        self.assertLess(smtp.log.index("STARTTLS"), smtp.log.index("AUTH"))
        pop = self.serve(PopServer([("U1", build("Pop"))], tls=self.server_ctx))
        pbox = self.mailbox(pop, "pop", security="starttls", ssl_context=self.trust)
        self.assertEqual(pbox.request("INBOX", {"op": "list"})["total"], 1)
        self.assertLess(pop.log.index("STLS"), pop.log.index("AUTH"))

    def test_implicit_tls_smtp(self):
        smtp = self.serve(SmtpServer(tls=self.server_ctx, implicit=True))
        imap = self.serve(ImapServer(GMAIL_FOLDERS(make_inbox()), tls=self.server_ctx, implicit=True))
        box = self.mailbox(imap, smtp=smtp, **self.tls_config(imap))
        self.assertIn("Message sent", box.request("INBOX", {"op": "write", "action": "send",
                                                            "values": ["bob@example.invalid", "s", "b"]})["status"])

    def test_no_starttls_means_no_credentials(self):
        imap = self.serve(ImapServer({"INBOX": make_inbox()}, caps="IMAP4rev1 AUTH=XOAUTH2"))
        box = self.mailbox(imap, security="starttls", ssl_context=self.trust)
        self.assertIn("cannot encrypt", box.request("INBOX", {"op": "list"})["error"])
        self.assertNotIn("AUTHENTICATE", imap.log)
        smtp = self.serve(SmtpServer())
        sbox = self.mailbox(self.serve(ImapServer(GMAIL_FOLDERS(make_inbox()))), smtp=smtp, smtp_security="starttls",
                            ssl_context=self.trust)
        self.assertIn("cannot encrypt", sbox.request("INBOX", {"op": "write", "action": "send",
                                                               "values": ["bob@example.invalid", "s", "b"]})["error"])
        self.assertNotIn("AUTH", smtp.log)
        pop = self.serve(PopServer([], caps="TOP UIDL"))
        pbox = self.mailbox(pop, "pop", security="starttls", ssl_context=self.trust)
        self.assertIn("cannot encrypt", pbox.request("INBOX", {"op": "list"})["error"])
        self.assertNotIn("AUTH", pop.log)


if __name__ == "__main__":
    unittest.main()
