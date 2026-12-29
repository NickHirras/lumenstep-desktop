#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic stand-in for the account library socket, used only by tests.

Speaks the account service JSON-lines protocol for the mail
service with fictional accounts and messages. Nothing here touches real data.
Usage: fake-library.py SOCKET_PATH [LOG_PATH]
"""
from datetime import date, datetime
import base64
import json
import os
import re
import socketserver
import sys
import threading
import time

SOCK = sys.argv[1]
LOG = sys.argv[2] if len(sys.argv) > 2 else None
LOCK = threading.Lock()

def lake_picture():
    """Small original landscape for the embedded-picture fixture."""
    import math
    import struct
    import zlib

    def chunk(tag, data):
        return (struct.pack(">I", len(data)) + tag + data +
                struct.pack(">I", zlib.crc32(tag + data)))

    pixels = bytearray()
    for y in range(200):
        pixels.append(0)
        for x in range(640):
            rgb = (250, 160 + y // 2, 138 + y // 4)
            if (x - 440)**2 + (y - 86)**2 < 46**2:
                rgb = (255, 247, 192)
            if y > 84 + math.sin(x/61)*29 + math.sin(x/23)*12:
                rgb = (162, 112, 140)
            if y > 98 + math.sin(x/43 - 2)*24 + math.sin(x/27)*8:
                rgb = (65, 82, 122)
            if y > 134:
                rgb = (109 + y//3, 171, 176)
                if y % 4 == 0 and abs(x-440+12*math.cos(y)) < y//4:
                    rgb = (255, 215, 160)
            if y > 92 + x/3 + 10*math.cos(x/10) or y > 130 + (640-x)/2 + 6*math.sin(x/12):
                rgb = (24, 57, 77)
            pixels.extend(rgb)
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 640, 200, 8, 2, 0, 0, 0)) +
           chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))
    return base64.b64encode(png).decode()


LAKE = lake_picture()
# Either crashes GNUstep when it is given to NSImage: a GIF with no colors, and a TIFF for more than 4 GB.
DAMAGED = {"gif": base64.b64encode(b"GIF89a\2\0\2\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\x84Q\0;").decode(),
           "tiff": base64.b64encode(b"II+\0\x08\0\0\0" + b"\xff" * 64).decode()}
EXHIBITION = """<!DOCTYPE html>
<html><body style="margin:0;background:#fcf6ed;color:#18394d">
<table width="100%" cellspacing="0" cellpadding="0">
<tr><td style="padding:24px 32px;font-size:13px;letter-spacing:3px"><b>NORTH SHORE</b></td>
<td align="right" style="padding:24px 32px;font-size:13px">EXHIBITION  /  04</td></tr>
<tr><td colspan="2"><img src="cid:lake" width="660" style="display:block;width:100%" alt="Afterglow"></td></tr>
<tr><td colspan="2" style="padding:20px 32px 26px">
<div style="font:40px Georgia,serif">The light on the lake</div>
<p style="line-height:1.6">Hi Alex, the gallery confirmed our dates for the North Shore exhibition.
We have the whole west room, including the wall that catches the afternoon light.</p>
<table width="100%" style="background:#e3edea;border-radius:12px" cellpadding="16">
<tr><td><b>Friday, October 16</b><br>3:00 pm</td><td><b>West room</b><br>North Shore Gallery</td></tr></table>
<p>Can you bring the first print of <i>Afterglow</i> to the studio on Friday?</p>
<p><a href="https://gallery.example.invalid/visit?campaign=sample">View exhibition details</a></p>
<p>See you there,<br>Maya</p><img src="https://gallery.example.invalid/mark.png" alt=""></td></tr></table></body></html>"""


PEOPLE = [
    ("Maya Brooks", "maya.brooks"), ("Jon Bell", "jon.bell"), ("Ella Park", "ella.park"),
    ("Theo Reed", "theo.reed"), ("Nina Young", "nina.young"), ("Sam Rivera", "sam.rivera"),
    ("June Ellis", "june.ellis"), ("Lucas Chen", "lucas.chen"), ("Ada Moore", "ada.moore"),
    ("Clara Fox", "clara.fox"),
]
SUBJECTS = [
    "Print samples are ready", "October field recordings", "Gallery keys", "Map for the walking tour",
    "Workshop registration", "Updated floor plan", "Saturday at the studio", "New proofs for the cover",
    "A palette for Afterglow", "Invoice 2026-114", "Lunch on Thursday?", "Framing supplies",
]
BODIES = [
    "The uncoated stock looks especially good with the deep blues. I left a few samples by the window.",
    "The last recording has a full minute of waves against the breakwater. It might work under the opening credits.",
    "I can pick up the keys on Friday morning. Would you like me to check the lighting while I'm there?",
    "The trail behind the old station has reopened, so we can take the shorter route after all.",
    "Twelve people have signed up for the pixel art session. I've saved two extra seats for walk-ins.",
]

ACCOUNTS = {
    "alex@example.invalid": [("inbox", "Inbox", "inbox"), ("sent", "Sent", "sent"), ("drafts", "Drafts", "drafts"),
                             ("archive", "Archive", "archive"), ("trash", "Trash", "trash"),
                             ("projects", "Projects", "folder"), ("receipts", "Receipts", "folder")],
    "studio@example.invalid": [("inbox", "Inbox", "inbox"), ("sent", "Sent", "sent"), ("shared", "Team Shared", "folder")],
}
READONLY = {"studio@example.invalid/shared"}

STATE = {"sources": [], "rows": {}, "attachments": {}, "empty": False, "counter": 1000}


def source_id(account, key):
    return "mail:%s/%s" % (account, key)


def make_attachment_bytes(name):
    if name.endswith(".png"):
        return base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")
    return b"Synthetic attachment for tests.\nNo real data here.\n"


def build():
    for account, folders in ACCOUNTS.items():
        for key, name, kind in folders:
            sid = source_id(account, key)
            STATE["sources"].append({"source": sid, "name": name, "account": account, "kind": kind,
                                     "readonly": "%s/%s" % (account, key) in READONLY, "status": "Synced"})
            STATE["rows"][sid] = []
    inbox = STATE["rows"][source_id("alex@example.invalid", "inbox")]
    for i in range(130):
        name, handle = PEOPLE[i % len(PEOPLE)]
        subject = SUBJECTS[i % len(SUBJECTS)] + ("" if i < len(SUBJECTS) else " #%d" % i)
        body = BODIES[i % len(BODIES)]
        inbox.append(row(source_id("alex@example.invalid", "inbox"), "m%d" % i, subject, "%s <%s@example.invalid>" % (name, handle),
                         date_label(i), unread=i in (0, 2, 5, 8, 9, 13) or i % 17 == 0, star=i in (3, 21), body=body))
    first = inbox[0]
    first["title"] = "North Shore exhibition"
    first["subtitle"] = "Maya Brooks <maya.brooks@example.invalid>"
    first["body"] = ("Hi Alex,\n\nThe gallery confirmed our dates for the North Shore exhibition. We have the whole west room, "
                     "including the wall that catches the afternoon light.\n\nI'd like to open with the lake photographs, then hang "
                     "the pixel landscapes opposite them. Can you bring the first print of Afterglow to the studio on Friday?\n\n"
                     "On Oct 12, Alex wrote:\n> Do we know the opening date yet?\n> I can start framing next week.\n\nSee you there,\nMaya")
    first["preview"] = "Hi Alex, The gallery confirmed our dates for the North Shore exhibition."
    first["people"] = {"toAddresses": ["alex@example.invalid", "ada.moore@example.invalid"],
                       "cc": "lucas.chen@example.invalid, studio@example.invalid",
                       "replyTo": "gallery@example.invalid", "messageId": "<north-shore@example.invalid>"}
    STATE["attachments"]["m0"] = [("hanging-plan.txt", "a1"), ("lake-study.png", "a2")]
    inbox[1]["body"] = ("Line one of a long message.\n" + "A paragraph that keeps going so the reading pane has to scroll. " * 40 + "\n") * 6
    inbox[4]["title"] = "Résumé · Montréal ✓"
    sent = STATE["rows"][source_id("alex@example.invalid", "sent")]
    sent.append(row(source_id("alex@example.invalid", "sent"), "s1", "Re: Gallery keys", "Nina Young <nina.young@example.invalid>",
                    "Yesterday", unread=False, star=False, body="Friday morning works well. Thank you!"))
    studio = STATE["rows"][source_id("studio@example.invalid", "inbox")]
    for i in range(4):
        studio.append(row(source_id("studio@example.invalid", "inbox"), "t%d" % i, "Studio update %d" % (i + 1),
                          "Print Shop <shop@example.invalid>", "Oct %d" % (10 - i), unread=i == 0, star=False,
                          body="Your proofs are ready for review."))
    STATE["rows"][source_id("alex@example.invalid", "projects")].append(
        row(source_id("alex@example.invalid", "projects"), "p1", "Cover revisions", "Lucas Chen <lucas.chen@example.invalid>",
            "Oct 3", unread=False, star=False, body="Revision three is attached to the shared drive."))
    STATE["rows"][source_id("studio@example.invalid", "shared")].append(
        row(source_id("studio@example.invalid", "shared"), "r1", "Shared mailbox note", "Team <team@example.invalid>",
            "Oct 1", unread=True, star=False, body="This mailbox is read-only."))
    STATE["rows"][source_id("studio@example.invalid", "shared")][0]["restricted"] = True


def date_label(i):
    if i < 3:
        return "%d:%02d" % (10 + i, 42 - i * 7)
    if i < 6:
        return "Yesterday"
    return "Oct %d" % max(1, 15 - i // 4)


def row_timestamp(date):
    try:
        if ":" in date:
            return time.time()
        if date == "Yesterday":
            return time.time() - 86400
        parts = date.split()
        if len(parts) == 2 and parts[0] == "Oct":
            return datetime(2026, 10, int(parts[1]), 12, 0).timestamp()
    except (TypeError, ValueError):
        pass
    return 0


def scan_search_tokens(query):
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
        yield query[start:i]


def unquote_search(val):
    if not val.startswith('"'):
        return val
    inner = val[1:-1] if len(val) >= 2 and val.endswith('"') else val[1:]
    return re.sub(r"\\(.)", r"\1", inner)


def parse_ymd(text):
    m = re.fullmatch(r"(\d{4})[-/](\d{1,2})[-/](\d{1,2})", text.strip())
    if not m:
        return None
    try:
        return date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    except ValueError:
        return None


def row_matches_query(r, query):
    title = r["title"].lower()
    subtitle = r["subtitle"].lower()
    address = r.get("address", "").lower()
    to_text = " ".join(r.get("people", {}).get("toAddresses", [])).lower()
    cc_text = r.get("people", {}).get("cc", "").lower()
    all_text = " ".join((title, subtitle, address, to_text, r["body"].lower()))
    msg_date = datetime.fromtimestamp(r["time"]).date() if r.get("time") else None
    for raw in scan_search_tokens(query):
        m = re.match(r"^(from|to|subject|is|has|after|before|on):(.*)$", raw, re.I | re.S)
        if m:
            op, val = m.group(1).lower(), unquote_search(m.group(2))
            if op == "from":
                if val.lower() not in subtitle + " " + address:
                    return False
                continue
            if op == "to":
                if val.lower() not in to_text + " " + cc_text + " " + address:
                    return False
                continue
            if op == "subject":
                if val.lower() not in title:
                    return False
                continue
            if op == "is":
                low = val.lower()
                if low == "unread" and not r["unread"]:
                    return False
                if low == "read" and r["unread"]:
                    return False
                if low == "starred" and not r["star"]:
                    return False
                if low in ("unread", "read", "starred"):
                    continue
            if op == "has" and val.lower() == "attachment":
                if not STATE["attachments"].get(r["id"]):
                    return False
                continue
            if op in ("after", "before", "on"):
                d = parse_ymd(val)
                if d is not None:
                    if msg_date is None:
                        return False
                    if op == "after" and msg_date < d:
                        return False
                    if op == "before" and msg_date >= d:
                        return False
                    if op == "on" and msg_date != d:
                        return False
                    continue
        needle = unquote_search(raw).lower()
        if needle and needle not in all_text:
            return False
    return True


def row(source, ident, subject, sender, date, unread, star, body):
    address = sender[sender.rfind("<") + 1:-1] if "<" in sender else sender
    return {"source": source, "id": ident, "version": "1", "title": subject, "subtitle": sender, "detail": "",
            "values": [], "restricted": False, "date": date, "time": row_timestamp(date),
            "unread": unread, "star": star, "preview": body[:120], "address": address, "body": body}


def public(r, full):
    out = {k: v for k, v in r.items() if k not in ("body", "people")}
    if full:
        out.update(r.get("people", {}))
        out["detail"] = r["body"]
        out["attachments"] = [{"name": n, "size": len(make_attachment_bytes(n)), "id": a}
                              for n, a in STATE["attachments"].get(r["id"], [])]
    return out


def log(entry):
    if LOG:
        with open(LOG, "a") as handle:
            handle.write(json.dumps(entry) + "\n")


def handle(req):
    op = req.get("op")
    if op == "test-smtp":
        STATE["ready"] = req["ready"]
        return {}
    if op == "sources":
        return {"sources": [] if STATE["empty"] else STATE["sources"]}
    if op == "test-delay-attachment":
        STATE["delayAttachment"] = True
        return {"status": "ok"}
    if op == "test-delay-next":
        STATE["delay"] = True
        return {"status": "ok"}
    if op == "test-empty":
        STATE["empty"] = bool(req.get("value", True))
        return {"status": "ok"}
    if op == "test-add":
        sid = req["source"]
        STATE["counter"] += 1
        new = row(sid, "n%d" % STATE["counter"], req.get("title", "A brand new message"), "Ada Moore <ada.moore@example.invalid>",
                  "Just now", True, False, "Fresh arrival for the refresh test.")
        new["thread"] = req.get("thread")
        STATE["rows"][sid].insert(0, new)
        return {"status": "ok"}
    source = req.get("source")
    if source not in STATE["rows"]:
        return {"error": "That mailbox is no longer available."}
    rows = STATE["rows"][source]
    if op == "list":
        offset, limit = int(req.get("offset", 0)), min(200, int(req.get("limit", 100)))
        query = (req.get("q") or "").strip()
        if query:
            rows = [r for r in rows if row_matches_query(r, query)]
        page = rows[offset:offset + limit]
        return {"rows": [public(r, False) for r in page], "more": offset + limit < len(rows),
                "status": "Synced · 2 min ago", "total": len(rows)}
    if op == "get":
        if STATE.pop("delay", False):
            time.sleep(1.8)
        for r in rows:
            if r["id"] == req.get("id"):
                result = public(r, True)
                if r["id"] == "m0":
                    result["hasHTML"] = True
                    if req.get("format") == "html":
                        result["markup"] = EXHIBITION
                        result["inlineImages"] = {"lake": LAKE}
                elif r["id"] == "m3" and req.get("format") == "html":
                    result.update(hasHTML=True, inlineImages=dict(DAMAGED, lake=LAKE), markup=(
                        '<h2>Three pictures</h2><p><img src="cid:gif" alt="Damaged chart"></p>'
                        '<p><img src="cid:tiff" alt="Damaged scan"></p><img src="cid:lake" width="600">'))
                elif r["id"] == "m2" and req.get("format") == "html":
                    result.update(hasHTML=True, markup="<html><div hidden>Malformed")
                return {"row": result}
        return {"error": "That message is no longer available."}
    if op == "attachment":
        if STATE.pop("delayAttachment", False):
            time.sleep(2)
        names = dict((a, n) for n, a in STATE["attachments"].get(req.get("id"), []))
        if req.get("part") not in names:
            return {"error": "That attachment is no longer available."}
        return {"data": base64.b64encode(make_attachment_bytes(names[req["part"]])).decode()}
    if op == "smtpReady":
        time.sleep(.9)
        return {"ready": True} if STATE.get("ready") else {"offline": True}
    if op == "write":
        action = req.get("action")
        if action == "send" and STATE.get("ready") is False:
            return {"error": "Could not connect to smtp.example.invalid. Nothing was sent.", "offline": True}
        log({"action": action, "source": source, "id": req.get("id"), "values": req.get("values"), "files": req.get("files", []),
             **{k: req[k] for k in ("cc", "bcc", "inReplyTo") if k in req}})
        if action == "send":
            values = req.get("values") or []
            if len(values) != 3:
                return {"error": "The message could not be checked."}
            if "BOUNCE" in values[1]:
                return {"error": "The mail service refused this message."}
            if "NO COPY" in values[1]:
                return {"status": "Message sent to " + values[0], "note": "A copy couldn’t be saved in Sent."}
            if "REJECT" in values[1]:
                return {"status": "rejected"}
            if req.get("composerSend") is not True:
                return {"error": "Missing composer confirmation."}
            time.sleep(2)
            account = source.split(":", 1)[1].split("/")[0]
            sent = STATE["rows"][source_id(account, "sent")]
            STATE["counter"] += 1
            sent.insert(0, row(source_id(account, "sent"), "n%d" % STATE["counter"], values[1], values[0], "Just now", False, False, values[2]))
            if values[1] == "LOSE ACK":
                return {"error": "Could not confirm delivery.", "uncertain": True}
            return {"status": "Message sent to " + values[0]}
        for r in rows:
            if r["id"] == req.get("id"):
                if r["restricted"] or STATE["sources"] and any(s["source"] == source and s["readonly"] for s in STATE["sources"]):
                    return {"status": "conflict"}
                if str(req.get("version")) != r["version"]:
                    return {"status": "conflict"}
                if action in ("read", "unread"):
                    r["unread"] = action == "unread"
                elif action in ("star", "unstar"):
                    r["star"] = action == "star"
                else:
                    return {"error": "Unsupported action."}
                r["version"] = str(int(r["version"]) + 1)
                return {"status": "Applied to Google"}
        return {"status": "conflict"}
    return {"error": "Unknown request."}


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        for line in self.rfile:
            try:
                with LOCK:
                    reply = handle(json.loads(line))
            except Exception as exc:  # noqa: BLE001 - test server reports everything
                reply = {"error": "Request failed: %s" % type(exc).__name__}
            self.wfile.write((json.dumps(reply) + "\n").encode())
            self.wfile.flush()


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True


if __name__ == "__main__":
    build()
    if os.path.exists(SOCK):
        os.unlink(SOCK)
    with Server(SOCK, Handler) as server:
        os.chmod(SOCK, 0o600)
        print("fake library ready", flush=True)
        server.serve_forever()
