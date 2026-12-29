# SPDX-License-Identifier: GPL-2.0-or-later
"""Mailbox access for Google accounts over IMAP or POP3 and SMTP.

The installed account service builds one Mailbox per account from GNOME Online
Accounts credentials (an XOAUTH2 token callable or a password callable).  Only
the Python standard library is used, every connection is verified TLS, and no
secret is ever logged, cached or placed in an error.

    box = Mailbox(config, cache_dir)
    box.folders()               -> [{id, name, kind, readonly}]
    box.request(folder_id, req) -> reply dict for op list/get/attachment/write

Reads never change server state: IMAP uses EXAMINE and BODY.PEEK, POP3 never
issues DELE.  Large mailboxes are paged newest first with bounded FETCHes of
headers only; bodies and attachments are fetched per part with size caps.
The default get returns plain detail and hasHTML. A get with format="html"
also supplies untrusted markup and referenced MIME pictures to the isolated
renderer. This service never follows URLs or decodes pixels.
Writes (read/unread/star/unstar/send) must be called only after the host has
shown the user an approval.  Flag changes check the row version, then re-read
the flags and report success only when the server confirms them.  Uncertain
writes are never replayed automatically.
"""
import base64
import codecs
import hashlib
import html.parser
import io
import ipaddress
import json
import os
import quopri
import re
import smtplib
import socket
import ssl
import tempfile
import threading
import time
import urllib.parse
from datetime import date, datetime, timedelta, timezone
from email import message_from_bytes, policy, utils
from email import header as emailheader
from email.message import EmailMessage

MAX_LINE = 4 << 20            # one protocol line (a SEARCH of ~500k UIDs)
MAX_LITERAL = 8 << 20         # one IMAP literal we did not size ourselves
MAX_RESPONSE = 32 << 20       # everything the server sends for one command
HEADER_BYTES = 4096           # header block fetched per row
MESSAGE_HEADER_BYTES = 64 << 10   # and for one open message, with everybody it went to
TEXT_PART_MAX = 384 << 10     # per displayed text part
TEXT_TOTAL_MAX = 768 << 10    # all displayed text of one message
MAX_TEXT_FETCHES = 12         # cap round trips even for many empty MIME alternatives
MAX_INLINE_PARTS = 16         # all in one bounded IMAP FETCH
INLINE_PART_MAX = 512 << 10   # before transfer decoding on IMAP
INLINE_TOTAL_MAX = 1536 << 10
ATTACHMENT_MAX = 25 << 20     # decoded attachment size
CHUNK = 1 << 20
PAGE_MAX = 200
QUERY_MAX = 256
POP_MESSAGE_MAX = 40 << 20
POP_SEARCH = 200              # newest messages scanned by POP search
POP_CACHE = 5000
IDLE_RECONNECT = 240
REPLY_SECONDS = 120           # one whole reply, however steadily it trickles in
RECIPIENTS_MAX = 100          # addresses of one message offered to Reply All

HEADER_FIELDS = "FROM TO SUBJECT DATE MESSAGE-ID REFERENCES IN-REPLY-TO"
MESSAGE_FIELDS = HEADER_FIELDS + " CC REPLY-TO"
MESSAGE_ID = re.compile(r"<[\x21-\x3b\x3d\x3f-\x7e]{1,512}>")
ADDRESS = re.compile(r"[a-zA-Z0-9._%+'-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}")
HOST = re.compile(r"[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?")
PART = re.compile(r"[0-9]{1,4}(\.[0-9]{1,4}){0,7}")
UIDL = re.compile(r"[\x21-\x7e]{1,70}")
TOKEN = re.compile(r"[\x21-\x7e]{1,4096}")
CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")
BIDI = dict.fromkeys(map(ord, "‎‏؜‪‫‬‭‮"
                              "⁦⁧⁨⁩"))
KINDS = ("inbox", "sent", "drafts", "archive", "trash", "folder")
SPECIAL = {"\\sent": "sent", "\\drafts": "drafts", "\\trash": "trash",
           "\\archive": "archive", "\\all": "archive"}
NAMED = {"sent": "sent", "sent items": "sent", "sent mail": "sent",
         "drafts": "drafts", "trash": "trash", "deleted items": "trash",
         "deleted messages": "trash", "archive": "archive", "all mail": "archive"}
DEFAULT_PORTS = {993: "ssl", 995: "ssl", 465: "ssl", 143: "starttls",
                 110: "starttls", 587: "starttls", 25: "starttls"}
IMAP_MONTHS = ("Jan", "Feb", "Mar", "Apr", "May", "Jun",
               "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
_SEARCH_OP = re.compile(r"^(from|to|subject|is|has|after|before|on):(.*)$", re.IGNORECASE | re.DOTALL)


def _parse_ymd(text):
    m = re.fullmatch(r"(\d{4})[-/](\d{1,2})[-/](\d{1,2})", str(text).strip())
    if not m:
        return None
    try:
        return date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    except ValueError:
        return None


def _imap_date(d):
    return f"{d.day:02d}-{IMAP_MONTHS[d.month - 1]}-{d.year:04d}"


def _unquote_search(text):
    if len(text) >= 2 and text[0] == '"' and text[-1] == '"':
        inner = text[1:-1]
    elif text.startswith('"'):
        inner = text[1:]
    else:
        return text
    out, i, n = [], 0, len(inner)
    while i < n:
        ch = inner[i]
        if ch == "\\" and i + 1 < n:
            out.append(inner[i + 1])
            i += 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def _scan_search_tokens(query):
    """Yield (start, end, raw) spans, splitting on whitespace outside quotes."""
    i, n = 0, len(query)
    while i < n:
        while i < n and query[i].isspace():
            i += 1
        if i >= n:
            break
        start = i
        while i < n and not query[i].isspace():
            if query[i] == '"':
                i += 1
                while i < n:
                    if query[i] == "\\" and i + 1 < n:
                        i += 2
                    elif query[i] == '"':
                        i += 1
                        break
                    else:
                        i += 1
            else:
                i += 1
        yield start, i, query[start:i]


def parse_search_query(query):
    """Parse structured Mail search operators into (kind, value) clauses."""
    clauses = []
    for _, _, raw in _scan_search_tokens(query or ""):
        m = _SEARCH_OP.match(raw)
        if m:
            op = m.group(1).lower()
            val = _unquote_search(m.group(2))
            if op in ("from", "to", "subject"):
                if val:
                    clauses.append((op, val))
                continue
            if op == "is":
                low = val.lower()
                if low in ("unread", "read", "starred"):
                    clauses.append(("is", low))
                    continue
            elif op == "has":
                if val.lower() == "attachment":
                    clauses.append(("has", "attachment"))
                    continue
            elif op in ("after", "before", "on"):
                parsed = _parse_ymd(val)
                if parsed is not None:
                    clauses.append((op, parsed))
                    continue
        val = _unquote_search(raw) if raw.startswith('"') else raw
        if val:
            clauses.append(("text", val))
    return clauses


def gmail_search_query(query):
    """Keep Gmail X-GM-RAW syntax intact while expanding on:YYYY/MM/DD."""
    text = query or ""
    pieces, pos = [], 0
    for start, end, raw in _scan_search_tokens(text):
        m = _SEARCH_OP.match(raw)
        if m and m.group(1).lower() == "on":
            parsed = _parse_ymd(_unquote_search(m.group(2)))
            if parsed is not None:
                nxt = parsed + timedelta(days=1)
                pieces.append(text[pos:start])
                pieces.append(
                    f"after:{parsed.year:04d}/{parsed.month:02d}/{parsed.day:02d} "
                    f"before:{nxt.year:04d}/{nxt.month:02d}/{nxt.day:02d}"
                )
                pos = end
    if not pos:
        return text
    pieces.append(text[pos:])
    return "".join(pieces)


def _pop_matches(head, seen, star, clauses):
    subject = head["subject"].casefold()
    senders = " ".join(x for p in head["from"] for x in p).casefold()
    recips = " ".join(x for p in head["to"] for x in p).casefold()
    all_text = " ".join([subject, senders, recips])
    msg_date = None
    ts = head.get("ts")
    if ts:
        try:
            msg_date = datetime.fromtimestamp(float(ts)).date()
        except (OSError, OverflowError, TypeError, ValueError):
            msg_date = None
    for kind, val in clauses:
        if kind == "from":
            if val.casefold() not in senders:
                return False
        elif kind == "to":
            if val.casefold() not in recips:
                return False
        elif kind == "subject":
            if val.casefold() not in subject:
                return False
        elif kind == "is":
            if val == "unread" and seen:
                return False
            if val == "read" and not seen:
                return False
            if val == "starred" and not star:
                return False
        elif kind == "has" and val == "attachment":
            return False
        elif kind == "after":
            if msg_date is None or msg_date < val:
                return False
        elif kind == "before":
            if msg_date is None or msg_date >= val:
                return False
        elif kind == "on":
            if msg_date is None or msg_date != val:
                return False
        elif kind == "text":
            if val.casefold() not in all_text:
                return False
    return True


class MailError(Exception):
    """A failure whose message is a safe sentence for the user."""


class Offline(MailError):
    """The SMTP connection could not be established. No sign-in was attempted."""


class Unconfirmed(MailError):
    """A mutation might have reached the server. Never replay it."""


class Lost(MailError):
    """The connection or the protocol stream failed; reconnect before reuse."""


# --------------------------------------------------------------- text helpers

def clean(text, limit=None, multiline=False):
    """Drop control and bidi override characters; collapse a single line."""
    text = str(text).replace("\r\n", "\n").replace("\r", "\n")
    text = CONTROL.sub("", text).translate(BIDI)
    if not multiline:
        text = " ".join(text.split())
    return text[:limit] if limit else text


def text_of(value):
    if isinstance(value, bytes):
        return value.decode("utf-8", "replace")
    return "" if value is None else str(value)


def decode_bytes(data, charset=None):
    try:
        return data.decode(codecs.lookup(charset).name if charset else "utf-8", "replace")
    except (LookupError, TypeError):
        return data.decode("utf-8", "replace")


def decode_words(value):
    """Decode RFC 2047 encoded words in one header value."""
    value = re.sub(r"\r?\n[ \t]+", " ", value)
    try:
        parts = emailheader.decode_header(value)
        text = "".join(decode_bytes(d, cs) if isinstance(d, bytes) else d for d, cs in parts)
    except Exception:
        text = value
    return clean(text, 998)


def imap_utf7(name):
    """Decode a modified UTF-7 mailbox name for display."""
    def part(match):
        body = match.group(1)
        if not body:
            return "&"
        raw = body.replace(",", "/")
        raw += "=" * (-len(raw) % 4)
        try:
            return base64.b64decode(raw).decode("utf-16-be", "replace")
        except Exception:
            return match.group(0)
    return re.sub(r"&([^-]*)-", part, name)


def parse_header_block(raw):
    text = re.sub(r"\r?\n[ \t]+", " ", raw.decode("utf-8", "replace"))
    out = {}
    for line in text.split("\n"):
        name, sep, value = line.partition(":")
        name = name.strip().lower()
        if sep and name and name not in out:
            out[name] = value.strip()
    return out


def address_list(raw):
    """[(display name, bare lowercase address)] with invalid addresses dropped."""
    found = []
    try:
        pairs = utils.getaddresses([raw])
    except Exception:
        pairs = []
    for name, addr in pairs:
        if ADDRESS.fullmatch(addr):
            found.append((decode_words(name), addr.lower()))
    return found


def display_people(people):
    names = [clean(n or a, 120) for n, a in people[:3]]
    return clean(", ".join(names) + (f" +{len(people) - 3}" if len(people) > 3 else ""), 300)


def timestamp(header, internal=None):
    for value in (header, internal):
        if value:
            try:
                dt = utils.parsedate_to_datetime(text_of(value))
                return int((dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)).timestamp())
            except Exception:
                continue
    return 0


def display_time(ts, now=None):
    if not ts:
        return ""
    when, now = datetime.fromtimestamp(ts), datetime.fromtimestamp(now or time.time())
    if when.date() == now.date():
        return when.strftime("%H:%M")
    return when.strftime("%b %d" if when.year == now.year else "%Y-%m-%d")


def whole_headers(raw, limit):
    """Half an address can look like somebody else's: stop at the last whole one."""
    if len(raw) < limit:
        return raw
    raw = raw[:limit]
    return raw[:max(raw.rfind(b"\n"), raw.rfind(b","), 0)]


def message_headers(raw, internal=None, limit=MESSAGE_HEADER_BYTES):
    fields = parse_header_block(whole_headers(raw, limit))
    senders = address_list(fields.get("from", ""))
    people = address_list(fields.get("to", ""))
    ts = timestamp(fields.get("date"), internal)
    refs = re.findall(r"<[^<>\s]{1,512}>", fields.get("references") or fields.get("in-reply-to") or fields.get("message-id", ""))
    return {"thread": hashlib.sha256(refs[0].encode()).hexdigest() if refs else None,
            "subject": decode_words(fields.get("subject", "")) or "(no subject)",
            "from": senders, "to": people, "ts": ts}


def reply_details(raw):
    """Whom an answer goes to. Only an open message carries it; a list row shows names."""
    fields = parse_header_block(whole_headers(raw, MESSAGE_HEADER_BYTES))
    people = {k: [a for _, a in address_list(fields.get(k, ""))[:RECIPIENTS_MAX]] for k in ("to", "cc", "reply-to")}
    ident = MESSAGE_ID.fullmatch(fields.get("message-id", ""))
    return {"toAddresses": people["to"], "cc": ", ".join(people["cc"]), "replyTo": ", ".join(people["reply-to"][:5]),
            "messageId": ident.group() if ident else ""}


def mail_row(source, rid, version, head, kind, unread, star, **extra):
    outgoing = kind in ("sent", "drafts")
    people = head["to"] if outgoing else head["from"]
    row = {"source": source, "id": rid, "version": version, "title": head["subject"],
           "subtitle": display_people(people), "detail": "",
           "values": [people[0][1] if people else "", head["subject"], ""],
           "restricted": False, "date": display_time(head["ts"]), "time": head["ts"],
           "unread": bool(unread), "star": bool(star), "preview": "",
           "address": people[0][1] if people else "",
           "to": display_people(head["to"]), "from": display_people(head["from"])}
    if head.get("thread"):
        row["thread"] = head["thread"]
    row.update(extra)
    return row


def web_link(value):
    """Keep short HTTP(S) destinations in the text fallback, omit long tracking URLs."""
    if not value or len(value) > 80 or clean(value) != value or re.search(r'[\s\\<>"\x00-\x1f]', value):
        return None
    try:
        url = urllib.parse.urlsplit(value)
        if url.scheme in ("http", "https") and url.hostname and url.username is None:
            if url.port is None or url.port > 0:
                return value
    except ValueError:
        pass
    return None


def content_id(value):
    """Normalized Content-ID, without the MIME delimiters."""
    cid = text_of(value).strip()
    if cid.startswith("<") and cid.endswith(">"):
        cid = cid[1:-1]
    return cid if re.fullmatch(r"[\x21-\x7e]{1,255}", cid) and "<" not in cid and ">" not in cid else None


class MailHTML(html.parser.HTMLParser):
    """Extract fallback text and CID references. Not an HTML sanitizer."""
    SKIP = {"script", "style", "head", "title", "template", "noscript", "svg", "iframe",
            "object", "audio", "video", "button", "select", "textarea", "canvas"}
    VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link",
            "meta", "param", "source", "track", "wbr"}
    LINE = {"br", "tr", "li", "div", "section", "article", "hr", "header", "footer"}
    PARAGRAPH = {"p", "table", "ul", "ol", "blockquote", "pre", "h1", "h2", "h3", "h4", "h5", "h6"}
    HIDDEN = re.compile(r"(?:^|;)(?:display:none|visibility:hidden|mso-hide:all|"
                        r"(?:opacity|font-size|max-height):0(?:px|pt|em|%)?)(?:!important)?(?:;|$)")
    CSS_IMAGE = re.compile(r"""url\(\s*["']?(cid:[^"'\s)]+)""", re.I)

    def __init__(self, remaining=TEXT_TOTAL_MAX):
        super().__init__(convert_charrefs=True)
        self.stack = []
        self.hidden = self.pre = self.truncated = self.pictures = False
        self.pending = ""
        self.parts = []
        self.alt = []
        self.references = set()
        self.remaining = remaining

    def image(self, url):
        url = (url or "").strip()
        if url[:4].lower() == "cid:":
            cid = content_id(urllib.parse.unquote(url[4:]))
            if cid:
                self.references.add(cid)
                self.pictures = True
        elif url.lower().startswith(("https://", "http://", "data:image/", "//")):
            self.pictures = True

    def boundary(self, tag):
        if tag in self.PARAGRAPH:
            self.pending = "\n\n"
        elif tag in self.LINE and self.pending != "\n\n":
            self.pending = "\n"
        elif tag in ("td", "th") and not self.pending:
            self.pending = " "

    def handle_starttag(self, tag, attrs):
        if tag == "body" and self.hidden:
            self.handle_endtag("head")  # tolerate an omitted </head>
        if self.stack and tag in ("li", "p", "tr", "td", "th") and self.stack[-1][0] == tag:
            self.handle_endtag(tag)
        if len(self.stack) >= 96:
            raise ValueError("HTML nesting limit")
        attrs = dict(attrs)
        style = attrs.get("style") or ""
        hidden = self.hidden or tag in self.SKIP or "hidden" in attrs or bool(
            self.HIDDEN.search("".join(style.lower().split())))
        if not hidden:
            self.boundary(tag)
            if tag == "img":
                self.image(attrs.get("src"))
                label = clean(attrs.get("alt") or "", 120)
                if label and label not in self.alt and len(self.alt) < 12:
                    self.alt.append(label)
            if "background" in attrs:
                self.image(attrs["background"])
            for url in self.CSS_IMAGE.findall(style):
                self.image(url)
        if tag in self.VOID:
            return
        link = web_link(attrs.get("href")) if tag == "a" and not hidden else None
        self.stack.append((tag, self.hidden, self.pre, link, len(self.parts)))
        self.hidden = hidden
        if tag == "pre":
            self.pre = True
        if tag == "li":
            self.handle_data("• ")

    def handle_endtag(self, tag):
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i][0] == tag:
                _, hidden, pre, link, start = self.stack[i]
                if not self.hidden:
                    self.boundary(tag)
                    if link and len(self.parts) > start and "".join(self.parts[start:]).strip() != link:
                        self.append(" (" + link + ")")
                self.hidden, self.pre = hidden, pre
                del self.stack[i:]
                break

    def append(self, text):
        if len(text) > self.remaining:
            self.parts.append(text[:self.remaining])
            self.remaining = 0
            raise ValueError("HTML text limit")
        self.parts.append(text)
        self.remaining -= len(text)

    def handle_data(self, data):
        if self.hidden:
            if self.stack and self.stack[-1][0] == "style":
                for url in self.CSS_IMAGE.findall(data):
                    self.image(url)
            return
        text = clean(data, multiline=True).replace("\xa0", " ")
        if not self.pre:
            if text[:1].isspace() and not self.pending:
                self.pending = " "
            text = " ".join(text.split())
        if not text:
            return
        if self.parts:
            text = self.pending + text
        self.pending = " " if not self.pre and data[-1:].isspace() else ""
        self.append(text)

    def parse(self, markup):
        try:
            self.feed(markup)
            self.close()
        except (ValueError, AssertionError):
            self.truncated = True
        return "".join(self.parts).strip()


def html_to_text(markup):
    return MailHTML().parse(markup)


def decode_transfer(data, encoding):
    encoding = (encoding or "").lower()
    if encoding == "base64":
        data = re.sub(rb"[^A-Za-z0-9+/]", b"", data)
        if len(data) % 4 == 1:
            data = data[:-1]
        data += b"=" * (-len(data) % 4)
        try:
            return base64.b64decode(data)
        except Exception:
            return b""
    if encoding == "quoted-printable":
        return quopri.decodestring(data)
    return data


def sanitize_name(name, fallback="attachment"):
    name = clean(name or "", 400).replace("\\", "/").rsplit("/", 1)[-1].strip(" .")
    return name[:120] or fallback


# ------------------------------------------------------------ MIME structure

def params_of(items):
    out = {}
    if isinstance(items, list):
        pairs = [(text_of(items[i]).lower(), text_of(items[i + 1])) for i in range(0, len(items) - 1, 2)]
        # A long name arrives in numbered pieces, filename*0*=, filename*1*= (RFC 2231).
        pieces = {}
        for key, value in pairs:
            if part := re.fullmatch(r"([^*]+)\*([0-9]{1,3})(\*?)", key):
                pieces.setdefault(part[1], {}).setdefault(int(part[2]), (value, bool(part[3])))
        for key, found in pieces.items():
            joined, coded = [], found.get(0, ("", False))[1]
            for index in range(len(found)):
                if index not in found:
                    break
                value, encoded = found[index]
                joined.append(value if encoded or not coded else urllib.parse.quote(value))
            pairs.append((key + "*" * coded, "".join(joined)))
        for key, value in pairs:
            if key.endswith("*"):
                key = key[:-1]
                if value.count("'") >= 2:
                    charset, _, rest = value.split("'", 2)
                    try:
                        value = urllib.parse.unquote(rest, encoding=charset or "utf-8", errors="replace")
                    except LookupError:
                        value = urllib.parse.unquote(rest, errors="replace")
            out.setdefault(key, decode_words(value))
    return out


def parse_body(item, path="", depth=0, budget=None):
    """A BODYSTRUCTURE list as nested nodes: multipart groups and leaf parts."""
    budget = [200] if budget is None else budget
    budget[0] -= 1
    if depth > 8 or budget[0] < 0 or not isinstance(item, list) or not item:
        raise Lost("The message structure could not be read.")
    if isinstance(item[0], list):
        kids, i = [], 0
        while i < len(item) and isinstance(item[i], list):
            kids.append(parse_body(item[i], f"{path}.{i + 1}" if path else str(i + 1),
                                   depth + 1, budget))
            i += 1
        sub = text_of(item[i]).lower() if i < len(item) else "mixed"
        params = params_of(item[i + 1]) if sub == "related" and i + 1 < len(item) else {}
        disposition = item[i + 2] if i + 2 < len(item) else None
        return {"multi": True, "subtype": sub, "children": kids, "start": content_id(params.get("start")),
                "disp": text_of(disposition[0]).lower() if isinstance(disposition, list) and disposition else None}
    kind, sub = text_of(item[0]).lower(), text_of(item[1]).lower()
    params = params_of(item[2])
    index = 9 if kind == "text" else 11 if (kind, sub) == ("message", "rfc822") else 8
    disposition = item[index] if len(item) > index and isinstance(item[index], list) else None
    disp, dparams = None, {}
    if disposition and disposition[0] is not None:
        disp = text_of(disposition[0]).lower()
        dparams = params_of(disposition[1]) if len(disposition) > 1 else {}
    try:
        size = int(text_of(item[6]))
    except ValueError:
        size = 0
    name = dparams.get("filename") or params.get("name")
    return {"multi": False, "path": path or "1", "type": kind, "subtype": sub,
            "charset": params.get("charset"), "enc": text_of(item[5]).lower(),
            "size": size, "disp": disp, "name": name, "cid": content_id(item[3])}


def leaves(node):
    if node["multi"]:
        for child in node["children"]:
            yield from leaves(child)
    else:
        yield node


def leaf_info(node):
    ctype = f'{node["type"]}/{node["subtype"]}'
    default = "message.eml" if ctype == "message/rfc822" else "attachment"
    return {"part": node["path"], "name": sanitize_name(node["name"], default),
            "type": clean(ctype, 100), "size": node["size"]}


def collect(node, preferred="plain", related=()):
    """Pair each selectable text part with pictures from its own related branch."""
    if node.get("disp") == "attachment":
        return [], list(leaves(node))
    if not node["multi"]:
        is_text = node["type"] == "text" and node["subtype"] in ("plain", "html")
        if is_text and not node["name"]:
            return [{"node": dict(node, related=related), "fallback": []}], []
        return [], [node]
    sub = node["subtype"]
    if sub == "related" and node["children"]:
        children = node["children"]
        start = node.get("start")
        root = next((c for c in children if start and c.get("cid") == start), children[0])
        resources, attachments = [], []
        for child in children:
            if child is root:
                continue
            for leaf in leaves(child):
                if leaf["disp"] == "attachment" or not leaf["cid"]:
                    attachments.append(leaf)
                elif child is leaf and leaf["type"] == "image":
                    resources.append(leaf)
        entries, files = collect(root, preferred, tuple(resources) + related)
        return entries, files + attachments
    kids = [collect(c, preferred, related) for c in node["children"]]
    attachments = [a for _, atts in kids for a in atts]
    if sub == "alternative":
        pick = next((k for k in kids if any(e["node"]["subtype"] == preferred for e in k[0])),
                    next((k for k in kids if k[0]), None))
        if not pick:
            return [], attachments
        entries = pick[0]
        entries[0]["fallback"].extend(leaf for k in kids if k is not pick for e in k[0]
                                      for leaf in [e["node"], *e["fallback"]])
        return entries, attachments
    return [e for texts, _ in kids for e in texts][:6], attachments


def inline_images(related, references, fetch_images):
    """Select by Content-ID, but request only locally generated part numbers."""
    selected = {}
    budget = INLINE_TOTAL_MAX
    for leaf in related:
        cid, size = leaf["cid"], leaf["size"]
        if (cid in references and cid not in selected and 0 < size <= min(INLINE_PART_MAX, budget)
                and leaf["subtype"] in ("jpeg", "jpg", "png", "gif", "webp")):
            selected[cid] = leaf
            budget -= size
            if len(selected) >= MAX_INLINE_PARTS:
                break
    if not selected:
        return {}
    parts = fetch_images(selected.values())
    images = {}
    for cid, leaf in selected.items():
        data = parts.get(leaf["path"])
        if not isinstance(data, bytes) or len(data) != leaf["size"]:
            continue
        data = decode_transfer(data, leaf["enc"])
        # Do not pass HTML or SVG disguised as an image to the renderer.
        if (data.startswith((b"\x89PNG\r\n\x1a\n", b"\xff\xd8\xff", b"GIF87a", b"GIF89a"))
                or (data[:4] == b"RIFF" and data[8:12] == b"WEBP")):
            images[cid] = base64.b64encode(data).decode("ascii")
    return images


def render_message(struct, fetch_part, formatted=False, fetch_images=None):
    """Prefer the requested alternative, deriving fallback text from the same bytes."""
    texts, attachments = collect(struct, preferred="html" if formatted else "plain")
    has_html = any(leaf["subtype"] == "html" for entry in texts
                   for leaf in [entry["node"], *entry["fallback"]])
    budget = remaining = TEXT_TOTAL_MAX
    fetches = 0
    truncated = from_html = False
    pieces = []
    document = None
    for entry in texts:
        alt = []
        for leaf in [entry["node"], *entry["fallback"]]:
            if fetches >= MAX_TEXT_FETCHES or budget <= 0 or remaining <= 0:
                truncated = True
                break
            fetches += 1
            data, cut = fetch_part(leaf, min(TEXT_PART_MAX, budget))
            budget -= len(data)
            truncated |= cut
            text = decode_bytes(data, leaf["charset"])
            if leaf["subtype"] == "html":
                parser = MailHTML(remaining)
                fallback = parser.parse(text)
                remaining = parser.remaining
                truncated |= parser.truncated
                # Image-only newsletters can have a useful plain alternative.
                # Preserve the original markup even when we need that fallback.
                if formatted and document is None and (fallback or parser.pictures):
                    document = text, leaf["related"], parser.references
                if not alt:
                    alt = parser.alt
                text = fallback
                if text:
                    from_html = True
            else:
                text = clean(text, multiline=True).strip()
                truncated |= len(text) > remaining
                text = text[:remaining]
                remaining -= len(text)
            if text:
                pieces.append(text)
                break
        else:
            if alt:
                pieces.append("\n".join(alt))
                from_html = True
    detail = "\n\n".join(pieces)
    result = dict(detail=detail, preview=clean(detail, 140), truncated=truncated, html=from_html,
                  hasHTML=has_html, attachments=[leaf_info(a) for a in attachments[:100]])
    # A single layout must not cover up another inline message part (for
    # example a mailing list footer), or hide the truncation notice.
    if document and len(texts) == 1 and not truncated:
        markup, related, references = document
        result["markup"] = markup
        result["inlineImages"] = inline_images(related, references, fetch_images) if fetch_images else {}
    return result


# ------------------------------------------------------------------ plumbing

def check_config(config):
    email = str(config.get("email") or "").strip()
    protocol = config.get("protocol", "imap")
    if not ADDRESS.fullmatch(email) or protocol not in ("imap", "pop"):
        raise ValueError("Invalid mailbox account.")
    oauth, password = config.get("oauth"), config.get("password")
    if bool(callable(oauth)) == bool(callable(password)):
        raise ValueError("Provide exactly one of oauth or password.")
    cfg = {"email": email, "protocol": protocol, "oauth": oauth, "password": password,
           "username": str(config.get("username") or email),
           "timeout": float(config.get("timeout") or 30), "ctx": config.get("ssl_context")}
    for key, prefix in (("mail_", ""), ("smtp_", "smtp_")):
        host, port = str(config.get(prefix + "host") or ""), config.get(prefix + "port")
        if not HOST.fullmatch(host) or not isinstance(port, int) or not 0 < port < 65536:
            raise ValueError("Invalid server address.")
        security = config.get(prefix + "security") or DEFAULT_PORTS.get(port, "ssl")
        if security not in ("ssl", "starttls", "none"):
            raise ValueError("Invalid security setting.")
        if security == "none" and not loopback(host):
            raise ValueError("Unencrypted connections are only allowed to this computer.")
        cfg[key + "host"], cfg[key + "port"], cfg[key + "security"] = host, port, security
    return cfg


def loopback(host):
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return host == "localhost"


def tls_context(cfg):
    if cfg["ctx"]:
        return cfg["ctx"]
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    return ctx


def wrap_tls(sock, host, ctx):
    try:
        return ctx.wrap_socket(sock, server_hostname=host)
    except ssl.SSLCertVerificationError:
        sock.close()
        raise MailError(f"The identity of {host} could not be verified, so nothing was sent.")
    except (ssl.SSLError, OSError):
        sock.close()
        raise Lost(f"Could not make a secure connection to {host}.")


def open_socket(host, port, security, ctx, timeout):
    try:
        sock = socket.create_connection((host, port), timeout)
    except OSError:
        raise Lost(f"Could not connect to {host}.")
    return wrap_tls(sock, host, ctx) if security == "ssl" else sock


def xoauth2_raw(user, token):
    if not TOKEN.fullmatch(token) or CONTROL.search(user):
        raise MailError("Sign in again in Online Accounts.")
    return f"user={user}\x01auth=Bearer {token}\x01\x01"


def sasl_xoauth2(user, token):
    return base64.b64encode(xoauth2_raw(user, token).encode()).decode()


def secret(fn):
    """Call a credential callable without letting its failure text escape."""
    try:
        value = fn()
    except Exception:
        raise MailError("Sign in again in Online Accounts.")
    if not isinstance(value, str) or not value or CONTROL.search(value):
        raise MailError("Sign in again in Online Accounts.")
    return value


class TimedReader(io.RawIOBase):
    """Reads a socket until a deadline. A socket's own timeout starts again with every
    byte, so a server that trickles would hold the mailbox, and its lock, for good."""

    def __init__(self, sock, timeout):
        self.sock, self.timeout = sock, timeout
        self.allow()

    def allow(self):
        self.until = time.monotonic() + REPLY_SECONDS

    def readable(self):
        return True

    def readinto(self, buffer):
        left = self.until - time.monotonic()
        if left <= 0:
            raise TimeoutError("reply took too long")
        self.sock.settimeout(min(self.timeout, left))
        try:
            return self.sock.recv_into(buffer)
        finally:
            self.sock.settimeout(self.timeout)


def tls_info(sock):
    if not isinstance(sock, ssl.SSLSocket):
        return {"version": None, "cipher": None, "fingerprint": None}
    cert = sock.getpeercert(binary_form=True)
    return {"version": sock.version(), "cipher": (sock.cipher() or [None])[0],
            "fingerprint": hashlib.sha256(cert).hexdigest() if cert else None}


class Literal:
    def __init__(self, data):
        self.data = data


def quote(value):
    value = str(value)
    if re.fullmatch(r"[\x20-\x7e]*", value):
        return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'
    return Literal(value.encode("utf-8"))


OPEN, CLOSE = object(), object()


def lex(text, out):
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c in b" \t":
            i += 1
        elif c == 0x28:
            out.append(OPEN)
            i += 1
        elif c == 0x29:
            out.append(CLOSE)
            i += 1
        elif c == 0x22:
            j, buf = i + 1, bytearray()
            while j < n and text[j] != 0x22:
                if text[j] == 0x5C and j + 1 < n:
                    j += 1
                buf.append(text[j])
                j += 1
            if j >= n:
                raise Lost("The mail server sent an invalid response.")
            out.append(bytes(buf))
            i = j + 1
        else:
            j = i
            while j < n and text[j] not in b' \t()"':
                if text[j] == 0x5B:
                    j = text.find(b"]", j)
                    if j < 0:
                        raise Lost("The mail server sent an invalid response.")
                j += 1
            token = text[i:j].decode("latin-1")
            out.append(None if token.upper() == "NIL" else token)
            i = j


def nest(tokens):
    stack = [[]]
    for token in tokens:
        if token is OPEN:
            stack.append([])
            if len(stack) > 40:
                raise Lost("The mail server sent an invalid response.")
        elif token is CLOSE:
            if len(stack) < 2:
                raise Lost("The mail server sent an invalid response.")
            done = stack.pop()
            stack[-1].append(done)
        else:
            stack[-1].append(token)
    if len(stack) != 1:
        raise Lost("The mail server sent an invalid response.")
    return stack[0]


STATUS = re.compile(rb"(OK|NO|BAD|BYE|PREAUTH)(?: \[([^\]]*)\])?(?: (.*))?", re.S)
TAGGED = re.compile(rb"(\S+) (OK|NO|BAD)(?: \[([^\]]*)\])?(?: (.*))?", re.S)
LITERAL_END = re.compile(rb"\{(\d+)\+?\}\r?\n$")


class Result:
    def __init__(self, code, text, data):
        self.code, self.text, self.data = code, text, data


def fetch_map(tokens):
    """{'UID': '5', 'FLAGS': [...], 'HEADER': b'', '1.2': b'', ...} from one FETCH."""
    out = {}
    items = tokens[2] if len(tokens) > 2 and isinstance(tokens[2], list) else []
    for i in range(0, len(items) - 1, 2):
        key = items[i]
        if not isinstance(key, str):
            continue
        key = key.upper()
        match = re.fullmatch(r"BODY\[(.*)\](?:<\d+>)?", key, re.S)
        if match:
            key = "HEADER" if match.group(1).startswith("HEADER") else match.group(1)
        out[key] = items[i + 1]
    return out


class Imap:
    def __init__(self, cfg, ctx):
        self.cfg, self.ctx = cfg, ctx
        self.tag, self.caps, self.last = 0, set(), time.monotonic()
        self.sock = self.file = None
        self.budget = MAX_RESPONSE

    # transport
    def _reader(self):
        self.timed = TimedReader(self.sock, self.cfg["timeout"])
        return io.BufferedReader(self.timed)

    def _write(self, data):
        try:
            self.sock.sendall(data)
        except OSError:
            raise Lost("The connection to the mail server was lost.")

    def _line(self):
        try:
            line = self.file.readline(MAX_LINE + 1)
        except (OSError, ValueError):
            raise Lost("The mail server stopped responding.")
        if not line:
            raise Lost("The mail server closed the connection.")
        if len(line) > MAX_LINE or not line.endswith(b"\n"):
            raise Lost("The mail server sent an oversized response.")
        self.budget -= len(line)
        if self.budget < 0:
            raise Lost("The mail server sent an oversized response.")
        return line

    def _response(self):
        segments = []
        while True:
            line = self._line()
            match = LITERAL_END.search(line)
            if not match:
                segments.append((line.rstrip(b"\r\n"), None))
                break
            size = int(match.group(1))
            self.budget -= size
            if size > MAX_LITERAL or self.budget < 0:
                raise Lost("The mail server sent an oversized response.")
            try:
                data = self.file.read(size)
            except (OSError, ValueError):
                raise Lost("The mail server stopped responding.")
            if len(data) != size:
                raise Lost("The mail server closed the connection.")
            segments.append((line[:match.start()], data))
        head = segments[0][0]
        if head.startswith(b"+"):
            return ("cont", head[1:].strip())
        if head.startswith(b"* "):
            status = STATUS.fullmatch(head[2:]) if len(segments) == 1 else None
            if status:
                return ("status", status.group(1).decode(), text_of(status.group(2)),
                        text_of(status.group(3)))
            tokens = []
            segments[0] = (head[2:], segments[0][1])
            for text, literal in segments:
                lex(text, tokens)
                if literal is not None:
                    tokens.append(literal)
            return ("data", nest(tokens))
        match = TAGGED.fullmatch(head)
        if not match:
            raise Lost("The mail server sent an invalid response.")
        return ("tag", match.group(1).decode(), match.group(2).decode(),
                text_of(match.group(3)), text_of(match.group(4)))

    def _send(self, tag, parts):
        buf = bytearray(tag.encode() + b" ")
        for part in parts:
            if isinstance(part, str):
                buf += part.encode("ascii")
                continue
            buf += b"{%d}\r\n" % len(part.data)
            self._write(bytes(buf))
            buf.clear()
            reply = self._response()
            if reply[0] != "cont":
                raise MailError("The mail server did not accept the request.")
            buf += part.data
        self._write(bytes(buf) + b"\r\n")

    def command(self, *parts):
        self.tag += 1
        tag = f"A{self.tag:05d}"
        self.budget = MAX_RESPONSE
        self.timed.allow()
        self._send(tag, parts)
        data = []
        while True:
            reply = self._response()
            if reply[0] == "tag":
                if reply[1] != tag:
                    raise Lost("The mail server sent an unexpected response.")
                self.last = time.monotonic()
                if reply[2] == "OK":
                    self._learn(reply[3])
                    return Result(reply[3], reply[4], data)
                if reply[2] == "NO":
                    raise MailError("The mail server refused the request: "
                                    + (clean(reply[4], 120) or "no reason given") + ".")
                raise MailError("The mail server could not understand the request.")
            if reply[0] == "cont":
                raise Lost("The mail server sent an unexpected response.")
            if reply[0] == "status":
                if reply[1] == "BYE":
                    raise Lost("The mail server closed the connection.")
                self._learn(reply[2])
            data.append(reply)

    def _learn(self, code):
        if code.upper().startswith("CAPABILITY "):
            self.caps = {c.upper() for c in code.split()[1:]}

    def refresh_caps(self):
        res = self.command("CAPABILITY")
        for r in res.data:
            if r[0] == "data" and r[1] and str(r[1][0]).upper() == "CAPABILITY":
                self.caps = {str(c).upper() for c in r[1][1:]}

    # session
    def open(self):
        cfg = self.cfg
        self.sock = open_socket(cfg["mail_host"], cfg["mail_port"], cfg["mail_security"],
                                self.ctx, cfg["timeout"])
        self.sock.settimeout(cfg["timeout"])
        self.file = self._reader()
        try:
            self.budget = MAX_RESPONSE
            greeting = self._response()
            if greeting[0] != "status" or greeting[1] not in ("OK", "PREAUTH"):
                raise Lost("The mail server is not accepting connections.")
            self.greeting = clean(greeting[3], 120)
            self._learn(greeting[2])
            if not self.caps:
                self.refresh_caps()
            if cfg["mail_security"] == "starttls":
                if "STARTTLS" not in self.caps:
                    raise MailError("This mail server cannot encrypt the connection, "
                                    "so the sign-in was not sent.")
                self.command("STARTTLS")
                self.sock = wrap_tls(self.sock, cfg["mail_host"], self.ctx)
                self.sock.settimeout(cfg["timeout"])
                self.file = self._reader()
                self.caps = set()
                self.refresh_caps()
            if not self.caps & {"IMAP4REV1", "IMAP4REV2"}:
                raise MailError("This server does not speak IMAP.")
            self.login()
            self.refresh_caps()
        except BaseException:
            self.close()
            raise
        self.last = time.monotonic()

    def login(self):
        cfg = self.cfg
        if cfg["oauth"]:
            if "AUTH=XOAUTH2" not in self.caps:
                raise MailError("This server does not accept Google sign-in tokens.")
            blob = sasl_xoauth2(cfg["username"], secret(cfg["oauth"])).encode()
            self.tag += 1
            tag = f"A{self.tag:05d}"
            self.budget = MAX_RESPONSE
            self.timed.allow()
            self._write(f"{tag} AUTHENTICATE XOAUTH2\r\n".encode())
            sent, ok = 0, False
            while True:
                reply = self._response()
                if reply[0] == "cont":
                    self._write((blob if not sent else b"") + b"\r\n")
                    sent += 1
                elif reply[0] == "tag":
                    ok = reply[1] == tag and reply[2] == "OK"
                    if ok:
                        self._learn(reply[3])
                    break
                elif reply[0] == "status" and reply[1] == "BYE":
                    raise Lost("The mail server closed the connection.")
        else:
            if "LOGINDISABLED" in self.caps:
                raise MailError("This server does not allow password sign-in.")
            try:
                self.command("LOGIN ", quote(cfg["username"]), " ", quote(secret(cfg["password"])))
                ok = True
            except Lost:
                raise
            except MailError as error:
                if "Sign in again" in str(error):
                    raise
                ok = False
        if not ok:
            raise MailError("The mail server rejected the sign-in. Sign in again in Online Accounts.")

    def close(self):
        sock, self.sock = self.sock, None
        try:
            if sock:
                sock.sendall(b"Z LOGOUT\r\n")
        except OSError:
            pass
        for item in (self.file, sock):
            try:
                if item:
                    item.close()
            except OSError:
                pass
        self.file = None

    # operations
    def select(self, name, readonly):
        res = self.command("EXAMINE " if readonly else "SELECT ", quote(name))
        info = {"exists": 0, "uidvalidity": 0,
                "readonly": readonly or res.code.upper() == "READ-ONLY"}
        for r in res.data:
            if r[0] == "data" and len(r[1]) == 2 and str(r[1][1]).upper() == "EXISTS":
                info["exists"] = int(r[1][0])
            elif r[0] == "status" and r[2].upper().startswith("UIDVALIDITY "):
                info["uidvalidity"] = int(r[2].split()[1])
        if not info["uidvalidity"]:
            raise MailError("This mailbox cannot be used safely because it has no stable IDs.")
        return info

    def fetch(self, spec, items, by_uid=True):
        res = self.command("UID FETCH " if by_uid else "FETCH ", spec, f" ({items})")
        out = []
        for r in res.data:
            if r[0] == "data" and len(r[1]) > 2 and str(r[1][1]).upper() == "FETCH":
                out.append((int(r[1][0]), fetch_map(r[1])))
        return out

    def search(self, query, gmail):
        if gmail:
            res = self.command("UID SEARCH X-GM-RAW ", quote(gmail_search_query(query)))
        else:
            clauses = parse_search_query(query)
            if not clauses:
                return []
            needs_utf8 = any(kind in ("from", "to", "subject", "text") and not re.fullmatch(r"[\x20-\x7e]*", val)
                             for kind, val in clauses)
            parts = ["UID SEARCH CHARSET UTF-8 " if needs_utf8 else "UID SEARCH "]
            for idx, (kind, val) in enumerate(clauses):
                if idx:
                    parts.append(" ")
                if kind == "from":
                    parts.extend(("FROM ", quote(val)))
                elif kind == "to":
                    parts.extend(("TO ", quote(val)))
                elif kind == "subject":
                    parts.extend(("SUBJECT ", quote(val)))
                elif kind == "is":
                    parts.append({"unread": "UNSEEN", "read": "SEEN", "starred": "FLAGGED"}[val])
                elif kind == "has":
                    parts.append('HEADER Content-Type "multipart/mixed"')
                elif kind == "after":
                    parts.append(f"SINCE {_imap_date(val)}")
                elif kind == "before":
                    parts.append(f"BEFORE {_imap_date(val)}")
                elif kind == "on":
                    parts.append(f"ON {_imap_date(val)}")
                else:
                    parts.extend(("TEXT ", quote(val)))
            res = self.command(*parts)
        found = []
        for r in res.data:
            if r[0] == "data" and r[1] and str(r[1][0]).upper() == "SEARCH":
                found += [int(n) for n in r[1][1:] if str(n).isdigit()]
        return found


class Pop:
    def __init__(self, cfg, ctx):
        self.cfg, self.ctx = cfg, ctx
        self.sock = self.file = None
        self.caps = set()

    def _reader(self):
        self.timed = TimedReader(self.sock, self.cfg["timeout"])
        return io.BufferedReader(self.timed)

    def _line(self, limit=4096):
        try:
            line = self.file.readline(limit + 1)
        except (OSError, ValueError):
            raise Lost("The mail server stopped responding.")
        if not line or len(line) > limit or not line.endswith(b"\n"):
            raise Lost("The mail server closed the connection.")
        return line.rstrip(b"\r\n")

    def _send(self, line):
        try:
            self.timed.allow()
            self.sock.sendall(line.encode("utf-8") + b"\r\n")
        except OSError:
            raise Lost("The connection to the mail server was lost.")

    def command(self, line, multiline=False, limit=1 << 20):
        self._send(line)
        head = self._line()
        if not head.startswith(b"+OK"):
            raise MailError("The mail server refused the request.")
        if not multiline:
            return text_of(head[3:]).strip(), []
        lines, total = [], 0
        while True:
            row = self._line(MAX_LINE)
            if row == b".":
                return text_of(head[3:]).strip(), lines
            total += len(row) + 2
            if total > limit:
                raise MailError("That message is too large to open here.")
            lines.append(row[1:] if row.startswith(b"..") else row)

    def open(self):
        cfg = self.cfg
        self.sock = open_socket(cfg["mail_host"], cfg["mail_port"], cfg["mail_security"],
                                self.ctx, cfg["timeout"])
        self.sock.settimeout(cfg["timeout"])
        self.file = self._reader()
        try:
            greeting = self._line()
            if not greeting.startswith(b"+OK"):
                raise Lost("The mail server is not accepting connections.")
            self.greeting = clean(text_of(greeting[3:]), 120)
            if cfg["mail_security"] == "starttls":
                self.caps = self._capa()
                if "STLS" not in self.caps:
                    raise MailError("This mail server cannot encrypt the connection, "
                                    "so the sign-in was not sent.")
                self.command("STLS")
                self.sock = wrap_tls(self.sock, cfg["mail_host"], self.ctx)
                self.sock.settimeout(cfg["timeout"])
                self.file = self._reader()
            self.caps = self._capa()
            self.login()
        except BaseException:
            self.close()
            raise

    def _capa(self):
        try:
            return {text_of(l).split()[0].upper() for l in self.command("CAPA", True)[1] if l.split()}
        except Lost:
            raise
        except MailError:
            return set()

    def login(self):
        cfg = self.cfg
        if cfg["oauth"]:
            blob = sasl_xoauth2(cfg["username"], secret(cfg["oauth"]))
            self._send("AUTH XOAUTH2")
            first = self._line()
            if first.startswith(b"+") and not first.startswith(b"+OK"):
                self._send(blob)
                reply = self._line()
                if reply.startswith(b"+OK"):
                    return
                if reply.startswith(b"+"):
                    self._send("")
                    self._line()
        else:
            try:
                self.command("USER " + cfg["username"])
                self.command("PASS " + secret(cfg["password"]))
                return
            except Lost:
                raise
            except MailError as error:
                if "Sign in again" in str(error):
                    raise
        raise MailError("The mail server rejected the sign-in. Sign in again in Online Accounts.")

    def close(self):
        sock, self.sock = self.sock, None
        try:
            if sock:
                sock.sendall(b"QUIT\r\n")
        except OSError:
            pass
        for item in (self.file, sock):
            try:
                if item:
                    item.close()
            except OSError:
                pass
        self.file = None

    def uidls(self):
        _, lines = self.command("UIDL", True, 8 << 20)
        out = []
        for line in lines:
            number, _, uid = text_of(line).partition(" ")
            if number.isdigit() and UIDL.fullmatch(uid):
                out.append((int(number), uid))
        return out

    def top(self, number):
        return b"\r\n".join(self.command(f"TOP {number} 0", True, 256 << 10)[1])

    def retr(self, number):
        text, _ = self.command(f"LIST {number}")
        fields = text.split()
        if len(fields) > 1 and fields[1].isdigit() and int(fields[1]) > POP_MESSAGE_MAX:
            raise MailError("That message is too large to open here.")
        return b"\r\n".join(self.command(f"RETR {number}", True, POP_MESSAGE_MAX)[1])


def email_structure(msg):
    """(structure, {path: decoded bytes}) in the same shape as parse_body."""
    registry = {}

    def walk(part, path, depth):
        if depth < 8 and part.get_content_maintype() == "multipart" and part.is_multipart():
            kids = [walk(child, f"{path}.{i}" if path else str(i), depth + 1)
                    for i, child in enumerate(part.iter_parts(), 1)]
            return {"multi": True, "subtype": part.get_content_subtype(), "children": kids,
                    "start": content_id(part.get_param("start")), "disp": part.get_content_disposition()}
        try:
            if part.get_content_type() == "message/rfc822":
                data = part.get_payload(0).as_bytes()
            else:
                data = part.get_payload(decode=True) or b""
        except Exception:
            data = b""
        name = part.get_filename()
        registry[path or "1"] = data
        return {"multi": False, "path": path or "1", "type": part.get_content_maintype(),
                "subtype": part.get_content_subtype(), "charset": part.get_content_charset(),
                "enc": "", "size": len(data), "disp": part.get_content_disposition(),
                "name": decode_words(str(name)) if name else None,
                "cid": content_id(part["content-id"])}

    return walk(msg, "", 0), registry


def imap_version(validity, uid, flags):
    return hashlib.sha256(f"{validity}:{uid}:{','.join(sorted(flags))}".encode()).hexdigest()[:16]


def pop_version(uidl, seen, star):
    return hashlib.sha256(f"{uidl}:{int(seen)}:{int(star)}".encode()).hexdigest()[:16]


def number(value, default, low, high):
    try:
        return max(low, min(high, int(value)))
    except (TypeError, ValueError, OverflowError):
        return default


def parse_id(rid):
    match = re.fullmatch(r"([0-9]{1,10}):([0-9]{1,10})", str(rid or ""))
    if not match or int(match.group(2)) < 1:
        raise MailError("That message is not available any more. Refresh the list.")
    return int(match.group(1)), int(match.group(2))


def check_people(text):
    people = [r.strip() for r in re.split(r"[,;]", text or "") if r.strip()]
    if not all(ADDRESS.fullmatch(r) for r in people):
        raise MailError("Enter valid recipient email addresses.")
    return people


def check_send(values):
    if not isinstance(values, list) or len(values) != 3 or not all(isinstance(v, str) for v in values):
        raise MailError("Enter a recipient, a subject and a message.")
    to, subject, body = values[0], values[1], values[2].replace("\r\n", "\n")
    recipients = check_people(to)
    if not 0 < len(recipients) <= 20:
        raise MailError("Enter valid recipient email addresses.")
    if len(subject) > 512 or CONTROL.search(subject) or len(body) > 32000 \
            or re.search(r"[\x00-\x08\x0b-\x1f\x7f]", body):
        raise MailError("The subject or message has unsupported characters or is too long.")
    if not body.strip():
        raise MailError("Enter a message.")
    return recipients, subject.strip(), body


def password_login(smtp, user, password):
    """smtplib only signs in with ASCII. A password may hold any letter (RFC 4616)."""
    if (user + password).isascii():
        return smtp.login(user, password)
    if "PLAIN" not in smtp.esmtp_features.get("auth", "").upper().split():
        raise MailError("This mail server does not accept a password with accented letters. Nothing was sent.")
    code, reply = smtp.docmd("AUTH", "PLAIN " + base64.b64encode(f"\0{user}\0{password}".encode()).decode())
    if code not in (235, 503):
        raise smtplib.SMTPAuthenticationError(code, reply)


def shorten(people):
    return ", ".join(people[:3]) + (f" and {len(people) - 3} more" if len(people) > 3 else "")


class Mailbox:
    def __init__(self, config, cache_dir):
        self.cfg = check_config(config)
        self.ctx = tls_context(self.cfg)
        self.cache = os.fspath(cache_dir)
        os.makedirs(self.cache, 0o700, exist_ok=True)
        os.chmod(self.cache, 0o700)
        self.lock = threading.RLock()
        self.conn = None
        self.folder_map = None
        self.known = self._account_state()

    # ------------------------------------------------------------- cache files
    def _read(self, name, default):
        try:
            with open(os.path.join(self.cache, name), encoding="utf-8") as handle:
                data = json.load(handle)
            return data if isinstance(data, type(default)) else default
        except (OSError, ValueError):
            return default

    def _write(self, name, data):
        fd, tmp = tempfile.mkstemp(dir=self.cache, prefix=".tmp-")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(data, handle)
            os.replace(tmp, os.path.join(self.cache, name))
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise

    def _account_state(self):
        cfg = self.cfg
        account = {"protocol": cfg["protocol"], "host": cfg["mail_host"].lower(),
                   "port": cfg["mail_port"], "user": cfg["username"].lower()}
        saved = self._read("identity.json", {})
        if saved.get("account") != account:
            for name in ("pop-headers.json", "pop-state.json"):
                try:
                    os.unlink(os.path.join(self.cache, name))
                except OSError:
                    pass
            saved = {"account": account, "validity": {}}
            try:
                self._write("identity.json", saved)
            except OSError:
                pass
        saved.setdefault("validity", {})
        return saved

    def _note_validity(self, folder_id, validity):
        """True when the server renumbered this folder since we last saw it."""
        old = self.known["validity"].get(folder_id)
        if old != validity:
            self.known["validity"][folder_id] = validity
            try:
                self._write("identity.json", self.known)
            except OSError:
                pass
        return old is not None and old != validity

    # -------------------------------------------------------------- connections
    @property
    def imap(self):
        return self.cfg["protocol"] == "imap"

    def _conn(self):
        conn = self.conn
        if conn and time.monotonic() - conn.last > IDLE_RECONNECT:
            self._drop()
            conn = None
        if not conn:
            conn = Imap(self.cfg, self.ctx)
            conn.open()
            self.conn = conn
        return conn

    def _drop(self):
        conn, self.conn = self.conn, None
        if conn:
            conn.close()

    def close(self):
        with self.lock:
            self._drop()

    def _run(self, fn, uncertain=None):
        """Run fn(connection); reads reconnect once, writes never replay."""
        for attempt in (0, 1):
            conn = self._conn()
            try:
                return fn(conn)
            except Lost as error:
                self._drop()
                if uncertain:
                    raise Unconfirmed(uncertain)
                if attempt:
                    raise error

    def _pop(self, fn):
        for attempt in (0, 1):
            conn = Pop(self.cfg, self.ctx)
            try:
                conn.open()
                return fn(conn)
            except Lost:
                if attempt:
                    raise
            finally:
                conn.close()

    def identity(self):
        """Who we are talking to: transport, TLS certificate hash and capabilities."""
        with self.lock:
            cfg = self.cfg
            info = {"protocol": cfg["protocol"], "host": cfg["mail_host"], "port": cfg["mail_port"],
                    "account": cfg["username"], "smtp_host": cfg["smtp_host"],
                    "smtp_port": cfg["smtp_port"]}

            def describe(conn):
                caps = sorted(conn.caps)[:80]
                return {"tls": tls_info(conn.sock), "server": conn.greeting, "capabilities": caps,
                        "gmail": "X-GM-EXT-1" in conn.caps}
            if self.imap:
                info.update(self._run(describe))
            else:
                info.update(self._pop(describe))
            return info

    # ------------------------------------------------------------------ folders
    def folders(self):
        with self.lock:
            if self.imap:
                found = self._run(self._list_folders)
            else:
                found = [{"id": "INBOX", "name": "Inbox", "kind": "inbox", "readonly": False}]
            self.folder_map = {f["id"]: f for f in found}
            return [dict(f) for f in found]

    @staticmethod
    def _list_folders(conn):
        extended = {"LIST-EXTENDED", "SPECIAL-USE"} <= conn.caps
        res = conn.command('LIST "" "*" RETURN (SPECIAL-USE)' if extended else 'LIST "" "*"')
        found = []
        for r in res.data:
            tokens = r[1] if r[0] == "data" else []
            if len(tokens) < 4 or str(tokens[0]).upper() != "LIST" or not isinstance(tokens[1], list):
                continue
            flags = {text_of(f).lower() for f in tokens[1]}
            name = text_of(tokens[3])
            if flags & {"\\noselect", "\\nonexistent"} or not name or len(name) > 255 \
                    or CONTROL.search(name):
                continue
            display = imap_utf7(name)
            display = re.sub(r"^\[(Gmail|Google Mail)\]/", "", display)
            if name.upper() == "INBOX":
                kind, display = "inbox", "Inbox"
            else:
                kind = next((SPECIAL[f] for f in flags if f in SPECIAL), None)
                if not kind and not flags & {"\\junk", "\\flagged", "\\important"}:
                    kind = NAMED.get(display.rsplit("/", 1)[-1].lower())
            found.append({"id": name, "name": clean(display, 200), "kind": kind or "folder",
                          "readonly": False})
        found.sort(key=lambda f: (KINDS.index(f["kind"]), f["name"].casefold()))
        return found

    def _folder(self, folder_id):
        if self.folder_map is None or folder_id not in self.folder_map:
            self.folders()
        folder = self.folder_map.get(folder_id) if isinstance(folder_id, str) else None
        if not folder:
            raise MailError("That mail folder no longer exists.")
        return folder

    # ------------------------------------------------------------------ request
    def request(self, folder_id, req):
        try:
            if not isinstance(req, dict):
                raise MailError("The request was not understood.")
            op = req.get("op")
            with self.lock:
                folder = self._folder(folder_id)
                source = req.get("source") if isinstance(req.get("source"), str) else folder["id"]
                if op == "list":
                    return self._list(folder, source, req)
                if op == "get":
                    return self._get(folder, source, req)
                if op == "smtpReady" and folder["kind"] == "inbox":
                    # Authenticate over the same verified connection as delivery.
                    # No envelope, recipients or message data are submitted.
                    self._smtp(None, [])
                    return {"ready": True}
                if op == "attachment":
                    return self._attachment(folder, req)
                if op == "write":
                    return self._write_op(folder, req)
            raise MailError("The request was not understood.")
        except Offline as error:
            return {"error": str(error), "offline": True}
        except Unconfirmed as error:
            return {"error": str(error), "uncertain": True}
        except MailError as error:
            return {"error": str(error)}
        except Exception:
            return {"error": "Something went wrong with this mailbox. Try again in a moment.", "uncertain": True}

    # ---------------------------------------------------------------------- list
    def _list(self, folder, source, req):
        limit = number(req.get("limit"), 100, 1, PAGE_MAX)
        offset = number(req.get("offset"), 0, 0, 10 ** 9)
        query = clean(req.get("q") or "", QUERY_MAX).strip()
        if self.imap:
            return self._run(lambda c: self._imap_list(c, folder, source, offset, limit, query))
        return self._pop(lambda c: self._pop_list(c, folder, source, offset, limit, query))

    @staticmethod
    def _summary(total, shown, offset, query, extra=""):
        if not total:
            return "No matching messages" if query else "No messages"
        word = ("match" if total == 1 else "matches") if query else ("message" if total == 1 else "messages")
        if shown and shown < total:
            return f"Showing {offset + 1}–{offset + shown} of {total} {word}{extra}"
        return f"{total} {word}{extra}"

    def _imap_row(self, source, validity, kind, item, gmail, limit=HEADER_BYTES):
        try:
            uid = int(item["UID"])
        except (KeyError, TypeError, ValueError):
            return None
        flags = {text_of(f).lower() for f in item.get("FLAGS") or [] if f}
        if "\\deleted" in flags:
            return None
        raw = item.get("HEADER") or b""
        head = message_headers(raw if isinstance(raw, bytes) else raw.encode(), item.get("INTERNALDATE"), limit)
        extra = {}
        if gmail:
            labels = [clean(imap_utf7(text_of(x)).lstrip("\\"), 80) for x in item.get("X-GM-LABELS") or [] if x]
            extra["labels"] = labels[:20]
        return mail_row(source, f"{validity}:{uid}", imap_version(validity, uid, flags), head, kind,
                        "\\seen" not in flags, "\\flagged" in flags, **extra)

    def _imap_list(self, conn, folder, source, offset, limit, query):
        gmail = "X-GM-EXT-1" in conn.caps
        sel = conn.select(folder["id"], True)
        renumbered = self._note_validity(folder["id"], sel["uidvalidity"])
        fields = ("UID FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[HEADER.FIELDS "
                  f"({HEADER_FIELDS})]<0.{HEADER_BYTES}>" + (" X-GM-LABELS" if gmail else ""))
        if query:
            found = sorted(set(conn.search(query, gmail)), reverse=True)
            total, page = len(found), found[offset:offset + limit]
            items = {m.get("UID"): m for _, m in
                     (conn.fetch(",".join(map(str, page)), fields) if page else [])}
            ordered = [items[str(u)] for u in page if str(u) in items]
            more = offset + limit < total
        else:
            total = sel["exists"]
            high = total - offset
            ordered, more = [], False
            if high >= 1:
                low = max(1, high - limit + 1)
                fetched = conn.fetch(f"{low}:{high}", fields, by_uid=False)
                ordered = [m for _, m in sorted(fetched, key=lambda x: -x[0])]
                more = low > 1
        rows = [r for r in (self._imap_row(source, sel["uidvalidity"], folder["kind"], m, gmail)
                            for m in ordered) if r]
        note = "; this folder was renumbered by the server" if renumbered else ""
        return {"rows": rows, "more": more, "total": total,
                "status": self._summary(total, len(ordered), offset, query, note)}

    # ----------------------------------------------------------------------- get
    def _get(self, folder, source, req):
        formatted = req.get("format") == "html"
        if self.imap:
            return self._run(lambda c: self._imap_get(c, folder, source, req.get("id"), formatted))
        return self._pop(lambda c: self._pop_get(c, folder, source, req.get("id"), formatted))

    def _imap_item(self, conn, folder, rid, items):
        validity, uid = parse_id(rid)
        sel = conn.select(folder["id"], True)
        self._note_validity(folder["id"], sel["uidvalidity"])
        if sel["uidvalidity"] != validity:
            raise MailError("This folder was reset on the server. Refresh the list.")
        for _, item in conn.fetch(str(uid), items):
            if item.get("UID") == str(uid):
                return validity, uid, item
        raise MailError("That message no longer exists on the server.")

    def _imap_get(self, conn, folder, source, rid, formatted):
        gmail = "X-GM-EXT-1" in conn.caps
        validity, uid, item = self._imap_item(
            conn, folder, rid, "UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE BODY.PEEK[HEADER.FIELDS "
            f"({MESSAGE_FIELDS})]<0.{MESSAGE_HEADER_BYTES}>" + (" X-GM-LABELS" if gmail else ""))
        row = self._imap_row(source, validity, folder["kind"], item, gmail, MESSAGE_HEADER_BYTES)
        if not row:
            raise MailError("That message no longer exists on the server.")
        row.update(reply_details(item.get("HEADER") if isinstance(item.get("HEADER"), bytes) else b""))
        struct = parse_body(item.get("BODYSTRUCTURE"))

        def part(leaf, limit):
            size = leaf["size"]
            want = min(size, limit)
            if want <= 0:
                return b"", False
            data = b""
            for _, m in conn.fetch(str(uid), f"BODY.PEEK[{leaf['path']}]<0.{want}>"):
                if m.get("UID") == str(uid) and isinstance(m.get(leaf["path"]), bytes):
                    data = m[leaf["path"]]
            return decode_transfer(data[:want], leaf["enc"]), size > want or len(data) > want

        def images(selected):
            items = " ".join(f"BODY.PEEK[{leaf['path']}]<0.{leaf['size']}>" for leaf in selected)
            parts = {}
            try:
                for _, result in conn.fetch(str(uid), items):
                    if result.get("UID") == str(uid):
                        parts.update(result)
            except Lost:
                self._drop()  # the message itself is already complete
            except MailError:
                pass
            return parts

        return {"row": {**row, **render_message(struct, part, formatted, images)}}

    # ---------------------------------------------------------------- attachment
    def _attachment(self, folder, req):
        part = str(req.get("part") or "")
        if not PART.fullmatch(part):
            raise MailError("That attachment is not available.")
        if self.imap:
            return self._run(lambda c: self._imap_attachment(c, folder, req.get("id"), part))
        return self._pop(lambda c: self._pop_attachment(c, req.get("id"), part))

    @staticmethod
    def _reply_attachment(leaf, data):
        if len(data) > ATTACHMENT_MAX:
            raise MailError("That attachment is larger than 25 MB.")
        info = leaf_info(leaf)
        return {"data": base64.b64encode(data).decode("ascii"), "name": info["name"],
                "type": info["type"], "size": len(data)}

    def _imap_attachment(self, conn, folder, rid, part):
        _, uid, item = self._imap_item(conn, folder, rid, "UID BODYSTRUCTURE")
        leaf = next((x for x in leaves(parse_body(item.get("BODYSTRUCTURE"))) if x["path"] == part), None)
        if not leaf:
            raise MailError("That attachment is not available.")
        if leaf["size"] > ATTACHMENT_MAX * 4 // 3 + 4096:
            raise MailError("That attachment is larger than 25 MB.")
        chunks, offset = [], 0
        while offset < leaf["size"]:
            want = min(CHUNK, leaf["size"] - offset)
            data = b""
            for _, m in conn.fetch(str(uid), f"BODY.PEEK[{part}]<{offset}.{want}>"):
                if isinstance(m.get(part), bytes):
                    data = m[part]
            if not data:
                break
            chunks.append(data)
            offset += len(data)
        return self._reply_attachment(leaf, decode_transfer(b"".join(chunks), leaf["enc"]))

    # --------------------------------------------------------------------- write
    def _write_op(self, folder, req):
        action = req.get("action")
        if action == "send":
            return self._send(folder, req)
        if action not in ("read", "unread", "star", "unstar"):
            raise MailError("That change is not supported.")
        if not isinstance(req.get("version"), str) or not req.get("id"):
            raise MailError("Refresh the list and try again.")
        if self.imap:
            return self._run(lambda c: self._imap_flag(c, folder, req, action),
                             "The connection dropped before the server confirmed the change. "
                             "It was not retried; refresh to see the current state.")
        return self._pop_flag(req, action)

    FLAGS = {"read": ("\\Seen", True, "Marked as read"), "unread": ("\\Seen", False, "Marked as unread"),
             "star": ("\\Flagged", True, "Starred"), "unstar": ("\\Flagged", False, "Star removed")}

    @staticmethod
    def _flags_of(conn, uid):
        for _, m in conn.fetch(str(uid), "UID FLAGS"):
            if m.get("UID") == str(uid):
                return {text_of(f).lower() for f in m.get("FLAGS") or [] if f}
        return None

    def _imap_flag(self, conn, folder, req, action):
        validity, uid = parse_id(req["id"])
        sel = conn.select(folder["id"], False)
        self._note_validity(folder["id"], sel["uidvalidity"])
        if sel["readonly"]:
            raise MailError("The server only allows reading this folder.")
        if sel["uidvalidity"] != validity:
            raise MailError("This folder was reset on the server. Refresh the list.")
        flag, add, status = self.FLAGS[action]
        before = self._flags_of(conn, uid)
        if before is None:
            raise MailError("That message no longer exists on the server.")
        if imap_version(validity, uid, before) != req["version"]:
            raise MailError("This message changed on the server. Refresh and try again.")
        conn.command("UID STORE ", str(uid), " +FLAGS.SILENT " if add else " -FLAGS.SILENT ", f"({flag})")
        after = self._flags_of(conn, uid)
        if after is None or (flag.lower() in after) != add:
            raise Unconfirmed("The server did not confirm the change. Refresh to see the current state.")
        return {"status": status, "version": imap_version(validity, uid, after),
                "unread": "\\seen" not in after, "star": "\\flagged" in after}

    def _send(self, folder, req):
        if folder["kind"] != "inbox":
            raise MailError("Send new messages from the Inbox.")
        recipients, subject, body = check_send(req.get("values"))
        copies, blind = (check_people(req[k]) if isinstance(req.get(k), str) else [] for k in ("cc", "bcc"))
        everybody = list(dict.fromkeys(recipients + copies + blind))
        if len(everybody) > 20:
            raise MailError("Send to 20 people or fewer at a time. Nothing was sent.")
        files, answers = req.get("files", []), req.get("inReplyTo")
        cfg = self.cfg
        msg = EmailMessage(policy=policy.SMTP)
        msg["From"] = cfg["email"]
        msg["To"] = ", ".join(recipients)
        if copies:
            msg["Cc"] = ", ".join(copies)
        if blind:
            msg["Bcc"] = ", ".join(blind)      # for the copy in Sent; smtplib never transmits it
        if isinstance(answers, str) and MESSAGE_ID.fullmatch(answers):
            msg["In-Reply-To"] = msg["References"] = answers
        msg["Subject"] = subject
        msg["Date"] = utils.formatdate(localtime=True)
        msg["Message-ID"] = utils.make_msgid(domain=cfg["email"].split("@", 1)[1])
        msg.set_content(body)
        if not isinstance(files, list) or len(files) > 20:
            raise MailError("Choose up to 20 attachments. Nothing was sent.")
        remaining = 5 << 20
        for item in files:
            try:
                name, content = item["name"], item["data"]
                if not isinstance(name, str) or not name or len(name) > 120 or CONTROL.search(name):
                    raise ValueError
                data = base64.b64decode(content, validate=True)
            except (KeyError, TypeError, ValueError):
                raise MailError("Invalid attachment. Nothing was sent.") from None
            remaining -= len(data)
            if remaining < 0:
                raise MailError("Attachments exceed 5 MiB. Nothing was sent.")
            msg.add_attachment(data, maintype="application", subtype="octet-stream", filename=sanitize_name(name))
        refused = self._smtp(msg, everybody) or {}
        # The message is on its way. Nothing below may say anything else.
        reached = [r for r in everybody if r not in refused]
        reply = {"status": "Message sent to " + shorten(reached)}
        notes = []
        if refused:
            notes.append(f"The server refused {shorten(list(refused))}.")
        if self.imap and not self._keep_copy(msg):
            notes.append("A copy couldn’t be saved in Sent.")
        if notes:
            reply["note"] = " ".join(notes)
        return reply

    def _keep_copy(self, msg):
        """Put a sent message in Sent, unless the server already does so by itself."""
        def keep(conn):
            sent = next((f["id"] for f in self.folder_map.values() if f["kind"] == "sent"), None)
            if "X-GM-EXT-1" in conn.caps:
                return True
            if not sent:
                return False
            conn.select(sent, True)
            found = conn.command("UID SEARCH HEADER Message-ID ", quote(msg["Message-ID"]))
            if not any(r[0] == "data" and len(r[1]) > 1 and str(r[1][0]).upper() == "SEARCH" for r in found.data):
                conn.command("APPEND ", quote(sent), " (\\Seen) ", Literal(msg.as_bytes()))
            return True
        try:
            return self._run(keep, "The copy was not confirmed.")
        except Exception:
            return False

    def _smtp(self, msg, recipients):
        cfg, host = self.cfg, self.cfg["smtp_host"]
        nothing = " Nothing was sent."
        try:
            if cfg["smtp_security"] == "ssl":
                smtp = smtplib.SMTP_SSL(host, cfg["smtp_port"], "localhost", timeout=cfg["timeout"],
                                        context=self.ctx)
            else:
                smtp = smtplib.SMTP(host, cfg["smtp_port"], "localhost", timeout=cfg["timeout"])
        except ssl.SSLCertVerificationError:
            raise MailError(f"The identity of {host} could not be verified." + nothing)
        except (ssl.SSLError, smtplib.SMTPException):
            raise MailError(f"Could not connect to {host}." + nothing)
        except OSError:
            raise Offline(f"Could not connect to {host}." + nothing)
        sending = False
        try:
            smtp.ehlo()
            if cfg["smtp_security"] == "starttls":
                if not smtp.has_extn("starttls"):
                    raise MailError("The mail server cannot encrypt the connection." + nothing)
                smtp.starttls(context=self.ctx)
                smtp.ehlo()
            if cfg["oauth"]:
                if "xoauth2" not in smtp.esmtp_features.get("auth", "").lower():
                    raise MailError("This server does not accept Google sign-in tokens." + nothing)
                blob = xoauth2_raw(cfg["username"], secret(cfg["oauth"]))   # smtplib base64-encodes it
                smtp.auth("XOAUTH2", lambda challenge=None: blob if challenge is None else "")
            else:
                password_login(smtp, cfg["username"], secret(cfg["password"]))
            if msg is None:
                return
            sending = True
            return smtp.send_message(msg, from_addr=cfg["email"], to_addrs=recipients)
        except MailError:
            raise
        except ssl.SSLCertVerificationError:
            raise MailError(f"The identity of {host} could not be verified." + nothing)
        except smtplib.SMTPAuthenticationError:
            raise MailError("The mail server rejected the sign-in. Sign in again in Online Accounts." + nothing)
        except (smtplib.SMTPRecipientsRefused, smtplib.SMTPSenderRefused, smtplib.SMTPDataError):
            raise MailError("The mail server refused the message." + nothing)
        except Exception as error:
            if sending:
                raise Unconfirmed("The connection dropped before the server confirmed the message. "
                                "It was not retried; check Sent before sending again.")
            if not isinstance(error, (smtplib.SMTPException, OSError)):
                raise
            raise MailError(f"Could not sign in to {host}." + nothing)
        finally:
            try:
                smtp.quit()
            except (smtplib.SMTPException, OSError):
                smtp.close()

    # ----------------------------------------------------------------------- POP
    def _pop_state(self):
        state = self._read("pop-state.json", {})
        return {k: set(map(str, state.get(k) or [])) for k in ("seen", "star")}

    def _pop_row(self, source, uidl, head, state):
        seen, star = uidl in state["seen"], uidl in state["star"]
        return mail_row(source, uidl, pop_version(uidl, seen, star), head, "inbox", not seen, star)

    def _pop_list(self, conn, folder, source, offset, limit, query):
        newest = conn.uidls()[::-1]
        live = {u for _, u in newest}
        state = self._pop_state()
        pruned = {k: v & live for k, v in state.items()}
        if pruned != state and newest:
            state = pruned
            try:
                self._write("pop-state.json", {k: sorted(v) for k, v in state.items()})
            except OSError:
                pass
        cache = self._read("pop-headers.json", {})
        changed = [False]

        def head(number, uidl):
            if uidl not in cache:
                parsed = message_headers(conn.top(number))
                cache[uidl] = {"subject": parsed["subject"], "from": parsed["from"][:3],
                               "to": parsed["to"][:20], "ts": parsed["ts"]}
                changed[0] = True
            return cache[uidl]

        if query:
            clauses = parse_search_query(query)
            pool = newest[:POP_SEARCH]
            hits = [(n, u) for n, u in pool
                    if _pop_matches(head(n, u), u in state["seen"], u in state["star"], clauses)]
            note = f"; searched the newest {len(pool)} messages" if len(newest) > POP_SEARCH else ""
        else:
            hits, note = newest, ""
        page = hits[offset:offset + limit]
        rows = [self._pop_row(source, u, head(n, u), state) for n, u in page]
        if changed[0]:
            while len(cache) > POP_CACHE:
                del cache[next(iter(cache))]
            try:
                self._write("pop-headers.json", cache)
            except OSError:
                pass
        return {"rows": rows, "more": offset + limit < len(hits), "total": len(hits),
                "status": self._summary(len(hits), len(rows), offset, query, note)}

    def _pop_message(self, conn, uidl):
        if not isinstance(uidl, str) or not UIDL.fullmatch(uidl):
            raise MailError("That message is not available any more. Refresh the list.")
        number = next((n for n, u in conn.uidls() if u == uidl), None)
        if number is None:
            raise MailError("That message no longer exists on the server.")
        raw = conn.retr(number)
        return raw, message_from_bytes(raw, policy=policy.default)

    def _pop_get(self, conn, folder, source, uidl, formatted):
        raw, msg = self._pop_message(conn, uidl)
        head = message_headers(re.split(rb"\r?\n\r?\n", raw, maxsplit=1)[0])
        row = self._pop_row(source, uidl, head, self._pop_state())
        row.update(reply_details(re.split(rb"\r?\n\r?\n", raw, maxsplit=1)[0]))
        struct, registry = email_structure(msg)

        def part(leaf, limit):
            data = registry.get(leaf["path"], b"")
            return data[:limit], len(data) > limit
        return {"row": {**row, **render_message(struct, part, formatted, lambda _: registry)}}

    def _pop_attachment(self, conn, uidl, part):
        _, msg = self._pop_message(conn, uidl)
        struct, registry = email_structure(msg)
        leaf = next((x for x in leaves(struct) if x["path"] == part), None)
        if not leaf:
            raise MailError("That attachment is not available.")
        return self._reply_attachment(leaf, registry[part])

    def _pop_flag(self, req, action):
        uidl = req["id"]
        if not isinstance(uidl, str) or not UIDL.fullmatch(uidl) or uidl not in self._read("pop-headers.json", {}):
            raise MailError("Refresh the list and try again.")
        state = self._pop_state()
        if pop_version(uidl, uidl in state["seen"], uidl in state["star"]) != req["version"]:
            raise MailError("This message changed. Refresh and try again.")
        flag, add, status = self.FLAGS[action]
        key = "seen" if flag == "\\Seen" else "star"
        (state[key].add if add else state[key].discard)(uidl)
        try:
            self._write("pop-state.json", {k: sorted(v) for k, v in state.items()})
        except OSError:
            raise MailError("The change could not be saved on this computer.")
        after = self._pop_state()
        if (uidl in after[key]) != add:
            raise MailError("The change could not be saved on this computer.")
        seen, star = uidl in after["seen"], uidl in after["star"]
        return {"status": status + " (kept on this computer only; POP cannot change the server)",
                "version": pop_version(uidl, seen, star), "unread": not seen, "star": star}
