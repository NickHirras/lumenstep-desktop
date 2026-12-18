# SPDX-License-Identifier: GPL-2.0-or-later
"""Generate disposable chaptered and multipart books using synthetic tones."""
import json
import os
from pathlib import Path
import subprocess
import sys

import sources

CHAPTERS = ''';FFMETADATA1
title=The Lightkeeper
artist=Ada Marsh
composer=Leo Brooks
[CHAPTER]
TIMEBASE=1/1000
START=0
END=12000
title=The harbor
[CHAPTER]
TIMEBASE=1/1000
START=12000
END=26000
title=The crossing
[CHAPTER]
TIMEBASE=1/1000
START=26000
END=42000
title=Homeward
'''


def tone(path, duration, frequency, flags):
    subprocess.run(['nice', '-n', '15', 'ffmpeg', '-v', 'error', '-threads', '2', '-filter_threads', '2',
                    '-f', 'lavfi', '-i', f'sine=frequency={frequency}:duration={duration}', *flags,
                    '-threads', '2', '-y', str(path)], check=True)

if __name__ == '__main__':
    root = Path('/tmp/Books')
    root.mkdir(mode=0o700)
    folder = root / 'River Atlas'
    folder.mkdir()
    metadata = root / 'chapters.txt'
    metadata.write_text(CHAPTERS)
    m4b = root / 'Lightkeeper.m4b'
    tone(m4b, 42, 330, ['-i', str(metadata), '-map_metadata', '1', '-map_chapters', '1',
                        '-c:a', 'aac', '-f', 'mp4'])
    for number in (2, 10):
        tone(folder / f'{number}.mp3', 9, 200 + 20*number,
             ['-metadata', 'artist=Nina Hart', '-metadata', f'title=River {number}'])
    ogg = root / 'spare.ogg'
    tone(ogg, 1, 250, ['-metadata', 'artist=Hana Liu', '-metadata', 'title=A long walk'])
    tagged = sources.book(ogg)
    assert tagged['title'] == 'A long walk' and tagged['artist'] == 'Hana Liu'
    first = sources.book(m4b)
    second = sources.book(folder)
    assert [c['title'] for c in second['chapters']] == ['River 2', 'River 10']
    assert [c['start'] for c in first['chapters']] == [0, 12, 26]
    assert first['title'] == 'The Lightkeeper' and first['narrator'] == 'Leo Brooks'
    assert abs(second['duration'] - 18) < .2
    boundary = round(second['chapters'][1]['start'] * 48000) / 48000
    for book, start, rate in [(first, 28, 2), (second, 6, 1.25), (second, 14, .75),
                              (second, boundary, 1), (second, 0, 3)]:
        command = dict(action='decode', item=book, start=start, speed=rate, directory='/tmp')
        pcm = subprocess.check_output([sys.executable, '-I', sources.__file__], input=json.dumps(command).encode())
        assert pcm[-1:] == b'!' and any(pcm[:-1])
        seconds = (len(pcm)-1)/384000
        assert abs(seconds - (book['duration']-start)/rate) < .0001, seconds

    # The same path is the same book. A replaced part cannot silently play using
    # the old timeline, and an invalid import cannot produce a partial shelf item.
    assert sources.book(folder)['id'] == second['id']
    part = folder / '10.mp3'
    before = part.stat()
    os.utime(part, ns=(before.st_atime_ns, before.st_mtime_ns + 1_000_000_000))
    command = dict(action='decode', item=second, start=boundary, speed=1, directory='/tmp')
    changed = subprocess.run([sys.executable, '-I', sources.__file__],
                             input=json.dumps(command).encode(), stdout=subprocess.PIPE)
    assert changed.returncode and not changed.stdout
    os.utime(part, ns=(before.st_atime_ns, before.st_mtime_ns))
    broken = folder / 'invalid.m4b'
    broken.write_bytes(b'invalid')
    try:
        sources.book(folder)
    except subprocess.CalledProcessError:
        pass
    else:
        raise AssertionError('Accepted a damaged chapter')
    broken.unlink()
    print('M4B and Ogg tags, embedded chapters, seeks, tempo, multipart playback and damaged files passed')
