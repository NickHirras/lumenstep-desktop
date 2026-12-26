#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fetch one read-only snapshot before starting the isolated native desktop."""
import argparse
import base64
import html
import http.client
import json
import os
import re
import stat
import subprocess
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import quote, urlencode

import sign_in

SCOPES = {name: "https://www.googleapis.com/auth/" + scope for name, scope in (
    ("mail", "gmail.readonly"), ("contacts", "contacts.readonly"),
    ("calendar", "calendar.events.readonly"))}
GMAIL = "/gmail/v1/users/me/messages"
# How long the browser sign-in may take, in seconds.
SIGN_IN_LIMIT = 180


class Failure(Exception):
    """Safe to display without disclosing response data."""


def request(host, path, *, token=None, form=None):
    # No redirects, proxy environment, response logging or configurable endpoints.
    conn = http.client.HTTPSConnection(host, timeout=20)
    try:
        if form is not None:
            conn.request("POST", path, urlencode(form),
                         {"Content-Type": "application/x-www-form-urlencoded"})
        else:
            conn.request("GET", path, headers={"Authorization": "Bearer " + token})
        response = conn.getresponse()
        if response.status != 200:
            raise Failure(f"{host} returned HTTP {response.status}. Check API access and consent.")
        data = response.read(8 * 1024 * 1024 + 1)
        if len(data) > 8 * 1024 * 1024:
            raise Failure(f"Response from {host} exceeded 8 MiB.")
        return json.loads(data)
    finally:
        conn.close()


# What the browser shows at each end of the sign-in. See sign_in.Pages.
PAGES = sign_in.Pages(
    done=("Signed in.", "Return to the LumenStep terminal."),
    declined=("Sign-in was cancelled.", "Return to the LumenStep terminal."),
    failed=("Sign-in did not finish.", "Return to the LumenStep terminal."),
    late=("This sign-in is over.", "Run the command again to start another."),
    again=("This page only opens once.", "Run the command again to start another."))


def authorize(client, services):
    scope = " ".join(SCOPES[s] for s in services)
    try:
        # The address the browser comes back to is the one the desktop's own Drive sign-in listens at.
        with sign_in.Browser(client["client_id"], scope, PAGES, prompt="select_account") as asked:
            form = dict(client_id=client["client_id"], redirect_uri=asked.redirect, code=asked.wait(SIGN_IN_LIMIT),
                        code_verifier=asked.verifier, grant_type="authorization_code")
            if client.get("client_secret"):
                form["client_secret"] = client["client_secret"]
            result = request("oauth2.googleapis.com", "/token", form=form)
            if not set(scope.split()).issubset(result.get("scope", "").split()):
                raise Failure("Some permissions were declined. Retry with fewer services.")
            token = result["access_token"]
            asked.done()
            return token
    except sign_in.NoBrowser:
        raise Failure("Could not launch the system browser.") from None
    except sign_in.Late:
        raise Failure("Sign-in timed out.") from None
    except (sign_in.Declined, sign_in.Refused):
        raise Failure("Sign-in was cancelled or denied.") from None
    except sign_in.Stopped:
        raise Failure("Sign-in was stopped.") from None


def row(title, subtitle, *lines):
    def single(value):
        return " ".join(value.split())[:512]
    return dict(title=single(title), subtitle=single(subtitle),
                detail="\n".join(line for line in lines if line)[:32768])


def plain(part):
    if part.get("filename") or part.get("mimeType") == "message/rfc822":
        return ""
    if part.get("mimeType") == "text/plain":
        data = part.get("body", {}).get("data", "")
        return base64.urlsafe_b64decode(data + "===").decode("utf-8", "replace")
    for child in part.get("parts", []):
        text = plain(child)
        if text:
            return text
    return ""


def mailbox(get):
    host = "gmail.googleapis.com"
    messages = get(host, GMAIL, labelIds="INBOX", maxResults=25)
    for item in messages.get("messages", []):
        msg = get(host, GMAIL + "/" + quote(item["id"], safe=""), format="full")
        part = msg["payload"]
        headers = {h["name"].lower(): h["value"] for h in part.get("headers", [])}
        subject = headers.get("subject") or "(No subject)"
        sender = headers.get("from", "")
        body = plain(part) or "[Preview only] " + html.unescape(msg.get("snippet", ""))
        yield row(subject, sender, subject, sender, headers.get("date"), "\n" + body)


def people(get):
    token = None
    for _ in range(10):
        page = get("people.googleapis.com", "/v1/people/me/connections",
                   personFields="names,emailAddresses,phoneNumbers", pageSize=100,
                   sortOrder="FIRST_NAME_ASCENDING", **({"pageToken": token} if token else {}))
        for person in page.get("connections", []):
            names = [n["displayName"] for n in person.get("names", []) if n.get("displayName")]
            values = [v["value"] for key in ("emailAddresses", "phoneNumbers")
                      for v in person.get(key, []) if v.get("value")]
            name = next(iter(names or values), "(Unnamed)")
            yield row(name, values[0] if values else "", name, *values)
        token = page.get("nextPageToken")
        if not token:
            break


def events(get):
    now = datetime.now(timezone.utc)
    page = get("www.googleapis.com", "/calendar/v3/calendars/primary/events",
               timeMin=now.isoformat(), timeMax=(now + timedelta(days=30)).isoformat(),
               singleEvents="true", orderBy="startTime", maxResults=250,
               fields="items(summary,start,end,location,description,status)")
    for event in page.get("items", []):
        if event.get("status") == "cancelled":
            continue
        title = event.get("summary") or "(Busy)"
        start, end = event["start"], event["end"]
        if "date" in start:
            when = f'{start["date"]} until {end["date"]} (all day, end exclusive)'
        else:
            when = start["dateTime"] + " to " + end["dateTime"]
        yield row(title, when, title, when, event.get("location"), event.get("description"))


def fetch(directory, services, token):
    def get(host, path, **params):
        return request(host, path + "?" + urlencode(params), token=token)

    for service in services:
        reader = {"contacts": people, "calendar": events, "mail": mailbox}[service]
        rows = list(reader(get))
        snapshot = dict(rows=rows, fetched=datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"))
        path = directory / (service + ".json")
        with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as output:
            json.dump(snapshot, output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("services", choices=list(SCOPES), nargs="+")
    args = parser.parse_args()
    if not os.environ.get("WAYLAND_DISPLAY"):
        raise Failure("Start from a Wayland session.")
    path = Path.home() / ".config/lumenstep/google-client.json"
    try:
        info = path.lstat()
    except FileNotFoundError:
        raise Failure("Missing ~/.config/lumenstep/google-client.json. See google/README.md.")
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise Failure("Use an owner-only regular client file (chmod 600).")
    client = json.loads(path.read_bytes())["installed"]
    if not re.fullmatch(r"[\w.-]+\.apps\.googleusercontent\.com", client["client_id"]):
        raise Failure("Expected Google Desktop app credentials.")
    services = list(dict.fromkeys(args.services))
    with tempfile.TemporaryDirectory(prefix="lumen-google-", dir="/tmp") as directory:
        fetch(Path(directory), services, authorize(client, services))
        del client
        return subprocess.call(["bash", "desktop/run", "native", "--google-snapshot", directory],
                               cwd=Path(__file__).resolve().parents[1])


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Failure as error:
        raise SystemExit(str(error)) from None
    except Exception:
        raise SystemExit("Google import failed. Check client configuration, connectivity and API responses.") from None
