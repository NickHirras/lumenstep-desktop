#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Build a bare content Snap exposing LumenStep's GTK and symbolic icon themes."""
from __future__ import annotations

import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "desktop"))
import appearance
import toolkit


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(f"Usage: {argv[0]} <snap_version> <out_dir>", file=sys.stderr)
        return 2
    snap_version = argv[1]
    out_dir = Path(argv[2])
    out_dir.mkdir(parents=True, exist_ok=True)
    snap_path = out_dir / "lumenstep-themes.snap"
    hash_path = out_dir / "lumenstep-themes.sha256"

    with tempfile.TemporaryDirectory(prefix="lumenstep-themes-") as tmp:
        stage = Path(tmp)
        share = stage / "share"
        toolkit.write_symbolic_window_icons(share)

        theme_paths = []
        for mode in ("light", "dark"):
            for _slug, hex6 in toolkit.SNAP_ACCENT_PRESETS:
                for tinted in (False, True):
                    palette = appearance.compute_palette(mode, hex6, tinted)
                    dark = palette["scheme"] == "dark"
                    for suffix in ("A", "B"):
                        prev = "LumenStep-x-A" if suffix == "B" else ""
                        theme_name = toolkit.theme_name(palette, prev)
                        theme_paths.append(f"      - $SNAP/share/themes/{theme_name}")
                        for version in (3, 4):
                            directory = share / "themes" / theme_name / f"gtk-{version}.0"
                            css = toolkit.gtk_css(
                                palette,
                                appearance.DEFAULT_FONT_FAMILY,
                                appearance.DEFAULT_FONT_SIZE,
                                version,
                            )
                            toolkit.write_window_control_assets(directory, dark)
                            toolkit.replace(directory / "gtk.css", css)
                            if dark:
                                toolkit.replace(directory / "gtk-dark.css", css)

        meta = stage / "meta"
        meta.mkdir(parents=True, exist_ok=True)
        (meta / "snap.yaml").write_text(
            "name: lumenstep-themes\n"
            f"version: '{snap_version}'\n"
            "summary: LumenStep GTK and icon themes for Snap applications\n"
            "description: >\n"
            "  Exposes LumenStep's light and dark GTK 3/4 themes and symbolic window\n"
            "  control icons to strictly confined Snap applications.\n"
            "architectures:\n"
            "- all\n"
            "base: bare\n"
            "confinement: strict\n"
            "grade: stable\n"
            "slots:\n"
            "  gtk-3-themes:\n"
            "    interface: content\n"
            "    source:\n"
            "      read:\n"
            + "\n".join(theme_paths)
            + "\n"
            "  icon-themes:\n"
            "    interface: content\n"
            "    source:\n"
            "      read:\n"
            "      - $SNAP/share/icons/LumenStep\n",
            encoding="utf-8",
        )

        stage.chmod(0o755)
        for entry in stage.rglob("*"):
            entry.chmod(0o755 if entry.is_dir() else 0o644)

        tmp_snap = out_dir / "lumenstep-themes.snap.tmp"
        tmp_snap.unlink(missing_ok=True)
        subprocess.run(
            [
                "mksquashfs",
                str(stage),
                str(tmp_snap),
                "-noappend",
                "-comp",
                "xz",
                "-no-xattrs",
                "-all-root",
                "-quiet",
            ],
            check=True,
        )
        tmp_snap.replace(snap_path)

    digest = hashlib.sha256(snap_path.read_bytes()).hexdigest()
    hash_path.write_text(f"{digest}\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
