# SPDX-License-Identifier: GPL-2.0-or-later
"""Make a tiny disposable BIOS disk that echoes keystrokes. No downloads or compiler."""
from pathlib import Path
import struct
import sys


def guest():
    # Real-mode x86. Initialize DS, ES and the stack, then select 80 × 25 text mode.
    code = bytearray.fromhex("fa 31c0 8ed8 8ec0 8ed0 bc007c fb fc b80300 cd10")
    strings = bytearray()
    for row, color, text in (
        (6, 0x0B, b"LumenStep"),
        (8, 0x0F, b"Hello from your virtual machine!"),
        (10, 0x07, b"Type a few words to try the guest keyboard."),
        (13, 0x0B, b"> "),
    ):
        # BIOS write string (AH=13h), advancing the cursor to the next character.
        code.extend(struct.pack("<BHBHBHBHBH", 0xB8, 0x1301, 0xBB, color, 0xB9, len(text),
                                0xBA, row << 8 | 16, 0xBD, 0x7D00 + len(strings)))
        code.extend(b"\xcd\x10")
        strings.extend(text)
    # BIOS read key (INT 16h) and teletype (INT 10h) in a loop.
    code.extend(bytes.fromhex("31c0 cd16 b40e cd10 ebf6"))
    return code.ljust(256, b"\0") + strings.ljust(254, b"\0") + b"\x55\xaa"


if __name__ == "__main__":
    with Path(sys.argv[1]).open("xb") as image:
        image.write(guest())
        image.truncate(1024 * 1024)
