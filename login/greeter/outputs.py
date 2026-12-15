# SPDX-License-Identifier: GPL-2.0-or-later
"""Use integer scaling on high-density panels before AppKit opens its window."""
import json
import subprocess


def scales(outputs):
    for output in outputs:
        width = (output.get('physical_size') or {}).get('width') or 0
        if not output.get('enabled') or not width or output.get('scale', 1) != 1:
            continue
        for mode in output.get('modes', []):
            if (mode.get('current') and mode['width'] * 25.4 / width >= 180
                    and min(mode['width'], mode['height']) >= 1200):
                yield output['name']


if __name__ == '__main__':
    try:
        data = subprocess.check_output(['wlr-randr', '--json'], timeout=2)
        args = ['wlr-randr']
        for name in scales(json.loads(data)):
            args.extend(['--output=' + name, '--scale=2'])
        if len(args) > 1:
            subprocess.run(args, timeout=2, check=True)
    except (OSError, ValueError, subprocess.SubprocessError):
        pass  # Keep the compositor's defaults if output management is unavailable.
