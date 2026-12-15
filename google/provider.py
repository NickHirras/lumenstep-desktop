# SPDX-License-Identifier: GPL-2.0-or-later
"""Google-specific projection, validation and conditional mutations."""
import base64
import html
import re
from datetime import date, datetime, timedelta, timezone
from email.message import EmailMessage
from email.policy import SMTP
from urllib.parse import urlsplit

import httplib2
from google.auth.transport.requests import AuthorizedSession
from googleapiclient.discovery import build

from launch import plain, row

SCOPES = {s: "https://www.googleapis.com/auth/" + scope for s, scope in (
    ("mail", "gmail.modify"), ("calendar", "calendar.events"), ("contacts", "contacts"))}
FIELDS = "metadata,names,emailAddresses,phoneNumbers"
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


class Transport:
    """Use the SDK's request builder with bounded, non-redirecting HTTP."""
    def __init__(self, credentials):
        self.session = AuthorizedSession(credentials, max_refresh_attempts=0)
        self.session.trust_env = False

    def request(self, uri, method="GET", body=None, headers=None, **kwargs):
        if urlsplit(uri).netloc not in {"gmail.googleapis.com", "people.googleapis.com",
                                        "www.googleapis.com"} or not uri.startswith("https://"):
            raise ValueError("Unexpected Google endpoint")
        with self.session.request(method, uri, data=body, headers=headers, stream=True,
                                  timeout=25, allow_redirects=False) as response:
            data = bytearray()
            for chunk in response.iter_content(65536):
                data.extend(chunk)
                if len(data) > 12 * 1024 * 1024:
                    raise ValueError("Response too large")
            if 300 <= response.status_code < 400:
                raise ValueError("Unexpected redirect")
            info = httplib2.Response(dict(response.headers, status=str(response.status_code)))
            info.reason = response.reason
            return info, bytes(data)


def contact(person):
    source = next(s for s in person["metadata"]["sources"] if s["type"] == "CONTACT")
    names = person.get("names", [{}])[0]
    emails = person.get("emailAddresses", [])
    phones = person.get("phoneNumbers", [])
    values = [names.get("givenName", ""), names.get("familyName", ""),
              emails[0]["value"] if emails else "", phones[0]["value"] if phones else ""]
    title = names.get("displayName") or values[2] or values[3] or "(Unnamed)"
    record = row(title, values[2] or values[3], title, *(v["value"] for v in emails + phones))
    return dict(record, id=person["resourceName"], version=source["etag"], values=values)


def event(item):
    start, end = item["start"], item["end"]
    key = "date" if "date" in start else "dateTime"
    title = item.get("summary", "")
    location = item.get("location", "")
    when = start[key] + " to " + end[key] + (" (end exclusive)" if key == "date" else "")
    record = row(title or "(Busy)", when, title, when, location, item.get("description"))
    return dict(record, id=item["id"], version=item["etag"],
                values=[title, start[key], end[key], location],
                restricted=bool(item.get("attendees") or item.get("locked") or
                                item.get("eventType", "default") != "default" or
                                not item.get("organizer", {}).get("self", False)))


def message(item):
    labels = item.get("labelIds", [])
    part = item["payload"]
    headers = {h["name"].lower(): h["value"] for h in part.get("headers", [])}
    subject = headers.get("subject") or "(No subject)"
    sender = headers.get("from", "")
    sent = "SENT" in labels and "INBOX" not in labels
    address = "To: " + headers.get("to", "") if sent else sender
    body = plain(part) or "[Preview only] " + html.unescape(item.get("snippet", ""))
    unread, star = "UNREAD" in labels, "STARRED" in labels
    prefix = ("★ " if star else "") + ("● " if unread else "")
    record = row(("[Sent] " if sent else "") + prefix + subject, address,
                 subject, address, headers.get("date"), "\n" + body)
    return dict(record, id=item["id"], version=str(item["historyId"]), unread=unread, star=star)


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


def validate(service, action, values, old):
    if action not in ACTIONS[service] or not isinstance(values, list):
        raise ValueError()
    if action not in ("create", "send") and (not old or old.get("restricted")):
        raise Conflict()
    expected = len(FORMS[service]) if action in ("edit", "create", "send") else 0
    if len(values) != expected:
        raise ValueError()
    for i, v in enumerate(values):
        multiline = service == "mail" and i == 2
        if not isinstance(v, str) or len(v) > (32000 if multiline else 512):
            raise ValueError()
        if any(ord(c) < 32 and not (multiline and c in "\n\t") for c in v):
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
    elif not any(v.strip() for v in values):
        raise ValueError()
    if action == "edit" and values == old["values"]:
        raise ValueError()


class Google:
    def __init__(self, transport, email, services):
        self.email = email
        self.messages = {}
        for service in services:
            api, version = {"mail": ("gmail", "v1"), "contacts": ("people", "v1"),
                            "calendar": ("calendar", "v3")}[service]
            client = build(api, version, http=transport, static_discovery=True)
            if service == "mail":
                self.mail = client.users().messages()
            elif service == "contacts":
                self.people = client.people()
            else:
                self.calendar = client.events()

    def pull(self, service):
        if service == "mail":
            fresh = {}
            for label, size in (("INBOX", 25), ("SENT", 10)):
                page = self.mail.list(userId="me", labelIds=[label], maxResults=size).execute()
                for item in page.get("messages", []):
                    key = item["id"]
                    if key in fresh:
                        continue
                    cached = self.messages.get(key)
                    if cached:
                        info = self.mail.get(userId="me", id=key, format="minimal").execute()
                        if str(info["historyId"]) == cached["version"]:
                            fresh[key] = cached
                            continue
                    fresh[key] = message(self.mail.get(userId="me", id=key, format="full").execute())
            self.messages = fresh
            return list(fresh.values())
        if service == "calendar":
            now = datetime.now(timezone.utc)
            params = dict(calendarId="primary", timeMin=now.isoformat(),
                          timeMax=(now + timedelta(days=30)).isoformat(), singleEvents=True,
                          orderBy="startTime", maxResults=250)
            method, key, convert = self.calendar.list, "items", event
        else:
            params = dict(resourceName="people/me", personFields=FIELDS, pageSize=250,
                          sources=["READ_SOURCE_TYPE_CONTACT"], sortOrder="FIRST_NAME_ASCENDING")
            method, key, convert = self.people.connections().list, "connections", contact
        rows = []
        while True:
            page = method(**params).execute()
            rows.extend(convert(item) for item in page.get(key, []) if item.get("status") != "cancelled")
            if not page.get("nextPageToken"):
                return rows
            params["pageToken"] = page["nextPageToken"]

    def push(self, service, action, values, old):
        validate(service, action, values, old)
        if service == "mail":
            if action == "send":
                mail = EmailMessage(policy=SMTP)
                mail["From"], mail["To"], mail["Subject"] = self.email, values[0], values[1]
                mail.set_content(values[2])
                raw = base64.urlsafe_b64encode(mail.as_bytes()).decode()
                return self.mail.send(userId="me", body={"raw": raw}).execute()
            key = "addLabelIds" if action in ("star", "unread") else "removeLabelIds"
            label = "STARRED" if action in ("star", "unstar") else "UNREAD"
            return self.mail.modify(userId="me", id=old["id"], body={key: [label]}).execute()
        if service == "calendar":
            if values:
                start, end = times(values)
                body = dict(summary=values[0], start=start, end=end, location=values[3])
            if action == "create":
                return self.calendar.insert(calendarId="primary", body=body).execute()
            params = dict(calendarId="primary", eventId=old["id"])
            request = (self.calendar.delete(**params) if action == "delete"
                       else self.calendar.patch(body=body, **params))
            request.headers["If-Match"] = old["version"]
            return request.execute()
        person = {}
        if old:
            person = self.people.get(resourceName=old["id"], personFields=FIELDS,
                                     sources=["READ_SOURCE_TYPE_CONTACT"]).execute()
            if contact(person)["version"] != old["version"]:
                raise Conflict()
            if action == "delete":
                return self.people.deleteContact(resourceName=old["id"]).execute()
        previous = old["values"] if old else [""] * 4
        changes = {}
        if values[:2] != previous[:2]:
            name = person.get("names", [{}])[0]
            name.update(givenName=values[0], familyName=values[1])
            changes["names"] = [name]
        for index, field in [(2, "emailAddresses"), (3, "phoneNumbers")]:
            if previous[index] != values[index]:
                entries = person.get(field, [])
                first = dict(entries[0] if entries else {}, value=values[index])
                changes[field] = ([first] if values[index] else []) + entries[1:]
        if not old:
            return self.people.createContact(body=changes).execute()
        return self.people.updateContact(resourceName=old["id"], updatePersonFields=",".join(changes),
                                         body=dict(changes, metadata=person["metadata"])).execute()
