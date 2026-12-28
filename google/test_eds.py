# SPDX-License-Identifier: GPL-2.0-or-later
"""Only run against a disposable container's private D-Bus and temporary HOME."""
import os
import time
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

from library_eds import Book
from eds import GLib, B, AddressBook, Calendar, E, ECal, I, Conflict


class EvolutionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        assert os.environ.get("LUMEN_DISPOSABLE_EDS") == "1" and Path.home().is_relative_to("/tmp")
        cls.registry = E.SourceRegistry.new_sync(None)

    def exercise(self, backend, values):
        self.assertEqual(backend.pull(), [])
        backend.push("create", values, None)
        record, = backend.pull()
        self.assertEqual(record["values"][0], values[0])
        backend.push("edit", ["Edited", *values[1:]], record)
        updated, = backend.pull()
        self.assertEqual(updated["values"][0], "Edited")
        with self.assertRaises(Conflict):
            backend.push("delete", [], record)
        backend.push("delete", [], updated)
        self.assertEqual(backend.pull(), [])

    def test_address_book(self):
        self.exercise(AddressBook(self.registry.ref_default_address_book()),
                      ["Ada", "Lee", "test@example.invalid", "+1234"])

    def test_calendar(self):
        now = datetime.now(timezone.utc) + timedelta(days=1)
        cal = Calendar(self.registry.ref_default_calendar())
        for fmt, delta in [("%Y-%m-%d", timedelta(days=1)), ("%Y-%m-%dT%H:%M:%SZ", timedelta(hours=1))]:
            self.exercise(cal, ["Event", now.strftime(fmt), (now + delta).strftime(fmt), "Room"])

    def test_repeated_meeting_across_daylight_saving(self):
        events = Book("calendar", self.registry.ref_default_calendar())
        client = events.backend().client
        flags = ECal.OperationFlags.DISABLE_ITIP_MESSAGE
        event = I.Component.new_from_string("""BEGIN:VEVENT
UID:lumen-weekly-dst-test
SUMMARY:Weekly studio meeting
DTSTART;TZID=America/New_York:20260301T090000
DTEND;TZID=America/New_York:20260301T100000
RRULE:FREQ=WEEKLY;COUNT=3
END:VEVENT
""")
        _, uid = client.create_object_sync(event, flags, None)
        self.addCleanup(client.remove_object_sync, uid, None, ECal.ObjModType.ALL, flags, None)
        start = datetime(2026, 3, 1, tzinfo=timezone.utc)
        query = dict(op="list", start=start.timestamp(), end=(start + timedelta(days=20)).timestamp(),
                     offset=0, limit=10)
        rows = events.request(query)["rows"]
        self.assertEqual(len(rows), 3)
        self.assertEqual(len({row["id"] for row in rows}), 3)
        self.assertTrue(all(row["restricted"] for row in rows))
        self.assertEqual([datetime.fromtimestamp(row["start"], timezone.utc).hour for row in rows], [14, 13, 13])
        self.assertEqual([row["end"] - row["start"] for row in rows], [3600] * 3)

    def test_rule_that_never_rests(self):
        # A stranger's invitation must not take the calendar away.
        events = Book("calendar", self.registry.ref_default_calendar())
        client = events.backend().client
        flags = ECal.OperationFlags.DISABLE_ITIP_MESSAGE
        rules = {"plain": "", "weekly": "RRULE:FREQ=WEEKLY;COUNT=3\n", "second": "RRULE:FREQ=SECONDLY\n",
                 "minutes": "RRULE:FREQ=DAILY;BYHOUR=1,2,3;BYMINUTE=" + ",".join(map(str, range(60))) + "\n"}
        for name, rule in rules.items():
            event = I.Component.new_from_string(
                f"BEGIN:VEVENT\nUID:rest-{name}\nSUMMARY:{name}\nDTSTART:20260601T090000Z\n"
                f"DTEND:20260601T100000Z\n{rule}END:VEVENT\n")
            _, uid = client.create_object_sync(event, flags, None)
            self.addCleanup(client.remove_object_sync, uid, None, ECal.ObjModType.ALL, flags, None)
        start = datetime(2026, 6, 1, tzinfo=timezone.utc)
        begun = time.monotonic()
        rows = events.request(dict(op="list", start=start.timestamp(), end=(start + timedelta(days=300)).timestamp(),
                                   offset=0, limit=50))["rows"]
        self.assertLess(time.monotonic() - begun, 5)
        titles = sorted(row["title"] for row in rows)
        self.assertEqual(titles, ["minutes", "plain", "second", "weekly", "weekly", "weekly"])

    def test_contact_work_details(self):
        people = Book("contacts", self.registry.ref_default_address_book())
        backend = people.backend()
        self.assertTrue(backend.supports_work)
        base = ["Lake", "Reed", "lake@example.invalid", "+1234"]
        query = dict(op="list", limit=10, offset=0, q="reed")
        people.request(dict(op="write", action="create", values=base + ["Studio", "Editor"]))
        row, = people.request(query)["rows"]
        uid = row["id"]
        self.addCleanup(backend.client.remove_contact_by_uid_sync, uid, B.BookOperationFlags.NONE, None)
        self.assertEqual((row["company"], row["job"]), ("Studio", "Editor"))
        card = backend.client.get_contact_sync(uid, None)[1]
        card.props.email_2 = "team@example.invalid"
        card.props.home_phone = "+5678"
        card.props.note = "Keep this note."
        backend.client.modify_contact_sync(card, B.BookOperationFlags.CONFLICT_FAIL, None)
        def edit(previous, values):
            people.request(dict(op="write", action="edit", id=uid, version=previous["version"], values=values))
            return people.get(uid)
        with self.assertRaises(Conflict):
            edit(row, base + ["Studio", "Manager"])
        original = people.get(uid)
        updated = edit(original, base + ["Studio", "Manager"])
        self.assertEqual(updated["job"], "Manager")
        with self.assertRaises(Conflict):
            edit(original, base + ["Other", "Manager"])
        legacy = edit(updated, ["Sam", *base[1:]])
        self.assertEqual((legacy["company"], legacy["job"]), ("Studio", "Manager"))
        cleared = edit(legacy, [*legacy["values"], "", ""])
        self.assertFalse(cleared["company"] or cleared["job"])
        self.assertIn("team@example.invalid", cleared["emails"])
        self.assertIn("+5678", cleared["phones"])
        self.assertEqual(cleared["notes"], "Keep this note.")
        def change_addresses(row, emails):
            people.request(dict(op="write", action="edit", id=uid, version=row["version"],
                                values=row["values"], extraEmails=emails))
            return people.get(uid)
        for invalid in ([], ["surprise", "another"], ["line\nbreak"], ["a" * 513], [None]):
            with self.assertRaises(ValueError):
                change_addresses(cleared, invalid)
        secondary = change_addresses(cleared, ["office@example.invalid"])
        self.assertEqual(secondary["emails"], [base[2], "office@example.invalid"])
        self.assertEqual(secondary["notes"], "Keep this note.")
        with self.assertRaises(Conflict):
            change_addresses(cleared, ["overwrite@example.invalid"])
        self.assertEqual(change_addresses(secondary, [""])["emails"], [base[2]])

    def test_contact_revision_from_another_client(self):
        source = self.registry.ref_default_address_book()
        people = Book("contacts", source)
        base = ["Sam", "River", "sam@example.invalid", ""]
        people.request(dict(op="write", action="create", values=base + ["Studio", "Editor"]))
        row, = people.people(dict(offset=0, limit=10))["rows"]
        other = AddressBook(source).client
        self.addCleanup(other.remove_contact_by_uid_sync, row["id"], B.BookOperationFlags.NONE, None)
        card = other.get_contact_sync(row["id"], None)[1]
        card.props.title = "Senior Editor"
        card.props.email_2 = "team@example.invalid"
        context = GLib.MainContext.default()
        while context.iteration(False):
            pass
        people.changed.clear()
        other.modify_contact_sync(card, B.BookOperationFlags.CONFLICT_FAIL, None)
        end = time.monotonic() + 5
        while not people.changed.is_set() and time.monotonic() < end:
            context.iteration(False)
            time.sleep(.02)
        self.assertTrue(people.changed.is_set())
        latest = people.get(row["id"])
        self.assertEqual(latest["job"], "Senior Editor")
        self.assertIn("team@example.invalid", latest["emails"])

    def test_business_without_person(self):
        people = Book("contacts", self.registry.ref_default_address_book())
        base = ["", "", "", ""]
        people.request(dict(op="write", action="create", values=base + ["North Shore Press", ""]))
        row, = people.people(dict(offset=0, limit=1))["rows"]
        self.addCleanup(people.backend().client.remove_contact_by_uid_sync,
                        row["id"], B.BookOperationFlags.NONE, None)
        self.assertEqual(row["values"], base)
        people.request(dict(op="write", action="edit", id=row["id"], version=row["version"],
                            values=base + ["South Shore Press", ""]))
        self.assertEqual(people.get(row["id"])["title"], "South Shore Press")

    def test_installed_library(self):
        people = Book("contacts", self.registry.ref_default_address_book())
        people.request(dict(op="write", action="create", values=["Zoë", "Smith", "", "+1234"]))
        request = dict(op="list", limit=10, offset=0, q="zoe")
        person, = people.request(request)["rows"]
        self.assertEqual(person["phones"], ["+1234"])
        people.request(dict(op="write", action="delete", id=person["id"], version=person["version"]))
        self.assertEqual(people.request(request)["rows"], [])

        events = Book("calendar", self.registry.ref_default_calendar())
        start = datetime(2014, 1, 3, 15, 0, tzinfo=timezone.utc)
        end = start + timedelta(hours=2)
        events.request(dict(op="write", action="create",
                            values=["Past appointment", start.isoformat(), end.isoformat(), ""]))
        query = dict(op="list", start=start.timestamp(), end=end.timestamp(), offset=0, limit=10)
        event, = events.request(query)["rows"]
        self.assertEqual(event["start"], start.timestamp())
        self.assertEqual(event["end"], end.timestamp())
        events.request(dict(op="write", action="delete", id=event["id"], version=event["version"]))
        self.assertEqual(events.request(query)["rows"], [])

if __name__ == "__main__":
    unittest.main()
