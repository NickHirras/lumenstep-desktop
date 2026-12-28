#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic Online Accounts hub for the Calendar tests. Fixtures only.

Speaks the library.sock protocol (one JSON request and one JSON reply per line) for the
calendar service. Everything is invented; no account, token or network is involved.
`hub-control.json` in the run directory injects failures while a test is running:
  {"sources": "normal" | "error" | "empty", "fail": {"<source>": "message"}, "delay": 0.0,
   "removed": ["<calendar name>"], "gone": ["<event title>"]}
Every request is appended to hub.log so a test can check what the app sent.
"""
import json
import os
import socketserver
import subprocess
import sys
import threading
import time
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

RUN = os.environ["LUMEN_RUN"]
TZ = ZoneInfo(os.environ.get("TZ", "UTC"))
TODAY = date(2026, 12, 14)

ACCOUNTS = {
    "alice@example.test": [("work", "Work", False), ("family", "Family", True), ("holidays", "Holidays", True)],
    "bob@example.test": [("side", "Side project", False), ("flaky", "Studio", False)],
}
lock = threading.Lock()
events = {}
counter = [0]
revision = [0]
GUESTS = ["avery@example.test", "blair@example.test"]


def simulated_delivery():
    return os.environ.get("LUMEN_ONLINE_ONLY") == "delivery" and control().get("delivery") is True



def source_id(account, key):
    return f"{account}/{key}"


def at(day, hour, minute=0):
    return datetime(day.year, day.month, day.day, hour, minute, tzinfo=TZ)


def add(source, title, start, end, all_day=False, location="", notes="", restricted=False):
    counter[0] += 1
    events.setdefault(source, []).append({
        "id": f"ev{counter[0]}", "title": title, "start": start, "end": end, "allDay": all_day,
        "location": location, "notes": notes, "restricted": restricted, "version": 1})


def seed():
    day = lambda n: TODAY + timedelta(days=n)
    work = source_id("alice@example.test", "work")
    dense = [("Standup", 9, 0, 10, 0), ("Design sync", 9, 0, 9, 45), ("1:1 with Priya", 9, 15, 10, 15),
             ("Roadmap review", 9, 30, 11, 0), ("Interview: Backend", 9, 30, 10, 30),
             ("Budget check", 9, 45, 10, 45), ("Planning", 10, 0, 11, 30), ("Support triage", 10, 0, 10, 30),
             ("Workshop", 10, 30, 12, 0), ("Vendor call", 11, 0, 11, 30), ("Launch retro", 14, 0, 15, 0)]
    for title, h1, m1, h2, m2 in dense:
        add(work, title, at(day(0), h1, m1), at(day(0), h2, m2), location="Room 4" if h1 == 9 else "")
    add(work, "Board review", at(day(3), 16), at(day(3), 17), location="Boardroom",
        notes="Restricted: managed by the board secretary.", restricted=True)
    add(work, "Team offsite", day(0), day(1), all_day=True, location="North Workshop")
    add(work, "Conference", day(2), day(5), all_day=True, location="Convention Centre",
        notes="Three-day conference. Badge pickup at the front desk.")
    add(work, "Customer demo", at(day(1), 10), at(day(1), 11), location="Meet", notes="Walk through the new release.")
    add(work, "Kickoff 2027", at(date(2027, 1, 5), 11), at(date(2027, 1, 5), 12), location="Studio 02")
    for i in range(18):
        add(work, f"Ops check {i + 1}", at(day(7), 8 + i // 2, 30 * (i % 2)), at(day(7), 8 + i // 2, 30 * (i % 2) + 25))
    family = source_id("alice@example.test", "family")
    add(family, "Family dinner", at(day(0), 18, 30), at(day(0), 20), location="Nora’s")
    add(family, "Grandma visiting", day(0), day(3), all_day=True)
    add(family, "Holiday dinner", day(10), day(11), all_day=True)
    holidays = source_id("alice@example.test", "holidays")
    add(holidays, "Winter solstice", day(7), day(8), all_day=True)
    add(holidays, "Christmas Day", day(11), day(12), all_day=True)
    side = source_id("bob@example.test", "side")
    add(side, "Lunch with Sam", at(day(0), 12), at(day(0), 13), location="Juniper Café")
    add(side, "Hack night", at(day(1), 19), at(day(1), 21))
    flaky = source_id("bob@example.test", "flaky")
    add(flaky, "Design review", at(day(3), 15), at(day(3), 15, 30))


def control():
    try:
        with open(os.path.join(RUN, "hub-control.json"), encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return {}


def log(entry):
    with open(os.path.join(RUN, "hub.log"), "a", encoding="utf-8") as handle:
        handle.write(json.dumps(entry, sort_keys=True) + "\n")


def row(source, event):
    start, end = event["start"], event["end"]
    if event["allDay"]:
        first, last = start.isoformat(), end.isoformat()
        stamp = lambda d: int(datetime(d.year, d.month, d.day, tzinfo=TZ).timestamp())
        seconds = (stamp(start), stamp(end))
    else:
        first, last = start.isoformat(), end.isoformat()
        seconds = (int(start.timestamp()), int(end.timestamp()))
    result = {"source": source, "id": event["id"], "version": str(event["version"]), "title": event["title"],
            "subtitle": event["location"], "detail": event["notes"],
            "values": [event["title"], first, last, event["location"]], "restricted": event["restricted"],
            "start": seconds[0], "end": seconds[1], "allDay": event["allDay"]}

    # Match an expanded EDS occurrence. Its record is restricted and
    # its identity includes the original recurrence ID.
    if event["title"] == "Board review" and event["restricted"]:
        result["id"] += "/20261217T160000"
    if simulated_delivery() and event["id"] == "ev2":
        result.update(account="alice@example.test", fixtureGuests=GUESTS)
    return result


def sources():
    state = control().get("sources", "normal")
    if state == "error":
        return {"error": "Online Accounts could not reach the account service. Check System Settings."}
    out = []
    if state != "empty":
        for account, calendars in ACCOUNTS.items():
            for key, name, readonly in calendars:
                if name in control().get("removed", []):
                    continue
                out.append({"source": source_id(account, key), "name": name, "account": account,
                            "readonly": readonly, "status": "Up to date", "kind": "calendar"})
    return {"sources": out}


def parse_values(values):
    if not isinstance(values, list) or len(values) != 4 or not all(isinstance(v, str) for v in values):
        raise ValueError("Malformed event values.")
    title, first, last, where = values
    if not title.strip():
        raise ValueError("The event needs a title.")
    if len(first) == 10:
        start, end, all_day = date.fromisoformat(first), date.fromisoformat(last), True
    else:
        start, end, all_day = datetime.fromisoformat(first), datetime.fromisoformat(last), False
        if not start.tzinfo or not end.tzinfo:
            raise ValueError("Include timezone offsets.")
        start, end = start.astimezone(TZ), end.astimezone(TZ)
    if end <= start:
        raise ValueError("Invalid date range.")
    return title, start, end, all_day, where


def listing(request):
    source = request.get("source")
    failure = control().get("fail", {}).get(source)
    delay = float(control().get("delay", 0))
    if delay:
        time.sleep(delay)
    if failure:
        return {"error": failure}
    if source not in events and source not in [source_id(a, k) for a, cs in ACCOUNTS.items() for k, _, _ in cs]:
        return {"error": "Unknown calendar."}
    start, end = request["start"], request["end"]
    found = []
    with lock:
        for event in events.get(source, []):
            first, last = row(source, event)["start"], row(source, event)["end"]
            if first < end and (last > start or first >= start) and event["title"] not in control().get("gone", []):
                found.append(row(source, event))
    found.sort(key=lambda r: (r["start"], r["title"]))
    offset, limit = request.get("offset", 0), min(request.get("limit", 100), 2000)
    page = found[offset:offset + limit]
    return {"rows": page, "more": offset + limit < len(found), "total": len(found), "status": "Up to date"}


def write(request):
    source, action = request.get("source"), request.get("action")
    calendar = None
    for account, calendars in ACCOUNTS.items():
        for key, name, readonly in calendars:
            if source_id(account, key) == source:
                calendar = (name, readonly, account)
    if not calendar:
        return {"error": "Unknown calendar."}
    if calendar[1]:
        return {"error": f"{calendar[0]} is read only."}
    with lock:
        existing = None
        if action in ("edit", "delete", "fixtureUpdate"):
            for event in events.get(source, []):
                if event["id"] == request.get("id"):
                    existing = event
            if not existing:
                return {"error": "That event no longer exists."}
            if existing["restricted"]:
                return {"error": "This event is restricted and can’t be changed."}
            if str(existing["version"]) != str(request.get("version")):
                return {"error": "This event changed elsewhere. Reload the calendar and try again."}
        if action == "fixtureUpdate":
            if not simulated_delivery() or existing["id"] != "ev2" or request.get("account") != calendar[2]:
                return {"error": "Unsupported update."}
            retry = existing.get("attempted", False)
            if request.get("guests") != (GUESTS[1:] if retry else GUESTS) or existing.get("complete"):
                return {"error": "Unexpected recipient set."}
            existing["attempted"] = True
            if control().get("unknown"):
                return {"fixtureResults": {GUESTS[0]: "accepted"}}
            if retry:
                existing["complete"] = True
                return {"fixtureResults": {GUESTS[1]: "accepted"}}
            return {"fixtureResults": {GUESTS[0]: "accepted", GUESTS[1]: "rejected"}}
        if action == "delete":
            if os.environ.get("LUMEN_TEST_REVIEW") == "1":
                prompt = dict(heading="Delete this event?", action="Delete", account=calendar[2],
                              source=calendar[0], detail=existing["title"])
                result = subprocess.run(["/tmp/LumenReview", "-GSTheme", "/work/build/Lumen.theme",
                                         "-GSSuppressAppIcon", "YES", "-NSInterfaceStyleDefault", "NSWindows95InterfaceStyle"],
                                        input=json.dumps(prompt), text=True, stdout=subprocess.PIPE, timeout=20)
                if result.returncode or result.stdout.strip() != "approved":
                    return {"error": "Change cancelled."}
            events[source].remove(existing)
            status = "Event deleted."
        elif action in ("create", "edit"):
            try:
                title, start, end, all_day, where = parse_values(request.get("values"))
            except ValueError as problem:
                return {"error": str(problem)}
            if action == "create":
                add(source, title, start, end, all_day=all_day, location=where)
                status = f"Event created in {calendar[0]}."
            else:
                existing.update(title=title, start=start, end=end, allDay=all_day, location=where,
                                version=existing["version"] + 1)
                status = "Event updated."
        else:
            return {"error": "Unsupported action."}
    revision[0] += 1
    with open(os.path.join(RUN, "library.changed"), "w", encoding="utf-8") as handle:
        handle.write(str(revision[0]))
    if action == "edit" and simulated_delivery() and existing["id"] == "ev2":
        existing.pop("attempted", None)
        existing.pop("complete", None)
        return {"status": status, "fixtureSaved": row(source, existing)}
    return {"status": status}


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        try:
            request = json.loads(self.rfile.readline())
        except ValueError:
            return
        log(request)
        if request.get("service") != "calendar":
            reply = {"error": "Unknown service."}
        elif request.get("op") == "sources":
            reply = sources()
        elif request.get("op") == "sync":
            reply = {}
        elif request.get("op") == "list":
            reply = listing(request)
        elif request.get("op") == "write":
            reply = write(request)
        else:
            reply = {"error": "Unsupported request."}
        self.wfile.write(json.dumps(reply).encode() + b"\n")


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True


if __name__ == "__main__":
    seed()
    path = os.path.join(RUN, "library.sock")
    if os.path.exists(path):
        os.unlink(path)
    with open(os.path.join(RUN, "library.changed"), "w", encoding="utf-8") as handle:
        handle.write("0")
    server = Server(path, Handler)
    print("hub ready", flush=True)
    server.serve_forever()
