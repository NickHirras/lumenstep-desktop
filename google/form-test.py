# SPDX-License-Identifier: GPL-2.0-or-later
"""Mock the host socket for the compiled AppKit client, inside the test container."""
import json
import socket
import subprocess
from pathlib import Path

directory = Path("/run/lumen-google")
forms = {"mail": ["To", "Subject", "Message"], "contacts": ["Given name", "Family name", "Email", "Phone"],
         "calendar": ["Title", "Start", "End", "Location"]}
with socket.socket(socket.AF_UNIX) as server:
    server.bind(str(directory / "accounts.sock"))
    server.listen(2)
    server.settimeout(5)
    for service, fields in forms.items():
        record = dict(title="Fixture", subtitle="Sample", id="123", version="v1",
                      values=["Test", "2027-01-01", "2027-01-02", "House"], detail="Check", unread=True)
        snapshot = dict(rows=[record], fields=fields, fetched="Test", account="test@example.invalid",
                        status="Offline")
        (directory / (service + ".json")).write_text(json.dumps(snapshot))
        process = subprocess.Popen(["/tmp/view", service])
        for action in (["sync", "read", "star", "send"] if service == "mail" else
                       ["sync", "edit", "delete", "create"]):
            with server.accept()[0] as connection:
                connection.settimeout(2)
                cmd = json.loads(connection.makefile("rb").readline())
                assert cmd["service"] == service and cmd["action"] == action, cmd
                if action in ("read", "star", "edit", "delete"):
                    assert cmd["id"] == "123" and cmd["version"] == "v1"
                if action in ("edit", "create", "send"):
                    assert cmd["values"][0] == "test@example.invalid"
                connection.sendall(b"OK\n")
        assert process.wait(timeout=3) == 0
        print("Verified native form and socket for", service, flush=True)
