# SPDX-License-Identifier: GPL-2.0-or-later
"""Only run against a disposable container's private D-Bus and temporary HOME."""
import os
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

from library_eds import Book
from eds import AddressBook, Calendar, E, ECal, I, Conflict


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
