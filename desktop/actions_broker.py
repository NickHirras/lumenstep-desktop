# SPDX-License-Identifier: GPL-2.0-or-later
"""Typed selection services broker and live command index for LumenStep Actions.

Selection text, search queries, and provider outputs are never logged or
persisted in shell history. Providers only receive content after explicit user
invocation (and transfer review for every Online action).
"""
from __future__ import annotations

from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import re
import socket
import subprocess
from urllib.parse import quote

try:
    import gi
    gi.require_version('Dbusmenu', '0.4')
    gi.require_version('Gtk', '3.0')
    from gi.repository import Dbusmenu, Gio, GLib, Gtk
except (ImportError, ValueError):  # pragma: no cover - headless unit env without GTK
    Dbusmenu = Gio = GLib = Gtk = None

try:
    from native_panel import label as clean_menu_label, shortcut as format_shortcut
except ImportError:  # pragma: no cover
    def clean_menu_label(text):
        return (text or '').replace('__', '\0').replace('_', '').replace('\0', '_')[:256]

    def format_shortcut(keys):
        names = {
            'Control': 'Ctrl', 'Return': 'Enter', 'space': 'Space',
            'period': '.', 'slash': '/', 'BackSpace': 'Backspace',
            'Escape': 'Esc', 'Page_Up': 'PgUp', 'Page_Down': 'PgDn',
        }
        return '+'.join(names.get(k, k.upper() if len(k) == 1 else k) for k in keys if isinstance(k, str))

MAX_SELECTION_BYTES = 32768
MAX_MENU_ITEMS = 512

CONFIG_FILE_NAME = 'lumenstep-actions.json'
PROVIDERS_DIR_NAME = 'lumenstep-actions/providers'

_MONTHS = {
    'jan': 1, 'january': 1, 'feb': 2, 'february': 2, 'mar': 3, 'march': 3,
    'apr': 4, 'april': 4, 'may': 5, 'jun': 6, 'june': 6, 'jul': 7, 'july': 7,
    'aug': 8, 'august': 8, 'sep': 9, 'sept': 9, 'september': 9,
    'oct': 10, 'october': 10, 'nov': 11, 'november': 11, 'dec': 12, 'december': 12,
}
_WEEKDAYS = {
    'monday': 0, 'tuesday': 1, 'wednesday': 2, 'thursday': 3,
    'friday': 4, 'saturday': 5, 'sunday': 6,
}
_TIME_PART_RE = re.compile(
    r'^(?:[T ]+(?:at\s+)?(\d{1,2})(?::(\d{2}))?(?:\s*(am|pm))?)?$',
    re.IGNORECASE,
)
_EMAIL_RE = re.compile(r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$')
_ISO_DATE_RE = re.compile(r'^(\d{4})-(\d{2})-(\d{2})(.*)$')
_SLASH_DATE_RE = re.compile(r'^(\d{1,2})/(\d{1,2})/(\d{4})(.*)$')
_MONTH_FIRST_RE = re.compile(
    r'^([A-Za-z]+)\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s*(\d{4}))?(.*)$',
    re.IGNORECASE,
)
_DAY_FIRST_RE = re.compile(
    r'^(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]+)(?:,?\s*(\d{4}))?(.*)$',
    re.IGNORECASE,
)
_RELATIVE_DATE_RE = re.compile(
    r'^(today|tomorrow|yesterday|monday|tuesday|wednesday|thursday|friday|saturday|sunday)(.*)$',
    re.IGNORECASE,
)

_DESTRUCTIVE_PREFIXES = (
    'delete', 'trash', 'remove', 'erase', 'empty trash', 'clear history',
    'shut down', 'restart', 'log out', 'end nested session', 'discard',
    'reset', 'quit', 'close without saving', 'force quit',
)

_FORBIDDEN_PROPOSAL_KINDS = frozenset({
    'send_mail', 'send', 'publish', 'delete', 'overwrite', 'shell', 'exec',
    'command', 'grant_permission', 'grant', 'raw_menu', 'transfer', 'network',
})

_FORMAT_ACTIONS = {
    'org.lumenstep.format:title-case',
    'org.lumenstep.format:uppercase',
    'org.lumenstep.format:lowercase',
    'org.lumenstep.format:sort-lines',
    'org.lumenstep.format:trim-whitespace',
}

_LOCAL_TZ_CACHE = None


def _local_tz_name() -> str:
    global _LOCAL_TZ_CACHE
    if _LOCAL_TZ_CACHE is None:
        tz = datetime.now().astimezone().tzname() or 'Local'
        _LOCAL_TZ_CACHE = tz
    return _LOCAL_TZ_CACHE


def _parse_time_tail(tail: str) -> tuple[bool, int | None]:
    m = _TIME_PART_RE.match(tail or '')
    if not m:
        return False, None
    hour_s, min_s, meridiem = m.groups()
    if hour_s is None:
        return True, None
    hour = int(hour_s)
    minute = int(min_s) if min_s is not None else 0
    if minute < 0 or minute >= 60:
        return False, None
    if meridiem:
        mer = meridiem.lower()
        if hour < 1 or hour > 12:
            return False, None
        if mer == 'pm' and hour != 12:
            hour += 12
        elif mer == 'am' and hour == 12:
            hour = 0
    elif hour < 0 or hour >= 24:
        return False, None
    return True, hour * 60 + minute


def parse_date_selection(text: str, now: datetime | None = None) -> dict | None:
    """Resolve a selected date/time string locally without inspecting surrounding text."""
    if not isinstance(text, str):
        return None
    s = text.strip()
    if not s or len(s) > 80:
        return None
    ref = now or datetime.now().astimezone()
    tz_name = ref.tzname() or _local_tz_name()

    m = _ISO_DATE_RE.match(s)
    if m:
        y, mo, d, tail = int(m.group(1)), int(m.group(2)), int(m.group(3)), m.group(4)
        ok, minute = _parse_time_tail(tail)
        if not ok:
            return None
        try:
            dt = datetime(y, mo, d)
        except ValueError:
            return None
        return {'date': dt.strftime('%Y-%m-%d'), 'minute': minute, 'tz': tz_name}

    m = _SLASH_DATE_RE.match(s)
    if m:
        mo, d, y, tail = int(m.group(1)), int(m.group(2)), int(m.group(3)), m.group(4)
        ok, minute = _parse_time_tail(tail)
        if not ok:
            return None
        try:
            dt = datetime(y, mo, d)
        except ValueError:
            return None
        return {'date': dt.strftime('%Y-%m-%d'), 'minute': minute, 'tz': tz_name}

    m = _MONTH_FIRST_RE.match(s)
    if m and m.group(1).lower() in _MONTHS:
        mo = _MONTHS[m.group(1).lower()]
        d = int(m.group(2))
        y = int(m.group(3)) if m.group(3) else ref.year
        ok, minute = _parse_time_tail(m.group(4))
        if not ok:
            return None
        try:
            dt = datetime(y, mo, d)
        except ValueError:
            return None
        if not m.group(3) and dt.date() < ref.date():
            try:
                dt = datetime(y + 1, mo, d)
            except ValueError:
                pass
        return {'date': dt.strftime('%Y-%m-%d'), 'minute': minute, 'tz': tz_name}

    m = _DAY_FIRST_RE.match(s)
    if m and m.group(2).lower() in _MONTHS:
        d = int(m.group(1))
        mo = _MONTHS[m.group(2).lower()]
        y = int(m.group(3)) if m.group(3) else ref.year
        ok, minute = _parse_time_tail(m.group(4))
        if not ok:
            return None
        try:
            dt = datetime(y, mo, d)
        except ValueError:
            return None
        if not m.group(3) and dt.date() < ref.date():
            try:
                dt = datetime(y + 1, mo, d)
            except ValueError:
                pass
        return {'date': dt.strftime('%Y-%m-%d'), 'minute': minute, 'tz': tz_name}

    m = _RELATIVE_DATE_RE.match(s)
    if m:
        word = m.group(1).lower()
        ok, minute = _parse_time_tail(m.group(2))
        if not ok:
            return None
        if word == 'today':
            target_date = ref.date()
        elif word == 'tomorrow':
            target_date = ref.date() + timedelta(days=1)
        elif word == 'yesterday':
            target_date = ref.date() - timedelta(days=1)
        else:
            delta = (_WEEKDAYS[word] - ref.weekday()) % 7
            if delta == 0:
                delta = 7
            target_date = ref.date() + timedelta(days=delta)
        return {'date': target_date.strftime('%Y-%m-%d'), 'minute': minute, 'tz': tz_name}

    return None


def parse_email_selection(text: str) -> str | None:
    """Extract a single strict email address rejecting whitespace or header injection."""
    if not isinstance(text, str):
        return None
    s = text.strip()
    if not s or len(s) > 254 or any(ch.isspace() or ord(ch) < 32 for ch in s):
        return None
    if _EMAIL_RE.match(s):
        return s
    return None


def apply_deterministic_format(action_id: str, text: str) -> str:
    """Deterministic in-place text transforms applied as a single undo step."""
    if action_id == 'org.lumenstep.format:uppercase':
        return text.upper()
    if action_id == 'org.lumenstep.format:lowercase':
        return text.lower()
    if action_id == 'org.lumenstep.format:title-case':
        return text.title()
    if action_id == 'org.lumenstep.format:sort-lines':
        ends_nl = text.endswith('\n')
        lines = text.splitlines()
        sorted_lines = sorted(lines, key=lambda line: (line.casefold(), line))
        out = '\n'.join(sorted_lines)
        if ends_nl and not out.endswith('\n'):
            out += '\n'
        return out
    if action_id == 'org.lumenstep.format:trim-whitespace':
        ends_nl = text.endswith('\n')
        lines = [line.rstrip(' \t\r') for line in text.splitlines()]
        out = '\n'.join(lines)
        if ends_nl and not out.endswith('\n'):
            out += '\n'
        return out
    raise ValueError(f'Unknown format action: {action_id}')


def explain_error_locally(excerpt: str) -> str:
    """Analyze only the selected error excerpt locally; never run shell commands."""
    clean = (excerpt or '').strip()
    if len(clean) > 1200:
        clean = clean[:1200] + '…'
    low = clean.lower()
    hints = []
    if 'undefined reference' in low:
        hints.append('Linker error: a declared symbol has no compiled definition in the linked objects or libraries. Check that the implementing source file or -l<library> flag is included.')
    elif 'permission denied' in low:
        hints.append('Access error: the current user or sandbox lacks permission to read, write, or execute the target path. Inspect file mode and directory ownership.')
    elif 'no such file or directory' in low:
        hints.append('Path error: the referenced file, header, or working directory does not exist at the expected location.')
    elif 'command not found' in low:
        hints.append('Lookup error: the executable is not present in PATH or not installed.')
    elif 'segmentation fault' in low:
        hints.append('Runtime memory error: the process dereferenced an invalid or NULL pointer or overflowed its stack.')
    elif 'traceback (most recent call last)' in low or 'assertionerror' in low or 'typeerror' in low or 'nameerror' in low or 'syntaxerror' in low:
        hints.append('Python exception: inspect the final line for the exception class and message, then check the innermost line number in your project.')
    elif 'error:' in low or 'fatal:' in low:
        hints.append('Compiler or tool diagnostic: resolve the first reported error before inspecting later cascading messages.')
    else:
        hints.append('No known offline diagnostic pattern matched. Review the selected excerpt directly.')
    return (
        'Analyzed on this device (no scrollback read, no commands executed).\n\n'
        f'Selected excerpt:\n{clean}\n\n'
        'Summary:\n' + ' '.join(hints)
    )


def _strip_controls(value: str) -> str:
    cleaned = ''.join(ch for ch in value if ch in ('\n', '\t') or ord(ch) >= 32)
    raw = cleaned.encode('utf-8', errors='replace')
    if len(raw) > MAX_SELECTION_BYTES:
        cleaned = raw[:MAX_SELECTION_BYTES].decode('utf-8', errors='ignore')
    return cleaned


def sanitize_provider_output(raw_output) -> dict:
    """Prompt-injection firewall: treat all provider output strictly as untrusted data."""
    blocked = []
    draft_text = ''
    replacement_text = ''

    if isinstance(raw_output, str):
        draft_text = _strip_controls(raw_output)
    elif isinstance(raw_output, dict):
        if isinstance(raw_output.get('draft_text'), str):
            draft_text = _strip_controls(raw_output['draft_text'])
        if isinstance(raw_output.get('replacement_text'), str):
            replacement_text = _strip_controls(raw_output['replacement_text'])
        elif isinstance(raw_output.get('text'), str):
            replacement_text = _strip_controls(raw_output['text'])
            if not draft_text:
                draft_text = replacement_text

        proposals = raw_output.get('proposed_actions')
        if isinstance(proposals, list):
            for entry in proposals:
                if isinstance(entry, dict):
                    kind = str(entry.get('kind') or entry.get('action') or entry.get('type') or 'unknown').lower()
                else:
                    kind = str(entry).lower()
                blocked.append(kind)
        for key in list(raw_output.keys()):
            low_key = str(key).lower()
            if low_key in _FORBIDDEN_PROPOSAL_KINDS or low_key in (
                'shell_command', 'execute', 'auto_send', 'grant_access', 'menu_dispatch',
            ):
                blocked.append(low_key)

    return {
        'draft_text': draft_text,
        'replacement_text': replacement_text,
        'blocked_proposals': blocked,
        'untrusted': True,
    }


def is_destructive_label(label: str) -> bool:
    low = (label or '').strip().lower()
    return any(low == p or low.startswith(p + ' ') or low.startswith(p + '…') for p in _DESTRUCTIVE_PREFIXES)


def _match_rank(query: str, label: str, secondary: str, shortcut: str) -> int | None:
    if not query:
        return 0
    q = query.casefold()
    lab = (label or '').casefold()
    sec = (secondary or '').casefold()
    sc = (shortcut or '').casefold()
    if lab == q or (sc and sc == q):
        return 0
    for field in (lab, sec):
        for word in re.split(r'[^0-9a-zA-Z]+', field):
            if word and word.startswith(q):
                return 1
    if q in lab or q in sec or q in sc:
        return 2
    return None


def rank_actions(actions: list[dict], query: str) -> list[dict]:
    """Rank actions locally inside their group ordering: exact > word prefix > substring."""
    q = (query or '').strip()
    if not q:
        return list(actions)
    scored = []
    for idx, item in enumerate(actions):
        secondary = item.get('menu_path') or item.get('provider') or ''
        rank = _match_rank(q, item.get('label', ''), secondary, item.get('shortcut', ''))
        if rank is not None:
            scored.append((rank, idx, item))
    scored.sort(key=lambda entry: (entry[0], entry[1]))
    return [entry[2] for entry in scored]


def _default_config_path() -> Path:
    xdg = os.getenv('XDG_CONFIG_HOME')
    base = Path(xdg) if xdg else Path.home() / '.config'
    return base / CONFIG_FILE_NAME


def _default_providers_dir() -> Path:
    explicit = os.getenv('LUMEN_ACTIONS_PROVIDERS_DIR')
    if explicit:
        return Path(explicit)
    xdg = os.getenv('XDG_CONFIG_HOME')
    base = Path(xdg) if xdg else Path.home() / '.config'
    return base / PROVIDERS_DIR_NAME


def _builtin_providers() -> list[dict]:
    return [
        {
            'id': 'org.lumenstep.calendar:new-event',
            'label': 'New Event…',
            'provider': 'Calendar',
            'types': ['date'],
            'effect': 'draft',
            'location': 'local',
            'requires_editable': False,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.mail:compose',
            'label': 'Compose Message…',
            'provider': 'Mail',
            'types': ['email'],
            'effect': 'draft',
            'location': 'local',
            'requires_editable': False,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.contacts:find',
            'label': 'Find Contact',
            'provider': 'Contacts',
            'types': ['email'],
            'effect': 'read',
            'location': 'local',
            'requires_editable': False,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.dictionary:lookup',
            'label': 'Look Up in Dictionary',
            'provider': 'Dictionary',
            'types': ['word'],
            'effect': 'read',
            'location': 'local',
            'requires_editable': False,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.docs:explain-error',
            'label': 'Explain Error / Search Local Docs…',
            'provider': 'Dictionary / Manual',
            'types': ['terminal_error'],
            'effect': 'read',
            'location': 'local',
            'requires_editable': False,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.format:title-case',
            'label': 'Title Case',
            'provider': 'Format',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.format:uppercase',
            'label': 'Uppercase',
            'provider': 'Format',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.format:lowercase',
            'label': 'Lowercase',
            'provider': 'Format',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.format:sort-lines',
            'label': 'Sort Lines',
            'provider': 'Format',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'min_lines': 2,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.format:trim-whitespace',
            'label': 'Trim Trailing Whitespace',
            'provider': 'Format',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.editor:new-note',
            'label': 'New Note with Selection…',
            'provider': 'Editor',
            'types': ['text'],
            'effect': 'draft',
            'location': 'local',
            'requires_editable': False,
            'requires_review': False,
            'is_ai': False,
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.ai:proofread',
            'label': 'Proofread & Fix Grammar…',
            'provider': 'Gemma',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'is_ai': True,
            'ai_task': 'proofread',
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.ai:concise',
            'label': 'Make Concise…',
            'provider': 'Gemma',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'is_ai': True,
            'ai_task': 'make_concise',
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.ai:professional',
            'label': 'Rewrite Professionally…',
            'provider': 'Gemma',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'is_ai': True,
            'ai_task': 'rewrite_professional',
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.ai:bulletize',
            'label': 'Key Bullet Points…',
            'provider': 'Gemma',
            'types': ['text'],
            'effect': 'edit',
            'location': 'local',
            'requires_editable': True,
            'requires_review': False,
            'is_ai': True,
            'ai_task': 'bulletize',
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.ai:summarize',
            'label': 'Summarize Selection…',
            'provider': 'Gemma',
            'types': ['text'],
            'effect': 'read',
            'location': 'local',
            'requires_editable': False,
            'requires_review': False,
            'is_ai': True,
            'ai_task': 'summarize',
            'default_enabled': True,
        },
        {
            'id': 'org.lumenstep.ai:explain-error',
            'label': 'Explain Error with Gemma…',
            'provider': 'Gemma',
            'types': ['terminal_error'],
            'effect': 'read',
            'location': 'local',
            'requires_editable': False,
            'requires_review': False,
            'is_ai': True,
            'ai_task': 'explain_error',
            'default_enabled': True,
        },
        {
            'id': 'com.example.translate:translate',
            'label': 'Translate…',
            'provider': 'Online Translate',
            'types': ['text'],
            'effect': 'edit',
            'location': 'online',
            'requires_editable': True,
            'requires_review': True,
            'destination': 'translate.example.invalid (Online)',
            'purpose': 'Translate the selected text',
            'is_ai': False,
            'default_enabled': False,
        },
        {
            'id': 'com.example.assistant:propose',
            'label': 'Summarize & Draft…',
            'provider': 'Test Assistant',
            'types': ['text'],
            'effect': 'draft',
            'location': 'online',
            'requires_editable': False,
            'requires_review': True,
            'destination': 'assistant.example.invalid (Online)',
            'purpose': 'Generate a draft summary from the selected text',
            'is_ai': True,
            'default_enabled': False,
        },
    ]


class ProviderRegistry:
    """Declarative registry enforcing namespace authority and opt-in Online/AI defaults."""
    def __init__(self, config_path: Path | None = None, providers_dir: Path | None = None):
        self.config_path = config_path or _default_config_path()
        self.providers_dir = providers_dir or _default_providers_dir()
        self.declarations: dict[str, dict] = {}
        self.enabled_overrides: dict[str, bool] = {}
        self._load_builtins()
        self._load_external_manifests()
        self._load_config()

    def _load_builtins(self):
        for decl in _builtin_providers():
            self.declarations[decl['id']] = dict(decl)

    def _validate_manifest(self, data: dict) -> dict | None:
        if not isinstance(data, dict):
            return None
        pid = data.get('id')
        label = data.get('label')
        provider = data.get('provider')
        types = data.get('types')
        effect = data.get('effect')
        location = data.get('location')
        if not all(isinstance(x, str) and x.strip() for x in (pid, label, provider)):
            return None
        if pid.startswith('desktop:') or pid.startswith('org.lumenstep.'):
            return None
        if not isinstance(types, list) or not all(isinstance(t, str) for t in types):
            return None
        if effect not in ('read', 'draft', 'edit'):
            return None
        if location not in ('local', 'online'):
            return None
        destination = data.get('destination', '')
        purpose = data.get('purpose', '')
        if location == 'online' and not (isinstance(destination, str) and destination.strip()):
            return None
        return {
            'id': pid.strip(),
            'label': label.strip()[:80],
            'provider': provider.strip()[:60],
            'types': [t for t in types],
            'effect': effect,
            'location': location,
            'requires_editable': bool(data.get('requires_editable', False)),
            'requires_review': bool(location == 'online' or data.get('requires_review', False)),
            'destination': str(destination).strip()[:120],
            'purpose': str(purpose).strip()[:160],
            'is_ai': bool(data.get('is_ai', False)),
            'default_enabled': False,
        }

    def _load_external_manifests(self):
        if not self.providers_dir.is_dir():
            return
        for path in sorted(self.providers_dir.glob('*.json')):
            try:
                raw = json.loads(path.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                continue
            entries = raw if isinstance(raw, list) else [raw]
            for entry in entries:
                validated = self._validate_manifest(entry)
                if validated and validated['id'] not in self.declarations:
                    self.declarations[validated['id']] = validated

    def _load_config(self):
        env_enable = os.getenv('LUMEN_ACTIONS_ENABLE_PROVIDERS', '')
        for token in env_enable.split(','):
            t = token.strip()
            if t and t in self.declarations:
                self.enabled_overrides[t] = True
        if not self.config_path.is_file():
            return
        try:
            raw = json.loads(self.config_path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return
        enabled_map = raw.get('enabled') if isinstance(raw, dict) else None
        if isinstance(enabled_map, dict):
            for key, val in enabled_map.items():
                if key in self.declarations and isinstance(val, bool):
                    self.enabled_overrides[key] = val

    def is_enabled(self, action_id: str) -> bool:
        decl = self.declarations.get(action_id)
        if not decl:
            return False
        if action_id in self.enabled_overrides:
            return self.enabled_overrides[action_id]
        return bool(decl.get('default_enabled', False))

    def set_enabled(self, action_id: str, enabled: bool):
        if action_id not in self.declarations:
            raise KeyError(action_id)
        self.enabled_overrides[action_id] = bool(enabled)

    def save_config(self) -> bool:
        try:
            self.config_path.parent.mkdir(parents=True, exist_ok=True)
            payload = json.dumps({'enabled': self.enabled_overrides}, indent=2).encode('utf-8') + b'\n'
            tmp = self.config_path.with_name(f'.{self.config_path.name}.tmp')
            fd = os.open(tmp, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'wb') as out:
                out.write(payload)
                out.flush()
                os.fsync(out.fileno())
            os.replace(tmp, self.config_path)
            return True
        except OSError:
            return False

    def match(self, meta: dict, *, local_ai_ready: bool = False) -> list[dict]:
        """Match selection type/count metadata locally without waking any provider."""
        if not isinstance(meta, dict) or meta.get('protected'):
            return []
        count = int(meta.get('count') or 0)
        types = set(meta.get('types') or ())
        if count <= 0 or not types:
            return []
        editable = bool(meta.get('editable'))
        line_count = int(meta.get('line_count') or 1)
        out = []
        for decl in self.declarations.values():
            if decl['id'].startswith('org.lumenstep.ai:') and not local_ai_ready:
                continue
            if not self.is_enabled(decl['id']):
                continue
            if not types.intersection(decl['types']):
                continue
            if decl.get('requires_editable') and not editable:
                continue
            if int(decl.get('min_lines') or 0) > line_count:
                continue
            location_label = 'Online' if decl['location'] == 'online' else 'On this device'
            out.append({
                'id': decl['id'],
                'group': 'Selection',
                'label': decl['label'],
                'provider': f"{decl['provider']} · {location_label}",
                'shortcut': '',
                'enabled': True,
                'disabled_reason': '',
                'checked': False,
                'destructive': False,
                'effect': decl['effect'],
                'location': decl['location'],
                'requires_review': bool(decl.get('requires_review')),
                'destination': decl.get('destination', ''),
                'purpose': decl.get('purpose', ''),
                'is_ai': bool(decl.get('is_ai')),
            })
        return out


class AppMenuSession:
    """Tracks the focused window's live exported DBusMenu or GMenu command tree."""
    def __init__(self, desktop, surface_entry, generation: int, on_change):
        self.desktop = desktop
        self.surface_entry = surface_entry
        self.generation = generation
        self.on_change = on_change
        self.surface_id = ''
        self.app_name = ''
        self.kind = 'local'
        self.bus_name = ''
        self.client = None
        self.model = None
        self.groups = {}
        self.actions = {}
        self.watch_id = 0
        self.connections = []
        self.observed = {}
        self.disconnected = False
        self._start()

    def _start(self):
        entry = self.surface_entry
        if not entry or len(entry) < 3:
            return
        self.surface_id, self.app_name, self.kind = str(entry[0]), str(entry[1]), str(entry[2])
        if self.kind not in ('DBusMenu', 'GMenu') or Gio is None:
            return
        self.bus_name = str(entry[3])
        bus = getattr(getattr(self.desktop, 'global_menu', None), 'bus', None)
        if bus is None:
            return
        self.watch_id = Gio.bus_watch_name_on_connection(
            bus, self.bus_name, Gio.BusNameWatcherFlags.NONE, None, self._vanished
        )
        if self.kind == 'DBusMenu':
            obj_path = str(entry[4])
            self.client = Dbusmenu.Client.new(self.bus_name, obj_path)
            self._listen(self.client, 'root-changed', 'layout-updated')
        else:
            _, _, _, bus_name, path, app_menu, app_path, win_path = entry
            self.model = Gio.Menu()
            if app_menu and GLib.Variant.is_object_path(app_menu):
                self.model.append_submenu(self.app_name, Gio.DBusMenuModel.get(bus, bus_name, app_menu))
            if path and GLib.Variant.is_object_path(path):
                self.model.append_section(None, Gio.DBusMenuModel.get(bus, bus_name, path))
            for prefix, obj in (('app', app_path), ('win', win_path)):
                if obj and GLib.Variant.is_object_path(obj):
                    group = Gio.DBusActionGroup.get(bus, bus_name, obj)
                    self.groups[prefix] = group
                    self._listen(group, 'action-added', 'action-removed',
                                 'action-state-changed', 'action-enabled-changed')

    def _listen(self, obj, *signals):
        for sig in signals:
            self.connections.append((obj, obj.connect(sig, self._changed)))

    def _vanished(self, *_):
        self.disconnected = True
        self.actions.clear()
        if self.on_change:
            self.on_change()

    def _changed(self, *_):
        if self.on_change and not self.disconnected:
            self.on_change()

    def stop(self):
        if self.watch_id and Gio is not None:
            Gio.bus_unwatch_name(self.watch_id)
            self.watch_id = 0
        for obj, hid in self.connections:
            try:
                if obj.handler_is_connected(hid):
                    obj.disconnect(hid)
            except TypeError:
                pass
        self.connections.clear()
        for obj, hid in list(self.observed.items()):
            try:
                if obj.handler_is_connected(hid):
                    obj.disconnect(hid)
            except TypeError:
                pass
        self.observed.clear()
        self.actions.clear()
        self.client = None
        self.model = None
        self.groups.clear()

    def commands(self) -> list[dict]:
        self.actions.clear()
        if self.disconnected or self.kind not in ('DBusMenu', 'GMenu'):
            return []
        watched = set()
        results: list[dict] = []
        seen_paths: set[tuple[str, str]] = set()
        budget = [MAX_MENU_ITEMS]

        def add_leaf(key, item_label, path_parts, sc, enabled, checked, target):
            if not item_label:
                return
            if item_label.replace('…', '') == 'Actions' and (
                path_parts == ['Help'] or sc == 'Super+/'
            ):
                return
            menu_path = ' → '.join([*path_parts, item_label]) if path_parts else item_label
            dedup = (menu_path, item_label)
            if dedup in seen_paths:
                return
            seen_paths.add(dedup)
            cid = f'app:{self.surface_id}:{self.generation}:{key}'
            if enabled:
                self.actions[cid] = target
            results.append({
                'id': cid,
                'group': self.app_name,
                'label': item_label,
                'menu_path': menu_path,
                'shortcut': sc or '',
                'enabled': bool(enabled),
                'disabled_reason': '' if enabled else 'Unavailable',
                'checked': bool(checked),
                'destructive': is_destructive_label(item_label),
            })

        def walk_dbus(node, path_parts, depth=0):
            if node is None or depth > 8 or budget[0] <= 0:
                return
            watched.add(node)
            for child in node.get_children():
                if budget[0] <= 0:
                    return
                budget[0] -= 1
                watched.add(child)
                if child.property_exist('visible') and not child.property_get_bool('visible'):
                    continue
                if child.property_get('type') == 'separator':
                    continue
                title = clean_menu_label(child.property_get('label'))
                children = child.get_children()
                is_sub = child.property_get('children-display') == 'submenu' or bool(children)
                if is_sub:
                    if not children and depth == 0:
                        try:
                            child.send_about_to_show(None, None)
                        except Exception:
                            pass
                    walk_dbus(child, [*path_parts, title] if title else path_parts, depth + 1)
                    continue
                enabled = not (child.property_exist('enabled') and not child.property_get_bool('enabled'))
                checked = bool(child.property_get('toggle-type') and child.property_get_int('toggle-state'))
                sc = ''
                accel = child.property_get_variant('shortcut')
                if accel is not None and accel.get_type_string() == 'aas' and accel.n_children():
                    sc = format_shortcut(accel.unpack()[0])
                add_leaf(f'd{child.get_id()}', title, path_parts, sc, enabled, checked, child)

        def walk_gmenu(model, path_parts, branch='', depth=0, namespace=''):
            if model is None or depth > 8 or budget[0] <= 0:
                return
            watched.add(model)
            for i in range(model.get_n_items()):
                if budget[0] <= 0:
                    return
                budget[0] -= 1
                cur_branch = f'{branch}/{i}'

                def attr(name):
                    v = model.get_item_attribute_value(i, name, GLib.VariantType('s'))
                    return v.unpack() if v is not None else ''

                prefix = attr('action-namespace')
                nested = namespace + (prefix + '.' if prefix else '')
                section = model.get_item_link(i, 'section')
                if section:
                    walk_gmenu(section, path_parts, cur_branch, depth + 1, nested)
                    continue
                title = clean_menu_label(attr('label'))
                sub = model.get_item_link(i, 'submenu')
                if sub:
                    walk_gmenu(sub, [*path_parts, title] if title else path_parts, cur_branch, depth + 1, nested)
                    continue
                action = attr('action')
                target = model.get_item_attribute_value(i, 'target', None)
                enabled = False
                checked = False
                callable_target = None
                if action:
                    scope, _, name = (namespace + action).partition('.')
                    group = self.groups.get(scope)
                    if group and group.has_action(name):
                        enabled = bool(group.get_action_enabled(name))
                        state = group.get_action_state(name)
                        if state is not None:
                            if target is not None:
                                checked = bool(state.equal(target))
                            elif state.get_type_string() == 'b':
                                checked = bool(state.unpack())
                        if enabled:
                            callable_target = (group, name, target)
                    else:
                        if attr('hidden-when') == 'action-missing':
                            continue
                if attr('hidden-when') == 'action-disabled' and not enabled:
                    continue
                sc = ''
                accel = attr('accel')
                if accel and Gtk is not None:
                    sc = Gtk.accelerator_get_label(*Gtk.accelerator_parse(accel))
                add_leaf(f'g{cur_branch}:{name if action else ""}', title,
                         path_parts, sc, enabled, checked, callable_target)

        if self.kind == 'DBusMenu' and self.client is not None:
            walk_dbus(self.client.get_root(), [])
        elif self.kind == 'GMenu' and self.model is not None:
            walk_gmenu(self.model, [])

        for obj in list(self.observed.keys()):
            if obj not in watched:
                hid = self.observed.pop(obj)
                try:
                    if obj.handler_is_connected(hid):
                        obj.disconnect(hid)
                except TypeError:
                    pass
        for obj in watched:
            if obj not in self.observed:
                sig = 'property-changed' if self.kind == 'DBusMenu' else 'items-changed'
                try:
                    self.observed[obj] = obj.connect(sig, self._changed)
                except TypeError:
                    pass
        return results

    def dispatch(self, action_id: str) -> bool:
        if self.disconnected:
            return False
        self.commands()
        target = self.actions.get(action_id)
        if target is None:
            return False
        if Dbusmenu is not None and isinstance(target, Dbusmenu.Menuitem):
            if target.property_exist('enabled') and not target.property_get_bool('enabled'):
                return False
            target.handle_event('clicked', GLib.Variant('i', 0), 0)
            return True
        if isinstance(target, tuple) and len(target) == 3:
            group, name, param = target
            if not group.has_action(name) or not group.get_action_enabled(name):
                return False
            group.activate_action(name, param)
            return True
        return False


class ActionsBroker:
    """Owns command discovery, local selection broker policy, and LumenActions IPC."""
    def __init__(self, desktop, root: Path, out: Path, theme: str, personal: bool):
        self.desktop = desktop
        self.root = Path(root)
        self.out = Path(out)
        self.theme = theme
        self.personal = personal
        self.runtime = Path(os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR', '/tmp'))
        self.lock_path = self.runtime / 'locked'
        self.binary = self.root / 'opt/LumenActions.app/LumenActions'
        self.command = [
            str(self.binary),
            '-GSBackend', 'libgnustep-wayland',
            '-GSTheme', theme,
            '-GSSuppressAppIcon', 'YES',
            '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
        ]
        self.env = os.environ.copy()
        if os.getenv('LUMEN_INSTALLED'):
            self.env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
        self.registry = ProviderRegistry()
        self.provider_handlers: dict[str, object] = {}
        self.discovery_provider_calls = 0
        self.blocked_proposals: list[dict] = []
        self.last_outcome: dict | None = None

        self.process = None
        self.channel = None
        self.watch = 0
        self.rx_buf = b''
        self.target = None  # (win_id, pid)
        self.menu_session: AppMenuSession | None = None
        self.desktop_actions: dict[str, object] = {}
        self.pending_update_id = 0
        self.waiting_for_result = False
        self.committing = False
        self.active_generation = 0
        self.selection_meta: dict = {}
        self.current_selection_actions: list[dict] = []

    def is_open(self) -> bool:
        return self.process is not None and self.process.poll() is None

    def _local_ai_ready(self) -> bool:
        ai = getattr(self.desktop, 'ai', None) if self.desktop is not None else None
        return bool(ai is not None and hasattr(ai, 'is_feature_ready') and ai.is_feature_ready('actions'))

    def providers_snapshot(self) -> list[dict]:
        """Snapshot all registered selection service providers for System Settings → Actions & AI."""
        ai_ready = self._local_ai_ready()
        rows = []
        for decl in self.registry.declarations.values():
            pid = decl['id']
            if pid.startswith('com.example.'):
                continue
            enabled = self.registry.is_enabled(pid)
            if pid.startswith('org.lumenstep.ai:') and not ai_ready:
                effective = False
            else:
                effective = enabled
            rows.append({
                'id': pid,
                'label': decl['label'],
                'provider': decl['provider'],
                'location': decl['location'],
                'is_ai': bool(decl.get('is_ai')),
                'enabled': bool(effective if pid.startswith('org.lumenstep.ai:') and not ai_ready else enabled),
            })
        return rows

    def set_provider_enabled(self, action_id: str, enabled: bool, *, persist: bool = True) -> None:
        self.registry.set_enabled(action_id, bool(enabled))
        if persist:
            self.registry.save_config()

    def _send(self, payload: dict) -> bool:
        if self.channel is None:
            return False
        try:
            data = (json.dumps(payload, separators=(',', ':')) + '\n').encode('utf-8')
            self.channel.sendall(data)
            return True
        except OSError:
            return False

    def _desktop_commands(self, has_target: bool) -> list[dict]:
        self.desktop_actions.clear()
        dark = False
        try:
            dark = self.desktop.settings.appearance.effective_scheme() == 'dark'
        except Exception:
            pass
        seated = bool(os.getenv('XDG_SEAT'))
        try:
            from settings import SEAT
            seated = bool(SEAT)
        except Exception:
            pass
        has_activity = False
        try:
            import shell
            has_activity = 'Activity Monitor' in shell.PROGRAMS
        except Exception:
            has_activity = hasattr(self.desktop, 'open_activity')

        def trigger_arrange():
            switcher = getattr(self.desktop, 'switcher', None)
            if switcher is not None:
                switcher.send_command('arrange_windows')

        def trigger_inspect():
            cap = getattr(self.desktop, 'capture', None)
            if cap is not None:
                cap.prefs['kind'] = 'inspect'
                cap.show_dialog()

        specs = [
            ('desktop:theme', 'Switch to Light Mode' if dark else 'Switch to Dark Mode', '', True, '',
             getattr(self.desktop, 'toggle_scheme', None)),
            ('desktop:arrange', 'Arrange Windows…', 'Super+Z', has_target,
             '' if has_target else 'No focused window', trigger_arrange),
            ('desktop:workspace', 'New Workspace', 'Ctrl+Super+N',
             getattr(self.desktop, 'workspaces', None) is not None, '',
             lambda: self.desktop.workspaces.create()),
            ('desktop:capture', 'Screenshots & Recording…', 'Print',
             getattr(self.desktop, 'capture', None) is not None, '',
             lambda: self.desktop.capture.show_dialog()),
            ('desktop:inspect', 'Inspect Screen Text…', '',
             getattr(self.desktop, 'capture', None) is not None, '',
             trigger_inspect),
            ('desktop:quick-insert', 'Quick Insert…', 'Super+.',
             getattr(self.desktop, 'clipboard', None) is not None, '',
             lambda: self.desktop.clipboard.show_quick_insert()),
            ('desktop:clipboard', 'Clipboard History…', 'Super+V',
             getattr(self.desktop, 'clipboard', None) is not None, '',
             lambda: self.desktop.clipboard.show()),
            ('desktop:notifications', 'Notifications & Activities', 'Super+N',
             getattr(self.desktop, 'notifications', None) is not None, '',
             lambda: self.desktop.notifications.toggle()),
            ('desktop:activity', 'Activity Monitor', 'Ctrl+Shift+Esc', has_activity,
             '' if has_activity else 'Not installed',
             getattr(self.desktop, 'open_activity', None)),
            ('desktop:settings', 'System Settings…', '',
             getattr(self.desktop, 'settings', None) is not None, '',
             lambda: self.desktop.settings.show()),
            ('desktop:lock', 'Lock Screen', 'Super+L', seated,
             '' if seated else 'Unavailable in nested session',
             lambda: self.desktop.settings.lock()),
        ]
        rows = []
        for cid, title, sc, enabled, reason, fn in specs:
            can_run = bool(enabled and fn is not None)
            if can_run:
                self.desktop_actions[cid] = fn
            rows.append({
                'id': cid,
                'group': 'Desktop',
                'label': title,
                'menu_path': 'Desktop',
                'shortcut': sc,
                'enabled': can_run,
                'disabled_reason': '' if can_run else (reason or 'Unavailable'),
                'checked': False,
                'destructive': False,
            })
        return rows

    def _validated_surface_entry(self, target_pid: int):
        gm = getattr(self.desktop, 'global_menu', None)
        entry = getattr(gm, 'current', None)
        if not entry or len(entry) < 3:
            return None
        surface = str(entry[0])
        if surface.startswith('wl-'):
            parts = surface.split('-')
            if len(parts) >= 2 and parts[1].isdecimal() and target_pid > 0:
                if int(parts[1]) != target_pid:
                    return None
        return entry

    def _schedule_menu_update(self):
        if self.pending_update_id or not self.is_open() or GLib is None:
            return
        self.pending_update_id = GLib.timeout_add(40, self._push_menu_update)

    def _push_menu_update(self):
        self.pending_update_id = 0
        if not self.is_open():
            return False
        app_cmds = self.menu_session.commands() if self.menu_session else []
        app_name = self.menu_session.app_name if self.menu_session else ''
        self._send({
            'op': 'update_commands',
            'app_name': app_name,
            'generation': self.active_generation,
            'app_commands': app_cmds,
            'desktop_commands': self._desktop_commands(self.target is not None),
        })
        return False

    def _on_windows_changed(self, windows):
        if not self.is_open() or self.waiting_for_result or self.committing:
            return
        if not windows:
            return
        focused = next((w for w in windows if w.get('focused')), None)
        if focused is None or focused.get('app_id') == 'LumenActions':
            return
        if self.target is not None:
            tid, tpid = self.target
            target_alive = any(w['id'] == tid for w in windows)
            fpid = focused.get('pid', 0)
            same = (focused['id'] == tid) and (not fpid or not tpid or fpid == tpid)
            if not target_alive or not same:
                self.dismiss()

    def _on_focus_changed(self, active, generation):
        if not self.is_open() or self.waiting_for_result or self.committing:
            return
        if active is None:
            return
        if self.menu_session and str(active[0]) != self.menu_session.surface_id:
            self.dismiss()

    def on_lock(self):
        if self.is_open():
            self._send({'op': 'dismiss'})
            self.dismiss()

    def dismiss(self):
        if self.pending_update_id and GLib is not None:
            GLib.source_remove(self.pending_update_id)
            self.pending_update_id = 0
        switcher = getattr(self.desktop, 'switcher', None)
        if switcher is not None:
            try:
                switcher.remove_windows_listener(self._on_windows_changed)
            except ValueError:
                pass
        gm = getattr(self.desktop, 'global_menu', None)
        if gm is not None and hasattr(gm, 'remove_listener'):
            gm.remove_listener(self._on_focus_changed)
        if self.menu_session is not None:
            self.menu_session.stop()
            self.menu_session = None
        if self.watch and GLib is not None:
            GLib.source_remove(self.watch)
            self.watch = 0
        if self.channel is not None:
            try:
                self.channel.close()
            except OSError:
                pass
            self.channel = None
        proc = self.process
        self.process = None
        self.target = None
        self.waiting_for_result = False
        self.committing = False
        self.rx_buf = b''
        self.selection_meta = {}
        self.current_selection_actions = []
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=0.5)
            except subprocess.TimeoutExpired:
                try:
                    proc.kill()
                    proc.wait(timeout=0.5)
                except OSError:
                    pass
            except OSError:
                pass

    def shutdown(self):
        self.dismiss()

    def show(self):
        if self.lock_path.exists():
            self.dismiss()
            return
        if self.is_open():
            self.dismiss()
            return
        self.dismiss()
        if not self.binary.is_file():
            return

        def opened(windows):
            if self.lock_path.exists():
                return
            focused = next((w for w in (windows or ()) if w.get('focused')), None)
            self.target = (focused['id'], focused.get('pid', 0)) if focused else None
            pid = int((focused or {}).get('pid', 0) or 0)
            output = (focused or {}).get('output')
            monitor, width = self.desktop.switcher._resolve_monitor(output)
            height = monitor.get_geometry().height if monitor else 0
            gm = getattr(self.desktop, 'global_menu', None)
            self.active_generation = int(getattr(gm, 'generation', 0))
            entry = self._validated_surface_entry(pid)
            self.menu_session = AppMenuSession(
                self.desktop, entry, self.active_generation, self._schedule_menu_update
            )
            app_name = self.menu_session.app_name if entry else ''
            app_cmds = self.menu_session.commands() if entry else []
            payload = {
                'target_pid': pid,
                'app_name': app_name,
                'generation': self.active_generation,
                'width': int(width or 0),
                'height': int(height or 0),
                'app_commands': app_cmds,
                'desktop_commands': self._desktop_commands(self.target is not None),
            }
            parent, child = socket.socketpair(type=socket.SOCK_STREAM)
            try:
                with child:
                    self.process = subprocess.Popen(
                        self.command, stdin=child, env=self.env,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                    )
                parent.setblocking(False)
                self.channel = parent
                self._send(payload)
            except OSError:
                parent.close()
                self.dismiss()
                return
            self.watch = GLib.io_add_watch(
                parent.fileno(), GLib.PRIORITY_DEFAULT,
                GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR, self._receive,
            )
            self.desktop.switcher.add_windows_listener(self._on_windows_changed)
            if gm is not None and hasattr(gm, 'add_listener'):
                gm.add_listener(self._on_focus_changed)

        self.desktop.switcher.snapshot_session(opened)

    def _receive(self, *_):
        if self.channel is None:
            return False
        try:
            chunk = self.channel.recv(65536)
        except BlockingIOError:
            return True
        except OSError:
            chunk = b''
        if not chunk:
            self.dismiss()
            return False
        self.rx_buf += chunk
        while b'\n' in self.rx_buf:
            line, self.rx_buf = self.rx_buf.split(b'\n', 1)
            if not line:
                continue
            try:
                msg = json.loads(line.decode('utf-8'))
            except (ValueError, UnicodeDecodeError):
                continue
            if isinstance(msg, dict):
                self._handle_message(msg)
        return self.channel is not None

    def _wait_focus_restored(self, callback):
        switcher = self.desktop.switcher
        target = self.target
        done = [False]
        timeout_id = [0]
        delay_id = [0]

        def finish(ok: bool):
            if done[0]:
                return False
            done[0] = True
            if timeout_id[0]:
                GLib.source_remove(timeout_id[0])
                timeout_id[0] = 0
            if delay_id[0]:
                GLib.source_remove(delay_id[0])
                delay_id[0] = 0
            switcher.remove_windows_listener(changed)
            callback(bool(ok and not self.lock_path.exists()))
            return False

        def validate(windows):
            if done[0]:
                return
            focused = next((w for w in (windows or ()) if w.get('focused')), None)
            cur = (focused['id'], focused.get('pid', 0)) if focused else None
            if target is not None and cur == target and not self.lock_path.exists():
                delay_id[0] = GLib.timeout_add(30, lambda: finish(True))
            else:
                finish(False)

        def changed(windows):
            if not any(w.get('app_id') == 'LumenActions' for w in windows):
                switcher.remove_windows_listener(changed)
                switcher.snapshot_session(validate)

        def expired():
            timeout_id[0] = 0
            finish(False)
            return False

        timeout_id[0] = GLib.timeout_add(900, expired)
        switcher.add_windows_listener(changed)

    def _handle_message(self, msg: dict):
        op = msg.get('op')
        if op == 'selection_meta':
            self.selection_meta = {
                'protected': bool(msg.get('protected')),
                'types': list(msg.get('types') or ()),
                'count': int(msg.get('count') or 0),
                'editable': bool(msg.get('editable')),
                'revision': int(msg.get('revision') or 0),
                'line_count': int(msg.get('line_count') or 1),
                'char_count': int(msg.get('char_count') or 0),
            }
            self.current_selection_actions = self.registry.match(
                self.selection_meta,
                local_ai_ready=self._local_ai_ready(),
            )
            self._send({'op': 'init_actions', 'selection_actions': self.current_selection_actions})
            return

        if op == 'invoke_command':
            cid = str(msg.get('id') or '')
            group = str(msg.get('group') or '')
            gen = int(msg.get('generation', -1))
            if group == 'Desktop':
                fn = self.desktop_actions.get(cid)
                self.committing = True
                self._send({'op': 'done'})
                if fn is not None:
                    GLib.idle_add(lambda f=fn: (f(), False)[1])
                self.dismiss()
                return
            session = self.menu_session
            if session is None or gen != self.active_generation or session.disconnected:
                self._send({'op': 'done', 'ok': False})
                self.dismiss()
                return
            self.committing = True
            saved_session = session
            self._wait_focus_restored(lambda ok: (
                saved_session.dispatch(cid) if ok and not saved_session.disconnected else False,
                self._send({'op': 'done', 'ok': ok}),
                self.dismiss(),
            ))
            return

        if op == 'commit_edit':
            self.committing = True
            self._wait_focus_restored(lambda ok: self._send({'op': 'commit_ok', 'ok': ok}))
            return

        if op == 'format_compute':
            action_id = str(msg.get('action_id') or '')
            text = msg.get('text')
            if action_id not in _FORMAT_ACTIONS or not isinstance(text, str):
                self._send({'op': 'format_result', 'ok': False, 'reason': 'Invalid format request.'})
                return
            transformed = apply_deterministic_format(action_id, text)
            self._send({'op': 'format_result', 'ok': True, 'text': transformed})
            return

        if op == 'invoke_selection':
            action_id = str(msg.get('action_id') or '')
            text = msg.get('text')
            rev = int(msg.get('revision') or 0)
            confirmed = bool(msg.get('confirmed_transfer'))
            if not isinstance(text, str) or self.selection_meta.get('protected'):
                self._send({'op': 'done', 'ok': False})
                return
            decl = self.registry.declarations.get(action_id)
            if not decl or not self.registry.is_enabled(action_id):
                self._send({'op': 'done', 'ok': False})
                return
            if decl.get('requires_review') and not confirmed:
                self._send({'op': 'done', 'ok': False})
                return
            self._dispatch_selection(decl, text, rev)
            return

        if op == 'apply_done':
            self.last_outcome = {
                'ok': bool(msg.get('ok')),
                'reason': str(msg.get('reason') or ''),
                'preserved_result': msg.get('preserved_result', ''),
            }
            if self.last_outcome['ok']:
                self.dismiss()
            else:
                self.waiting_for_result = False
            return

    def _dispatch_selection(self, decl: dict, text: str, rev: int):
        action_id = decl['id']
        if action_id == 'org.lumenstep.calendar:new-event':
            parsed = parse_date_selection(text)
            if not parsed:
                self._send({
                    'op': 'show_preview',
                    'title': 'Couldn’t Read Date',
                    'body': 'Select a clearer date or time (for example, 2026-12-24 or December 24, 2026).',
                })
                return
            uri = f"lumen-calendar-draft:new?date={parsed['date']}"
            if parsed['minute'] is not None:
                uri += f"&minute={parsed['minute']}"
            self._send({'op': 'done', 'ok': True})
            self.desktop.open('Calendar', args=[uri])
            self.dismiss()
            return

        if action_id == 'org.lumenstep.mail:compose':
            addr = parse_email_selection(text)
            if not addr:
                self._send({
                    'op': 'show_preview',
                    'title': 'Couldn’t Read Email Address',
                    'body': 'Select a single valid email address to compose a draft.',
                })
                return
            self._send({'op': 'done', 'ok': True})
            self.desktop.open('Mail', args=[f'mailto:{quote(addr)}'])
            self.dismiss()
            return

        if action_id == 'org.lumenstep.contacts:find':
            self._send({'op': 'done', 'ok': True})
            self.desktop.open('Contacts')
            self.dismiss()
            return

        if action_id == 'org.lumenstep.dictionary:lookup':
            term = text.strip()[:80]
            self._open_dictionary(term)
            self._send({'op': 'done', 'ok': True})
            self.dismiss()
            return

        if action_id == 'org.lumenstep.editor:new-note':
            self._open_note(text)
            self._send({'op': 'done', 'ok': True})
            self.dismiss()
            return

        if action_id == 'org.lumenstep.docs:explain-error':
            body = explain_error_locally(text)
            self._send({
                'op': 'show_preview',
                'title': 'Local Documentation & Error Excerpt',
                'body': body,
            })
            return

        if action_id.startswith('org.lumenstep.ai:'):
            ai = getattr(self.desktop, 'ai', None) if self.desktop is not None else None
            ai_task = decl.get('ai_task')
            if ai is None or not ai_task or not self._local_ai_ready():
                self._send({
                    'op': 'show_preview',
                    'title': 'On-Device AI Unavailable',
                    'body': 'Enable On-Device AI and prepare a local Gemma model in System Settings → Actions & AI. Your selection was preserved.',
                })
                return
            self.waiting_for_result = True
            can_replace = bool(decl['effect'] == 'edit' and self.selection_meta.get('editable'))
            clean_title = decl['label'].rstrip('…')

            def on_ai_done(ok: bool, result_or_err: str):
                self.waiting_for_result = False
                if not ok:
                    self._send({
                        'op': 'show_preview',
                        'title': 'On-Device AI Couldn’t Complete',
                        'body': f'{result_or_err}\n\nYour selection was kept unchanged.',
                    })
                    return
                sanitized = sanitize_provider_output({'text': result_or_err})
                out_text = sanitized['replacement_text'] or sanitized['draft_text']
                if not out_text:
                    self._send({
                        'op': 'show_preview',
                        'title': 'No Text Generated',
                        'body': 'Gemma returned an empty response. Your selection was kept unchanged.',
                    })
                    return
                self._send({
                    'op': 'review_generated',
                    'title': f'{clean_title} · On this device',
                    'body': out_text,
                    'can_replace': can_replace,
                    'revision': rev,
                })

            ai.submit_task(str(ai_task), text, on_ai_done, timeout=20.0)
            return

        handler = self.provider_handlers.get(action_id)
        if handler is None:
            self._send({
                'op': 'show_preview',
                'title': f"{decl['provider']} Unavailable",
                'body': f"{decl['provider']} is not configured on this device. Your selection was kept unchanged.",
            })
            return

        if decl['effect'] == 'edit':
            self.waiting_for_result = True

        delivered = [False]

        def done_cb(raw_result):
            def deliver():
                if delivered[0]:
                    return False
                delivered[0] = True
                sanitized = sanitize_provider_output(raw_result)
                if sanitized['blocked_proposals']:
                    self.blocked_proposals.extend(
                        {'provider': action_id, 'kind': k} for k in sanitized['blocked_proposals']
                    )
                if decl['effect'] == 'edit':
                    self._send({
                        'op': 'apply_result',
                        'text': sanitized['replacement_text'],
                        'revision': rev,
                    })
                else:
                    body = sanitized['draft_text'] or 'No text returned.'
                    if sanitized['blocked_proposals']:
                        blocked_list = ', '.join(sorted(set(sanitized['blocked_proposals'])))
                        body += (
                            f'\n\n—\nUntrusted output contained blocked action proposals '
                            f'({blocked_list}). Nothing was sent, changed, granted, or executed.'
                        )
                    self._send({
                        'op': 'show_preview',
                        'title': 'Proposed Draft (Review Only)',
                        'body': body,
                    })
                return False

            if GLib is not None:
                GLib.idle_add(deliver)
            else:
                deliver()

        try:
            handler(text, dict(self.selection_meta), done_cb)
        except Exception:
            self.waiting_for_result = False
            self._send({
                'op': 'show_preview',
                'title': f"{decl['provider']} Error",
                'body': 'The provider failed to complete. Your selection was preserved.',
            })

    def _open_dictionary(self, term: str):
        binary = self.root / 'opt/LumenDictionary.app/LumenDictionary'
        if not binary.is_file():
            binary = Path('/opt/LumenDictionary.app/LumenDictionary')
        if not binary.is_file() or not term:
            return
        try:
            import plistlib
            state = {'reading': {'word': term, 'query': term, 'source': 'all', 'tab': 0}}
            lookup_path = self.runtime / 'lumen-dict-lookup.plist'
            fd = os.open(lookup_path, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'wb') as out:
                plistlib.dump(state, out, fmt=plistlib.FMT_XML)
            env = dict(self.env, LUMEN_DICT_STATE=str(lookup_path))
            subprocess.Popen(
                [str(binary), '-GSBackend', 'libgnustep-wayland', '-GSTheme', self.theme,
                 '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
                 '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle'],
                env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
        except OSError:
            pass

    def _open_note(self, text: str):
        try:
            stamp = datetime.now().strftime('%Y-%m-%d %H-%M-%S')
            target = self.runtime / f'Selection {stamp}.txt'
            fd = os.open(target, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'w', encoding='utf-8') as out:
                out.write(text)
            self.desktop.open('Editor', args=[str(target)])
        except OSError:
            pass
