#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Validate the production Desktop registration. Never print credentials to a terminal."""
import argparse
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

PROJECT = "lumenstep-desktop"
NUMBER = "374939789147"
REPO = "NickHirras/lumenstep-desktop"


def registration(raw):
    # Reconstruct only desktop fields. Never copy arbitrary JSON into packages.
    client = json.loads(raw)["installed"]
    if client["project_id"] != PROJECT or not re.fullmatch(
            NUMBER + r"-[a-z0-9]+\.apps\.googleusercontent\.com", client["client_id"]):
        raise ValueError()
    if not re.fullmatch(r"[A-Za-z0-9_-]{16,256}", client["client_secret"]):
        raise ValueError()
    return json.dumps({"installed": {k: client[k] for k in ("project_id", "client_id", "client_secret")}})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["check", "upload", "package"])
    parser.add_argument("file", type=Path)
    args = parser.parse_args()
    checkout = Path(__file__).resolve().parents[1]
    if args.file.resolve().is_relative_to(checkout):
        raise SystemExit("Keep the downloaded client file outside the checkout.")
    with os.fdopen(os.open(args.file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise SystemExit("Use an owner-only regular file (chmod 600).")
        data = registration(source.read(16384))
    if args.mode == "upload":
        subprocess.run(["gh", "secret", "set", "GOOGLE_DESKTOP_CLIENT_JSON",
                        "--repo", REPO, "--env", "google-release"], input=data, text=True, check=True)
    elif args.mode == "package":
        if not stat.S_ISFIFO(os.fstat(sys.stdout.fileno()).st_mode):
            raise SystemExit("The package command requires a private pipe.")
        sys.stdout.write(data)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError, TypeError, OSError):
        raise SystemExit("Expected an owner-only production Google Desktop client JSON.") from None
