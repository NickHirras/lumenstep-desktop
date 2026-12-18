# SPDX-License-Identifier: GPL-2.0-or-later
"""Evolution clients for sources belonging to a specific GOA account."""
import hashlib
import time
from datetime import datetime, timezone
from functools import cached_property

import gi
for namespace, version in (("Goa", "1.0"), ("EDataServer", "1.2"), ("EBook", "1.2"),
                           ("EBookContacts", "1.2"), ("ECal", "2.0"), ("ICalGLib", "3.0")):
    gi.require_version(namespace, version)
from gi.repository import Goa, EDataServer as E, EBook, EBookContacts as B, ECal, ICalGLib as I, GLib

from launch import row
from model import Conflict, times, validate


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def sources(registry, account_id, extension):
    # A local or another user's default source is never a fallback.
    for source in registry.list_enabled(extension):
        parent = registry.find_extension(source, E.SOURCE_EXTENSION_GOA)
        if parent and parent.get_extension(E.SOURCE_EXTENSION_GOA).get_account_id() == account_id:
            yield source


def contact_vcard(card):
    fmt = getattr(B, "VCardFormat", None)
    return card.to_string(fmt(1)) if fmt else card.to_string()


def contact_record(card):
    p = card.props
    name = (p.full_name or p.org or p.email_1 or p.mobile_phone
            or p.home_phone or p.business_phone or "(Unnamed)")
    values = [v or "" for v in [p.given_name, p.family_name, p.email_1, p.mobile_phone]]
    result = row(name, p.email_1 or p.mobile_phone or "", name, p.email_1, p.email_2,
                 p.email_3, p.email_4, p.mobile_phone, p.home_phone, p.business_phone)
    # EDS can reorder UID and TEL parameters between list and get.
    revision = next((line for line in contact_vcard(card).splitlines()
                     if line.startswith("REV:")), "")
    etag = card.get_attribute("X-EVOLUTION-WEBDAV-ETAG")
    version = (revision, values, result, p.org, p.title)
    if etag:
        version += (etag.get_value(),)
    return dict(result, id=p.id, version=digest(repr(version)), values=values)


def date_text(t, component, kind):
    if t.is_date():
        return f"{t.get_year():04}-{t.get_month():02}-{t.get_day():02}"
    # as_timet() interprets the wall clock as UTC even for a zoned time.
    # Stored VEVENTs can carry a TZID without a resolved VTIMEZONE object.
    prop = component.get_first_property(kind)
    tzid = prop.get_parameter_as_string("TZID") if prop else None
    zone = t.get_timezone()
    if not zone and tzid:
        zone = (component.get_timezone(tzid) or I.Timezone.get_builtin_timezone(tzid)
                or I.Timezone.get_builtin_timezone_from_tzid(tzid))
    if not zone and not t.is_utc():
        # Floating events follow the local clock, including its DST rules.
        return datetime(t.get_year(), t.get_month(), t.get_day(), t.get_hour(),
                        t.get_minute(), t.get_second()).astimezone().isoformat()
    stamp = t.as_timet_with_zone(zone or I.Timezone.get_utc_timezone())
    return datetime.fromtimestamp(stamp, timezone.utc).astimezone().isoformat()


def ical_date(spec):
    if "date" in spec:
        return I.Time.new_from_string(spec["date"].replace("-", ""))
    instant = datetime.fromisoformat(spec["dateTime"])
    return I.Time.new_from_timet_with_zone(int(instant.timestamp()), False, I.Timezone.get_utc_timezone())


def event_record(component):
    title, address = component.get_summary() or "", component.get_location() or ""
    start = date_text(component.get_dtstart(), component, I.PropertyKind.DTSTART_PROPERTY)
    end = date_text(component.get_dtend(), component, I.PropertyKind.DTEND_PROPERTY)
    when = start + " to " + end + (" (end exclusive)" if len(start) == 10 else "")
    result = row(title or "(Busy)", when, title, when, address, component.get_description())
    restricted = any(component.count_properties(getattr(I.PropertyKind, key + "_PROPERTY"))
                     for key in ("RRULE", "RDATE", "RECURRENCEID", "ATTENDEE", "ORGANIZER"))
    return dict(result, id=component.get_uid(), version=digest(component.as_ical_string()),
                values=[title, start, end, address], restricted=restricted)


class AddressBook:
    def __init__(self, source):
        self.client = EBook.BookClient.connect_sync(source, 3, None)

    @cached_property
    def supports_work(self):
        try:
            # Some introspection builds include literal quotes in the constant.
            ok, names = self.client.get_backend_property_sync("supported-fields", None)
            return bool(ok and names and {"org", "title"} <= set(names.split(",")))
        except GLib.Error:
            return False

    def pull(self):
        _, cards = self.client.get_contacts_sync('(contains "x-evolution-any-field" "")', None)
        return sorted((contact_record(card) for card in cards), key=lambda r: r["title"].casefold())

    def push(self, action, values, old, *, current=None, extra_emails=None):
        flags = B.BookOperationFlags.CONFLICT_FAIL
        if old:
            _, card = self.client.get_contact_sync(old["id"], None)
            if current:
                fresh = current(card)
                if fresh is not card:
                    # EDS delete takes only a UID and would use the old ETag.
                    # Modify accepts a full vCard and checks its supplied ETag.
                    if action == "delete":
                        raise Conflict()
                    card = fresh.duplicate()
            if contact_record(card)["version"] != old["version"]:
                raise Conflict()
            if action == "delete":
                return self.client.remove_contact_sync(card, flags, None)
        else:
            card = B.Contact.new()
        p = card.props
        derived_name = old and not any(old["values"][:2]) and p.full_name in (
            p.org, p.email_1, p.mobile_phone, None, "")
        if len(values) == 6:
            if not self.supports_work:
                raise Conflict()
            if (p.org or "") != values[4]:
                p.org = values[4] or None
            if (p.title or "") != values[5]:
                p.title = values[5] or None
        if not old or old["values"][:2] != values[:2] or derived_name:
            p.full_name = " ".join(values[:2]).strip() or p.org or values[2] or values[3]
            # Setting FN can infer names from an organization or email.
            p.given_name, p.family_name = values[:2]
            p.file_as = p.full_name
        # Removing a vCard EMAIL shifts later slots. Apply changes backwards
        # and leave untouched attributes (including their labels) alone.
        if extra_emails is not None:
            for index in reversed(range(len(extra_emails))):
                if extra_emails[index] != old["emails"][index + 1]:
                    setattr(p, f"email_{index + 2}", extra_emails[index] or None)
        if not old or values[2] != old["values"][2]:
            p.email_1 = values[2] or None
        if not old or values[3] != old["values"][3]:
            p.mobile_phone = values[3] or None
        if old:
            return self.client.modify_contact_sync(card, flags, None)
        return self.client.add_contact_sync(card, flags, None)


class Calendar:
    def __init__(self, source):
        self.client = ECal.Client.connect_sync(source, ECal.ClientSourceType.EVENTS, 3, None)

    def pull(self):
        now, rows = int(time.time()), []
        def collect(component, start, end, *unused):
            record = event_record(component)
            if self.client.is_readonly():
                record["restricted"] = True
            rows.append(record)
            return True
        self.client.generate_instances_sync(now, now + 30 * 86400, None, collect, None)
        return sorted(rows, key=lambda r: r["values"][1])

    def push(self, action, values, old):
        flags = ECal.OperationFlags.CONFLICT_FAIL | ECal.OperationFlags.DISABLE_ITIP_MESSAGE
        if self.client.is_readonly():
            raise Conflict()
        if old:
            _, component = self.client.get_object_sync(old["id"], None, None)
            current = event_record(component)
            if current["restricted"] or current["version"] != old["version"]:
                raise Conflict()
            if action == "delete":
                return self.client.remove_object_sync(old["id"], None, ECal.ObjModType.ALL, flags, None)
        else:
            component = I.Component.new_vevent()
        component.set_summary(values[0])
        component.set_location(values[3])
        if not old or values[1:3] != old["values"][1:3]:
            start, end = map(ical_date, times(values))
            component.set_dtstart(start)
            component.set_dtend(end)
        if old:
            return self.client.modify_object_sync(component, ECal.ObjModType.ALL, flags, None)
        return self.client.create_object_sync(component, flags, None)
