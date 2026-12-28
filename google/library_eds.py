# SPDX-License-Identifier: GPL-2.0-or-later
"""Read a calendar interval or a page of an address book. Apply account-scoped changes."""
import random
import re
import threading
import time
import unicodedata
from datetime import datetime

from eds import AddressBook, Calendar, Conflict, contact_record, event_record, validate
from gi.repository import GObject
from google_card import GoogleCards
from profiles import Notice


# An event that repeats more often than hourly. No calendar shows one usefully, and a
# single invitation with such a rule makes millions of dates out of a year.
RELENTLESS = re.compile(r"^RRULE[^:]*:.*(FREQ=(SECONDLY|MINUTELY)|BY(SECOND|MINUTE)=[^;]*,)", re.M | re.I)


def folded(text):
    return "".join(c for c in unicodedata.normalize("NFD", text.casefold())
                   if not unicodedata.combining(c))


def contact(card):
    row = contact_record(card)
    props = card.props
    def fields(*names):
        return [str(getattr(props, name)) for name in names if getattr(props, name, None)]
    row.update(company=getattr(props, "org", "") or "", job=getattr(props, "title", "") or "",
               emails=fields("email_1", "email_2", "email_3", "email_4"),
               phones=fields("mobile_phone", "home_phone", "business_phone"),
               notes=(getattr(props, "note", "") or "")[:32768])
    return row


def page(items, req):
    offset, limit = req["offset"], req["limit"]
    return dict(rows=items[offset:offset + limit], total=len(items), more=len(items) > offset + limit)


class Book:
    def __init__(self, service, source):
        self.service = service
        self.source = source
        self.loaded = 0
        self.lock = threading.Lock()
        self.connect_lock = threading.Lock()
        self.connection = None
        self.cards = GoogleCards() if service == "contacts" else None
        self.deletes = None
        self.changed = threading.Event()
        self.sync_lock = threading.Lock()
        self.next_sync = 0
        self.failures = 0

    def backend(self):
        with self.connect_lock:
            if self.connection is None:
                self.connection = (AddressBook if self.service == "contacts" else Calendar)(self.source)
                # Connect before the first read. A provider refresh can finish
                # later, and another client can change the same EDS source.
                changed = self.changed
                def on_property(client, name, value):
                    if name == "revision":
                        changed.set()
                # BookClient.connect is a constructor, not signal hookup.
                GObject.Object.connect(self.connection.client, "backend-property-changed", on_property)
            return self.connection

    def sync_source(self):
        # Only explicit foreground activity requests provider I/O. Local reads,
        # service notifications and typing in the search field never request it.
        if not self.sync_lock.acquire(blocking=False):
            return
        try:
            if time.monotonic() < self.next_sync:
                return
            try:
                if self.deletes:
                    self.deletes.schedule()
                client = self.backend().client
                if client.check_refresh_supported() and client.is_online():
                    if not client.refresh_sync(None):
                        raise Notice("Could not refresh this source.")
            except Exception:
                self.failures = min(5, self.failures + 1)
                raise
            else:
                self.failures = 0
            finally:
                delay = min(900, 60 * 2 ** self.failures)
                self.next_sync = time.monotonic() + delay + random.uniform(0, 10)
        finally:
            self.sync_lock.release()

    def people(self, req):
        with self.lock:
            if not self.loaded or time.monotonic() - self.loaded > 90:
                client = self.backend().client
                _, cards = client.get_contacts_sync('(contains "x-evolution-any-field" "")', None)
                if self.deletes:
                    cards = self.deletes.visible(cards)
                rows = sorted((contact(self.cards.current(card)) for card in cards),
                              key=lambda row: (folded(row["title"]), row["id"]))
                self.people_index = [(item, folded(" ".join([item["detail"], item["company"],
                                                             item["job"], item["notes"]])))
                                     for item in rows]
                self.loaded = time.monotonic()
            index = self.people_index
        terms = folded(req.get("q", "")).split()
        result = page([item for item, text in index if all(term in text for term in terms)], req)
        result["bookTotal"] = len(index)
        return result

    def events(self, req):
        start, end = int(req["start"]), int(req["end"])
        if not 0 < end - start <= 370 * 86400:
            raise Notice("Choose a date range of up to one year.")
        client = self.backend().client
        readonly = client.is_readonly()
        rows = []
        def collect(component, first, last, *unused):
            record = event_record(component)
            # Repeated instances share an iCalendar UID. Their occurrence IDs
            # must stay distinct across paging, selection and overlapped views.
            if component.get_recurrenceid() and not component.get_recurrenceid().is_null_time():
                record["id"] += "/" + component.get_recurrenceid().as_ical_string()
                record["restricted"] = True
            if readonly:
                record["restricted"] = True
            start_date, end_date = record["values"][1:3]
            def instant(value):
                return int(datetime.fromisoformat(value).timestamp())
            record.update(start=instant(start_date), end=instant(end_date), allDay=len(start_date) == 10)
            if folded(req.get("q", "")) in folded(record["detail"]):
                rows.append(record)
            return True
        repeating = client.get_object_list_sync("(has-recurrences?)", None)[1]
        relentless = {event.get_uid() for event in repeating
                      if RELENTLESS.search(event.as_ical_string().replace("\r\n ", ""))}
        if not relentless:
            client.generate_instances_sync(start, end, None, collect, None)
        else:
            # Everything else is still expanded. These show their first date only.
            seen = set()
            for event in client.get_object_list_sync("#t", None)[1]:
                uid = event.get_uid()
                if uid in seen:
                    continue
                seen.add(uid)
                if uid not in relentless:
                    client.generate_instances_for_object_sync(event, start, end, None, collect)
                elif start <= event.get_dtstart().as_timet_with_zone(event.get_dtstart().get_timezone()) < end:
                    collect(event, None, None)
        return page(sorted(rows, key=lambda row: (row["start"], row["id"])), req)

    def get(self, uid):
        client = self.backend().client
        if self.service == "contacts":
            card = client.get_contact_sync(uid, None)[1]
            if self.deletes and not self.deletes.visible([card], full=False):
                raise Notice("This contact has been deleted.")
            return contact(self.cards.current(card))
        return event_record(client.get_object_sync(uid, None, None)[1])

    def request(self, req):
        if req["op"] == "list":
            return self.people(req) if self.service == "contacts" else self.events(req)
        if req["op"] == "get":
            return {"row": self.get(req["id"])}
        if req["op"] != "write":
            raise ValueError()
        action, values = req["action"], req.get("values", [])
        old = None
        if action != "create":
            old = self.get(req["id"])
            if old["version"] != req["version"]:
                raise Conflict()
        work = self.service == "contacts" and isinstance(values, list) and len(values) == 6
        if work and old:
            old = dict(old, values=old["values"] + [old["company"], old["job"]])
        extra = req.get("extraEmails")
        validate(self.service, action, values, old, contact_work=work, extra_emails=extra)
        backend = self.backend()
        if backend.client.is_readonly():
            raise Conflict()
        if old and self.cards:
            backend.push(action, values, old, current=self.cards.current, extra_emails=extra)
        else:
            backend.push(action, values, old)
        with self.lock:
            self.loaded = 0
        if self.service == "contacts":
            return {"status": {"create": "Contact created", "edit": "Changes saved",
                               "delete": "Contact deleted"}[action]}
        return {"status": "Saved on this computer. It can take a moment to reach your account."}
