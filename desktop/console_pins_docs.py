# SPDX-License-Identifier: GPL-2.0-or-later
"""Bounded, offline text-layer comparison. The decoder sees bytes, never a source path."""
from collections import Counter
from dataclasses import dataclass
import os
from pathlib import Path
import re
import resource
import subprocess
import sys
import time

_PAGES = 8
_LIMIT = 128 * 1024


def _worker():
    for kind, limit in ((resource.RLIMIT_CPU, 2), (resource.RLIMIT_AS, 384 << 20),
                        (resource.RLIMIT_FSIZE, _LIMIT + 1), (resource.RLIMIT_CORE, 0)):
        resource.setrlimit(kind, (limit, limit))
    sys.path.insert(0, '/')
    import preview_ocr

    raw = sys.stdin.buffer.read((16 << 20) + 1)
    if not raw.startswith(b'%PDF-') or len(raw) > 16 << 20 or b'/Encrypt' in raw:
        raise ValueError
    try:
        import gi
        gi.require_version('Poppler', '0.18')
    except (ImportError, ValueError):
        # Developer installs may only have poppler-utils. Keep the same
        # resource limits and anonymous descriptors, even in this fallback.
        sys.stdin.buffer.seek(0)
        os.execv('/usr/bin/pdftotext', ['pdftotext', '-enc', 'UTF-8', '-nopgbrk',
                                        '-l', str(_PAGES), '-', '-'])
    document = preview_ocr._PopplerDocument(raw, None)
    if not 1 <= document.page_count <= 4096:
        raise ValueError
    for number in range(1, min(_PAGES, document.page_count) + 1):
        text = document.text(number).rstrip('\f\n')
        sys.stdout.buffer.write(text.encode() + b'\n')


if __name__ == '__main__':
    _worker()
    sys.exit(0)


import console_attachments as attachments
import console_explorer_ops as files
from console_find import public_path


def check(path, identity):
    if not files.visible(path) or not public_path(path, Path.home()):
        raise ValueError('Select a visible document outside private folders.')
    attachments.check_identity(path, identity)


def largest(count):
    rows, limited = files.listing(Path.home()/'Downloads')
    if limited:
        raise ValueError('Too many items to rank all of Downloads. Select PDFs in /files.')
    eligible = [entry for entry in rows if not entry.folder and entry.path.suffix.lower() == '.pdf'
                and public_path(entry.path, Path.home())]
    if not eligible:
        raise ValueError('No visible PDFs directly in Downloads. Try /files.')
    return sorted(eligible, key=lambda e: (-e.size, e.path.name.casefold(), e.path.name))[:count]


def _sample(raw):
    text = attachments._document(raw).strip()
    if not text:
        raise ValueError('No readable text. Scanned pages need text recognition in Preview.')
    # Bound comparison work even for a densely packed document. Validate first,
    # so a secret or control character past the sample still rejects the input.
    return text[:16000]


class Reader:
    """One cancellable decoder at a time, polled by the panel's normal refresh."""
    def __init__(self, path, identity):
        self.process = self.output = None
        check(path, identity)
        if path.suffix.lower() not in ('.pdf', '.txt', '.md', '.markdown', '.rst'):
            raise ValueError('Compare PDFs, plain text or Markdown documents.')
        raw, _ = attachments._read(path, preview=True, expected=identity)
        if path.suffix.lower() != '.pdf':
            self.text = _sample(raw)
            return
        worker = Path(__file__).absolute()
        args = ['/usr/bin/bwrap', '--unshare-all', '--die-with-parent', '--new-session',
                '--ro-bind', '/usr', '/usr', '--symlink', 'usr/lib', '/lib',
                '--symlink', 'usr/lib64', '/lib64',
                '--ro-bind', str(worker), '/worker.py',
                '--ro-bind', str(worker.with_name('preview_ocr.py')), '/preview_ocr.py',
                '/usr/bin/python3', '-IB', '/worker.py']
        try:
            with os.fdopen(os.memfd_create('document'), 'w+b') as source:
                source.write(raw)
                source.seek(0)
                self.output = os.fdopen(os.memfd_create('excerpt'), 'w+b')
                self.process = subprocess.Popen(args, stdin=source, stdout=self.output,
                                                stderr=subprocess.DEVNULL,
                                                env={'PATH': '/usr/bin', 'LANG': 'C.UTF-8'})
                self.deadline = time.monotonic() + 4
        except OSError:
            self.close()
            raise ValueError('PDF reader unavailable. Check the local preview tools.') from None

    def poll(self):
        if self.process is None:
            return self.text
        if self.process.poll() is None:
            if time.monotonic() < self.deadline:
                return
            raise ValueError('PDF reader timed out. Try a smaller document.')
        self.output.seek(0)
        raw = self.output.read(_LIMIT + 1)
        if self.process.returncode or len(raw) > _LIMIT:
            raise ValueError('Cannot read this PDF. Check size, encryption and local preview tools.')
        return _sample(raw)

    def close(self):
        if self.process is not None and self.process.poll() is None:
            self.process.kill()
            self.process.wait()
        if self.output:
            self.output.close()


_WORD = re.compile(r"[^\W_]+(?:[’'-][^\W_]+)*")
_STOP = set('a an and are as at be by for from has in is it of on or that the this to was were with'.split())


def _terms(text):
    return [word for word in _WORD.findall(text.casefold()) if word not in _STOP and len(word) <= 32]


def _phrase(text, different):
    # Favor a short passage that actually distinguishes the item, including
    # numeric changes such as alternative prices in otherwise identical bids.
    phrases = re.split(r'\n+|(?<=[.!?]) +', text)
    candidates = (' '.join(line.split()) for line in phrases if line.strip())
    best = max(candidates, key=lambda s: len(set(_terms(s[:200])) & different), default='')
    return best if len(best) <= 200 else best[:199] + '…'


@dataclass(frozen=True)
class Report:
    comparison: str
    summary: str


def compare(samples):
    """Return only bounded findings, in the same order as the source list."""
    counts = [Counter(_terms(text)) for text in samples]
    common = set.intersection(*map(set, counts))
    totals = sum(counts, Counter())
    membership = Counter(term for group in counts for term in group)
    shared = ', '.join(sorted(common, key=lambda t: (-totals[t], t))[:8]) or 'none'
    scope = (f'{len(samples)} text samples · Up to 16,000 characters each · First {_PAGES} PDF pages\n'
             'PDF text can include hidden words and omit images. Check the originals.')
    summary = [scope, 'Shared terms · ' + shared]
    details = []
    for i, (text, group) in enumerate(zip(samples, counts), 1):
        unique = {term for term in group if membership[term] == 1}
        terms = ', '.join(sorted(unique, key=lambda t: (-group[t], t))[:6])
        phrase = _phrase(text, unique or (group.keys() - common))
        summary.append(f'#{i} · Only here · {terms or "no unique terms"}\n“{phrase}”')
        details.append(f'#{i} · {len(text):,} characters · {len(group)} distinct terms · {len(unique)} unique')
    if len(set(samples)) == 1:
        summary.insert(1, 'The text samples are identical.')
    elif all(group == counts[0] for group in counts):
        summary.insert(1, 'The samples differ but have the same counted terms.')
    return Report('\n'.join(details) + '\n\n' + '\n\n'.join(summary), '\n\n'.join(summary))
