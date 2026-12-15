#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Generate a tiny RFC 2229 .index/.dict fallback glossary for environments
where Debian dict-wn / dict-gcide are not yet installed."""
import os
import sys

ALPHA = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

def b64_int(n: int) -> str:
    if n == 0:
        return "A"
    out = []
    while n > 0:
        out.append(ALPHA[n % 64])
        n //= 64
    return "".join(reversed(out))

ENTRIES = [
    ("algorithm",
     "algorithm\n    n 1: a precise step-by-step procedure for solving a problem or performing a computation [syn: {procedure}, {method}]\n"),
    ("calligraphy",
     "calligraphy\n    n 1: decorative handwriting or handwritten lettering produced with a pen or brush\n"),
    ("ephemeral",
     "ephemeral\n    adj 1: lasting for a very short time; transitory [syn: {luminous}, {transient}]\n"),
    ("labyrinth",
     "labyrinth\n    n 1: a complex network of paths or passages in which it is difficult to find one's way\n"),
    ("luminous",
     "luminous\n    adj 1: softly bright or radiant; emitting or reflecting steady light [syn: {ephemeral}, {serendipity}]\n"),
    ("serendipity",
     "serendipity\n    n 1: the occurrence of finding valuable or agreeable things not sought for\n"),
    ("solstice",
     "solstice\n    n 1: either of the two times in the year when the sun reaches its highest or lowest point in the sky at noon\n"),
    ("verisimilitude",
     "verisimilitude\n    n 1: the appearance of being true or real\n"),
]

def main(out_dir: str) -> None:
    os.makedirs(out_dir, exist_ok=True)
    dict_path = os.path.join(out_dir, "fallback.dict")
    idx_path = os.path.join(out_dir, "fallback.index")
    offset = 0
    idx_lines = []
    with open(dict_path, "wb") as df:
        for word, body in sorted(ENTRIES, key=lambda x: x[0].lower()):
            raw = body.encode("utf-8")
            df.write(raw)
            idx_lines.append(f"{word}\t{b64_int(offset)}\t{b64_int(len(raw))}\n")
            offset += len(raw)
    with open(idx_path, "w", encoding="utf-8") as ix:
        ix.writelines(idx_lines)

if __name__ == "__main__":
    main(sys.argv[1])
