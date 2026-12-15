# SPDX-License-Identifier: GPL-2.0-or-later
"""Check real Podman UID mappings, read-only mount and socket with fabricated data."""
import os
import subprocess
import tempfile
import threading
from pathlib import Path
from unittest.mock import Mock

import accounts
from test_accounts import EVENT, MAIL, PERSON, PROFILE
from provider import contact, event, message

CLIENT = """
from pathlib import Path
import json, socket
root = Path('/run/lumen-google')
assert not (root / 'cache.sqlite').exists()
try:
    (root / 'test-write').touch()
except OSError:
    pass
else:
    raise AssertionError('writable mount')
for service, action in [('mail', 'read'), ('contacts', 'edit'), ('calendar', 'edit')]:
    row = json.loads((root / (service + '.json')).read_text())['rows'][0]
    request = dict(service=service, action=action, id=row['id'], version=row['version'])
    if action == 'edit':
        request['values'] = ['Edited', *row['values'][1:]]
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(3)
        sock.connect(str(root / 'accounts.sock'))
        sock.sendall(json.dumps(request).encode() + b'\\n')
        assert sock.recv(3) == b'OK\\n'
"""

os.umask(0o077)
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "cache.sqlite"
    share = Path(tmp) / "share"
    share.mkdir()
    db = accounts.database(path)
    api = Mock()
    api.pull.side_effect = {"mail": [message(MAIL)], "contacts": [contact(PERSON)],
                            "calendar": [event(EVENT)]}.__getitem__
    sync = accounts.Sync(db, PROFILE, share, api, approve=lambda *a, **kw: True)
    for key in PROFILE["services"]:
        sync.pull(key)
    with accounts.Server(str(share / "accounts.sock"), accounts.Handler) as server:
        server.sync = sync
        def serve():
            server.db = accounts.database(path)
            try:
                server.serve_forever()
            finally:
                server.db.close()
        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        try:
            subprocess.run(["podman", "run", "--rm", "--pull=never", "--network=none",
                            "--userns=keep-id:uid=1000,gid=1000", "--user", "1000:1000",
                            "-v", f"{share}:/run/lumen-google:ro", "localhost/lumen-desktop",
                            "python3", "-c", CLIENT], timeout=30, check=True)
        finally:
            server.shutdown()
            thread.join()
    assert not api.push.called
    for job in db.execute("SELECT * FROM outbox ORDER BY id").fetchall():
        sync.process(job)
    assert [c.args[:2] for c in api.push.call_args_list] == [
        ("mail", "read"), ("contacts", "edit"), ("calendar", "edit")]
    assert not db.execute("SELECT * FROM outbox").fetchall()
    db.close()
    print("Verified read-only container mount and three queued changes with mock approval and provider")
