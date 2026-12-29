# SPDX-License-Identifier: GPL-2.0-or-later
"""Local Find vocabulary. Never interpret a search term as an action."""
from datetime import datetime
from pathlib import Path
import re

from terminal_mcp import redact_terminal_scrollback


# IDs come from the live Settings page list. Keywords describe the controls,
# without copying any current value or connected device name into search.
PAGES = {
    'about': ('About', 'Version, storage and system information'),
    'accounts': ('Online Accounts', 'Mail, calendar and contacts'),
    'actions': ('Actions & AI', 'Assistant, models, providers and Desktop MCP'),
    'appearance': ('Appearance', 'Light or dark mode, accent color, theme and wallpaper (desktop background picture)'),
    'backups': ('Backups & Restore', 'File History, Backup Drive, earlier versions, excluded folders and system recovery'),
    'bluetooth': ('Bluetooth', 'Pair headphones, keyboards and other devices'),
    'clipboard': ('Clipboard', 'Clipboard history and pinned items'),
    'continuity': ('Continuity', 'Pair a phone and send files to it'),
    'defaults': ('Default Apps', 'Browser and file associations'),
    'desktop': ('Desktop & Dock', 'Dock icon size, position, visibility and desktop widgets'),
    'dictation': ('Dictation', 'Voice typing and speech recognition'),
    'displays': ('Displays', 'Monitor resolution, scale and rotation'),
    'input': ('Input Devices', 'Keyboard, mouse, touchpad and tap to click'),
    'lock': ('Sign-In & Lock Screen', 'Automatic locking, idle time, login, session restore, crash recovery and signing out'),
    'network': ('Network', 'Wi-Fi, wireless, Ethernet and VPN'),
    'notifications': ('Notifications', 'Alerts and Do Not Disturb'),
    'power': ('Power', 'Battery, brightness, charging and suspend'),
    'printers': ('Printers', 'Print queues and jobs'),
    'privacy': ('Privacy', 'Recent files, history and excluded folders'),
    'region': ('Clock & Region', '12-hour and 24-hour time, time zone, date, formats, My Place and local weather'),
    'sound': ('Sound', 'Audio volume, speakers, microphone and webcam'),
    'typography': ('Fonts & Text Size', 'Desktop and Terminal fonts'),
    'users': ('Users', 'Local accounts and passwords'),
    'widgets': ('Widgets', 'Desktop widgets and layout'),
}

TYPES = {
    'apps': 'open', 'app': 'open', 'applications': 'open', 'application': 'open',
    'window': 'windows', 'file': 'files', 'documents': 'document', 'docs': 'document',
    'notes': 'note', 'pdfs': 'pdf', 'calendar': 'event', 'events': 'event',
    'contacts': 'contact', 'email': 'mail', 'emails': 'mail', 'setting': 'settings',
    'workflow': 'run', 'workflows': 'run', 'conversation': 'chat', 'conversations': 'chat',
    'chats': 'chat',
}
_NOTES = {'md', 'markdown', 'txt', 'org', 'rst'}
_DOCUMENTS = _NOTES | {'pdf', 'rtf', 'doc', 'docx', 'odt', 'csv', 'tsv', 'xls', 'xlsx', 'ods',
                       'ppt', 'pptx', 'odp', 'epub'}
_SEARCH = re.compile(r'(?:(?:can|could|would|will) you )?(?:please )?'
                     r'(?:find|look for|search(?: (?:my |the )?desktop)?(?: for)?) (?:me )?(.+)', re.I)
_TOPIC = re.compile(r'(?:(?:the|my|all) )?(everything|anything|documents?|files?|notes?|pdfs?|'
                    r'windows?|apps?|applications?|calendar(?: events?)?|events?|contacts?|settings?|'
                    r'e-?mails?|mail|conversations?|chats?|workflows?) '
                    r'(?:related to|about|matching|for|called|named|containing|on) (?:the )?(.+)', re.I)


def request(raw):
    if not raw or raw.startswith('/'):
        return
    text = ' '.join(raw.split())
    match = _SEARCH.fullmatch(text.rstrip('.?!'))
    if not match:
        return
    # Dated downloads have their own resolver and must never broaden to Recall.
    phrase = match[1]
    if re.search(r'\b(?:downloaded|downloads)\b', phrase, re.I):
        return
    if (not raw.isprintable() or len(raw) > 256 or redact_terminal_scrollback(raw) != raw
            or re.search(r'[;|]|\b(?:then|and (?:open|send|run|delete|move|show|launch))\b', phrase, re.I)):
        raise ValueError('Use one local search without credentials. Try /find.')
    if topic := _TOPIC.fullmatch(phrase):
        group = topic[1].casefold().replace('-', '').split()[0]
        phrase = topic[2]
        if group not in ('everything', 'anything'):
            if re.search(r'\btype:', phrase, re.I):
                raise ValueError('Choose one search group in /find.')
            phrase = f'type:{group} {phrase}'
    if len(phrase) > 128:
        raise ValueError('Use up to 128 characters in /find.')
    return phrase


def matches_type(row, kind):
    if not kind or row.id[0] == kind:
        return True
    if row.id[0] != 'files' or kind in ('open', 'windows', 'settings', 'run', 'chat', 'event', 'contact', 'mail'):
        return False
    ext = Path(row.label).suffix.casefold().lstrip('.')
    if kind == 'note':
        return ext in _NOTES
    if kind == 'document':
        return ext in _DOCUMENTS
    return ext == kind


def modified(identity):
    try:
        return datetime.fromtimestamp(identity[4] // 1_000_000_000).strftime('%Y-%m-%d %H:%M')
    except (ValueError, OverflowError, OSError):
        return 'Unknown date'
