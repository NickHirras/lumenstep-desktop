# SPDX-License-Identifier: GPL-2.0-or-later
"""Save one guest framebuffer. Never request a capture of the host desktop."""
import contextlib
from datetime import datetime
import json
import os
from pathlib import Path
import sys
import tempfile


def save(stream):
    desktop = Path("/usr/lib/lumenstep/desktop")
    if (desktop / "capture.py").is_file():
        sys.path.insert(0, str(desktop))
        import capture
        directory = Path(capture.load_preferences(True)["picturesDir"])
        target = capture.unique_capture_path(directory, "screenshot")
        publish = capture.publish_screenshot
    else:
        # Standalone app on a different desktop, without LumenShell.
        directory = Path.home() / "Pictures"
        target = directory / datetime.now().strftime("Screenshot %Y-%m-%d %H-%M-%S-%f.png")
        publish = os.link
    directory.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=directory, prefix=".guest-", delete=False) as output:
        part = Path(output.name)
        try:
            first = stream.read(8)
            if first != b"\x89PNG\r\n\x1a\n":
                raise ValueError
            output.write(first)
            while block := stream.read(1024 * 1024):
                output.write(block)
            output.flush()
            os.fsync(output.fileno())
            publish(part, target)
        finally:
            with contextlib.suppress(FileNotFoundError):
                part.unlink()
    return str(target)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        print(json.dumps(dict(path=save(sys.stdin.buffer))))
    except (OSError, ValueError, ImportError):
        sys.exit(1)
