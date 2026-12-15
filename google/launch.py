#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fetch one read-only snapshot before starting the isolated native desktop."""
import argparse
import base64
import hashlib
import html
import http.client
import json
import os
import re
import secrets
import stat
import subprocess
import tempfile
import time
import webbrowser
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, urlencode, urlsplit

SCOPES = {name: "https://www.googleapis.com/auth/" + scope for name, scope in (
    ("mail", "gmail.readonly"), ("contacts", "contacts.readonly"),
    ("calendar", "calendar.events.readonly"))}
GMAIL = "/gmail/v1/users/me/messages"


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


class Callback(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        url = urlsplit(self.path)
        params = parse_qs(url.query)
        states = params.get("state", [])
        valid = (self.headers.get("Host") == self.server.authority and
                 url.path == "/" and len(states) == 1 and
                 secrets.compare_digest(states[0].encode(), self.server.state.encode()))
        if valid:
            codes = params.get("code", [])
            self.server.result = codes[0] if len(codes) == 1 and "error" not in params else ""
        self.send_response(200 if valid else 400)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        self.wfile.write(b"Return to the LumenStep terminal." if valid else b"Invalid callback.")


class Listener(HTTPServer):
    def server_bind(self):
        super().server_bind()
        self.authority = f"127.0.0.1:{self.server_port}"
        self.state = secrets.token_urlsafe(32)
        self.result = None

    def get_request(self):
        sock, addr = super().get_request()
        sock.settimeout(2)
        return sock, addr


def authorize(client, services):
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
    with Listener(("127.0.0.1", 0), Callback) as server:
        redirect = f"http://{server.authority}/"
        common = dict(client_id=client["client_id"], redirect_uri=redirect)
        params = dict(common, response_type="code", state=server.state,
                      code_challenge=challenge.decode().rstrip("="), code_challenge_method="S256",
                      scope=" ".join(SCOPES[s] for s in services), prompt="select_account")
        if not webbrowser.open("https://accounts.google.com/o/oauth2/v2/auth?" + urlencode(params)):
            raise Failure("Could not launch the system browser.")
        deadline = time.monotonic() + 180
        while server.result is None:
            server.timeout = deadline - time.monotonic()
            if server.timeout <= 0:
                raise Failure("Sign-in timed out.")
            server.handle_request()
        if not server.result:
            raise Failure("Sign-in was cancelled or denied.")
    form = dict(common, code=server.result, code_verifier=verifier, grant_type="authorization_code")
    if client.get("client_secret"):
        form["client_secret"] = client["client_secret"]
    result = request("oauth2.googleapis.com", "/token", form=form)
    if not set(params["scope"].split()).issubset(result.get("scope", "").split()):
        raise Failure("Some permissions were declined. Retry with fewer services.")
    return result["access_token"]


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
