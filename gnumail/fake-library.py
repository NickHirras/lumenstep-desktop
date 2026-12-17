#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic stand-in for the account library socket, used only by tests.

Speaks the account service JSON-lines protocol for the mail
service with fictional accounts and messages. Nothing here touches real data.
Usage: fake-library.py SOCKET_PATH [LOG_PATH]
"""
import base64
import json
import os
import socketserver
import sys
import threading
import time

SOCK = sys.argv[1]
LOG = sys.argv[2] if len(sys.argv) > 2 else None
LOCK = threading.Lock()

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


def row(source, ident, subject, sender, date, unread, star, body):
    address = sender[sender.rfind("<") + 1:-1] if "<" in sender else sender
    return {"source": source, "id": ident, "version": "1", "title": subject, "subtitle": sender, "detail": "",
            "values": [], "restricted": False, "date": date, "unread": unread, "star": star,
            "preview": body[:120], "address": address, "body": body}


def public(r, full):
    out = {k: v for k, v in r.items() if k != "body"}
    if full:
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
    if op == "sources":
        return {"sources": [] if STATE["empty"] else STATE["sources"]}
    if op == "test-empty":
        STATE["empty"] = bool(req.get("value", True))
        return {"status": "ok"}
    if op == "test-add":
        sid = req["source"]
        STATE["counter"] += 1
        new = row(sid, "n%d" % STATE["counter"], req.get("title", "A brand new message"), "Ada Moore <ada.moore@example.invalid>",
                  "Just now", True, False, "Fresh arrival for the refresh test.")
        STATE["rows"][sid].insert(0, new)
        return {"status": "ok"}
    source = req.get("source")
    if source not in STATE["rows"]:
        return {"error": "That mailbox is no longer available."}
    rows = STATE["rows"][source]
    if op == "list":
        offset, limit = int(req.get("offset", 0)), min(200, int(req.get("limit", 100)))
        query = (req.get("q") or "").lower()
        if query:
            rows = [r for r in rows if query in (r["title"] + r["subtitle"] + r["body"]).lower()]
        page = rows[offset:offset + limit]
        return {"rows": [public(r, False) for r in page], "more": offset + limit < len(rows),
                "status": "Synced · 2 min ago", "total": len(rows)}
    if op == "get":
        for r in rows:
            if r["id"] == req.get("id"):
                result = public(r, True)
                if r["id"] == "m0":
                    result["hasHTML"] = True
                    if req.get("format") == "html":
                        result["formatted"] = [
                            {"text": "North Shore exhibition\n\n", "heading": 1},
                            {"text": "Hi Alex,\n\nThe gallery confirmed our dates for the "},
                            {"text": "North Shore exhibition", "bold": True},
                            {"text": ". We have the whole west room, including the wall that catches the afternoon light.\n\n"},
                            {"text": "Can you bring the first print of "},
                            {"text": "Afterglow", "italic": True},
                            {"text": " to the studio on Friday?\n\n"},
                            {"text": "Do we know the opening date yet?\nI can start framing next week.\n\n", "quote": True},
                            {"text": "See you there,\nMaya"},
                        ]
                return {"row": result}
        return {"error": "That message is no longer available."}
    if op == "attachment":
        names = dict((a, n) for n, a in STATE["attachments"].get(req.get("id"), []))
        if req.get("part") not in names:
            return {"error": "That attachment is no longer available."}
        return {"data": base64.b64encode(make_attachment_bytes(names[req["part"]])).decode()}
    if op == "write":
        action = req.get("action")
        log({"action": action, "source": source, "id": req.get("id"), "values": req.get("values")})
        if action == "send":
            values = req.get("values") or []
            if len(values) != 3:
                return {"error": "The message could not be checked."}
            if "BOUNCE" in values[1]:
                return {"error": "The mail service refused this message."}
            if "REJECT" in values[1]:
                return {"status": "rejected"}
            if "REVIEW" in values[1]:
                time.sleep(1.5)
            account = source.split(":", 1)[1].split("/")[0]
            sent = STATE["rows"][source_id(account, "sent")]
            STATE["counter"] += 1
            sent.insert(0, row(source_id(account, "sent"), "n%d" % STATE["counter"], values[1], values[0], "Just now", False, False, values[2]))
            return {"status": "Review on host"}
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
