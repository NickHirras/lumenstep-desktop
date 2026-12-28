#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic library.sock mock server for LumenStep Contacts online testing.

Generates 10,000 deterministic fictional contacts across multiple accounts/books
to test sources, list paging, search, get detail, write (create/edit/delete),
and accountsChanged notifications without any real accounts or network access.
"""
import json
import os
import socket
import sys
import threading
import time
from pathlib import Path

FIRST_NAMES = [
    "Aarav", "Ada", "Aiden", "Alina", "Amara", "Anders", "Anika", "Arthur",
    "Beatrice", "Bram", "Camila", "Caleb", "Celine", "Clara", "Darius", "Dina",
    "Elena", "Elias", "Emiko", "Ezra", "Farah", "Felix", "Freya", "Gideon",
    "Hana", "Hugo", "Ida", "Ibrahim", "Iris", "Jonas", "Juno", "Kael",
    "Kira", "Leila", "Leo", "Linnea", "Lucas", "Maren", "Mateo", "Maya",
    "Nadia", "Nils", "Nora", "Omar", "Oskar", "Priya", "Quinn", "Rafael",
    "Rina", "Rowan", "Sana", "Soren", "Talia", "Tariq", "Uma", "Viktor",
    "Wren", "Yara", "Zane", "Zora",
]
LAST_NAMES = [
    "Abbott", "Alvarez", "Andersson", "Bauer", "Bennett", "Bergstrom", "Chen",
    "Costa", "Dalton", "Delgado", "Eriksen", "Farouk", "Fischer", "Fujimoto",
    "Garcia", "Gruber", "Haddad", "Hansen", "Holm", "Ibrahim", "Ito", "Jensen",
    "Keller", "Kim", "Kowalski", "Laurent", "Lind", "Lopez", "Malik", "Marino",
    "Meyer", "Moreau", "Nakamura", "Novak", "Okafor", "Ortega", "Patel",
    "Pereira", "Petrov", "Quinn", "Ramos", "Richter", "Rossi", "Sato",
    "Schmidt", "Silva", "Sorensen", "Takahashi", "Torres", "Vance", "Wagner",
]
COMPANIES = [
    "North Shore Press", "Lumen Field Studio", "Fjord Architecture",
    "Cascade Botanicals", "Harbor Soundworks", "Meridian Cartography",
    "Pinecone Labs", "Solaris Craft", "Timberline Editorial", "Verdant Optics",
]
JOBS = [
    "Principal Designer", "Systems Engineer", "Managing Editor",
    "Acoustic Researcher", "Cartographer", "Art Director",
    "Field Biologist", "Product Lead", "Archivist", "Operations Lead",
]


def make_10k_contacts():
    rows = []
    # 1. Featured top contact (alphabetically first) with rich multi-email/phone/notes
    rows.append({
        "source": "src-primary",
        "id": "c-00001",
        "version": "v1-c-00001",
        "title": "Aara Abbott",
        "subtitle": "North Shore Press",
        "detail": "Aara Abbott\naara.abbott@northshore.example\n+1 (503) 555-0142",
        "values": ["Aara", "Abbott", "aara.abbott@northshore.example", "+1 (503) 555-0142"],
        "restricted": False,
        "company": "North Shore Press",
        "job": "Principal Designer",
        "emails": ["aara.abbott@northshore.example", "aara@studio-archive.example"],
        "phones": ["+1 (503) 555-0142", "+1 (503) 555-0190"],
        "notes": "Lead typography reviewer for the winter monograph.\nPrefers morning check-ins on Pacific time and vCard 3.0 exports.",
    })
    # 2. Featured searchable contact mid-dataset
    rows.append({
        "source": "src-primary",
        "id": "c-05421",
        "version": "v1-c-05421",
        "title": "Linnea Holm",
        "subtitle": "Fjord Architecture",
        "detail": "Linnea Holm\nlinnea.holm@fjord.example\n+46 8 555 0174",
        "values": ["Linnea", "Holm", "linnea.holm@fjord.example", "+46 8 555 0174"],
        "restricted": False,
        "company": "Fjord Architecture",
        "job": "Lighting Architect",
        "emails": ["linnea.holm@fjord.example", "studio@fjord.example"],
        "phones": ["+46 8 555 0174", "+46 70 555 0188"],
        "notes": "Collaborating on daylighting guidelines for the coastal pavilion.",
    })
    # 3. Remaining 9,998 synthetic contacts = 10,000 total!
    idx = 2
    while len(rows) < 10000:
        fn = FIRST_NAMES[(idx * 7) % len(FIRST_NAMES)]
        ln = LAST_NAMES[(idx * 11 + idx // len(FIRST_NAMES)) % len(LAST_NAMES)]
        # Distribute middle initials across namesakes in the large directory.
        initial = chr(65 + (idx // (len(FIRST_NAMES) * len(LAST_NAMES))) % 26)
        full_last = f"{initial}. {ln}" if idx >= 120 else ln
        title = f"{fn} {full_last}"
        if title in ("Aarav Patel", "Linnea Holm"):
            idx += 1
            continue
        comp = COMPANIES[idx % len(COMPANIES)]
        job = JOBS[idx % len(JOBS)]
        email = f"{fn.lower()}.{ln.lower()}.{idx}@contacts.example"
        phone = f"+1 (503) 555-{1000 + (idx % 9000):04d}"
        cid = f"c-{idx + 10:05d}"
        rows.append({
            "source": "src-primary",
            "id": cid,
            "version": f"v1-{cid}",
            "title": title,
            "subtitle": comp,
            "detail": f"{title}\n{email}\n{phone}",
            "values": [fn, full_last, email, phone],
            "restricted": False,
            "company": comp,
            "job": job,
            "emails": [email],
            "phones": [phone],
            "notes": f"Synthetic directory record {idx} for 10k paging verification." if idx % 5 == 0 else "",
        })
        idx += 1
    rows.sort(key=lambda r: r["title"].casefold())
    return rows


def make_directory_contacts():
    entries = [
        ("Amara", "Okafor", "Studio Operations", "amara.okafor@northshore.example", "+1 (503) 555-0201"),
        ("Bram", "Keller", "Print Lab", "bram.keller@northshore.example", "+1 (503) 555-0202"),
        ("Celine", "Moreau", "Editorial Desk", "celine.moreau@northshore.example", "+1 (503) 555-0203"),
        ("Darius", "Novak", "IT & Infrastructure", "darius.novak@northshore.example", "+1 (503) 555-0204"),
        ("Elena", "Rossi", "Design Systems", "elena.rossi@northshore.example", "+1 (503) 555-0205"),
    ]
    rows = []
    for i, (fn, ln, dept, email, phone) in enumerate(entries, 1):
        cid = f"dir-{i:03d}"
        rows.append({
            "source": "src-dir",
            "id": cid,
            "version": f"v1-{cid}",
            "title": f"{fn} {ln}",
            "subtitle": dept,
            "detail": f"{fn} {ln}\n{email}\n{phone}",
            "values": [fn, ln, email, phone],
            "restricted": True,
            "company": "North Shore Press",
            "job": dept,
            "emails": [email],
            "phones": [phone],
            "notes": "Shared organization directory entry (read-only).",
        })
    return rows


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "full"
    run_dir = Path(os.environ["LUMEN_RUN"])
    run_dir.mkdir(parents=True, exist_ok=True)
    (run_dir / "out").mkdir(exist_ok=True)
    sock_path = run_dir / "library.sock"
    log_path = run_dir / "server-requests.jsonl"
    ctrl_path = run_dir / "mutate.trigger"
    if sock_path.exists():
        sock_path.unlink()

    if mode == "empty":
        sources = []
        books = {}
    else:
        sources = [
            {
                "source": "src-primary",
                "name": "Personal",
                "workFields": True,
                "account": "avery@northshore.example",
                "readonly": False,
                "status": "Synced",
                "kind": "book",
            },
            {
                "source": "src-dir",
                "name": "Studio Directory",
                "account": "avery@northshore.example",
                "readonly": True,
                "status": "Synced",
                "kind": "book",
            },
            {
                "source": "src-empty",
                "name": "Project Leads",
                "account": "team@lumenfield.example",
                "readonly": False,
                "status": "Synced",
                "kind": "book",
            },
        ]
        books = {
            "src-primary": make_10k_contacts(),
            "src-dir": make_directory_contacts(),
            "src-empty": [],
        }

    review = mode == "review"
    if review:
        people = books["src-primary"]
        people[1].update(title=people[0]["title"], values=["Aara", "Abbott", "other@field.example", "999"],
                         emails=["other@field.example"])
    lock = threading.Lock()
    by_id = {
        src: {r["id"]: r for r in rows}
        for src, rows in books.items()
    }

    def log_event(req, resp_summary):
        with lock:
            with open(log_path, "a", encoding="utf-8") as fh:
                fh.write(json.dumps({"req": req, "resp": resp_summary}) + "\n")

    def watcher():
        while True:
            time.sleep(0.25)
            if ctrl_path.exists():
                command = ctrl_path.read_text().strip()
                ctrl_path.unlink()
                with lock:
                    row = by_id.get("src-primary", {}).get("c-00001")
                    if row:
                        if review and command == "reverse":
                            people[:100] = reversed(people[:100])
                        if review and command == "phone":
                            row["phones"][0] = row["values"][3] = "503-555-0222"
                        row["version"] = "v3-c-00001" if command == "phone" else "v2-c-00001"
                        row["job"] = "Updated independently" if command == "phone" else "Staff Typography Director"
                        row["notes"] = "Updated via live sync notification (accountsChanged)."
                (run_dir / "library.contacts.changed").write_text(str(time.time()), encoding="utf-8")

    threading.Thread(target=watcher, daemon=True).start()

    def handle(conn):
        try:
            buf = b""
            while b"\n" not in buf:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                buf += chunk
            if not buf:
                return
            req = json.loads(buf.decode("utf-8").strip())
            op = req.get("op")
            state = run_dir / "response"
            scenario = state.read_text().strip() if review and state.exists() else ""
            if scenario == "offline":
                resp = {"error": "Offline fixture"}
            elif scenario == "refuse" and op == "write":
                resp = {"error": "The item changed or the fields are invalid. Reopen it before saving."}
            elif scenario == "unsure" and op == "write":
                resp = {"error": "Could not confirm the change. Check the service before trying again.", "uncertain": True}
            elif req.get("service") != "contacts":
                resp = {"error": "Unexpected service"}
            elif op in ("sync", "checkCard"):
                resp = {}
            elif op == "sources":
                resp = {"sources": [dict(item) for item in sources]}
                if scenario == "account":
                    resp["sources"][0]["account"] = "someone-else@example.invalid"
                elif scenario == "cold":
                    del resp["sources"][0]["workFields"]
                elif scenario == "no-work":
                    resp["sources"][0]["workFields"] = False
                elif scenario == "restricted":
                    resp["sources"][0]["readonly"] = True
            elif op == "list":
                src = req.get("source", "")
                offset = max(0, int(req.get("offset", 0)))
                if offset and os.getenv("LUMEN_TEST_SLOW_PAGES"):
                    time.sleep(1)
                limit = max(1, min(200, int(req.get("limit", 100))))
                q = (req.get("q") or "").strip().casefold()
                with lock:
                    all_rows = books.get(src)
                    if all_rows is None:
                        resp = {"error": "Address book not found."}
                    else:
                        if q:
                            filtered = [
                                r for r in all_rows
                                if q in r["title"].casefold()
                                or q in r.get("company", "").casefold()
                                or q in r.get("job", "").casefold()
                                or any(q in e.casefold() for e in r.get("emails", []))
                                or any(q in p.casefold() for p in r.get("phones", []))
                            ]
                        else:
                            filtered = all_rows
                        page = filtered[offset:offset + limit]
                        # List returns compact rows (notes omitted until get) to verify get enrichment!
                        compact = [
                            {k: v for k, v in r.items() if k != "notes"}
                            for r in page
                        ]
                        resp = {
                            "rows": compact,
                            "more": (offset + len(page)) < len(filtered),
                            "status": "Synced",
                            "total": len(filtered),
                        }
                        if scenario == "cold":
                            resp["workFields"] = True
            elif op == "get":
                src = req.get("source", "")
                rid = req.get("id", "")
                with lock:
                    row = by_id.get(src, {}).get(rid)
                    if row is None:
                        resp = {"error": "Contact not found."}
                    else:
                        resp = {"row": dict(row)}
                        if scenario == "wrong-book":
                            resp["row"]["source"] = "src-dir"
                        elif scenario == "restricted-row":
                            resp["row"]["restricted"] = True
            elif op == "write":
                src = req.get("source", "")
                action = req.get("action", "")
                vals = req.get("values")
                if scenario == "drop":
                    # Accept, lose the reply, then deliberately serve the stale cache.
                    log_event(req, {"accepted": True, "lostReply": True})
                    return
                if src not in books:
                    resp = {"error": "Unknown online address book."}
                elif src == "src-dir":
                    resp = {"error": "This address book is read-only."}
                elif action == "create":
                    if not isinstance(vals, list) or len(vals) not in (4, 6) or not any(v.strip() for v in vals):
                        resp = {"error": "Invalid contact values."}
                    else:
                        time.sleep(1.4)
                        resp = {"status": "Contact created"}
                elif action == "edit":
                    if not req.get("id") or not req.get("version"):
                        resp = {"error": "Missing id or version."}
                    elif not isinstance(vals, list) or len(vals) not in (4, 6):
                        resp = {"error": "Invalid contact values."}
                    else:
                        with lock:
                            row = by_id[src][req["id"]]
                            row["values"] = vals[:4]
                            row["emails"] = [vals[2], *req.get("extraEmails", row["emails"][1:])]
                            row["phones"][0] = vals[3]
                        resp = {"status": "Changes saved"}
                elif action == "delete":
                    if not req.get("id") or not req.get("version"):
                        resp = {"error": "Missing id or version."}
                    elif "values" in req:
                        resp = {"error": "Delete request must omit values."}
                    else:
                        with lock:
                            books[src].remove(by_id[src].pop(req["id"]))
                        resp = {"status": "Contact deleted"}
                else:
                    resp = {"error": f"Unsupported action: {action}"}
            else:
                resp = {"error": f"Unsupported operation: {op}"}

            log_event(req, {k: (len(v) if k == "rows" else v) for k, v in resp.items()})
            conn.sendall((json.dumps(resp) + "\n").encode("utf-8"))
        finally:
            conn.close()

    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(str(sock_path))
    srv.listen(32)
    (run_dir / "server.ready").write_text("ready\n", encoding="utf-8")
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle, args=(conn,), daemon=True).start()


if __name__ == "__main__":
    main()
