#!/usr/bin/python3 -IB
# SPDX-License-Identifier: GPL-2.0-or-later
"""Time Mail's isolated renderer on UTF-8 HTML piped to stdin."""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from mail_layout import MAX_INPUT, supervise


def main():
    if sys.argv[1:] not in ([], ['--load-pictures']) or sys.stdin.isatty():
        sys.exit('Pipe HTML to diagnose-layout.py [--load-pictures]. '
                 'Loading pictures contacts their hosts and may reveal that you opened a message.')
    raw = sys.stdin.buffer.read(MAX_INPUT + 1)
    if not raw or len(raw) > MAX_INPUT:
        sys.exit('Expected up to 6 MiB of UTF-8 HTML.')

    start = time.monotonic()

    def report(meta, pdf, stage='first'):
        print(f"{stage} layout in {time.monotonic() - start:.2f}s, "
              f"{meta['loaded']}/{meta['remote']} remote pictures", flush=True)

    try:
        data = dict(markup=raw.decode(), pictures='--load-pictures' in sys.argv)
        report(*supervise(data, emit=report), stage='final')
    except Exception:
        # Never print tracebacks, markup, URLs or response bodies.
        sys.exit('Could not lay out this message.')


if __name__ == '__main__':
    main()
