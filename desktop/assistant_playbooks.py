# SPDX-License-Identifier: GPL-2.0-or-later
"""Desktop Playbooks: `/slug [topic]` routines that expand to an editable Assistant draft.

Expansion is local text substitution. It never sends a message, calls a model or
reads anything beyond the playbook files themselves. Personal sessions also load
`$XDG_CONFIG_HOME/lumenstep/playbooks/<slug>.md`. Preview sessions use only the
built-in routines.
"""
from __future__ import annotations

import os
from pathlib import Path
import re
import stat
import threading


SLUG_RE = re.compile(r'[a-z0-9][a-z0-9-]{0,31}')
MAX_PLAYBOOK_BYTES = 32 * 1024
# Playbooks travel in every state snapshot, so bound the whole collection too.
MAX_USER_PLAYBOOKS = 32
MAX_USER_TOTAL_BYTES = 128 * 1024

_TOPIC = '{{topic}}'
# Left visible, and selected by the composer, when a template needs a topic.
TOPIC_PLACEHOLDER = '[topic]'
_COMMAND_RE = re.compile(r'/([a-z0-9][a-z0-9-]{0,31})(?:\s+(.*))?', re.DOTALL)
_HEADER_RE = re.compile(r'(title|description)\s*:\s*(.*)', re.IGNORECASE)


def _builtin(slug: str, title: str, description: str, prompt: str) -> dict:
    return {'slug': slug, 'title': title, 'description': description, 'prompt': prompt, 'source': 'builtin'}


BUILTIN_PLAYBOOKS: tuple[dict, ...] = (
    _builtin(
        'briefing',
        'Morning Briefing',
        'Today’s Calendar, unread Mail and Focus',
        'Give me a short morning briefing.\n'
        '1. List today’s Calendar events in order and point out conflicts or tight gaps.\n'
        '2. Summarize unread Mail that needs a reply or a decision today.\n'
        '3. Check my Focus status and suggest one block of time for focused work.\n'
        'Finish with the three things that matter most today. Do not send, schedule or change anything.',
    ),
    _builtin(
        'triage-mail',
        'Triage Mail',
        'Sort unread Mail and draft replies',
        'Triage my unread Mail.\n'
        '1. Group messages into Reply today, Read later and No action, with a one-line reason for each.\n'
        '2. Open an unsent draft for each message in Reply today, matching the tone of the thread.\n'
        '3. List any dates or commitments that belong in Calendar.\n'
        'Leave every draft unsent for my review.',
    ),
    _builtin(
        'meeting-notes',
        'Meeting Notes',
        'Summarize the latest Recorder transcript',
        'Turn my latest Recorder transcript into meeting notes.\n'
        '1. Summarize the discussion in five bullets or fewer.\n'
        '2. List decisions, then action items with an owner and due date where they were stated.\n'
        '3. Cite [MM:SS] timestamps for each decision and action item.\n'
        'Open the notes as a new Editor draft. Say so if there is no transcript yet.',
    ),
    _builtin(
        'fix-build',
        'Fix Build',
        'Diagnose the current ProjectCenter or Terminal error',
        'Diagnose the current build error in ProjectCenter, or the latest error in Terminal if no project is open.\n'
        '1. Quote the first real error with its file and line.\n'
        '2. Explain the root cause in plain language.\n'
        '3. Propose the smallest fix as a diff.\n'
        'Ask before you change files or run a build.',
    ),
    _builtin(
        'summarize-doc',
        'Summarize Document',
        'Summarize the open Preview PDF or Reader article',
        'Summarize the document I have open in Preview, or the current Reader article if no PDF is open.\n'
        '1. State the main point in two sentences.\n'
        '2. List the key findings and cite the page or section for each.\n'
        '3. Note open questions, caveats and anything that needs a follow-up.',
    ),
)
_BUILTIN_SLUGS = frozenset(p['slug'] for p in BUILTIN_PLAYBOOKS)


def default_playbooks_dir(home_dir: Path | None = None) -> Path:
    cfg = os.environ.get('XDG_CONFIG_HOME') or ''
    base = Path(cfg) if cfg.startswith('/') else (home_dir or Path.home()) / '.config'
    return base / 'lumenstep/playbooks'


def _one_line(text: str, limit: int) -> str:
    clean = ' '.join(''.join(ch if ch.isprintable() else ' ' for ch in text).split())
    return clean[:limit - 1].rstrip() + '…' if len(clean) > limit else clean


def parse_playbook(slug: str, text: str) -> dict | None:
    """Parse an optional `title:` / `description:` header, with or without `---` fences."""
    lines = text.replace('\r\n', '\n').lstrip('\ufeff\n').split('\n')
    fenced = lines[0].strip() == '---'
    meta: dict[str, str] = {}
    start = 1 if fenced else 0
    if fenced and '---' not in (line.strip() for line in lines[1:]):
        return None
    for index in range(start, len(lines)):
        line = lines[index].strip()
        if fenced and line == '---':
            start = index + 1
            break
        match = _HEADER_RE.fullmatch(line)
        if match:
            meta[match.group(1).lower()] = match.group(2).strip().strip('"\'')
        elif not fenced:
            break
        start = index + 1
    prompt = '\n'.join(lines[start:]).strip()
    if not prompt:
        return None
    return {
        'slug': slug,
        'title': _one_line(meta.get('title', ''), 60) or slug.replace('-', ' ').title(),
        'description': _one_line(meta.get('description', '') or prompt.split('\n', 1)[0], 100),
        'prompt': prompt,
        'source': 'user',
    }


def _trusted(info: os.stat_result) -> bool:
    return info.st_uid == os.getuid() and not info.st_mode & stat.S_IWOTH


def _read_playbook(dir_fd: int, name: str) -> str | None:
    """Read one regular file owned by this user, never following a link."""
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dir_fd)
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or not _trusted(info) or info.st_size > MAX_PLAYBOOK_BYTES:
            return None
        with os.fdopen(fd, 'rb', closefd=False) as handle:
            raw = handle.read(MAX_PLAYBOOK_BYTES + 1)
        text = raw.decode('utf-8')
    except (OSError, UnicodeDecodeError):
        return None
    finally:
        os.close(fd)
    return text if len(raw) <= MAX_PLAYBOOK_BYTES and '\0' not in text else None


class PlaybookCatalog:
    """Built-in and user playbooks. Files are reread only when the folder changes."""

    def __init__(self, directory: Path | None = None, *, personal: bool = False):
        self.directory = Path(directory) if directory is not None else default_playbooks_dir()
        self.personal = bool(personal)
        self._lock = threading.Lock()
        self._signature: tuple | None = None
        self._user: list[dict] = []

    def all(self) -> list[dict]:
        user = self._load_user() if self.personal else []
        return [dict(p) for p in (*BUILTIN_PLAYBOOKS, *user)]

    def find(self, slug: str) -> dict | None:
        return next((p for p in self.all() if p['slug'] == slug), None)

    def expand(self, text: str) -> str | None:
        """Expand `/slug [topic]`, or return None when it names no playbook."""
        match = _COMMAND_RE.fullmatch((text or '').strip())
        playbook = self.find(match.group(1)) if match else None
        return expand_prompt(playbook['prompt'], match.group(2) or '') if playbook else None

    def _load_user(self) -> list[dict]:
        try:
            dir_fd = os.open(self.directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
        except OSError:
            return []
        try:
            if not _trusted(os.fstat(dir_fd)):
                return []
            entries = []
            with os.scandir(dir_fd) as listing:
                for entry in listing:
                    slug, ext = os.path.splitext(entry.name)
                    if ext != '.md' or not SLUG_RE.fullmatch(slug) or slug in _BUILTIN_SLUGS:
                        continue
                    info = entry.stat(follow_symlinks=False)
                    entries.append((slug, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns))
            entries.sort()
            signature = tuple(entries)
            with self._lock:
                if signature != self._signature:
                    self._user = self._read_all(dir_fd, [e[0] for e in entries])
                    self._signature = signature
                return list(self._user)
        except OSError:
            return []
        finally:
            os.close(dir_fd)

    @staticmethod
    def _read_all(dir_fd: int, slugs: list[str]) -> list[dict]:
        found: list[dict] = []
        budget = MAX_USER_TOTAL_BYTES
        for slug in slugs:
            text = _read_playbook(dir_fd, slug + '.md')
            playbook = parse_playbook(slug, text) if text else None
            if playbook is None:
                continue
            budget -= len(text.encode('utf-8'))
            if budget < 0 or len(found) == MAX_USER_PLAYBOOKS:
                break
            found.append(playbook)
        return found


def expand_prompt(prompt: str, topic: str = '') -> str:
    """Fill `{{topic}}`, or append the trailing text when the template has no placeholder."""
    topic = topic.strip()
    if _TOPIC in prompt:
        return prompt.replace(_TOPIC, topic or TOPIC_PLACEHOLDER)
    return f'{prompt}\n\n{topic}' if topic else prompt
