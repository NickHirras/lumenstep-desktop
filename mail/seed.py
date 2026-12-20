# SPDX-License-Identifier: GPL-2.0-or-later
"""Create an offline, fictional mailbox for the disposable LumenMail demo."""
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage
from email.utils import format_datetime
from email.policy import default
from pathlib import Path
import sys

messages = [
    ("Ella Park", "Print samples are ready", "I left the paper samples by the window. The uncoated stock looks especially good with the deep blues."),
    ("Jon Bell", "October field recordings", "The last recording has a full minute of waves against the breakwater. It might work under the opening credits."),
    ("Nina Young", "Gallery keys", "I can pick up the keys on Friday morning. Would you like me to check the lighting while I'm there?"),
    ("Theo Reed", "Re: Map for the walking tour", "The trail behind the old station has reopened. We can take the shorter route after all."),
    ("Clara Fox", "Workshop registration", "Twelve people have signed up for the pixel art session. I've saved two extra seats for walk-ins."),
    ("Sam Rivera", "Updated floor plan", "The long wall has room for eight prints. I moved the projector to the opposite corner so visitors can walk through the room freely."),
    ("June Ellis", "Saturday at the studio", "The framing supplies arrived early. Come by any time after ten if you want to help assemble the large prints."),
    ("Lucas Chen", "New proofs for the cover", "I tried the title in a lighter weight and made the margin a little wider. It feels more like a field journal now."),
    ("Ada Moore", "A palette for Afterglow", "I sampled the last strip of light above the trees. That apricot shade works beautifully against the indigo hills.\n\nCould we try it on the exhibition cards as well?"),
    ("Maya Brooks", "North Shore exhibition", "Hi Alex,\n\nThe gallery confirmed our dates for the North Shore exhibition. We have the whole west room, including the wall that catches the afternoon light.\n\nI'd like to open with the lake photographs, then hang the pixel landscapes opposite them. Can you bring the first print of Afterglow to the studio on Friday?\n\nSee you there,\nMaya"),
]
folder = Path(sys.argv[1])
folder.mkdir(parents=True, exist_ok=True)
for name in ("Drafts", "Sent", "Trash", "Archive", "Projects", "Receipts"):
    (folder / name).touch()
with (folder / "Inbox").open("wb") as inbox:
    for i, (sender, subject, body) in enumerate(messages):
        when = datetime(2026, 10, 15, 16, 42, tzinfo=timezone.utc) - timedelta(minutes=157*(len(messages)-1-i))
        address = sender.lower().replace(" ", ".") + "@example.invalid"
        m = EmailMessage(policy=default.clone(max_line_length=78))
        m["From"] = f"{sender} <{address}>"
        m["To"] = "Alex Morgan <alex@example.invalid>"
        m["Subject"] = subject
        m["Date"] = format_datetime(when)
        m["Message-ID"] = f"<mail-{i}@example.invalid>"
        if i not in (2, 5, 8, 9):
            m["Status"] = "RO"
        m.set_content(body, cte="8bit")
        inbox.write(f"From {address} {when:%a %b %d %H:%M:%S %Y}\n".encode())
        inbox.write(m.as_bytes() + b"\n")
