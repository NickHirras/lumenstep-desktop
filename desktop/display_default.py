# SPDX-License-Identifier: GPL-2.0-or-later
"""The size a screen starts at before anyone has chosen one.

A dense panel starts at 2× so text is readable. The sign-in screen runs this
file from its own installed copy, as its own user, before AppKit opens its
window. A session follows the same rule for screens with no saved layout, in
displays.py.
"""
import json
import subprocess

DENSE_DPI = 180  # Along the width, from the size the panel reports.
DENSE_SHORT_SIDE = 1200  # Doubled, a panel with fewer pixels leaves too little room.


def default_scale(width, height, physical_width):
    """Return 2 for a dense panel and 1 for any other, or for one of unknown size."""
    dense = (physical_width > 0 and width * 25.4 / physical_width >= DENSE_DPI
             and min(width, height) >= DENSE_SHORT_SIDE)
    return 2 if dense else 1


def scales(outputs):
    """Yield (name, scale) for each `wlr-randr --json` output at 1× that starts larger."""
    for output in outputs:
        width = (output.get('physical_size') or {}).get('width') or 0
        if not output.get('enabled') or output.get('scale', 1) != 1:
            continue
        for mode in output.get('modes', []):
            scale = mode.get('current') and default_scale(mode['width'], mode['height'], width)
            if scale and scale != 1:
                yield output['name'], scale


if __name__ == '__main__':
    try:
        data = subprocess.check_output(['wlr-randr', '--json'], timeout=2)
        args = ['wlr-randr']
        for name, scale in scales(json.loads(data)):
            args.extend(['--output=' + name, f'--scale={scale}'])
        if len(args) > 1:
            subprocess.run(args, timeout=2, check=True)
    except (OSError, ValueError, subprocess.SubprocessError):
        pass  # Keep the compositor's defaults if output management is unavailable.
