# SPDX-License-Identifier: GPL-2.0-or-later
import re
from datetime import date, datetime

FORMS = {
    "contacts": ["Given name", "Family name", "Email", "Phone"],
    "calendar": ["Title", "Start", "End", "Location"],
    "mail": ["To", "Subject", "Message"],
}
ACTIONS = {"contacts": ("create", "edit", "delete"),
           "calendar": ("create", "edit", "delete"),
           "mail": ("send", "read", "unread", "star", "unstar")}


class Conflict(Exception):
    pass


def times(values):
    first, last = values[1:3]
    if len(first) == 10:
        start, end = map(date.fromisoformat, (first, last))
        key = "date"
    else:
        start, end = (datetime.fromisoformat(v.replace("Z", "+00:00")) for v in (first, last))
        if not start.tzinfo or not end.tzinfo:
            raise ValueError("Include timezone offsets")
        key = "dateTime"
    if end <= start:
        raise ValueError("Invalid date range")
    return [{key: t.isoformat()} for t in (start, end)]


def validate(service, action, values, old, *, contact_work=False, extra_emails=None):
    if action not in ACTIONS[service] or not isinstance(values, list):
        raise ValueError()
    if action not in ("create", "send") and (not old or old.get("restricted")):
        raise Conflict()
    expected = len(FORMS[service]) if action in ("edit", "create", "send") else 0
    if contact_work and service == "contacts" and action in ("create", "edit"):
        expected += 2
    if len(values) != expected:
        raise ValueError()
    for i, v in enumerate(values):
        multiline = service == "mail" and i == 2
        if not isinstance(v, str) or len(v) > (32000 if multiline else 512):
            raise ValueError()
        if any(ord(c) < 32 and not (multiline and c in "\n\t") for c in v):
            raise ValueError()
    if extra_emails is not None:
        if (service != "contacts" or action != "edit" or not isinstance(extra_emails, list)
                or not 1 <= len(extra_emails) <= 3 or len(extra_emails) != len(old["emails"]) - 1
                or any(not isinstance(v, str) or len(v) > 512 or any(ord(c) < 32 for c in v)
                       for v in extra_emails)):
            raise ValueError()
    if not values:
        return
    if service == "calendar":
        times(values)
        if not values[0].strip():
            raise ValueError()
    elif service == "mail":
        if not re.fullmatch(r"[a-zA-Z0-9._%+'-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}", values[0]):
            raise ValueError()
        if not values[2].strip():
            raise ValueError()
    elif not any(v.strip() for v in values[:5] + (extra_emails or [])):  # A job title alone cannot identify a contact.
        raise ValueError()
    if action == "edit" and values == old["values"] and (extra_emails is None or extra_emails == old["emails"][1:]):
        raise ValueError()
