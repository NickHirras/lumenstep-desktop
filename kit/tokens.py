#!/usr/bin/env python3
# SPDX-License-Identifier: LGPL-2.1-or-later
"""Generate the public, compile-time subset of the LumenStep design tokens."""
import argparse
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent


def title(key):
    return key[0].upper() + key[1:]


def constants(prefix, values):
    for key, value in values.items():
        name = prefix + title(key)
        if isinstance(value, dict):
            yield from constants(name, value)
        else:
            if isinstance(value, str) and value.startswith("#"):
                value = int(value[1:], 16)
                yield f"    {name} = 0x{value:06x},"
            elif type(value) is int:
                yield f"    {name} = {value},"
            else:
                raise ValueError(f"{name} needs an explicit token type")


def header(data):
    lines = ["// SPDX-License-Identifier: LGPL-2.1-or-later",
             "// Generated from docs/hig/tokens.json by kit/tokens.py. Do not edit.",
             "#pragma once", "", "enum {"]
    for index, value in enumerate(data["space"]):
        lines.append(f"    LMSpace{index} = {value},")
    for section in ("size", "layout", "stroke", "radius", "type", "palette", "time", "drag", "media", "power"):
        values = data[section]
        if section == "type":
            values = {k: dict(zip(("Size", "Height", "Weight"), v, strict=True))
                      for k, v in values.items()}
        if section == "stroke":
            values = {k: v for k, v in values.items() if k != "icon"}
        lines.extend(constants("LM" + title(section), values))
    lines.extend(["    LMAccentSeed = 0x" + data["accent"]["seed"][1:].lower() + ",",
                  "};", "", f'static const double LMStrokeIcon = {data["stroke"]["icon"]};'])
    for group in ("accent", "opacity", "scroll", "spring", "clipboard", "zoom", "navigation"):
        for name, value in data[group].items():
            if isinstance(value, (bool, str)):
                continue
            entries = value.items() if isinstance(value, dict) else [("", value)]
            for variant, number in entries:
                suffix = title(variant) if variant else ""
                if group == "zoom" and name == "step":
                    suffix = "Factor"
                lines.append(f"static const double LM{title(group)}{title(name)}{suffix} = {number};")
    lines.extend(["", "typedef struct { double milliseconds, x1, y1, x2, y2; } LMMotionSpec;"])
    motions = data["motion"]
    for name, value in motions.items():
        if name in ("curve", "reduced"):
            continue
        duration, curve = value
        fields = ", ".join(map(str, [duration, *motions["curve"][curve]]))
        lines.append(f"static const LMMotionSpec LMMotion{title(name)} = {{{fields}}};")
    lines.extend(["", "typedef struct { double omega, damping; } LMSpringSpec;"])
    for name, (omega, damping) in data["springs"].items():
        lines.append(f"static const LMSpringSpec LMSpring{title(name)} = {{{omega}, {damping}}};")
    lines.append("")
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    output = HERE / "LumenTokens.h"
    generated = header(json.loads((HERE.parent / "docs/hig/tokens.json").read_text()))
    if args.check:
        if not output.exists() or output.read_text() != generated:
            raise SystemExit("LumenTokens.h is stale. Run python3 kit/tokens.py")
    else:
        output.write_text(generated)
