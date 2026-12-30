# SPDX-License-Identifier: GPL-2.0-or-later
"""LumenStep Desktop MCP (`lumen-mcp`) stdio server and shell service broker.

Security & privacy invariants:
- Off by default (`enabled = False`). A request in Assistant turns it on until the
  person has turned it off in System Settings -> Actions & AI. From then it stays
  off, in Full Access too, until they turn it on themselves.
- Rejects all requests immediately while the session is locked (`$LUMEN_RUN/locked`).
- Authenticates local UNIX domain socket peers (`$XDG_RUNTIME_DIR/lumen-mcp.sock`,
  mode `0600`) via `SO_PEERCRED` same-UID verification.
- Screen inspection and screenshot tools publish an active screen-capture lease
  (`$LUMEN_RUN/sharing`) so the panel lights the green Hardware
  Privacy Pill with the standard 5-second linger.
- Safe Mode enforces 3 consequence tiers (`Read & Inspect`, `Drafts & Window
  Control`, `Writes` with inline user approval), shields sensitive credential
  paths (`~/.ssh`, `~/.gnupg`, keyrings, CLI auth files), and keeps outbound
  email sending strictly draft-only.
- Full Access (Unsupervised) mode—armed only after an explicit danger review—
  executes all tiers without confirmation prompts.
"""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import date, datetime, time as dtime, timedelta, timezone
import email
from email.policy import default as email_default_policy
import fnmatch
from functools import partial
import hashlib
from html.parser import HTMLParser
import json
import mmap
import os
from pathlib import Path
import plistlib
import re
import secrets
import shutil
import socket
import sqlite3
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import quote, unquote, urlsplit
import uuid
import zlib

import assistant_approvals
import vm_mcp
import notes_mcp

try:
    from gi.repository import Gio, GLib
except ImportError:  # pragma: no cover - headless unit tests without GI
    Gio = None
    GLib = None

try:
    import gi as _gi_mod
    _gi_mod.require_version('Poppler', '0.18')
    from gi.repository import Poppler as _Poppler
except Exception:  # pragma: no cover - headless unit tests without Poppler GI
    _Poppler = None

try:
    import clock_calendar
except ImportError:  # pragma: no cover
    clock_calendar = None

from doors import listening
from protected_paths import (
    _PROTECTED_REL_PREFIXES, RECORDS_REFUSED, assistant_records, is_assistant_record, is_protected_credential_path,
    named_record, without_records)


CONFIG_FILENAME = 'lumenstep-mcp.json'
SOCKET_FILENAME = 'lumen-mcp.sock'
_MAX_REQUEST_BYTES = 1 << 20
MCP_PROTOCOL_VERSION = '2024-11-05'
SERVER_NAME = 'lumenstep-desktop'
SERVER_VERSION = '0.10.0'

TIER_READ = 'read'
TIER_DRAFT = 'draft'
TIER_WRITE = 'write'
TIER_FULL_ACCESS_ONLY = 'full_access_only'

_SAFE_SETTINGS_KEYS = frozenset({
    'mode',
    'tint',
    'reducedMotion',
    'dockSize',
    'dockDodge',
    'autoSaver',
})


def default_pref_path() -> Path:
    cfg = os.environ.get('XDG_CONFIG_HOME')
    base = Path(cfg) if cfg else (Path.home() / '.config')
    return base / CONFIG_FILENAME


def default_runtime_dir() -> Path:
    run = os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
    if run:
        return Path(run)
    return Path(f'/tmp/lumen-runtime-{os.getuid()}')


def _atomic_write_private(path: Path, payload: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f'.{path.name}.', dir=str(path.parent))
    tmp_path = Path(tmp_name)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, 'wb') as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_path, path)
    except Exception:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def keep_both_destination(dest: Path) -> Path:
    """Choose a non-colliding `Name (2).ext` path per LumenStep HIG Collisions rule."""
    # A link that leads nowhere holds its name too. Written to, it would make the file it points at.
    if not os.path.lexists(dest):
        return dest
    stem = dest.stem
    suffix = dest.suffix
    parent = dest.parent
    for idx in range(2, 10000):
        candidate = parent / f'{stem} ({idx}){suffix}'
        if not os.path.lexists(candidate):
            return candidate
    return parent / f'{stem}-{uuid.uuid4().hex[:8]}{suffix}'


def external_mcp_config_snippet(command_path: str = '/usr/bin/lumen-mcp') -> str:
    """Return a standard `mcpServers` JSON snippet for external CLIs and IDEs."""
    return json.dumps(
        {
            'mcpServers': {
                'lumenstep': {
                    'command': command_path,
                    'args': [],
                }
            }
        },
        indent=2,
    )


# What a model is told when it asks for a tool while the switch is off, in words it can pass on.
TOOLS_OFF = ('Working with apps and windows is turned off on this computer, so nothing can be looked up or opened. '
             'Only the person can turn it on, with “Work with open apps & windows” in System Settings → Actions & AI.')


@dataclass
class MCPConfig:
    enabled: bool = False
    # The person turned it off. Only they turn it on again: a request in Assistant no longer does.
    kept_off: bool = False
    tier_read: bool = True
    tier_draft: bool = True
    tier_write: str = 'ask'  # 'ask' | 'off'
    allow_external_clis: bool = False

    @classmethod
    def load(cls, path: Path | None = None, *, personal: bool = True) -> 'MCPConfig':
        cfg = cls()
        target = path or default_pref_path()
        if not personal or not target.is_file():
            return cfg
        try:
            data = json.loads(target.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return cfg
        if not isinstance(data, dict):
            return cfg
        for attr, key in (
            ('enabled', 'enabled'),
            ('tier_read', 'tierRead'),
            ('tier_draft', 'tierDraft'),
            ('allow_external_clis', 'allowExternalCLIs'),
        ):
            if isinstance(data.get(key), bool):
                setattr(cfg, attr, data[key])
        tw = data.get('tierWrite')
        if tw in ('ask', 'off'):
            cfg.tier_write = tw
        # A file from before this was kept says off only where somebody turned it off: nothing
        # else is saved while it is off, since the rows under the switch are disabled then.
        kept = data.get('keptOff')
        cfg.kept_off = not cfg.enabled and (kept if isinstance(kept, bool) else data.get('enabled') is False)
        return cfg

    def save(self, path: Path | None = None, *, personal: bool = True) -> bool:
        if not personal:
            return True
        target = path or default_pref_path()
        payload = json.dumps(
            {
                'enabled': bool(self.enabled),
                'keptOff': bool(self.kept_off and not self.enabled),
                'tierRead': bool(self.tier_read),
                'tierDraft': bool(self.tier_draft),
                'tierWrite': self.tier_write if self.tier_write in ('ask', 'off') else 'ask',
                'allowExternalCLIs': bool(self.allow_external_clis),
            },
            indent=2,
        ).encode('utf-8') + b'\n'
        try:
            _atomic_write_private(target, payload, 0o600)
            return True
        except OSError:
            return False


# ============================================================================
# MCP Tool Schemas & Consequence Tiers
# ============================================================================

# Same rule as widgets.WIDGET_ID. Said here so that an agent never has to be refused to learn it.
_WIDGET_ID = {
    'type': 'string', 'pattern': '^[A-Za-z0-9_-]{1,64}$',
    'description': 'The widget_id that widgets_install returned: up to 64 letters, digits, hyphens and underscores.',
}


def _schema(props: dict | None = None, required: list[str] | None = None) -> dict:
    return {
        'type': 'object',
        'properties': props or {},
        'required': required or [],
    }


_BATCH_RENAME_PROPS = {
    'directory': {'type': 'string', 'description': 'Folder whose files to rename. Required unless undo_last is true.'},
    'find': {'type': 'string', 'description': 'Text to find in the full file name. Files without it are left alone.'},
    'replace': {'type': 'string', 'description': 'Replacement for find (default empty).'},
    'use_regex': {'type': 'boolean', 'description': 'Treat find as a Python regular expression (default false).'},
    'prefix': {'type': 'string', 'description': 'Text to add before the name.'},
    'suffix': {'type': 'string', 'description': 'Text to add before the extension.'},
    'number_start': {'type': 'integer', 'description': 'Add -N before the extension, counting up from this number in name order.'},
    'include_glob': {'type': 'string', 'description': 'Only rename files matching this pattern, such as *.jpg.'},
    'undo_last': {'type': 'boolean', 'description': 'Reverse the last batch rename instead (default false).'},
}

TOOL_DEFINITIONS: list[dict] = [
    # --- Desktop & Windows ---
    {
        'name': 'desktop_get_context',
        'tier': TIER_READ,
        'description': 'Get a snapshot of the active LumenStep desktop: focused window, active workspace, dark/light theme, displays, and running native apps.',
        'inputSchema': _schema(),
    },
    {
        'name': 'desktop_search',
        'tier': TIER_READ,
        'description': 'Search this device by keyword across notes, unlocked PDFs, Recorder transcripts, Reader articles, Calendar events, Contacts and local Mail in one call. Every word must match (prefixes count). Notes and PDFs are limited to Documents folders inside the thread\'s attached folders. Hits carry a PDF page or recording seek_seconds for citation. complete=false means indexing is still catching up, so search again.',
        'inputSchema': _schema(
            {
                'query': {'type': 'string', 'description': 'Keywords to find, for example "budget offsite".'},
                'kinds': {
                    'type': 'array',
                    'items': {'type': 'string', 'enum': ['note', 'pdf', 'recording', 'article', 'event', 'contact', 'mail']},
                    'description': 'Optional content kinds to include (default all).',
                },
                'limit': {'type': 'integer', 'description': 'Maximum hits to return (1..20, default 8).'},
            },
            ['query'],
        ),
    },
    {
        'name': 'windows_list',
        'tier': TIER_READ,
        'description': 'List open desktop windows across workspaces with view ID, app ID, title, workspace, focus, minimized, and maximized state.',
        'inputSchema': _schema(),
    },
    {
        'name': 'windows_focus',
        'tier': TIER_DRAFT,
        'description': 'Focus and raise an open window by its numeric view_id or matching title/app substring.',
        'inputSchema': _schema(
            {
                'view_id': {'type': 'integer', 'description': 'Numeric window view ID from windows_list.'},
                'query': {'type': 'string', 'description': 'Case-insensitive window title or app name match if view_id is omitted.'},
            }
        ),
    },
    {
        'name': 'windows_arrange',
        'tier': TIER_DRAFT,
        'description': 'Tile, maximize, minimize, or restore a window on the Wayland desktop.',
        'inputSchema': _schema(
            {
                'placement': {
                    'type': 'string',
                    'enum': ['left', 'right', 'maximize', 'restore', 'minimize', 'palette'],
                    'description': 'Target window arrangement.',
                },
                'view_id': {'type': 'integer', 'description': 'Optional numeric window ID (defaults to focused window).'},
            },
            ['placement'],
        ),
    },
    {
        'name': 'windows_close',
        'tier': TIER_WRITE,
        'description': 'Request a cooperative close of a window by view_id.',
        'inputSchema': _schema(
            {'view_id': {'type': 'integer', 'description': 'Numeric window view ID from windows_list.'}},
            ['view_id'],
        ),
    },
    {
        'name': 'workspaces_list',
        'tier': TIER_READ,
        'description': 'List virtual workspaces, their names, and which workspace index is active.',
        'inputSchema': _schema(),
    },
    {
        'name': 'workspaces_switch',
        'tier': TIER_DRAFT,
        'description': 'Switch to a virtual workspace by 0-based index (0..7) or relative direction.',
        'inputSchema': _schema(
            {
                'index': {'type': 'integer', 'description': '0-based workspace index.'},
                'direction': {'type': 'string', 'enum': ['next', 'prev'], 'description': 'Relative workspace step.'},
            }
        ),
    },
    {
        'name': 'workspaces_create',
        'tier': TIER_DRAFT,
        'description': 'Create a new virtual workspace and optionally switch to it.',
        'inputSchema': _schema(
            {
                'name': {'type': 'string', 'description': 'Optional workspace label.'},
                'switch': {'type': 'boolean', 'description': 'Switch to the new workspace immediately (default true).'},
            }
        ),
    },
    {
        'name': 'appearance_set',
        'tier': TIER_DRAFT,
        'description': 'Switch LumenStep between Light, Dark, or Automatic appearance.',
        'inputSchema': _schema(
            {'mode': {'type': 'string', 'enum': ['light', 'dark', 'auto', 'toggle']}},
            ['mode'],
        ),
    },
    {
        'name': 'app_open',
        'tier': TIER_DRAFT,
        'description': 'Launch or focus a LumenStep application by name (e.g. Files, Editor, Mail, Calendar, Contacts, Terminal, Preview, System Settings).',
        'inputSchema': _schema(
            {
                'app_name': {'type': 'string', 'description': 'Application display name.'},
                'args': {
                    'type': 'array',
                    'items': {'type': 'string'},
                    'description': 'Optional paths of files or folders for Files, Editor or Preview to show. '
                                   'Other apps take none. Options, commands and addresses are refused.',
                },
            },
            ['app_name'],
        ),
    },
    # --- Screen Capture & Offline OCR ---
    {
        'name': 'screen_list_outputs',
        'tier': TIER_READ,
        'description': 'List connected Wayland display outputs and their logical geometry.',
        'inputSchema': _schema(),
    },
    {
        'name': 'screen_inspect_ocr',
        'tier': TIER_READ,
        'description': 'Extract on-screen text offline via Tesseract OCR, decode QR/barcodes via ZBar, and sample dominant color for a display, window, or region. Lights the green Hardware Privacy Pill.',
        'inputSchema': _schema(
            {
                'window_id': {'type': 'integer', 'description': 'Optional window ID to inspect.'},
                'output': {'type': 'string', 'description': 'Optional display output name (e.g. WL-1, eDP-1).'},
                'region': {
                    'type': 'array',
                    'items': {'type': 'integer'},
                    'description': 'Optional [x, y, width, height] logical region.',
                },
            }
        ),
    },
    {
        'name': 'screen_capture_image',
        'tier': TIER_WRITE,
        'description': 'Capture a PNG screenshot of a window, region, or display into ~/Pictures (or a temporary runtime file). Lights the green Hardware Privacy Pill.',
        'inputSchema': _schema(
            {
                'window_id': {'type': 'integer', 'description': 'Optional window ID to capture.'},
                'output': {'type': 'string', 'description': 'Optional display output name.'},
                'region': {'type': 'array', 'items': {'type': 'integer'}, 'description': 'Optional [x, y, width, height].'},
                'temporary': {'type': 'boolean', 'description': 'Save to a private temporary file instead of ~/Pictures (default true).'},
            }
        ),
    },
    # --- Files ---
    {
        'name': 'files_get_active_window',
        'tier': TIER_READ,
        'description': 'Read the currently open folder, tabs, and selected file paths in the live LumenFiles window.',
        'inputSchema': _schema(),
    },
    {
        'name': 'files_list',
        'tier': TIER_READ,
        'description': 'List files and directories inside a local folder path.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Directory path (defaults to ~/LumenStep or ~).'},
                'include_hidden': {'type': 'boolean', 'description': 'Include dotfiles (default false).'},
            }
        ),
    },
    {
        'name': 'files_search',
        'tier': TIER_READ,
        'description': 'Search for files by filename pattern under a directory.',
        'inputSchema': _schema(
            {
                'query': {'type': 'string', 'description': 'Case-insensitive filename substring or glob pattern.'},
                'path': {'type': 'string', 'description': 'Root directory to search (defaults to ~/Documents or ~).'},
                'max_results': {'type': 'integer', 'description': 'Maximum results to return (default 50).'},
            },
            ['query'],
        ),
    },
    {
        'name': 'files_read_text',
        'tier': TIER_READ,
        'description': 'Read UTF-8 plain text from a local file (bounded to 64 KiB).',
        'inputSchema': _schema(
            {'path': {'type': 'string', 'description': 'Path to the file to read.'}},
            ['path'],
        ),
    },
    {
        'name': 'files_write_text',
        'tier': TIER_WRITE,
        'description': 'Write UTF-8 plain text atomically to a file inside an allowed folder.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Target file path.'},
                'content': {'type': 'string', 'description': 'Full UTF-8 text content to write.'},
            },
            ['path', 'content'],
        ),
    },
    {
        'name': 'files_reveal',
        'tier': TIER_DRAFT,
        'description': 'Open LumenFiles and highlight/reveal a file or folder.',
        'inputSchema': _schema(
            {'path': {'type': 'string', 'description': 'File or directory path to reveal.'}},
            ['path'],
        ),
    },
    {
        'name': 'files_trash',
        'tier': TIER_WRITE,
        'description': 'Move one or more local files to the reversible Trash (never permanent unlink).',
        'inputSchema': _schema(
            {'paths': {'type': 'array', 'items': {'type': 'string'}, 'description': 'Local paths to move to Trash.'}},
            ['paths'],
        ),
    },
    {
        'name': 'files_move_or_copy',
        'tier': TIER_WRITE,
        'description': 'Move or copy a local file/folder using safe Keep Both collision naming so existing files are never silently overwritten.',
        'inputSchema': _schema(
            {
                'source': {'type': 'string', 'description': 'Source file or folder path.'},
                'destination': {'type': 'string', 'description': 'Destination directory or file path.'},
                'operation': {'type': 'string', 'enum': ['copy', 'move'], 'description': 'copy or move (default copy).'},
            },
            ['source', 'destination'],
        ),
    },
    {
        'name': 'files_inspect_archive',
        'tier': TIER_READ,
        'description': 'List the contents of a .zip, .tar, .tar.gz, .tar.bz2, .tar.xz, .tar.zst or .7z archive (up to 200 entries) and optionally read one text entry (up to 64 KiB). Works in memory and extracts nothing to disk. Entries whose names could escape the destination are marked unsafe.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Local archive path.'},
                'entry_path': {'type': 'string', 'description': 'Optional exact entry name to read as text.'},
            },
            ['path'],
        ),
    },
    {
        'name': 'files_batch_rename_preview',
        'tier': TIER_READ,
        'description': 'Show the exact old and new names for a batch rename without changing any file. Takes the same arguments as files_batch_rename. Call this first.',
        'inputSchema': _schema(_BATCH_RENAME_PROPS),
    },
    {
        'name': 'files_batch_rename',
        'tier': TIER_WRITE,
        'description': 'Rename the regular files in one folder as a single undoable batch. Subfolders, links and hidden files are left alone. The whole batch is refused if any new name is unsafe or already taken. Set undo_last to reverse the last batch.',
        'inputSchema': _schema(_BATCH_RENAME_PROPS),
    },
    # --- Editor ---
    {
        'name': 'editor_get_open_tabs',
        'tier': TIER_READ,
        'description': 'Inspect open windows, tabs, dirty flags, active selection, and active content excerpt in LumenEditor.',
        'inputSchema': _schema(),
    },
    {
        'name': 'editor_read_tab',
        'tier': TIER_READ,
        'description': 'Read the full in-memory buffer (including unsaved edits) of an open LumenEditor tab.',
        'inputSchema': _schema(
            {
                'tab_id': {'type': 'string', 'description': 'Optional tab_id from editor_get_open_tabs (defaults to active tab).'},
                'path': {'type': 'string', 'description': 'Optional file path matching an open tab.'},
            }
        ),
    },
    {
        'name': 'editor_open_file',
        'tier': TIER_DRAFT,
        'description': 'Open a local plain-text or Markdown file in LumenEditor.',
        'inputSchema': _schema(
            {'path': {'type': 'string', 'description': 'Local file path to open.'}},
            ['path'],
        ),
    },
    {
        'name': 'editor_new_note_draft',
        'tier': TIER_DRAFT,
        'description': 'Open a new unsaved scratch tab in LumenEditor pre-populated with text or Markdown.',
        'inputSchema': _schema(
            {
                'title': {'type': 'string', 'description': 'Optional Markdown heading.'},
                'content': {'type': 'string', 'description': 'Initial draft text.'},
            },
            ['content'],
        ),
    },
    {
        'name': 'editor_edit_tab',
        'tier': TIER_DRAFT,
        'description': 'Insert or replace text in an open LumenEditor tab as a single Ctrl+Z undo step.',
        'inputSchema': _schema(
            {
                'text': {'type': 'string', 'description': 'Text to insert or replace.'},
                'mode': {
                    'type': 'string',
                    'enum': ['replace_selection', 'append', 'replace_buffer'],
                    'description': 'Where to apply the edit (default replace_selection).',
                },
                'tab_id': {'type': 'string', 'description': 'Optional target tab_id (defaults to active tab).'},
            },
            ['text'],
        ),
    },
    # --- Preview (PDF & Image Viewer, Page-Jump Citations) ---
    {
        'name': 'preview_get_active_window',
        'tier': TIER_READ,
        'description': 'Inspect open tabs, active document path, filename, kind (pdf or image), page count, current 1-based page, zoom mode, dirty state, annotation count, and active page plain-text excerpt in LumenPreview (omits text if password-locked).',
        'inputSchema': _schema(),
    },
    {
        'name': 'preview_read_pdf_pages',
        'tier': TIER_READ,
        'description': 'Read plain text per page with [Page N] citations from an allowed local PDF file (default pages 1..5, max 15 pages / 64 KiB per call; works even when LumenPreview is closed). Pass ocr_fallback=true to run offline Tesseract OCR on scanned pages whose embedded text layer is empty.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Local PDF file path inside allowed folders.'},
                'start_page': {'type': 'integer', 'description': '1-based start page (default 1).'},
                'end_page': {'type': 'integer', 'description': '1-based inclusive end page (default start_page + 4, max 15 pages per call).'},
                'ocr_fallback': {'type': 'boolean', 'description': 'When true, recognize scanned pages without embedded selectable text offline via Tesseract (default false).'},
                'language': {'type': 'string', 'description': 'Optional Tesseract language code such as "eng" or "eng+deu" when ocr_fallback is true (default "eng").'},
            },
            ['path'],
        ),
    },
    {
        'name': 'preview_search_pdf',
        'tier': TIER_READ,
        'description': 'Search all pages of an allowed local PDF file for a keyword or phrase and return matching 1-based page numbers with [Page N] snippets (works even when LumenPreview is closed).',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Local PDF file path inside allowed folders.'},
                'query': {'type': 'string', 'description': 'Case-insensitive text to search for.'},
                'max_results': {'type': 'integer', 'description': 'Maximum matches to return (1..100, default 20).'},
            },
            ['path', 'query'],
        ),
    },
    {
        'name': 'preview_open_page',
        'tier': TIER_DRAFT,
        'description': 'Open a PDF or image in LumenPreview directly at a 1-based cited page, optionally highlighting a search query or tiling beside Assistant.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Optional local PDF or image path inside allowed folders (defaults to active Preview document if already open).'},
                'page': {'type': 'integer', 'description': '1-based page number to navigate to (default 1).'},
                'find': {'type': 'string', 'description': 'Optional search highlight query in the PDF.'},
                'open_beside': {'type': 'boolean', 'description': 'Tile LumenPreview beside Assistant (default false).'},
            }
        ),
    },
    # --- Reader (RSS / Atom Offline Articles) ---
    {
        'name': 'reader_get_active_window',
        'tier': TIER_READ,
        'description': 'Inspect active scope (all/unread/favorites), selected folder or feed title, unread and favorite counts, and currently selected article in LumenReader without exposing secret feed URLs.',
        'inputSchema': _schema(),
    },
    {
        'name': 'reader_list_articles',
        'tier': TIER_READ,
        'description': 'List or search RSS/Atom articles from LumenReader (works offline when Reader is closed via Library.plist or queries live Reader), filtering by scope, feed/folder, and keyword while stripping secret feed query tokens and HTML tags.',
        'inputSchema': _schema(
            {
                'scope': {'type': 'string', 'enum': ['all', 'unread', 'favorites'], 'description': 'Filter scope (default all).'},
                'feed': {'type': 'string', 'description': 'Optional case-insensitive feed title, folder name, or feed ID filter.'},
                'query': {'type': 'string', 'description': 'Optional case-insensitive keyword filter across title, author, feed, and text.'},
                'max_results': {'type': 'integer', 'description': 'Maximum articles to return (1..100, default 25).'},
            }
        ),
    },
    {
        'name': 'reader_read_article',
        'tier': TIER_READ,
        'description': 'Read the full sanitized plain text (bounded to 64 KiB) and metadata of a LumenReader article by article_id or title query (works even when Reader is closed).',
        'inputSchema': _schema(
            {
                'article_id': {'type': 'string', 'description': 'Exact article_id from reader_list_articles or reader_get_active_window.'},
                'query': {'type': 'string', 'description': 'Case-insensitive article title or keyword query if article_id is omitted.'},
            }
        ),
    },
    {
        'name': 'reader_open_article',
        'tier': TIER_DRAFT,
        'description': 'Open LumenReader directly to a cited article by article_id or title query and raise the Reader window.',
        'inputSchema': _schema(
            {
                'article_id': {'type': 'string', 'description': 'Exact article_id from reader_list_articles or reader_read_article.'},
                'query': {'type': 'string', 'description': 'Case-insensitive article title or keyword query if article_id is omitted.'},
            }
        ),
    },
    # --- Recorder (Voice Memos & Dual-Channel Local Meeting Transcripts) ---
    {
        'name': 'recorder_get_status',
        'tier': TIER_READ,
        'description': 'Inspect Lumen Recorder state: whether running or actively recording, capture source (microphone/system/meeting), playback position, recording count, microphone privacy lease, and local Whisper backend status (works even when Recorder is closed).',
        'inputSchema': _schema(),
    },
    {
        'name': 'recorder_list_recordings',
        'tier': TIER_READ,
        'description': 'List or search voice memos and dual-channel meeting recordings in Lumen Recorder across titles and timestamped [You]/[System] transcripts (works offline when Recorder is closed).',
        'inputSchema': _schema(
            {
                'query': {'type': 'string', 'description': 'Optional case-insensitive search query across titles and transcript segments.'},
                'source': {
                    'type': 'string',
                    'enum': ['all', 'microphone', 'system', 'meeting'],
                    'description': 'Optional capture source filter (default all).',
                },
                'max_results': {'type': 'integer', 'description': 'Maximum recordings to return (1..100, default 25).'},
            }
        ),
    },
    {
        'name': 'recorder_read_transcript',
        'tier': TIER_READ,
        'description': 'Read timestamped [MM:SS] [Speaker] transcript segments (bounded to 64 KiB) and metadata of a Lumen Recorder recording by recording_id or search query (works offline when Recorder is closed).',
        'inputSchema': _schema(
            {
                'recording_id': {'type': 'string', 'description': 'Exact recording_id from recorder_list_recordings or recorder_get_status.'},
                'query': {'type': 'string', 'description': 'Case-insensitive recording title or transcript keyword query if recording_id is omitted.'},
            }
        ),
    },
    {
        'name': 'recorder_open_recording',
        'tier': TIER_DRAFT,
        'description': 'Open Lumen Recorder directly to a recording by recording_id or query and optionally seek playback to seek_seconds.',
        'inputSchema': _schema(
            {
                'recording_id': {'type': 'string', 'description': 'Exact recording_id from recorder_list_recordings.'},
                'query': {'type': 'string', 'description': 'Case-insensitive title or transcript query if recording_id is omitted.'},
                'seek_seconds': {'type': 'number', 'description': 'Optional playback timestamp in seconds to scrub directly to.'},
            }
        ),
    },
    {
        'name': 'recorder_start_recording',
        'tier': TIER_WRITE,
        'description': 'Start local audio capture in Lumen Recorder (Microphone, System Audio, or Meeting · Mic + System). Requires inline user approval in Safe Mode.',
        'inputSchema': _schema(
            {
                'source': {
                    'type': 'string',
                    'enum': ['microphone', 'system', 'meeting'],
                    'description': 'Capture source (default meeting or current Recorder selection).',
                },
            }
        ),
    },
    {
        'name': 'recorder_stop_recording',
        'tier': TIER_DRAFT,
        'description': 'Stop an active audio recording in Lumen Recorder and trigger local on-device Whisper transcription.',
        'inputSchema': _schema(
            {
                'title': {'type': 'string', 'description': 'Optional title for the saved recording.'},
            }
        ),
    },
    # --- Clip (Offline Screen Recording Transcripts, Subtitles & Trim Drafts) ---
    {
        'name': 'clip_transcribe_video',
        'tier': TIER_READ,
        'description': 'Transcribe the speech in a local MP4 screen recording on this computer and return phrases with start_ms/end_ms and frame numbers, plus chapter lines (64 KiB max, works when Clip is closed). Long recordings may exceed the 5-minute limit. Those are better transcribed in Clip.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Local MP4 path inside allowed folders.'},
                'query': {'type': 'string', 'description': 'Optional case-insensitive words. Returns only the matching phrases.'},
            },
            ['path'],
        ),
    },
    {
        'name': 'clip_export_subtitles',
        'tier': TIER_WRITE,
        'description': 'Transcribe a local MP4 on this computer and write a .vtt or .srt subtitle file, timed from start_seconds. Requires inline user approval in Safe Mode and never changes the recording.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Local MP4 path inside allowed folders.'},
                'output_path': {'type': 'string', 'description': 'Subtitle path inside allowed folders (default: beside the recording).'},
                'format': {'type': 'string', 'enum': ['vtt', 'srt'], 'description': 'Defaults to the output_path extension, otherwise vtt.'},
                'start_seconds': {'type': 'number', 'description': 'Start of the clip (default 0). Becomes time zero.'},
                'end_seconds': {'type': 'number', 'description': 'End of the clip (default: end of the recording).'},
                'overwrite': {'type': 'boolean', 'description': 'Replace an existing subtitle file (default false).'},
            },
            ['path'],
        ),
    },
    {
        'name': 'clip_open_trim_draft',
        'tier': TIER_DRAFT,
        'description': 'Open a local MP4 in Clip with Start and End already set for the user to review. Never saves or changes the recording.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Local MP4 path inside allowed folders.'},
                'start_seconds': {'type': 'number', 'description': 'Start of the selection (default 0).'},
                'end_seconds': {'type': 'number', 'description': 'End of the selection (default: end of the recording).'},
            },
            ['path'],
        ),
    },
    # --- Calendar ---
    {
        'name': 'calendar_get_active_window',
        'tier': TIER_READ,
        'description': 'Inspect the currently selected date, view mode, and selected appointment in LumenCalendar if open.',
        'inputSchema': _schema(),
    },
    {
        'name': 'calendar_list_events',
        'tier': TIER_READ,
        'description': 'Query appointments across local .ics calendars and connected online calendars in a date range (works even when Calendar is closed).',
        'inputSchema': _schema(
            {
                'start_date': {'type': 'string', 'description': 'ISO start date YYYY-MM-DD (defaults to today).'},
                'end_date': {'type': 'string', 'description': 'ISO end date YYYY-MM-DD (defaults to start_date + 7 days).'},
            }
        ),
    },
    {
        'name': 'calendar_find_free_slots',
        'tier': TIER_READ,
        'description': 'Find open time slots of at least duration_minutes during working hours across all calendars.',
        'inputSchema': _schema(
            {
                'date': {'type': 'string', 'description': 'ISO date YYYY-MM-DD to check.'},
                'duration_minutes': {'type': 'integer', 'description': 'Minimum slot length in minutes (default 30).'},
                'work_start_hour': {'type': 'integer', 'description': 'Start of day hour 0..23 (default 9).'},
                'work_end_hour': {'type': 'integer', 'description': 'End of day hour 1..24 (default 17).'},
            },
            ['date'],
        ),
    },
    {
        'name': 'calendar_open_event',
        'tier': TIER_DRAFT,
        'description': 'Show one existing appointment in LumenCalendar and select it. Pass event_id (the uid from calendar_list_events or item_id from desktop_search) or a title in query, with its date when known.',
        'inputSchema': _schema(
            {
                'event_id': {'type': 'string', 'description': 'Exact event UID.'},
                'query': {'type': 'string', 'description': 'Event title, used when event_id is missing or no longer exists.'},
                'date': {'type': 'string', 'description': 'ISO date YYYY-MM-DD of the occurrence to show.'},
            }
        ),
    },
    {
        'name': 'calendar_open_event_draft',
        'tier': TIER_DRAFT,
        'description': 'Open a pre-filled, unsaved appointment editor window in LumenCalendar for user review.',
        'inputSchema': _schema(
            {
                'title': {'type': 'string', 'description': 'Appointment title.'},
                'date': {'type': 'string', 'description': 'ISO date YYYY-MM-DD.'},
                'time': {'type': 'string', 'description': 'Optional 24-hour HH:MM start time.'},
                'duration_minutes': {'type': 'integer', 'description': 'Duration in minutes (default 60).'},
                'location': {'type': 'string', 'description': 'Optional location or meeting link.'},
                'notes': {'type': 'string', 'description': 'Optional event notes.'},
                'all_day': {'type': 'boolean', 'description': 'Whether this is an all-day event.'},
            },
            ['title', 'date'],
        ),
    },
    {
        'name': 'calendar_save_event',
        'tier': TIER_WRITE,
        'description': 'Save an appointment directly into a local LumenCalendar .ics calendar and refresh open Calendar views.',
        'inputSchema': _schema(
            {
                'title': {'type': 'string'},
                'date': {'type': 'string', 'description': 'ISO date YYYY-MM-DD.'},
                'time': {'type': 'string', 'description': 'Optional HH:MM 24h start time (omit if all_day).'},
                'duration_minutes': {'type': 'integer', 'description': 'Duration in minutes (default 60).'},
                'location': {'type': 'string'},
                'notes': {'type': 'string'},
                'all_day': {'type': 'boolean'},
                'calendar': {'type': 'string', 'description': 'Local calendar name (default Personal).'},
            },
            ['title', 'date'],
        ),
    },
    # --- Contacts ---
    {
        'name': 'contacts_get_active_window',
        'tier': TIER_READ,
        'description': 'Inspect the currently selected person card in LumenContacts if open.',
        'inputSchema': _schema(),
    },
    {
        'name': 'contacts_search',
        'tier': TIER_READ,
        'description': 'Search local and connected address books by name, email, phone, or organization (works even when Contacts is closed).',
        'inputSchema': _schema(
            {'query': {'type': 'string', 'description': 'Search string (empty lists up to 50 contacts).'}},
        ),
    },
    {
        'name': 'contacts_open_contact',
        'tier': TIER_DRAFT,
        'description': 'Show one existing person in LumenContacts and select their card. Pass contact_id (the id from contacts_search or item_id from desktop_search) or a name or email address in query.',
        'inputSchema': _schema(
            {
                'contact_id': {'type': 'string', 'description': 'Exact contact id.'},
                'query': {'type': 'string', 'description': 'Name or email address, used when contact_id is missing or no longer exists.'},
            }
        ),
    },
    {
        'name': 'contacts_open_draft',
        'tier': TIER_DRAFT,
        'description': 'Open LumenContacts with a pre-filled, unsaved new contact form for the user to review and save.',
        'inputSchema': _schema(
            {
                'name': {'type': 'string', 'description': 'Full name.'},
                'email': {'type': 'string'},
                'phone': {'type': 'string'},
                'organization': {'type': 'string'},
                'job_title': {'type': 'string'},
                'note': {'type': 'string'},
            },
            ['name'],
        ),
    },
    {
        'name': 'contacts_save_person',
        'tier': TIER_WRITE,
        'description': 'Add a person directly to the local LumenContacts address book and refresh Contacts if open.',
        'inputSchema': _schema(
            {
                'first_name': {'type': 'string'},
                'last_name': {'type': 'string'},
                'email': {'type': 'string'},
                'phone': {'type': 'string'},
                'organization': {'type': 'string'},
                'job_title': {'type': 'string'},
                'note': {'type': 'string'},
            },
            ['first_name'],
        ),
    },
    # --- Mail ---
    {
        'name': 'mail_get_active_window',
        'tier': TIER_READ,
        'description': 'Read the currently selected mailbox folder and open message in LumenMail if Mail is open.',
        'inputSchema': _schema(),
    },
    {
        'name': 'mail_list_folders',
        'tier': TIER_READ,
        'description': 'List available local and synced online Mail folders/mailboxes without exposing credentials.',
        'inputSchema': _schema(),
    },
    {
        'name': 'mail_search_messages',
        'tier': TIER_READ,
        'description': 'Search local mbox folders and synced online Mail caches by sender, subject, or body keyword (works even when Mail is closed).',
        'inputSchema': _schema(
            {
                'query': {'type': 'string', 'description': 'Case-insensitive search term (e.g. sender name, email, or subject keyword).'},
                'folder': {'type': 'string', 'description': 'Optional folder filter.'},
                'max_results': {'type': 'integer', 'description': 'Max messages to return (default 20).'},
            }
        ),
    },
    {
        'name': 'mail_read_message',
        'tier': TIER_READ,
        'description': 'Read the plain-text body and metadata of a specific message ID returned by mail_search_messages.',
        'inputSchema': _schema(
            {'message_id': {'type': 'string', 'description': 'Message identifier from mail_search_messages.'}},
            ['message_id'],
        ),
    },
    {
        'name': 'mail_open_message',
        'tier': TIER_DRAFT,
        'description': 'Show one existing message in LumenMail and select it. Pass message_id (the id from mail_search_messages, item_id from desktop_search or an email Message-ID) or a subject in query.',
        'inputSchema': _schema(
            {
                'message_id': {'type': 'string', 'description': 'Exact message id.'},
                'folder': {'type': 'string', 'description': 'Optional folder from mail_search_messages, searched first.'},
                'query': {'type': 'string', 'description': 'Subject, used when message_id is missing or no longer exists.'},
            }
        ),
    },
    {
        'name': 'mail_open_compose_draft',
        'tier': TIER_DRAFT,
        'description': 'Open a pre-filled, unsent Compose Message draft window in LumenMail for the user to review and send.',
        'inputSchema': _schema(
            {
                'to': {'type': 'string', 'description': 'Recipient email address.'},
                'cc': {'type': 'string'},
                'subject': {'type': 'string'},
                'body': {'type': 'string'},
            }
        ),
    },
    {
        'name': 'mail_open_reply_draft',
        'tier': TIER_DRAFT,
        'description': 'Open an unsent reply draft window in LumenMail quoting the currently selected message.',
        'inputSchema': _schema(
            {'body': {'type': 'string', 'description': 'Draft reply text placed above the quoted message.'}},
        ),
    },
    {
        'name': 'mail_send_message',
        'tier': TIER_FULL_ACCESS_ONLY,
        'description': 'Queue and send an email directly via LumenMail. Available ONLY when Full Access (Unsupervised) mode is active; otherwise use mail_open_compose_draft.',
        'inputSchema': _schema(
            {
                'to': {'type': 'string'},
                'subject': {'type': 'string'},
                'body': {'type': 'string'},
            },
            ['to', 'subject', 'body'],
        ),
    },
    # --- Watch (IPTV, XMLTV Guide & DVR) ---
    {
        'name': 'watch_get_status',
        'tier': TIER_READ,
        'description': 'Inspect Lumen Watch state: view mode, Picture-in-Picture, playback state (playing/connecting/paused/stopped/error), current channel and airing XMLTV program, audio/subtitle tracks, volume/mute, active DVR recording, and channel/group counts (works even when Watch is closed).',
        'inputSchema': _schema(),
    },
    {
        'name': 'watch_search_channels',
        'tier': TIER_READ,
        'description': 'Search and filter IPTV channels and airing XMLTV programs in Lumen Watch by keyword, channel number, group/category, scope, or favorites without interrupting playback (works even when Watch is closed).',
        'inputSchema': _schema(
            {
                'query': {'type': 'string', 'description': 'Case-insensitive channel name, number, group, or airing program keyword.'},
                'group': {'type': 'string', 'description': 'Optional channel group/category filter (e.g. News, Science, Sports).'},
                'language': {'type': 'string', 'description': 'Only channels in this language, by its English name (e.g. Spanish). "Not Listed" finds the channels without one.'},
                'scope': {'type': 'string', 'description': 'Optional Watch scope (all, favorites, recent, or source:<id>; default all).'},
                'favorites_only': {'type': 'boolean', 'description': 'Only return favorite channels (default false).'},
                'max_results': {'type': 'integer', 'description': 'Maximum channels to return (1..100, default 30).'},
            }
        ),
    },
    {
        'name': 'watch_get_schedule',
        'tier': TIER_READ,
        'description': 'Read upcoming XMLTV program guide listings for a channel in Lumen Watch by channel_id, channel_number, or name query (defaults to the currently playing or selected channel).',
        'inputSchema': _schema(
            {
                'channel_id': {'type': 'string', 'description': 'Channel ID from watch_search_channels or watch_get_status.'},
                'channel_number': {'type': 'string', 'description': 'Optional channel number.'},
                'query': {'type': 'string', 'description': 'Optional channel name query if channel_id is omitted.'},
                'hours': {'type': 'number', 'description': 'Lookahead window in hours (0.5..24, default 6).'},
            }
        ),
    },
    {
        'name': 'watch_list_recordings',
        'tier': TIER_READ,
        'description': 'List active and completed DVR recordings in Lumen Watch with status, duration, file size, and path (works even when Watch is closed).',
        'inputSchema': _schema(),
    },
    {
        'name': 'watch_play_channel',
        'tier': TIER_DRAFT,
        'description': 'Tune Lumen Watch directly to a channel (by channel_id, channel_number, or name query) or play a saved DVR recording (by recording_id), launching Watch automatically if closed. Optionally set wait_ms to confirm whether a live stream connected or failed.',
        'inputSchema': _schema(
            {
                'channel_id': {'type': 'string', 'description': 'Exact channel_id from watch_search_channels.'},
                'channel_number': {'type': 'string', 'description': 'Channel number to tune.'},
                'query': {'type': 'string', 'description': 'Case-insensitive channel name match if channel_id is omitted.'},
                'recording_id': {'type': 'string', 'description': 'Optional DVR recording_id from watch_list_recordings to play.'},
                'wait_ms': {'type': 'integer', 'description': 'Optional milliseconds (0..5000, default 0) to wait for stream connection status (playing or error).'},
            }
        ),
    },
    {
        'name': 'watch_control_playback',
        'tier': TIER_DRAFT,
        'description': 'Control playback, audio/subtitle tracks, volume/mute, view mode (live/guide/recordings), Picture-in-Picture, or favorites in Lumen Watch.',
        'inputSchema': _schema(
            {
                'action': {
                    'type': 'string',
                    'enum': [
                        'play',
                        'pause',
                        'toggle_play_pause',
                        'stop',
                        'next_channel',
                        'previous_channel',
                        'mute',
                        'unmute',
                        'toggle_mute',
                        'set_volume',
                        'seek',
                        'select_audio_track',
                        'select_subtitle_track',
                        'set_view_mode',
                        'enter_pip',
                        'exit_pip',
                        'raise',
                        'toggle_favorite',
                    ],
                    'description': 'Playback or UI control action.',
                },
                'volume': {'type': 'number', 'description': 'Volume percentage 0..100 (for set_volume).'},
                'position_seconds': {'type': 'number', 'description': 'Seek target in seconds (for seek on VOD/recordings).'},
                'track_index': {'type': 'integer', 'description': 'Track index (for select_audio_track or select_subtitle_track; -1 turns subtitles off).'},
                'view_mode': {'type': 'string', 'enum': ['live', 'guide', 'recordings'], 'description': 'Target Watch mode (for set_view_mode).'},
                'channel_id': {'type': 'string', 'description': 'Optional channel_id (for toggle_favorite).'},
            },
            ['action'],
        ),
    },
    {
        'name': 'watch_record_stream',
        'tier': TIER_WRITE,
        'description': 'Start or stop lossless MPEG-TS DVR stream recording in Lumen Watch.',
        'inputSchema': _schema(
            {
                'action': {'type': 'string', 'enum': ['start', 'stop'], 'description': 'Start or stop DVR recording.'},
                'channel_id': {'type': 'string', 'description': 'Optional channel_id to record (defaults to playing or selected channel).'},
                'query': {'type': 'string', 'description': 'Optional channel name query if channel_id is omitted.'},
                'program_title': {'type': 'string', 'description': 'Optional custom recording title.'},
            },
            ['action'],
        ),
    },
    # --- Focus Sessions & Listen (Audio / MPRIS2) ---
    {
        'name': 'focus_get_status',
        'tier': TIER_READ,
        'description': 'Read the current Focus Session timer state: active/idle status, remaining minutes, progress (0.0..1.0), Quiet mode state, music state, active scene, and available saved workspace scenes.',
        'inputSchema': _schema(),
    },
    {
        'name': 'focus_start',
        'tier': TIER_DRAFT,
        'description': 'Start a reversible timed Focus Session (1..240 minutes) with Live Update Pill progress, optional Quiet / Do Not Disturb, optional workspace scene from scenes.json, and optional Listen / MPRIS2 music playback.',
        'inputSchema': _schema(
            {
                'duration_minutes': {'type': 'integer', 'description': 'Focus session length in minutes (1..240, default 25).'},
                'title': {'type': 'string', 'description': 'Optional short focus label (e.g. "Writing" or "Deep Work").'},
                'scene': {'type': 'string', 'description': 'Optional saved workspace scene name from scenes.json.'},
                'quiet': {'type': 'boolean', 'description': 'Enable Quiet / Do Not Disturb for the session duration (default true).'},
                'play_music': {'type': 'boolean', 'description': 'Start or resume Listen / active MPRIS2 playback (default false).'},
            }
        ),
    },
    {
        'name': 'focus_stop',
        'tier': TIER_DRAFT,
        'description': 'End the active Focus Session early, restoring pre-focus Do Not Disturb state and pausing Focus-initiated music playback.',
        'inputSchema': _schema(
            {
                'undo_scene': {'type': 'boolean', 'description': 'Optional: undo any scene layout applied at session start if unchanged (default false).'},
            }
        ),
    },
    {
        'name': 'listen_get_status',
        'tier': TIER_READ,
        'description': 'Inspect the active MPRIS2 media session and Lumen Listen saved library, queue, and playlists under ~/.local/share/lumen-music/ safely (even when Listen is closed, with private server URLs/tokens redacted).',
        'inputSchema': _schema(),
    },
    {
        'name': 'listen_control',
        'tier': TIER_DRAFT,
        'description': 'Control Lumen Listen or the active MPRIS2 media player (play, pause, toggle, next, previous, or open_listen with an optional local track or playlist).',
        'inputSchema': _schema(
            {
                'action': {
                    'type': 'string',
                    'enum': ['play', 'pause', 'toggle', 'next', 'previous', 'open_listen'],
                    'description': 'Media playback or Listen launch action.',
                },
                'path': {'type': 'string', 'description': 'Optional local audio file to play in Listen. A playlist (.m3u/.pls), an audiobook (.m4b/.m4a) or a folder is added to its library and asks first.'},
                'playlist': {'type': 'string', 'description': 'Optional saved playlist name from listen_get_status to open in Listen.'},
            },
            ['action'],
        ),
    },
    # --- System Settings & Notifications ---
    {
        'name': 'settings_get_status',
        'tier': TIER_READ,
        'description': 'Read current LumenStep system status: appearance, power/battery, network summary, audio volume/mute, and Desktop MCP configuration.',
        'inputSchema': _schema(),
    },
    {
        'name': 'settings_open_page',
        'tier': TIER_DRAFT,
        'description': 'Open System Settings directly to a named page (e.g. appearance, displays, sound, network, bluetooth, printers, continuity, accounts, actions, about).',
        'inputSchema': _schema(
            {'page': {'type': 'string', 'description': 'Settings category name.'}},
            ['page'],
        ),
    },
    {
        'name': 'settings_set_preference',
        'tier': TIER_WRITE,
        'description': 'Change an allowlisted reversible desktop setting (mode, tint, reducedMotion, dockDodge, autoSaver).',
        'inputSchema': _schema(
            {
                'key': {'type': 'string', 'enum': sorted(_SAFE_SETTINGS_KEYS)},
                'value': {'description': 'Boolean or integer/string setting value.'},
            },
            ['key', 'value'],
        ),
    },
    {
        'name': 'notifications_list',
        'tier': TIER_READ,
        'description': 'Read current desktop notification counts and active Live Activities.',
        'inputSchema': _schema(),
    },
    {
        'name': 'notifications_post',
        'tier': TIER_DRAFT,
        'description': 'Post a calm desktop notification to the LumenStep notification center.',
        'inputSchema': _schema(
            {
                'title': {'type': 'string', 'description': 'Notification summary line.'},
                'body': {'type': 'string', 'description': 'Optional detail text.'},
            },
            ['title'],
        ),
    },
    # --- Personal Apps (`~/Apps/` & App Builder) ---
    {
        'name': 'apps_list',
        'tier': TIER_READ,
        'description': 'List personal apps in ~/Apps/ and built-in starter templates (MiniCRM, PageStudio, FillUp, CleanCSV, FieldSlips).',
        'inputSchema': _schema(),
    },
    {
        'name': 'apps_validate',
        'tier': TIER_READ,
        'description': 'Validate a personal app manifest and Python source across the 4-cell Light/Dark/320px/200% layout & contrast matrix in <100 ms.',
        'inputSchema': _schema(
            {
                'manifest': {'type': 'object', 'description': 'app.json manifest object.'},
                'app_py': {'type': 'string', 'description': 'app.py Python 3 source code.'},
            },
            ['manifest', 'app_py'],
        ),
    },
    {
        'name': 'apps_run',
        'tier': TIER_DRAFT,
        'description': 'Launch or hot-reload a personal app folder in ~/Apps/ on native Wayland via LumenAppHost.',
        'inputSchema': _schema(
            {'name_or_path': {'type': 'string', 'description': 'App name or folder path in ~/Apps/.'}},
            ['name_or_path'],
        ),
    },
    {
        'name': 'apps_create',
        'tier': TIER_WRITE,
        'description': 'Create a new personal app folder inside ~/Apps/ from a starter template or custom app.json + app.py.',
        'inputSchema': _schema(
            {
                'name': {'type': 'string', 'description': 'App name (1..32 chars).'},
                'template_id': {'type': 'string', 'description': 'Starter template ID (crm, website_builder, tracker, csv_tool, field_slips).'},
                'manifest': {'type': 'object', 'description': 'Optional custom app.json manifest.'},
                'app_py': {'type': 'string', 'description': 'Optional custom app.py source.'},
            },
            ['name'],
        ),
    },
    {
        'name': 'apps_update',
        'tier': TIER_WRITE,
        'description': 'Update an existing personal app in ~/Apps/ after validation and hot-reload its live window.',
        'inputSchema': _schema(
            {
                'name_or_path': {'type': 'string'},
                'manifest': {'type': 'object'},
                'app_py': {'type': 'string'},
            },
            ['name_or_path', 'manifest', 'app_py'],
        ),
    },
    {
        'name': 'apps_export',
        'tier': TIER_WRITE,
        'description': 'Export a personal app to a shareable .lumenapp bundle, stripping data/ and SQLite databases.',
        'inputSchema': _schema(
            {
                'name_or_path': {'type': 'string'},
                'destination': {'type': 'string', 'description': 'Output .lumenapp file path.'},
            },
            ['name_or_path', 'destination'],
        ),
    },
    # --- Desktop Widgets ---
    {
        'name': 'widgets_catalog',
        'tier': TIER_READ,
        'description': 'List Desktop Widget primitives, built-in data sources, curated templates, and currently placed widgets.',
        'inputSchema': _schema(),
    },
    {
        'name': 'widgets_validate',
        'tier': TIER_READ,
        'description': 'Validate a Desktop Widget bundle across the 12-cell size/theme/scale/overflow/WCAG-contrast matrix in <100 ms and optionally render a PNG contact sheet.',
        'inputSchema': _schema(
            {
                'bundle': {
                    'type': 'object',
                    'description': (
                        'Widget manifest and declarative view tree (widget.json). For wall times set "format": "time" on '
                        'a text or number node, bound to an ISO-8601 datetime or "HH:MM"; it follows the desktop 12h/24h '
                        'preference unless "timeFormat" is "12h" or "24h".'
                    ),
                },
                'source_py': {
                    'type': 'string',
                    'description': (
                        'Optional zero-compile Python 3 stdlib source.py code. Format wall times with '
                        'ctx.format_time(datetime, epoch, ISO string or "HH:MM").'
                    ),
                },
                'contact_sheet_path': {'type': 'string', 'description': 'Optional output PNG path inside attached workspace.'},
            },
            ['bundle'],
        ),
    },
    {
        'name': 'widgets_preview',
        'tier': TIER_DRAFT,
        'description': 'Stage a validated widget draft or plain-English prompt preview in Create My Widget Studio without persisting installation.',
        'inputSchema': _schema(
            {
                'bundle': {'type': 'object', 'description': 'Optional explicit widget.json bundle.'},
                'source_py': {'type': 'string', 'description': 'Optional Python 3 source.py.'},
                'prompt': {'type': 'string', 'description': 'Optional plain-English request. It matches the ready-made widgets only (weather, clock, countdown, calendar, folder, habit, system). For anything else write the widget and pass `bundle`.'},
                'refine': {'type': 'boolean', 'description': 'When true, conversationally refines the active studio draft.'},
                'open_studio': {'type': 'boolean', 'description': 'Whether to raise the Widget Studio window.'},
            },
        ),
    },
    {
        'name': 'widgets_install',
        'tier': TIER_WRITE,
        'description': 'Place a validated Desktop Widget onto the user desktop. Requests carrying private data grants, network hosts, or Python scripts always require explicit human approval even in Full Access.',
        'inputSchema': _schema(
            {
                'bundle': {'type': 'object', 'description': 'Validated widget.json bundle.'},
                'source_py': {'type': 'string', 'description': 'Optional sandboxed Python 3 source.py.'},
                'size': {'type': 'string', 'enum': ['small', 'wide', 'large']},
                'x': {'type': 'integer'},
                'y': {'type': 'integer'},
            },
            ['bundle'],
        ),
    },
    {
        'name': 'widgets_update',
        'tier': TIER_WRITE,
        'description': 'Update an installed Desktop Widget definition, size, or settings.',
        'inputSchema': _schema(
            {
                'widget_id': _WIDGET_ID,
                'bundle': {'type': 'object'},
                'source_py': {'type': 'string'},
                'size': {'type': 'string', 'enum': ['small', 'wide', 'large']},
                'settings': {'type': 'object'},
            },
            ['widget_id', 'bundle'],
        ),
    },
    {
        'name': 'widgets_remove',
        'tier': TIER_WRITE,
        'description': 'Remove a placed Desktop Widget reversibly.',
        'inputSchema': _schema(
            {
                'widget_id': _WIDGET_ID,
            },
            ['widget_id'],
        ),
    },
    # --- ProjectCenter Personal Software Studio (Native LumenKit App Builder) ---
    {
        'name': 'projectcenter_list_templates',
        'tier': TIER_READ,
        'description': 'List first-party native Objective-C / LumenKit application templates (form, reader, visual, tidewatch) and existing ProjectCenter projects in allowed project folders.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Optional project root directory inside allowed folders to inspect.'},
            }
        ),
    },
    {
        'name': 'projectcenter_get_active_window',
        'tier': TIER_READ,
        'description': 'Inspect live ProjectCenter IDE state over org.lumenstep.MCP: open workspace project paths, active editor tab file, dirty unsaved files, active build/run status, and parsed compiler issues (path, line, column, level, message).',
        'inputSchema': _schema(),
    },
    {
        'name': 'projectcenter_create_project',
        'tier': TIER_WRITE,
        'description': 'Scaffold a complete native Objective-C / LumenKit Wayland application project (.pcproj, GNUmakefile, main.m, AppController.h/.m, Info-gnustep.plist, plus MainMenu.gorm when template is visual). Supports optional app_controller_h and app_controller_m custom Objective-C source overrides.',
        'inputSchema': _schema(
            {
                'project_name': {
                    'type': 'string',
                    'description': 'PascalCase project name matching ^[A-Z][A-Za-z0-9]{1,31}$ (no spaces, hyphens, or path separators).',
                },
                'template': {
                    'type': 'string',
                    'enum': ['form', 'reader', 'visual', 'tidewatch'],
                    'description': 'Starter template: form (LMForm), reader (LMReader), visual (.gorm Interface Builder), or tidewatch (chart sample). Defaults to form.',
                },
                'directory': {
                    'type': 'string',
                    'description': 'Optional space-free parent folder inside allowed folders (defaults to ~/LumenStep/Documents/Projects, ~/Documents/Projects, or the active workspace folder).',
                },
                'app_controller_h': {
                    'type': 'string',
                    'description': 'Optional custom Objective-C header source for AppController.h.',
                },
                'app_controller_m': {
                    'type': 'string',
                    'description': 'Optional custom Objective-C implementation source for AppController.m.',
                },
                'keep_both': {
                    'type': 'boolean',
                    'description': 'If true and the project folder already exists, allocate a space-free sibling name (e.g. MyApp2) instead of failing (default false).',
                },
            },
            ['project_name'],
        ),
    },
    {
        'name': 'projectcenter_build_project',
        'tier': TIER_WRITE,
        'description': 'Compile a LumenKit / ProjectCenter project (`nice -n 15 make -j2`, 45 s timeout) and parse GCC / Objective-C compiler and linker output into structured line/column diagnostics.',
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Path to the project folder (or its .pcproj).'},
                'clean': {'type': 'boolean', 'description': 'Run make clean before building (default false).'},
            },
            ['path'],
        ),
    },
    {
        'name': 'projectcenter_open_project',
        'tier': TIER_DRAFT,
        'description': "Open a project in ProjectCenter at an optional source file and 1-based line ('open_ide'), or launch the built native Wayland .app ('run_app').",
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Path to the project folder (or .pcproj / .app) inside allowed folders.'},
                'action': {
                    'type': 'string',
                    'enum': ['open_ide', 'run_app'],
                    'description': "Open in ProjectCenter ('open_ide', default) or run the built .app on native Wayland ('run_app').",
                },
                'file': {'type': 'string', 'description': 'Optional source file (relative to project or absolute) to focus in ProjectCenter.'},
                'line': {'type': 'integer', 'description': 'Optional 1-based line number to jump to in ProjectCenter.'},
                'column': {'type': 'integer', 'description': 'Optional 1-based column number to jump to in ProjectCenter.'},
                'open_beside': {'type': 'boolean', 'description': 'Tile ProjectCenter or the launched app beside Assistant (default false).'},
            },
            ['path'],
        ),
    },
    {
        'name': 'projectcenter_verify_app',
        'tier': TIER_DRAFT,
        'description': (
            'Run an already built LumenKit .app on a private offscreen display in light, dark and compact 320-unit cells, '
            'without touching the live desktop. Returns per-cell PNG paths and measurements, a contact sheet PNG, and any '
            'Objective-C exceptions or early exits. Look at the contact sheet before calling the app finished. '
            'Build first with projectcenter_build_project.'
        ),
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Path to the built project folder (or its .app) inside allowed folders.'},
            },
            ['path'],
        ),
    },
    {
        'name': 'projectcenter_inspect_gorm',
        'tier': TIER_READ,
        'description': (
            "Inspect a .gorm interface: custom classes, outlets, actions and archived strings. 'mismatches' lists outlets "
            'with no matching ivar or property, actions with no implementation, and classes with no source in the project.'
        ),
        'inputSchema': _schema(
            {
                'path': {'type': 'string', 'description': 'Path to a project folder (uses Resources/MainMenu.gorm first) or a .gorm folder inside allowed folders.'},
            },
            ['path'],
        ),
    },
    # --- Activity Monitor & Store (read-only) ---
    {
        'name': 'activity_get_snapshot',
        'tier': TIER_READ,
        'description': 'Measure CPU load, memory, temperatures, GPU use and the busiest processes, with credentials removed from command lines. Includes the Activity Monitor view when it is open, with the time and age of its reading: it is held while live is false. Cannot stop processes.',
        'inputSchema': _schema(
            {
                'limit': {'type': 'integer', 'description': 'Number of processes to return, 1 to 25 (default 10).'},
                'query': {'type': 'string', 'description': 'Optional process name or command text to match.'},
            }
        ),
    },
    {
        'name': 'store_search_packages',
        'tier': TIER_READ,
        'description': 'Search the local APT catalog by package name and description. Works offline and changes nothing.',
        'inputSchema': _schema(
            {
                'query': {'type': 'string', 'description': 'Plain search words.'},
                'limit': {'type': 'integer', 'description': 'Maximum packages to return, 1 to 50 (default 20).'},
            },
            ['query'],
        ),
    },
    {
        'name': 'store_inspect_package',
        'tier': TIER_READ,
        'description': 'Read the version, installed state, description, section and size of one package from local APT metadata.',
        'inputSchema': _schema(
            {'package': {'type': 'string', 'description': 'Exact Debian package name.'}},
            ['package'],
        ),
    },
    {
        'name': 'store_open_package',
        'tier': TIER_DRAFT,
        'description': 'Open a package page in Store for the user to review. Never installs, removes or updates anything. Only the user can do that in Store.',
        'inputSchema': _schema(
            {'package': {'type': 'string', 'description': 'Exact Debian package name.'}},
            ['package'],
        ),
    },
    *__import__('terminal_mcp').TERMINAL_MCP_TOOLS,
    *__import__('camera_mcp').CAMERA_MCP_TOOLS,
    *__import__('preview_ocr').PREVIEW_OCR_MCP_TOOLS,
    *__import__('listen_mcp').LISTEN_MCP_TOOLS,
    *__import__('project_studio').GORM_STUDIO_MCP_TOOLS,
    *__import__('reference_mcp').REFERENCE_MCP_TOOLS,
    *vm_mcp.VM_MCP_TOOLS,
    *notes_mcp.TOOLS,
    # --- Structured Clarifying Question & Claude Permission Bridges ---
    {
        'name': 'ask_question',
        'tier': TIER_READ,
        'internal_only': True,
        'description': (
            'Ask the user a concise multiple-choice question inline in LumenAssistant ONLY when '
            'genuinely blocked between 2 to 5 concrete options. Never use for decorative follow-up '
            'suggestions after completing a task.'
        ),
        'inputSchema': _schema(
            {
                'question': {
                    'type': 'string',
                    'description': 'Clear, concise question explaining the decision needed.',
                },
                'options': {
                    'type': 'array',
                    'items': {'type': 'string'},
                    'description': '2 to 5 distinct option labels for the user to choose from.',
                },
                'allow_custom': {
                    'type': 'boolean',
                    'description': 'Allow the user to type a custom reply in the composer instead (default true).',
                },
            },
            ['question', 'options'],
        ),
    },
    {
        'name': 'request_permission',
        'tier': TIER_READ,
        'internal_only': True,
        'description': 'Internal permission prompt bridge used by subscription CLI harnesses to request inline user approval in LumenAssistant.',
        'inputSchema': _schema(
            {
                'tool_name': {'type': 'string'},
                'input': {'type': 'object'},
                'tool_use_id': {'type': 'string'},
            },
            ['tool_name'],
        ),
    },
]

_TEXT_OUTCOME_EXTS = frozenset({
    '.md', '.txt', '.py', '.json', '.sh', '.m', '.h', '.c',
    '.yaml', '.yml', '.toml', '.ini', '.cfg', '.log', '.csv',
})


def _render_widget_outcome_preview(bundle: dict, size_name: str = 'wide') -> str:
    """Render a crisp 1x single-card PNG preview for Assistant outcome chips.

    Returns an empty string if Cairo or the widgets module is unavailable.
    """
    try:
        if not isinstance(bundle, dict):
            return ''
        import cairo
        import widgets as widgets_mod

        sizes = [s for s in (bundle.get('sizes') or []) if s in widgets_mod.SIZE_DIMENSIONS]
        pref = str(bundle.get('preferred_size') or '').strip()
        if size_name in widgets_mod.SIZE_DIMENSIONS and (not sizes or size_name in sizes):
            sz = size_name
        elif pref in widgets_mod.SIZE_DIMENSIONS and (not sizes or pref in sizes):
            sz = pref
        elif sizes:
            sz = sizes[0]
        else:
            sz = 'wide'

        card_w, card_h = widgets_mod.SIZE_DIMENSIONS.get(sz, widgets_mod.SIZE_DIMENSIONS['wide'])
        margin = 16
        surf_w = int(card_w + 2 * margin)
        surf_h = int(card_h + 2 * margin)

        sample_data = bundle.get('sample') if isinstance(bundle.get('sample'), dict) else {}
        solved = widgets_mod.solve_widget_layout(bundle, sz, sample_data)
        pal = widgets_mod._palette_colors('light')

        surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, surf_w, surf_h)
        ctx = cairo.Context(surface)
        ctx.set_source_rgba(0, 0, 0, 0)
        ctx.set_operator(cairo.OPERATOR_SOURCE)
        ctx.paint()
        ctx.set_operator(cairo.OPERATOR_OVER)

        widgets_mod._cairo_rounded_rect(ctx, float(margin), float(margin), float(card_w), float(card_h), 12.0)
        ctx.set_source_rgb(*widgets_mod._hex_to_rgb(pal['surface']))
        ctx.fill()

        widgets_mod._paint_resolved_tree_cairo(ctx, solved['tree'], float(margin), float(margin), pal)
        if hasattr(widgets_mod, '_paint_aperture_rim_cairo'):
            widgets_mod._paint_aperture_rim_cairo(
                ctx, float(margin), float(margin), float(card_w), float(card_h), dark=False
            )

        base_dir = Path(os.environ['XDG_RUNTIME_DIR']) if os.environ.get('XDG_RUNTIME_DIR') else Path(tempfile.gettempdir())
        preview_dir = base_dir / 'lumen-widget-previews'
        preview_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(preview_dir, 0o700)

        raw_id = str(bundle.get('id') or bundle.get('widget_id') or bundle.get('name') or 'widget')
        safe_id = re.sub(r'[^A-Za-z0-9_-]+', '_', raw_id).strip('_')[:64] or 'widget'
        out_path = preview_dir / f'{safe_id}.png'
        surface.write_to_png(str(out_path))
        os.chmod(out_path, 0o600)
        return str(out_path)
    except Exception:
        return ''


def _record_chips(chips: list[dict]) -> list[dict]:
    """Keep the first three chips that open different things."""
    kept, seen = [], set()
    for chip in chips:
        record = next((chip[key] for key in ('event_id', 'contact_id', 'message_id') if chip.get(key)), None)
        key = ((chip['action'], record) if record
               else tuple(sorted((name, str(value)) for name, value in chip.items())))
        if key not in seen:
            seen.add(key)
            kept.append(chip)
    kept = kept[:3]
    mail = [chip for chip in kept if chip['action'] == 'open_mail']
    if len(mail) > 1:
        # One message needs no name. Several do.
        for chip in mail:
            subject = chip['query']
            chip['label'] = f"Open {subject if len(subject) <= 40 else subject[:39].rstrip() + '…'} in Mail"
    return kept


def outcomes_for_mcp_tool(name: str, args: dict, result: dict) -> list[dict]:
    """Return concrete, verified 1-click UI outcome descriptors for a completed `lumen-mcp` call."""
    # A failed verification still has a contact sheet worth opening.
    if not isinstance(result, dict) or (result.get('ok') is False and name != 'projectcenter_verify_app'):
        return []
    args = args if isinstance(args, dict) else {}

    if name == 'desktop_search':
        from recall import outcome_for_hit
        return _record_chips([outcome_for_hit(hit) for hit in result.get('results') or ()])

    def opened(key: str, live_key: str, title: str) -> tuple[dict]:
        """One record: as a running application described it, or as it was asked for."""
        return ({**result, live_key: result.get(live_key) or result.get(key),
                 title: result.get(title) or result.get('query')},)

    if name in ('calendar_list_events', 'calendar_open_event'):
        from recall import event_outcome
        return _record_chips([
            event_outcome(ev.get('uid'), ev.get('title'), ev.get('date') or ev.get('start'))
            for ev in (result.get('events') or () if name == 'calendar_list_events' else opened('event_id', 'uid', 'title'))
            if ev.get('uid') or ev.get('title')])
    if name in ('contacts_search', 'contacts_open_contact'):
        from recall import contact_outcome
        return _record_chips([
            contact_outcome(person.get('id'), person.get('name'))
            for person in (result.get('contacts') or () if name == 'contacts_search' else opened('contact_id', 'id', 'name'))
            if person.get('id') or person.get('name')])
    if name in ('mail_search_messages', 'mail_read_message', 'mail_open_message'):
        from recall import mail_outcome
        return _record_chips([
            mail_outcome(msg.get('id'), msg.get('subject'), msg.get('folder'))
            for msg in (result.get('messages') or () if name == 'mail_search_messages' else opened('message_id', 'id', 'subject'))
            if msg.get('id') or msg.get('subject')])

    if name in ('notes_list', 'notes_search', 'notes_read'):
        rows = [result['note']] if 'note' in result else result.get('notes', [])
        return _record_chips([dict(action='open_note', note_id=row['id'], icon='document',
                                   label='Open ' + ' '.join(row['title'].split())[:40] + ' in Notes')
                              for row in rows[:3]])
    if name in notes_mcp.DRAFT_TOOLS:
        label = 'Show Notes' if name == 'notes_open' else 'Review in Notes'
        return [dict(label=label, action='focus_app', app='Notes', icon='document')]
    if name.startswith('notes_') and result.get('id'):
        return [dict(action='open_note', note_id=result['id'], icon='document', label='Open in Notes')]

    if name in ('editor_open_file', 'editor_new_note_draft', 'editor_edit_tab'):
        p = str(result.get('path') or args.get('path') or '').strip()
        if p:
            return [{'label': f'Open {Path(p).name} in Editor', 'action': 'open_editor', 'path': p, 'icon': 'document'}]
        return [{'label': 'Show in Editor', 'action': 'focus_app', 'app': 'Editor', 'icon': 'document'}]

    if name == 'files_write_text':
        p = str(result.get('path') or args.get('path') or '').strip()
        if not p:
            return []
        fname = Path(p).name
        chips = [{'label': f'Reveal {fname} in Files', 'action': 'reveal_file', 'path': p, 'icon': 'folder'}]
        if Path(p).suffix.lower() in _TEXT_OUTCOME_EXTS:
            chips.append({'label': f'Open {fname} in Editor', 'action': 'open_editor', 'path': p, 'icon': 'document'})
        return chips

    if name == 'files_move_or_copy':
        p = str(result.get('destination') or '').strip()
        if p:
            return [{'label': f'Reveal {Path(p).name} in Files', 'action': 'reveal_file', 'path': p, 'icon': 'folder'}]
        return []

    if name == 'files_inspect_archive':
        p = str(result.get('path') or '').strip()
        return [{'label': 'Open in Files', 'action': 'open_files', 'path': p, 'icon': 'folder'}] if p else []

    if name == 'files_batch_rename':
        p = str(result.get('directory') or '').strip()
        plan = result.get('plan') if isinstance(result.get('plan'), list) else []
        if not p or not plan or result.get('dry_run'):
            return []
        names = [str(row.get('new_name') or '') for row in plan[:200] if isinstance(row, dict)]
        return [{'label': 'Open in Files', 'action': 'open_files', 'path': p, 'names': names, 'icon': 'folder'}]

    if name == 'activity_get_snapshot':
        q = str(args.get('query') or '').strip()
        return [{'label': 'Open Activity Monitor', 'action': 'open_activity', 'icon': 'sliders',
                 **({'query': q} if q else {})}]

    if name == 'store_open_package':
        pkg = str(result.get('package') or '').strip()
        return [{'label': f'View {pkg} in Store', 'action': 'open_store', 'package': pkg, 'icon': 'grid'}] if pkg else []

    if name.startswith('terminal_'):
        import terminal_mcp

        return terminal_mcp.outcomes_for_terminal_mcp_tool(name, args, result)

    if name.startswith('camera_'):
        import camera_mcp

        return camera_mcp.outcomes_for_camera_mcp_tool(name, args, result)

    if name == 'preview_ocr_pdf_pages':
        import preview_ocr

        return preview_ocr.outcomes_for_preview_ocr_mcp_tool(name, args, result)

    if name in ('listen_transcribe_media', 'listen_seek_seconds'):
        import listen_mcp

        return listen_mcp.outcomes_for_listen_mcp_tool(name, args, result)

    if name in ('projectcenter_compose_gorm', 'gorm_open_interface', 'gorm_get_active_window'):
        import project_studio

        return project_studio.outcomes_for_gorm_studio_tool(name, args, result)

    if name.startswith(('dictionary_', 'fonts_')):
        import reference_mcp

        return reference_mcp.outcomes_for_reference_mcp_tool(name, args, result)

    if name == 'files_reveal':
        p = str(result.get('path') or args.get('path') or '').strip()
        return [{'label': 'Show Files', 'action': 'focus_app', 'app': 'Files', 'path': p, 'icon': 'folder'}]

    if name in ('mail_open_compose_draft', 'mail_open_reply_draft'):
        return [{'label': 'Show Mail Draft', 'action': 'focus_app', 'app': 'Mail', 'icon': 'document'}]

    if name == 'calendar_open_event_draft':
        return [{'label': 'Show Event Draft', 'action': 'focus_app', 'app': 'Calendar', 'icon': 'list'}]
    if name == 'calendar_save_event':
        return [{'label': 'Open Calendar', 'action': 'focus_app', 'app': 'Calendar', 'icon': 'list'}]

    if name == 'contacts_open_draft':
        return [{'label': 'Show Contact Draft', 'action': 'focus_app', 'app': 'Contacts', 'icon': 'list'}]
    if name == 'contacts_save_person':
        return [{'label': 'Open Contacts', 'action': 'focus_app', 'app': 'Contacts', 'icon': 'list'}]

    if name == 'screen_capture_image':
        p = str(result.get('path') or '').strip()
        if p:
            return [
                {'label': 'Open Capture in Preview', 'action': 'open_preview', 'path': p, 'icon': 'image'},
                {'label': 'Reveal in Files', 'action': 'reveal_file', 'path': p, 'icon': 'folder'},
            ]
        return []

    if name == 'preview_open_page':
        p = str(result.get('path') or args.get('path') or '').strip()
        raw_pg = result.get('page') if result.get('page') is not None else args.get('page')
        pg = int(raw_pg) if isinstance(raw_pg, (int, float)) and int(raw_pg) > 0 else 0
        find_q = str(result.get('find') or args.get('find') or '').strip()
        if p and pg > 0:
            chip = {'label': f'Open p. {pg} in Preview', 'action': 'open_preview', 'path': p, 'page': pg, 'icon': 'document'}
            if find_q:
                chip['find'] = find_q
            return [chip]
        if p:
            return [{'label': f'Open {Path(p).name} in Preview', 'action': 'open_preview', 'path': p, 'icon': 'document'}]
        return [{'label': 'Show in Preview', 'action': 'focus_app', 'app': 'Preview', 'icon': 'document'}]

    if name == 'preview_read_pdf_pages':
        p = str(result.get('path') or args.get('path') or '').strip()
        if not p:
            return []
        pages = result.get('pages') if isinstance(result.get('pages'), list) else []
        first_pg = pages[0].get('page') if (pages and isinstance(pages[0], dict)) else None
        raw_pg = first_pg if first_pg is not None else (result.get('start_page') or args.get('start_page') or 1)
        pg = int(raw_pg) if isinstance(raw_pg, (int, float)) and int(raw_pg) > 0 else 1
        return [{'label': f'Open p. {pg} in Preview', 'action': 'open_preview', 'path': p, 'page': pg, 'icon': 'document'}]

    if name == 'preview_search_pdf':
        p = str(result.get('path') or args.get('path') or '').strip()
        matches = result.get('matches') if isinstance(result.get('matches'), list) else []
        if not p or not matches:
            return []
        find_q = str(result.get('query') or args.get('query') or '').strip()
        chips = []
        seen_pages: set[int] = set()
        for item in matches:
            if not isinstance(item, dict):
                continue
            raw_pg = item.get('page')
            pg = int(raw_pg) if isinstance(raw_pg, (int, float)) else 0
            if pg <= 0 or pg in seen_pages:
                continue
            seen_pages.add(pg)
            chip = {'label': f'Open p. {pg} in Preview', 'action': 'open_preview', 'path': p, 'page': pg, 'icon': 'document'}
            if find_q:
                chip['find'] = find_q
            chips.append(chip)
            if len(chips) >= 2:
                break
        return chips

    if name in ('reader_open_article', 'reader_read_article'):
        art = result.get('article') if isinstance(result.get('article'), dict) else result
        aid = str(art.get('article_id') or args.get('article_id') or '').strip()
        title = str(art.get('title') or args.get('query') or '').strip()
        if aid or title:
            chip = {'label': 'Open in Reader', 'action': 'open_reader', 'app': 'Reader', 'icon': 'list'}
            if aid:
                chip['article_id'] = aid
            if title:
                chip['query'] = title
            return [chip]
        return [{'label': 'Open in Reader', 'action': 'focus_app', 'app': 'Reader', 'icon': 'list'}]

    if name in ('recorder_open_recording', 'recorder_read_transcript', 'recorder_start_recording', 'recorder_stop_recording'):
        rec = result.get('recording') if isinstance(result.get('recording'), dict) else result
        rid = str(result.get('recording_id') or rec.get('recording_id') or args.get('recording_id') or '').strip()
        q = str(result.get('title') or rec.get('title') or args.get('query') or '').strip()
        raw_seek = args.get('seek_seconds')
        if name == 'recorder_start_recording':
            return [{'label': 'Open in Recorder', 'action': 'focus_app', 'app': 'Recorder', 'icon': 'list'}]
        if rid or q:
            chip = {'label': 'Open in Recorder', 'action': 'open_recorder', 'app': 'Recorder', 'icon': 'list'}
            if rid:
                chip['recording_id'] = rid
            if q:
                chip['query'] = q
            if isinstance(raw_seek, (int, float)) and not isinstance(raw_seek, bool) and float(raw_seek) >= 0.0:
                chip['seek_seconds'] = round(float(raw_seek), 2)
            return [chip]
        return [{'label': 'Open in Recorder', 'action': 'focus_app', 'app': 'Recorder', 'icon': 'list'}]

    if name in ('clip_transcribe_video', 'clip_export_subtitles', 'clip_open_trim_draft'):
        video = str(result.get('source_path') or result.get('path') or '').strip()
        if not video:
            return []
        chip = {'label': 'Open in Clip', 'action': 'open_clip', 'kind': 'open_clip', 'app': 'Clip', 'path': video, 'icon': 'video'}
        found = result.get('segments') if result.get('query') else None
        if found:
            chip.update(start_seconds=found[0]['start_ms'] / 1000, end_seconds=found[0]['end_ms'] / 1000)
        for key in ('start_seconds', 'end_seconds'):
            if key in result:
                chip[key] = result[key]
        if name != 'clip_export_subtitles':
            return [chip]
        saved = str(result['path'])
        return [{'label': f'Reveal {Path(saved).name} in Files', 'action': 'reveal_file', 'path': saved, 'icon': 'folder'}, chip]

    if name in ('watch_play_channel', 'watch_record_stream'):
        return [{'label': 'Show Watch', 'action': 'focus_app', 'app': 'Watch', 'icon': 'video'}]

    if name == 'focus_start':
        return [{'label': 'Show Focus Session', 'action': 'show_focus', 'icon': 'sliders'}]

    if name == 'listen_control':
        return [{'label': 'Show Listen', 'action': 'focus_app', 'app': 'Listen', 'icon': 'sliders'}]

    if name in ('settings_open_page', 'settings_set_preference', 'appearance_set'):
        pg = str(result.get('page') or args.get('page') or '').strip()
        return [{'label': 'System Settings', 'action': 'open_settings_page', 'page': pg, 'icon': 'sliders'}]

    if name == 'widgets_preview':
        bnd = (
            result.get('bundle')
            or result.get('draft')
            or args.get('bundle')
            or {}
        )
        wname = str(result.get('name') or (bnd.get('name') if isinstance(bnd, dict) else '') or 'Widget').strip() or 'Widget'
        png = str(result.get('preview_image') or '').strip()
        return [{
            'label': f'Open {wname} in Create My Widget',
            'action': 'open_widget_studio',
            'mode': 'create',
            'icon': 'grid',
            **({'preview_image': png} if png else {}),
        }]

    if name == 'widgets_validate':
        if result.get('valid') is not True:
            return []
        png = str(result.get('preview_image') or '').strip()
        return [{
            'label': 'Stage in Create My Widget',
            'action': 'open_widget_studio',
            'mode': 'create',
            'icon': 'grid',
            **({'preview_image': png} if png else {}),
        }]

    if name in ('widgets_install', 'widgets_update'):
        bnd = args.get('bundle') if isinstance(args.get('bundle'), dict) else {}
        wid = str(result.get('widget_id') or args.get('widget_id') or '').strip()
        wname = str(result.get('name') or bnd.get('name') or 'Widget').strip() or 'Widget'
        png = str(result.get('preview_image') or '').strip()
        return [
            {
                'label': 'Peek Widgets (Super+W)',
                'action': 'peek_widgets',
                'widget_id': wid,
                'icon': 'grid',
                **({'preview_image': png} if png else {}),
            },
            {
                'label': f'Edit {wname} in Studio',
                'action': 'open_widget_studio',
                'mode': 'create',
                'widget_id': wid,
                'icon': 'sliders',
            },
        ]

    if name == 'projectcenter_verify_app':
        sheet = str(result.get('contact_sheet_path') or '').strip()
        proj_path = str(result.get('project_path') or '').strip()
        if not sheet or not proj_path or Path(sheet).is_symlink() or not Path(sheet).is_file():
            return []
        proj_name = str(result.get('project_name') or '').strip() or Path(proj_path).name
        return [
            {'label': 'Open Verification Sheet in Preview', 'action': 'open_preview', 'path': sheet, 'icon': 'image'},
            {
                'label': f'Open {proj_name} in ProjectCenter',
                'action': 'open_projectcenter',
                'path': proj_path,
                'project_name': proj_name,
                'icon': 'document',
            },
        ]

    if name in ('projectcenter_create_project', 'projectcenter_build_project', 'projectcenter_open_project'):
        proj_path = str(result.get('project_path') or result.get('path') or args.get('path') or '').strip()
        if not proj_path:
            return []
        p_obj = Path(proj_path)
        if p_obj.name == 'PC.project':
            p_obj = p_obj.parent
        if p_obj.suffix in ('.pcproj', '.app'):
            p_obj = p_obj.parent
        proj_dir_str = str(p_obj)
        proj_name = (
            str(result.get('project_name') or result.get('name') or args.get('project_name') or p_obj.name).strip()
            or p_obj.name
        )
        open_chip: dict = {
            'label': f'Open {proj_name} in ProjectCenter',
            'action': 'open_projectcenter',
            'path': proj_dir_str,
            'project_name': proj_name,
            'icon': 'document',
        }
        opt_file = str(result.get('file') or args.get('file') or '').strip()
        raw_ln = result.get('line') if result.get('line') is not None else args.get('line')
        ln = int(raw_ln) if isinstance(raw_ln, (int, float)) and not isinstance(raw_ln, bool) and int(raw_ln) > 0 else 0
        if opt_file:
            open_chip['file'] = opt_file
        if ln > 0:
            open_chip['line'] = ln
        chips = [open_chip]

        exe_path = str(result.get('executable') or '').strip()
        is_built = bool(result.get('built'))
        if not exe_path and (p_obj / f'{proj_name}.app' / proj_name).is_file():
            cand_exe = p_obj / f'{proj_name}.app' / proj_name
            if os.access(cand_exe, os.X_OK):
                exe_path = str(cand_exe)
                is_built = True
        elif exe_path and not is_built:
            is_built = Path(exe_path).is_file() and os.access(exe_path, os.X_OK)
        if is_built and exe_path:
            chips.append(
                {
                    'label': f'Launch {proj_name}.app',
                    'action': 'launch_project_app',
                    'path': exe_path,
                    'project_path': proj_dir_str,
                    'project_name': proj_name,
                    'icon': 'forward',
                }
            )
        return chips

    return []

TOOL_BY_NAME: dict[str, dict] = {t['name']: t for t in TOOL_DEFINITIONS}


def public_mcp_tools(*, full_access: bool = False, include_internal: bool = False) -> list[dict]:
    """Return MCP `tools/list` definitions filtered by session capability."""
    out = []
    vm_installed = vm_mcp.installed()
    notes_installed = notes_mcp.installed()
    for spec in TOOL_DEFINITIONS:
        if spec['name'].startswith('notes_') and not notes_installed:
            continue
        if spec['name'].startswith('vm_') and not vm_installed:
            continue
        if spec['name'] == 'vm_exec' and (full_access or not include_internal):
            continue
        if spec.get('internal_only') and not include_internal:
            continue
        if spec['tier'] == TIER_FULL_ACCESS_ONLY and not full_access:
            continue
        tier = spec['tier']
        out.append(
            {
                'name': spec['name'],
                'description': spec['description'],
                'inputSchema': spec['inputSchema'],
                'annotations': {
                    'readOnlyHint': tier == TIER_READ,
                    'destructiveHint': spec['name'] in ('files_trash', 'windows_close', 'mail_send_message',
                                                        'vm_restore_point', 'vm_discard_sandbox', 'vm_exec'),
                    'openWorldHint': spec['name'] in ('mail_send_message', 'vm_control', 'vm_download_os',
                                                     'vm_finish_install'),
                },
            }
        )
    return out


# ============================================================================
# Offline / Closed-App Store Readers & Writers (Calendar, Contacts, Mail)
# ============================================================================

def _ics_escape(value: str) -> str:
    return (
        (value or '')
        .replace('\\', '\\\\')
        .replace(';', '\\;')
        .replace(',', '\\,')
        .replace('\r\n', '\\n')
        .replace('\n', '\\n')
    )


def append_local_ics_event(
    home: Path,
    *,
    title: str,
    event_date: str,
    start_time: str = '',
    duration_minutes: int = 60,
    location: str = '',
    notes: str = '',
    all_day: bool = False,
    calendar_name: str = 'Personal',
) -> dict:
    """Append a VEVENT atomically to `~/GNUstep/Library/LumenCalendar/<calendar>.ics`."""
    day = date.fromisoformat(event_date.strip())
    cal_clean = re.sub(r'[^A-Za-z0-9 _.-]+', '', (calendar_name or 'Personal').strip()) or 'Personal'
    stores_dir = home / 'GNUstep/Library/LumenCalendar/Stores'
    stores_dir.mkdir(parents=True, exist_ok=True)
    ics_path = stores_dir / f'{cal_clean}.ics'

    uid = f'lumen-mcp-{uuid.uuid4()}'
    stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    dur = max(5, min(1440, int(duration_minutes or 60)))

    vevent_lines = [
        'BEGIN:VEVENT',
        f'UID:{uid}',
        f'DTSTAMP:{stamp}',
        f'SUMMARY:{_ics_escape(title.strip())}',
    ]
    if all_day or not (start_time or '').strip():
        dt_start = day.strftime('%Y%m%d')
        dt_end = (day + timedelta(days=1)).strftime('%Y%m%d')
        vevent_lines.append(f'DTSTART;VALUE=DATE:{dt_start}')
        vevent_lines.append(f'DTEND;VALUE=DATE:{dt_end}')
    else:
        parts = start_time.strip().split(':')
        hh = max(0, min(23, int(parts[0])))
        mm = max(0, min(59, int(parts[1]) if len(parts) > 1 else 0))
        st_dt = datetime.combine(day, dtime(hh, mm))
        en_dt = st_dt + timedelta(minutes=dur)
        vevent_lines.append(f"DTSTART:{st_dt.strftime('%Y%m%dT%H%M%S')}")
        vevent_lines.append(f"DTEND:{en_dt.strftime('%Y%m%dT%H%M%S')}")
    if location.strip():
        vevent_lines.append(f'LOCATION:{_ics_escape(location.strip())}')
    if notes.strip():
        vevent_lines.append(f'DESCRIPTION:{_ics_escape(notes.strip())}')
    vevent_lines.append('END:VEVENT')
    vevent_block = '\r\n'.join(vevent_lines) + '\r\n'

    existing = ''
    if ics_path.is_file():
        existing = ics_path.read_text(encoding='utf-8', errors='replace')
    if 'END:VCALENDAR' in existing:
        idx = existing.rfind('END:VCALENDAR')
        updated = existing[:idx].rstrip('\r\n') + '\r\n' + vevent_block + 'END:VCALENDAR\r\n'
    else:
        updated = (
            'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//LumenStep//Calendar//EN\r\n'
            + vevent_block
            + 'END:VCALENDAR\r\n'
        )
    _atomic_write_private(ics_path, updated.encode('utf-8'), 0o600)
    return {'uid': uid, 'calendar': cal_clean, 'path': str(ics_path), 'date': day.isoformat()}


def local_event_uids(home: Path) -> dict[tuple[str, str], list[tuple[datetime | None, bool, str]]]:
    """Map `(calendar, title)` in the local .ics stores to `(start, repeats, UID)` entries."""
    from recall import _components, _first, _read_store
    found: dict[tuple[str, str], list[tuple[datetime | None, bool, str]]] = {}
    for path in sorted((home / 'GNUstep/Library/LumenCalendar/Stores').glob('[!.]*.ics')):
        try:
            events = _components(_read_store(path), 'VEVENT')
        except (OSError, ValueError):
            continue
        for props in events:
            uid = _first(props, 'UID').strip()
            if uid:
                start, _date_only = clock_calendar._parse_ical_date(_first(props, 'DTSTART'))
                title = _first(props, 'SUMMARY').strip() or '(No title)'
                found.setdefault((path.stem, title), []).append((start, 'RRULE' in props, uid))
    return found


def _matching_uid(uids: dict, row: dict, start) -> str:
    """Return the UID of one listed event, or nothing when the title fits several."""
    entries = uids.get((row['calendar'], row['title']), ())
    exact = [uid for when, _repeats, uid in entries if when == start]
    series = [uid for when, repeats, uid in entries
              if repeats and when is not None and isinstance(start, datetime) and when.time() == start.time()]
    for matches in (exact, series):
        if matches:
            return matches[0] if len(matches) == 1 else ''
    return ''


def _extract_primary_str(val) -> str:
    if isinstance(val, str):
        return val.strip()
    if isinstance(val, list):
        for item in val:
            s = _extract_primary_str(item)
            if s:
                return s
    if isinstance(val, dict):
        for k in ('value', 'Value', 'email', 'phone', 'text'):
            if k in val:
                s = _extract_primary_str(val[k])
                if s:
                    return s
        for v in val.values():
            s = _extract_primary_str(v)
            if s:
                return s
    return ''


def search_contacts_stores(home: Path, query: str = '', max_results: int = 40) -> list[dict]:
    """Search `AddressBook.plist`, `.vcf` files, and cached `library.sqlite` contacts (zero credentials)."""
    q = (query or '').strip().casefold()
    results: list[dict] = []
    seen_keys: set[tuple[str, str]] = set()

    def _maybe_add(person: dict):
        if len(results) >= max_results:
            return
        name = str(person.get('name') or '').strip()
        email_addr = str(person.get('email') or '').strip()
        phone = str(person.get('phone') or '').strip()
        org = str(person.get('organization') or '').strip()
        title = str(person.get('job_title') or '').strip()
        note = str(person.get('note') or '').strip()
        if not (name or email_addr or phone):
            return
        hay = ' '.join((name, email_addr, phone, org, title, note)).casefold()
        if q and q not in hay:
            return
        dedup = (name.casefold(), email_addr.casefold())
        if dedup in seen_keys:
            return
        seen_keys.add(dedup)
        results.append(
            {
                'id': str(person.get('id') or ''),
                'name': name or email_addr or phone,
                'email': email_addr,
                'phone': phone,
                'organization': org,
                'job_title': title,
                'source': str(person.get('source') or 'local'),
            }
        )

    # 1. Local GNUstep AddressBook.plist
    plist_path = home / 'GNUstep/Library/LumenContacts/AddressBook.plist'
    if plist_path.is_file():
        try:
            raw = plistlib.loads(plist_path.read_bytes())
            records = []
            if isinstance(raw, dict):
                if isinstance(raw.get('records'), list):
                    records = raw['records']
                elif isinstance(raw.get('People'), list):
                    records = raw['People']
                elif isinstance(raw.get('people'), list):
                    records = raw['people']
                else:
                    records = [v for v in raw.values() if isinstance(v, dict)]
            elif isinstance(raw, list):
                records = [v for v in raw if isinstance(v, dict)]
            for rec in records:
                fn = _extract_primary_str(rec.get('First') or rec.get('FirstName') or rec.get('ADFirstNameProperty'))
                ln = _extract_primary_str(rec.get('Last') or rec.get('LastName') or rec.get('ADLastNameProperty'))
                full = _extract_primary_str(rec.get('Name')) or f'{fn} {ln}'.strip()
                _maybe_add(
                    {
                        'id': _extract_primary_str(rec.get('UID') or rec.get('UniqueId')),
                        'name': full,
                        'email': _extract_primary_str(rec.get('Email') or rec.get('ADEmailProperty')),
                        'phone': _extract_primary_str(rec.get('Phone') or rec.get('ADPhoneProperty')),
                        'organization': _extract_primary_str(rec.get('Organization') or rec.get('Company')),
                        'job_title': _extract_primary_str(rec.get('JobTitle') or rec.get('Title')),
                        'note': _extract_primary_str(rec.get('Note')),
                        'source': 'local',
                    }
                )
        except Exception:
            pass

    # 2. Local vCard files under GNUstep/Library/LumenContacts or Addresses
    for sub in ('GNUstep/Library/LumenContacts', 'GNUstep/Library/Addresses'):
        cdir = home / sub
        if not cdir.is_dir():
            continue
        for vcf in sorted(cdir.glob('*.vcf')):
            try:
                text = vcf.read_text(encoding='utf-8', errors='replace')
            except OSError:
                continue
            for block in re.split(r'BEGIN:VCARD', text, flags=re.I)[1:]:
                fn = ''
                em = ''
                tel = ''
                org = ''
                uid = ''
                for line in block.splitlines():
                    up = line.upper()
                    if up.startswith('FN:') and not fn:
                        fn = line.split(':', 1)[1].strip()
                    elif (up.startswith('EMAIL:') or up.startswith('EMAIL;')) and not em:
                        em = line.split(':', 1)[1].strip()
                    elif (up.startswith('TEL:') or up.startswith('TEL;')) and not tel:
                        tel = line.split(':', 1)[1].strip()
                    elif up.startswith('ORG:') and not org:
                        org = line.split(':', 1)[1].replace(';', ' ').strip()
                    elif up.startswith('UID:') and not uid:
                        uid = line.split(':', 1)[1].strip()
                _maybe_add({'id': uid, 'name': fn, 'email': em, 'phone': tel, 'organization': org, 'source': 'local'})

    # 3. Cached online contacts in ~/.local/share/lumenstep/library/*/library.sqlite (no credentials touched)
    lib_root = home / '.local/share/lumenstep/library'
    if lib_root.is_dir():
        for db_path in sorted(lib_root.glob('*/library.sqlite')):
            try:
                conn = sqlite3.connect(f'file:{db_path}?mode=ro', uri=True, timeout=1.0)
                try:
                    cur = conn.execute("SELECT reply FROM pages WHERE source LIKE '%contact%' LIMIT 40")
                    for (reply_blob,) in cur.fetchall():
                        data = json.loads(reply_blob) if isinstance(reply_blob, (str, bytes)) else None
                        rows = data.get('rows') if isinstance(data, dict) else None
                        if isinstance(rows, list):
                            for r in rows:
                                if isinstance(r, dict) and not r.get('restricted'):
                                    _maybe_add(
                                        {
                                            'id': r.get('id', ''),
                                            'name': r.get('title', ''),
                                            'email': r.get('email') or r.get('subtitle', ''),
                                            'phone': r.get('phone', ''),
                                            'organization': r.get('company', ''),
                                            'source': 'online_cache',
                                        }
                                    )
                finally:
                    conn.close()
            except Exception:
                continue

    return results


def save_local_contact_vcard(
    home: Path,
    *,
    first_name: str,
    last_name: str = '',
    email_addr: str = '',
    phone: str = '',
    organization: str = '',
    job_title: str = '',
    note: str = '',
) -> dict:
    """Write or append a person to `~/GNUstep/Library/LumenContacts/AddressBook.vcf`."""
    cdir = home / 'GNUstep/Library/LumenContacts'
    cdir.mkdir(parents=True, exist_ok=True)
    vcf_path = cdir / 'AddressBook.vcf'
    uid = f'lumen-contact-{uuid.uuid4()}'
    fn = f'{first_name.strip()} {last_name.strip()}'.strip() or first_name.strip()
    lines = [
        'BEGIN:VCARD',
        'VERSION:3.0',
        f'UID:{uid}',
        f'N:{last_name.strip()};{first_name.strip()};;;',
        f'FN:{fn}',
    ]
    if organization.strip():
        lines.append(f'ORG:{organization.strip()}')
    if job_title.strip():
        lines.append(f'TITLE:{job_title.strip()}')
    if email_addr.strip():
        lines.append(f'EMAIL;TYPE=INTERNET:{email_addr.strip()}')
    if phone.strip():
        lines.append(f'TEL;TYPE=CELL:{phone.strip()}')
    if note.strip():
        clean_note = note.strip().replace('\n', '\\n')
        lines.append(f'NOTE:{clean_note}')
    lines.append('END:VCARD')
    card = '\r\n'.join(lines) + '\r\n'
    prior = vcf_path.read_text(encoding='utf-8', errors='replace') if vcf_path.is_file() else ''
    _atomic_write_private(vcf_path, (prior + card).encode('utf-8'), 0o600)
    return {'id': uid, 'name': fn, 'path': str(vcf_path)}


def _local_mail_dirs(home: Path) -> list[Path]:
    candidates = []
    env_dir = (os.environ.get('LUMEN_MAIL_LOCAL_DIR') or '').strip()
    if env_dir:
        candidates.append(Path(env_dir))
    candidates.append(home / 'Mailboxes')
    candidates.append(home / 'GNUstep/Library/LumenMail/Mailboxes')
    candidates.append(Path('/mail-seed'))
    out = []
    for p in candidates:
        if p.is_dir() and p not in out:
            out.append(p)
    return out


# Mail numbers messages by the same rule (`isMboxFromLine` in mail/LMailCore.m), so
# `mbox:<file>:<index>` names one message everywhere. `mailbox.mbox` also splits on
# body lines such as "From the desk of Ada", which would shift every later index.
_MBOX_SEPARATOR = re.compile(rb'(?m)^From [ \t]*[^ \t\n]+[ \t]+[^\n]*:')


def split_mbox(raw) -> list[tuple[int, int, int]]:
    """Return `(index, start, end)` for each message in mbox bytes, without its `From ` line."""
    first = re.search(rb'[^\r\n][^\n]*', raw)
    if first is None:
        return []
    starts = [first.start() if first.group().startswith(b'From ') else 0]
    starts += [match.start() for match in _MBOX_SEPARATOR.finditer(raw, first.end())]
    found = []
    for index, (start, end) in enumerate(zip(starts, [*starts[1:], len(raw)])):
        if raw[start:start + 5] == b'From ':
            newline = raw.find(b'\n', start, end)
            start = newline + 1 if newline >= 0 else end
        # An empty message still takes a number.
        if end - start > (raw[end - 1:end] == b'\n'):
            found.append((index, start, end))
    return found


def read_mbox(path: Path):
    """Yield `(index, message bytes)` from one mailbox file without reading it all into memory."""
    with open(path, 'rb') as stream:
        if not os.fstat(stream.fileno()).st_size:
            return
        with mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as raw:
            for index, start, end in split_mbox(raw):
                yield index, raw[start:end]


def parse_mail_message(raw: bytes) -> dict:
    """Decode the headers people see and the plain-text body of one message."""
    msg = email.message_from_bytes(raw, policy=email_default_policy)

    def header(name: str) -> str:
        try:
            return str(msg.get(name) or '').strip()
        except Exception:  # The email package raises many types on malformed headers.
            return next((str(value).strip() for key, value in msg.raw_items() if key.lower() == name), '')

    return {
        'subject': header('subject') or '(No subject)', 'from': header('from'), 'to': header('to'),
        'date': header('date'), 'message_id': header('message-id'), 'body': _extract_email_plain_body(msg),
    }


def _extract_email_plain_body(msg: email.message.Message) -> str:
    if msg.is_multipart():
        for part in msg.walk():
            ctype = part.get_content_type()
            disp = str(part.get('Content-Disposition') or '')
            if ctype == 'text/plain' and 'attachment' not in disp.lower():
                try:
                    payload = part.get_payload(decode=True)
                    if isinstance(payload, bytes):
                        charset = part.get_content_charset() or 'utf-8'
                        return payload.decode(charset, errors='replace').strip()
                except Exception:
                    continue
        return ''
    if msg.get_content_type() == 'text/plain':
        try:
            payload = msg.get_payload(decode=True)
            if isinstance(payload, bytes):
                charset = msg.get_content_charset() or 'utf-8'
                return payload.decode(charset, errors='replace').strip()
        except Exception:
            pass
    return ''


def list_mail_folders(home: Path) -> list[dict]:
    folders: list[dict] = []
    for mdir in _local_mail_dirs(home):
        for entry in sorted(mdir.iterdir()):
            if entry.is_file() and not entry.name.startswith('.') and not entry.name.endswith('.json'):
                folders.append({'id': f'local:{entry.name}', 'name': entry.stem, 'kind': 'local'})
    lib_root = home / '.local/share/lumenstep/library'
    if lib_root.is_dir():
        for fjson in sorted(lib_root.glob('*/mail/folders.json')):
            try:
                data = json.loads(fjson.read_text(encoding='utf-8'))
                items = data if isinstance(data, list) else data.get('folders', [])
                for it in items:
                    if isinstance(it, dict):
                        folders.append(
                            {
                                'id': str(it.get('source') or it.get('id') or ''),
                                'name': str(it.get('name') or it.get('title') or ''),
                                'kind': 'online',
                            }
                        )
            except Exception:
                continue
    return folders


def search_mail_stores(
    home: Path,
    *,
    query: str = '',
    folder: str = '',
    max_results: int = 20,
) -> list[dict]:
    q = (query or '').strip().casefold()
    f_filter = (folder or '').strip().casefold()
    matches: list[dict] = []

    for mdir in _local_mail_dirs(home):
        for mbox_file in sorted(mdir.iterdir()):
            if not mbox_file.is_file() or mbox_file.name.startswith('.') or mbox_file.suffix == '.json':
                continue
            fname = mbox_file.stem
            if f_filter and f_filter not in fname.casefold() and f_filter != f'local:{mbox_file.name}'.casefold():
                continue
            try:
                for idx, raw in read_mbox(mbox_file):
                    msg = parse_mail_message(raw)
                    if q and q not in f"{msg['subject']}\n{msg['from']}\n{msg['body']}".casefold():
                        continue
                    matches.append(
                        {
                            'id': f'mbox:{mbox_file.name}:{idx}',
                            'folder': fname,
                            'subject': msg['subject'],
                            'from': msg['from'],
                            'date': msg['date'],
                            'preview': msg['body'][:240].replace('\n', ' ').strip(),
                        }
                    )
                    if len(matches) >= max_results:
                        return matches
            except Exception:
                continue

    lib_root = home / '.local/share/lumenstep/library'
    if lib_root.is_dir():
        for db_path in sorted(lib_root.glob('*/library.sqlite')):
            try:
                conn = sqlite3.connect(f'file:{db_path}?mode=ro', uri=True, timeout=1.0)
                try:
                    cur = conn.execute("SELECT source, reply FROM pages LIMIT 80")
                    for src, reply_blob in cur.fetchall():
                        if f_filter and f_filter not in str(src).casefold():
                            continue
                        data = json.loads(reply_blob) if isinstance(reply_blob, (str, bytes)) else None
                        if not isinstance(data, dict):
                            continue
                        for row in data.get('rows') or ():
                            if not isinstance(row, dict) or row.get('restricted'):
                                continue
                            if 'contact' in str(src).lower() or 'calendar' in str(src).lower():
                                continue
                            subj = str(row.get('title') or '')
                            sender = str(row.get('subtitle') or row.get('address') or '')
                            preview = str(row.get('detail') or row.get('preview') or '')
                            if not (subj or sender):
                                continue
                            if q and q not in f'{subj}\n{sender}\n{preview}'.casefold():
                                continue
                            mid = str(row.get('id') or '')
                            matches.append(
                                {
                                    'id': f'hub:{db_path.parent.name}:{mid}',
                                    'folder': str(src),
                                    'subject': subj,
                                    'from': sender,
                                    'date': str(row.get('date') or ''),
                                    'preview': preview[:240].replace('\n', ' ').strip(),
                                }
                            )
                            if len(matches) >= max_results:
                                return matches
                finally:
                    conn.close()
            except Exception:
                continue

    return matches


def read_mail_message_by_id(home: Path, message_id: str) -> dict | None:
    mid = (message_id or '').strip()
    box_name, _, position = mid.removeprefix('mbox:').rpartition(':')
    by_position = mid.startswith('mbox:') and position.isdigit()
    if by_position or '@' in mid:
        for mdir in _local_mail_dirs(home):
            boxes = [mdir / box_name] if by_position else sorted(mdir.iterdir())
            for box in boxes:
                # A mailbox is one visible file in the mail folder. The id must not name any other path.
                if box.parent != mdir or box.name.startswith('.') or not box.is_file() or box.suffix == '.json':
                    continue
                try:
                    for idx, raw in read_mbox(box):
                        if by_position and idx != int(position):
                            continue
                        msg = parse_mail_message(raw)
                        if by_position or msg['message_id'].strip('<> ') == mid.strip('<> '):
                            msg['body'] = msg['body'][:16000]
                            return {'id': f'mbox:{box.name}:{idx}', 'folder': box.stem, **msg}
                except (OSError, ValueError):
                    continue
    if mid.startswith('hub:'):
        parts = mid.split(':', 2)
        if len(parts) == 3:
            acct_key, row_id = parts[1], parts[2]
            db_path = home / '.local/share/lumenstep/library' / acct_key / 'library.sqlite'
            if db_path.is_file():
                try:
                    conn = sqlite3.connect(f'file:{db_path}?mode=ro', uri=True, timeout=1.0)
                    try:
                        cur = conn.execute("SELECT source, reply FROM pages")
                        for src, reply_blob in cur.fetchall():
                            data = json.loads(reply_blob) if isinstance(reply_blob, (str, bytes)) else None
                            if not isinstance(data, dict):
                                continue
                            if str(data.get('id') or '') == row_id and not data.get('restricted'):
                                return {
                                    'id': mid,
                                    'folder': str(src),
                                    'subject': str(data.get('title') or ''),
                                    'from': str(data.get('subtitle') or data.get('address') or ''),
                                    'date': str(data.get('date') or ''),
                                    'body': str(data.get('detail') or data.get('preview') or '')[:16000],
                                }
                            for row in data.get('rows') or ():
                                if isinstance(row, dict) and str(row.get('id') or '') == row_id and not row.get('restricted'):
                                    return {
                                        'id': mid,
                                        'folder': str(src),
                                        'subject': str(row.get('title') or ''),
                                        'from': str(row.get('subtitle') or row.get('address') or ''),
                                        'date': str(row.get('date') or ''),
                                        'body': str(row.get('detail') or row.get('preview') or '')[:16000],
                                    }
                    finally:
                        conn.close()
                except Exception:
                    return None
    return None


_WATCH_URL_RE = re.compile(r'(?i)\b((?:https?|rtsps?|rtp|udp)://)([^\s"\'<>()\[\]{}]+)')


def redact_stream_url(text: str) -> str:
    """Redact user:pass@ credentials and ?query parameters from stream URLs."""
    if not text:
        return ''

    def _sub(match: re.Match) -> str:
        scheme = match.group(1)
        rest = match.group(2)
        slash = rest.find('/')
        auth_part = rest[:slash] if slash != -1 else rest
        if '@' in auth_part:
            after_at = auth_part.split('@', 1)[1]
            rest = '[redacted]@' + after_at + (rest[slash:] if slash != -1 else '')
        q_idx = rest.find('?')
        if q_idx != -1:
            rest = rest[:q_idx] + '?[redacted]'
        return scheme + rest

    return _WATCH_URL_RE.sub(_sub, str(text))


def _watch_state_dir(home: Path) -> Path:
    env_dir = (os.environ.get('LUMEN_TV_STATE_DIR') or '').strip()
    if env_dir:
        return Path(env_dir)
    return home / '.local/share/lumen-tv'


def _format_watch_duration(seconds: float) -> str:
    if not isinstance(seconds, (int, float)) or seconds < 0:
        seconds = 0.0
    total = int(seconds + 0.5)
    hours = total // 3600
    mins = (total % 3600) // 60
    rem = total % 60
    if hours > 0:
        return f'{hours}:{mins:02d}:{rem:02d}'
    return f'{mins}:{rem:02d}'


def _format_watch_bytes(byte_size: int) -> str:
    val = max(0, int(byte_size or 0))
    if val >= 1024 ** 3:
        return f'{val / (1024 ** 3):.2f} GiB'
    if val >= 1024 ** 2:
        return f'{val / (1024 ** 2):.1f} MiB'
    if val >= 1024:
        return f'{val / 1024:.0f} KiB'
    return f'{val} B'


def _load_offline_watch_state(home: Path) -> dict:
    sdir = _watch_state_dir(home)
    plist_path = sdir / 'watch.plist'
    cache_path = sdir / 'channels-cache.json'
    saved: dict = {}
    if plist_path.is_file():
        try:
            raw = plistlib.loads(plist_path.read_bytes())
            if isinstance(raw, dict):
                saved = raw
        except Exception:
            saved = {}

    lib = saved.get('library') if isinstance(saved.get('library'), dict) else {}
    sources_raw = lib.get('sources') if isinstance(lib.get('sources'), list) else []
    source_names: dict[str, str] = {}
    for item in sources_raw:
        if isinstance(item, dict):
            sid = str(item.get('sourceId') or '').strip()
            if sid:
                source_names[sid] = str(item.get('name') or '').strip()

    fav_ids = [
        str(x).strip()
        for x in (lib.get('favoriteIds') if isinstance(lib.get('favoriteIds'), list) else ())
        if isinstance(x, str) and x.strip()
    ]
    fav_set = set(fav_ids)
    recent_ids = [
        str(x).strip()
        for x in (lib.get('recentIds') if isinstance(lib.get('recentIds'), list) else ())
        if isinstance(x, str) and x.strip()
    ]

    ch_raw = lib.get('channels') if isinstance(lib.get('channels'), list) else None
    if ch_raw is None and cache_path.is_file():
        try:
            parsed_cache = json.loads(cache_path.read_text(encoding='utf-8'))
            if isinstance(parsed_cache, dict) and isinstance(parsed_cache.get('channels'), list):
                ch_raw = parsed_cache['channels']
            elif isinstance(parsed_cache, list):
                ch_raw = parsed_cache
        except Exception:
            ch_raw = []
    if ch_raw is None:
        ch_raw = []

    channels: list[dict] = []
    channel_by_id: dict[str, dict] = {}
    groups_set: set[str] = set()
    for item in ch_raw:
        if not isinstance(item, dict):
            continue
        cid = str(item.get('channelId') or '').strip()
        if not cid:
            continue
        sid = str(item.get('sourceId') or '').strip()
        grp = str(item.get('groupTitle') or '').strip()
        if grp:
            groups_set.add(grp)
        ch_dict = {
            'channel_id': cid,
            'name': str(item.get('name') or '').strip(),
            'number': str(item.get('channelNumber') or '').strip(),
            'group': grp,
            'languages': [x for x in item.get('languages') or () if isinstance(x, str)]
            if isinstance(item.get('languages'), list) else [],
            'source_id': sid,
            'source_name': source_names.get(sid, ''),
            'tvg_id': str(item.get('tvgId') or '').strip(),
            'favorite': cid in fav_set,
            'radio': bool(item.get('radio')),
        }
        channels.append(ch_dict)
        channel_by_id[cid] = ch_dict

    recs_raw = lib.get('recordings') if isinstance(lib.get('recordings'), list) else []
    status_names = {0: 'active', 1: 'completed', 2: 'failed', 3: 'canceled'}
    recordings: list[dict] = []
    for item in recs_raw:
        if not isinstance(item, dict):
            continue
        rid = str(item.get('recordingId') or '').strip()
        if not rid:
            continue
        st_code = item.get('status')
        st_str = status_names.get(int(st_code), 'completed') if isinstance(st_code, (int, float)) else 'completed'
        fp = str(item.get('filePath') or '').strip()
        bsize = int(item.get('byteSize') or 0)
        if st_str == 'active':
            if fp and os.path.isfile(fp) and os.path.getsize(fp) > 0:
                st_str = 'completed'
                bsize = os.path.getsize(fp)
            else:
                st_str = 'failed'
        dur = float(item.get('durationSeconds') or 0.0)
        rec_dict = {
            'recording_id': rid,
            'channel_id': str(item.get('channelId') or '').strip(),
            'channel_name': str(item.get('channelName') or '').strip(),
            'program_title': str(item.get('programTitle') or '').strip(),
            'file_path': fp,
            'status': st_str,
            'started_at': float(item.get('startedAt') or 0.0),
            'duration_seconds': dur,
            'formatted_duration': _format_watch_duration(dur),
            'byte_size': bsize,
            'formatted_size': _format_watch_bytes(bsize),
        }
        err_msg = str(item.get('errorMessage') or '').strip()
        if err_msg:
            rec_dict['error_message'] = redact_stream_url(err_msg)
        recordings.append(rec_dict)

    wmode_raw = saved.get('workingMode')
    view_mode = {1: 'guide', 2: 'recordings'}.get(int(wmode_raw), 'live') if isinstance(wmode_raw, (int, float)) else 'live'
    vol_raw = saved.get('volume')
    vol_pct = int(round(float(vol_raw) * 100.0)) if isinstance(vol_raw, (int, float)) else 100
    sel_id = str(saved.get('selectedChannelId') or '').strip()

    return {
        'view_mode': view_mode,
        'selected_scope': str(saved.get('selectedScope') or 'all'),
        'selected_channel_id': sel_id,
        'volume': max(0, min(100, vol_pct)),
        'muted': bool(saved.get('muted', False)),
        'source_count': len(source_names),
        'favorite_ids': fav_ids,
        'recent_ids': recent_ids,
        'channels': channels,
        'channel_by_id': channel_by_id,
        'groups': sorted(groups_set, key=str.casefold),
        'recordings': recordings,
    }


def read_offline_watch_status(home: Path) -> dict:
    st = _load_offline_watch_state(home)
    out = {
        'running': False,
        'view_mode': st['view_mode'],
        'pip_active': False,
        'window_visible': False,
        'selected_scope': st['selected_scope'],
        'search_query': '',
        'player_state': 'stopped',
        'pending_switch': False,
        'error_message': '',
        'volume': st['volume'],
        'muted': st['muted'],
        'source_count': st['source_count'],
        'channel_count': len(st['channels']),
        'favorite_count': len(st['favorite_ids']),
        'recording_count': len(st['recordings']),
        'groups': st['groups'],
    }
    sel = st['channel_by_id'].get(st['selected_channel_id'])
    if sel is not None:
        out['selected_channel'] = sel
    return out


def search_offline_watch_channels(
    home: Path,
    *,
    query: str = '',
    scope: str = 'all',
    group: str = '',
    language: str = '',
    favorites_only: bool = False,
    max_results: int = 30,
) -> dict:
    st = _load_offline_watch_state(home)
    lang_low = (language or '').strip().casefold()
    q_low = (query or '').strip().casefold()
    grp_low = (group or '').strip().casefold()
    sc = (scope or 'all').strip()
    limit = max(1, min(100, int(max_results or 30)))

    if favorites_only and sc in ('', 'all'):
        sc = 'favorites'

    if sc == 'favorites':
        pool = [st['channel_by_id'][cid] for cid in st['favorite_ids'] if cid in st['channel_by_id']]
    elif sc == 'recent':
        pool = [st['channel_by_id'][cid] for cid in st['recent_ids'] if cid in st['channel_by_id']]
    elif sc.startswith('source:'):
        want_src = sc.split(':', 1)[1]
        pool = [c for c in st['channels'] if c['source_id'] == want_src]
    elif sc.startswith('group:'):
        want_grp = sc.split(':', 1)[1].casefold()
        pool = [c for c in st['channels'] if c['group'].casefold() == want_grp]
    else:
        pool = st['channels']

    matched = []
    total = 0
    for ch in pool:
        if favorites_only and not ch['favorite']:
            continue
        if grp_low and grp_low not in ch['group'].casefold():
            continue
        if lang_low and lang_low not in ([x.casefold() for x in ch['languages']] or ['not listed']):
            continue
        if q_low:
            hay = ' '.join((ch['name'], ch['number'], ch['group'], ch['tvg_id'], ch['source_name'],
                            *ch['languages'])).casefold()
            if q_low not in hay:
                continue
        total += 1
        if len(matched) < limit:
            matched.append(ch)

    return {
        'ok': True,
        'running': False,
        'total_matches': total,
        'channels': matched,
    }


def list_offline_watch_recordings(home: Path) -> dict:
    st = _load_offline_watch_state(home)
    return {
        'ok': True,
        'running': False,
        'recordings': st['recordings'],
    }


_LISTEN_URL_RE = re.compile(r'(?i)\b(?:https?|rtsps?|subsonic|jellyfin)://[^\s"\'<>()\[\]{}]+')
_LISTEN_SECRET_KEYS = frozenset({
    'url', 'uri', 'streamuri', 'stream_uri', 'server', 'account', 'token',
    'access_token', 'apikey', 'api_key', 'password', 'passwd', 'secret',
    'salt', 'auth', 'authorization', 'cookie', 'headers',
})


def redact_listen_text(text: str) -> str:
    """Strip any remote server URLs, tokens, or credentials from Listen strings."""
    if not text:
        return ''
    cleaned = _LISTEN_URL_RE.sub('[redacted-url]', str(text))
    cleaned = re.sub(r'(?i)\b(token|api_key|apikey|password|passwd|auth|salt)=([^\s&"\']+)', r'\1=[redacted]', cleaned)
    return cleaned


def _listen_data_dir(home: Path) -> Path:
    env_dir = (os.environ.get('LUMEN_MUSIC_DATA_DIR') or '').strip()
    if env_dir:
        return Path(env_dir)
    return home / '.local/share/lumen-music'


def _parse_playlist_summary(path: Path, home: Path) -> dict | None:
    try:
        if not path.is_file() or path.is_symlink():
            return None
        size = path.stat().st_size
        if size < 0 or size > 2 * 1024 * 1024:
            return None
        raw_text = path.read_bytes().decode('utf-8', 'replace')
    except OSError:
        return None

    ext = path.suffix.lower()
    track_count = 0
    sample_tracks: list[str] = []
    if ext == '.pls':
        for line in raw_text.splitlines():
            stripped = line.strip()
            if stripped.lower().startswith('file') and '=' in stripped:
                val = stripped.split('=', 1)[1].strip()
                if not val:
                    continue
                track_count += 1
                if len(sample_tracks) < 10:
                    if _LISTEN_URL_RE.search(val):
                        sample_tracks.append('[redacted-url]')
                    else:
                        sample_tracks.append(Path(val).stem or Path(val).name)
    else:
        for line in raw_text.splitlines():
            stripped = line.strip()
            if not stripped or stripped.startswith('#'):
                continue
            track_count += 1
            if len(sample_tracks) < 10:
                if _LISTEN_URL_RE.search(stripped):
                    sample_tracks.append('[redacted-url]')
                else:
                    sample_tracks.append(Path(stripped).stem or Path(stripped).name)

    safe_path = '' if is_protected_credential_path(path, home=home) else str(path)
    return {
        'name': path.stem,
        'path': safe_path,
        'track_count': track_count,
        'sample_tracks': sample_tracks,
    }


def read_offline_listen_library(home: Path) -> dict:
    """Read Listen saved queue, catalog metadata, and playlists under `~/.local/share/lumen-music/` with full token/URL redaction."""
    data_dir = _listen_data_dir(home)
    plist_path = data_dir / 'player.plist'
    saved: dict = {}
    if plist_path.is_file() and not plist_path.is_symlink():
        try:
            if plist_path.stat().st_size <= 16 * 1024 * 1024:
                raw = plistlib.loads(plist_path.read_bytes())
                if isinstance(raw, dict):
                    saved = raw
        except Exception:
            saved = {}

    listen_state = saved.get('listen') if isinstance(saved.get('listen'), dict) else {}
    catalog_raw = listen_state.get('catalog') if isinstance(listen_state.get('catalog'), list) else []
    catalog_by_id: dict[str, dict] = {}
    for item in catalog_raw:
        if not isinstance(item, dict):
            continue
        # Never copy any secret/server/URL keys from catalog items!
        cid = str(item.get('id') or '').strip()
        if not cid:
            continue
        dur_val = item.get('duration')
        dur = round(float(dur_val), 1) if isinstance(dur_val, (int, float)) and dur_val >= 0 else 0.0
        catalog_by_id[cid] = {
            'id': cid,
            'title': redact_listen_text(str(item.get('title') or '').strip())[:160],
            'artist': redact_listen_text(str(item.get('artist') or '').strip())[:160],
            'album': redact_listen_text(str(item.get('album') or '').strip())[:160],
            'kind': redact_listen_text(str(item.get('kind') or 'song').strip())[:32],
            'duration_seconds': dur,
        }

    queue_raw = saved.get('queue') if isinstance(saved.get('queue'), list) else []
    queued_tracks: list[dict] = []
    for entry in queue_raw[:50]:
        if not isinstance(entry, str) or not entry.strip():
            continue
        val = entry.strip()
        if val in catalog_by_id:
            cat = catalog_by_id[val]
            queued_tracks.append({
                'title': cat['title'],
                'artist': cat['artist'],
                'kind': cat['kind'],
                'duration_seconds': cat['duration_seconds'],
            })
        elif _LISTEN_URL_RE.search(val):
            queued_tracks.append({
                'title': 'Remote stream',
                'artist': '',
                'kind': 'stream',
                'path': '[redacted-url]',
            })
        else:
            p = Path(val)
            safe_p = '' if is_protected_credential_path(p, home=home) else str(p)
            queued_tracks.append({
                'title': p.stem or p.name,
                'artist': '',
                'kind': 'file',
                'path': safe_p,
            })

    playlist_paths: list[Path] = []
    seen_pl: set[Path] = set()
    pl_dir = data_dir / 'playlists'
    if pl_dir.is_dir() and not pl_dir.is_symlink():
        try:
            for child in sorted(pl_dir.iterdir(), key=lambda x: x.name.casefold()):
                if child.suffix.lower() in ('.m3u', '.m3u8', '.pls'):
                    resolved = child.resolve()
                    if resolved not in seen_pl:
                        seen_pl.add(resolved)
                        playlist_paths.append(child)
        except OSError:
            pass

    for raw_pl in (saved.get('playlists') if isinstance(saved.get('playlists'), list) else ()):
        if not isinstance(raw_pl, str) or not raw_pl.strip() or _LISTEN_URL_RE.search(raw_pl):
            continue
        cand = Path(raw_pl.strip())
        if cand.suffix.lower() in ('.m3u', '.m3u8', '.pls') and cand.is_file() and not cand.is_symlink():
            try:
                resolved = cand.resolve()
            except OSError:
                continue
            if resolved not in seen_pl:
                seen_pl.add(resolved)
                playlist_paths.append(cand)

    playlists = []
    for pl_path in playlist_paths[:50]:
        summary = _parse_playlist_summary(pl_path, home)
        if summary is not None:
            playlists.append(summary)

    roots = []
    default_music = home / 'Music'
    if default_music.is_dir() and not is_protected_credential_path(default_music, home=home):
        roots.append(str(default_music))
    for r in (saved.get('roots') if isinstance(saved.get('roots'), list) else ()):
        if isinstance(r, str) and r.strip() and not _LISTEN_URL_RE.search(r):
            rp = Path(r.strip())
            if not is_protected_credential_path(rp, home=home) and str(rp) not in roots:
                roots.append(str(rp))

    vol_raw = saved.get('volume')
    vol_pct = int(round(float(vol_raw) * 100.0)) if isinstance(vol_raw, (int, float)) else 100
    q_idx = saved.get('index')
    queue_index = int(q_idx) if isinstance(q_idx, (int, float)) else -1
    pos_raw = saved.get('time')
    pos_sec = round(float(pos_raw), 1) if isinstance(pos_raw, (int, float)) and pos_raw >= 0 else 0.0
    fav_local = saved.get('favorites') if isinstance(saved.get('favorites'), list) else []
    fav_online = listen_state.get('favorites') if isinstance(listen_state.get('favorites'), list) else []
    books = listen_state.get('books') if isinstance(listen_state.get('books'), list) else []
    subs = listen_state.get('subscriptions') if isinstance(listen_state.get('subscriptions'), list) else []

    saved_track = None
    if 0 <= queue_index < len(queued_tracks):
        saved_track = dict(queued_tracks[queue_index], position_seconds=pos_sec)

    out_err = redact_listen_text(str(saved.get('outputError') or '').strip())
    result = {
        'volume': max(0, min(100, vol_pct)),
        'muted': bool(saved.get('mute', False)),
        'queue_count': len(queue_raw),
        'queue_index': queue_index,
        'position_seconds': pos_sec,
        'favorite_count': len(fav_local) + len(fav_online),
        'audiobook_count': len(books),
        'subscription_count': len(subs),
        'roots': roots,
        'playlists': playlists,
        'queued_tracks': queued_tracks[:25],
    }
    if saved_track is not None:
        result['saved_track'] = saved_track
    if out_err:
        result['output_error'] = out_err
    return result


# ============================================================================
# Offline PDF Extraction & Search + Offline LumenReader (`Library.plist`)
# ============================================================================

def _bound_utf8_text(text: str, max_bytes: int) -> tuple[str, bool]:
    raw = (text or '').encode('utf-8', errors='replace')
    if len(raw) <= max_bytes:
        return text or '', False
    end = max_bytes
    while end > 0 and (raw[end] & 0xC0) == 0x80:
        end -= 1
    return raw[:end].decode('utf-8', errors='ignore'), True


def _decode_pdf_literal_string(raw: bytes) -> str:
    out = bytearray()
    i = 0
    n = len(raw)
    while i < n:
        b = raw[i]
        if b == 0x5C and i + 1 < n:  # backslash
            nxt = raw[i + 1]
            if nxt in (0x6E,):  # \n
                out.append(0x0A)
                i += 2
            elif nxt in (0x72,):  # \r
                out.append(0x0D)
                i += 2
            elif nxt in (0x74,):  # \t
                out.append(0x09)
                i += 2
            elif nxt in (0x62,):  # \b
                out.append(0x08)
                i += 2
            elif nxt in (0x66,):  # \f
                out.append(0x0C)
                i += 2
            elif nxt in (0x0A, 0x0D):  # line continuation
                i += 2
                if nxt == 0x0D and i < n and raw[i] == 0x0A:
                    i += 1
            elif 0x30 <= nxt <= 0x37:  # octal \ddd
                oct_digits = bytes([nxt])
                i += 2
                for _ in range(2):
                    if i < n and 0x30 <= raw[i] <= 0x37:
                        oct_digits += bytes([raw[i]])
                        i += 1
                    else:
                        break
                out.append(int(oct_digits, 8) & 0xFF)
            else:
                out.append(nxt)
                i += 2
        else:
            out.append(b)
            i += 1
    if out.startswith(b'\xfe\xff'):
        return bytes(out[2:]).decode('utf-16-be', errors='replace')
    try:
        return bytes(out).decode('utf-8')
    except UnicodeDecodeError:
        return bytes(out).decode('latin-1', errors='replace')


def _decode_pdf_hex_string(hex_bytes: bytes) -> str:
    cleaned = re.sub(rb'\s+', b'', hex_bytes)
    if len(cleaned) % 2 == 1:
        cleaned += b'0'
    try:
        data = bytes.fromhex(cleaned.decode('ascii'))
    except ValueError:
        return ''
    if data.startswith(b'\xfe\xff'):
        return data[2:].decode('utf-16-be', errors='replace')
    try:
        return data.decode('utf-8')
    except UnicodeDecodeError:
        return data.decode('latin-1', errors='replace')


def _extract_text_from_pdf_content_stream(stream_bytes: bytes) -> str:
    """Pure-Python PDF content stream text operator decoder (Tj, TJ, ', ", Td, TD, T*)."""
    parts: list[str] = []
    i = 0
    n = len(stream_bytes)
    pending_items: list[tuple[str, object]] = []

    def _read_literal(pos: int) -> tuple[bytes, int]:
        depth = 1
        j = pos + 1
        buf = bytearray()
        while j < n and depth > 0:
            c = stream_bytes[j]
            if c == 0x5C and j + 1 < n:
                buf.append(c)
                buf.append(stream_bytes[j + 1])
                j += 2
                continue
            if c == 0x28:  # (
                depth += 1
                buf.append(c)
            elif c == 0x29:  # )
                depth -= 1
                if depth > 0:
                    buf.append(c)
            else:
                buf.append(c)
            j += 1
        return bytes(buf), j

    while i < n:
        ch = stream_bytes[i]
        if ch in b' \t\r\n\x00\x0c':
            i += 1
            continue
        if ch == 0x25:  # % comment
            while i < n and stream_bytes[i] not in (0x0A, 0x0D):
                i += 1
            continue
        if ch == 0x28:  # (literal)
            lit, i = _read_literal(i)
            pending_items.append(('str', _decode_pdf_literal_string(lit)))
            continue
        if ch == 0x3C:  # <hex> or <<dict>>
            if i + 1 < n and stream_bytes[i + 1] == 0x3C:
                i += 2
                continue
            end_hex = stream_bytes.find(b'>', i + 1)
            if end_hex == -1:
                break
            pending_items.append(('str', _decode_pdf_hex_string(stream_bytes[i + 1:end_hex])))
            i = end_hex + 1
            continue
        if ch == 0x3E and i + 1 < n and stream_bytes[i + 1] == 0x3E:
            i += 2
            continue
        if ch == 0x5B:  # [array for TJ]
            arr_items: list[tuple[str, object]] = []
            i += 1
            while i < n and stream_bytes[i] != 0x5D:
                c2 = stream_bytes[i]
                if c2 in b' \t\r\n\x00\x0c':
                    i += 1
                elif c2 == 0x28:
                    lit, i = _read_literal(i)
                    arr_items.append(('str', _decode_pdf_literal_string(lit)))
                elif c2 == 0x3C and not (i + 1 < n and stream_bytes[i + 1] == 0x3C):
                    eh = stream_bytes.find(b'>', i + 1)
                    if eh == -1:
                        i = n
                        break
                    arr_items.append(('str', _decode_pdf_hex_string(stream_bytes[i + 1:eh])))
                    i = eh + 1
                else:
                    j = i
                    while j < n and stream_bytes[j] not in b' \t\r\n\x00\x0c()<>[]/%':
                        j += 1
                    tok = stream_bytes[i:j]
                    try:
                        arr_items.append(('num', float(tok)))
                    except ValueError:
                        pass
                    i = max(i + 1, j)
            if i < n and stream_bytes[i] == 0x5D:
                i += 1
            pending_items.append(('arr', arr_items))
            continue
        if ch == 0x2F:  # /Name
            j = i + 1
            while j < n and stream_bytes[j] not in b' \t\r\n\x00\x0c()<>[]/%':
                j += 1
            pending_items.append(('name', stream_bytes[i:j]))
            i = j
            continue

        j = i
        while j < n and stream_bytes[j] not in b' \t\r\n\x00\x0c()<>[]/%':
            j += 1
        tok_bytes = stream_bytes[i:j]
        i = max(i + 1, j)
        try:
            num_val = float(tok_bytes)
            pending_items.append(('num', num_val))
            continue
        except ValueError:
            pass

        op = tok_bytes.decode('latin-1', errors='ignore')
        if op in ('Tj', "'", '"'):
            if op in ("'", '"') and parts and not parts[-1].endswith('\n'):
                parts.append('\n')
            for kind, val in reversed(pending_items):
                if kind == 'str' and isinstance(val, str):
                    parts.append(val)
                    break
            pending_items.clear()
        elif op == 'TJ':
            for kind, val in reversed(pending_items):
                if kind == 'arr' and isinstance(val, list):
                    chunk = []
                    for ak, av in val:
                        if ak == 'str' and isinstance(av, str):
                            chunk.append(av)
                        elif ak == 'num' and isinstance(av, float) and av < -120.0:
                            if not chunk or not chunk[-1].endswith((' ', '\n')):
                                chunk.append(' ')
                    parts.append(''.join(chunk))
                    break
            pending_items.clear()
        elif op in ('T*', 'ET'):
            if parts and not parts[-1].endswith('\n'):
                parts.append('\n')
            pending_items.clear()
        elif op in ('Td', 'TD'):
            nums = [v for k, v in pending_items if k == 'num' and isinstance(v, float)]
            if len(nums) >= 2 and abs(nums[-1]) > 0.5:
                if parts and not parts[-1].endswith('\n'):
                    parts.append('\n')
            elif len(nums) >= 2 and nums[-2] > 2.0:
                if parts and not parts[-1].endswith((' ', '\n')):
                    parts.append(' ')
            pending_items.clear()
        else:
            pending_items.clear()

    joined = ''.join(parts)
    lines = [re.sub(r'[ \t]+', ' ', ln).strip() for ln in joined.splitlines()]
    return '\n'.join(ln for ln in lines if ln).strip()


def _extract_pdf_stream_bytes(obj_body: bytes) -> bytes:
    m = re.search(rb'stream(?:\r\n|\n|\r)', obj_body)
    if not m:
        return b''
    start = m.end()
    end = obj_body.rfind(b'endstream')
    if end == -1 or end < start:
        return b''
    raw_stream = obj_body[start:end]
    if raw_stream.endswith(b'\r\n'):
        raw_stream = raw_stream[:-2]
    elif raw_stream.endswith((b'\n', b'\r')):
        raw_stream = raw_stream[:-1]
    hdr = obj_body[:m.start()]
    if re.search(rb'/FlateDecode\b', hdr):
        for wbits in (zlib.MAX_WBITS, -zlib.MAX_WBITS):
            try:
                return zlib.decompress(raw_stream, wbits)
            except zlib.error:
                continue
        return b''
    return raw_stream


def _extract_pdf_pages_pure_python(pdf_bytes: bytes) -> list[str]:
    """Pure-Python PDF page text extractor fallback for headless unit tests."""
    if not pdf_bytes.lstrip().startswith(b'%PDF-'):
        raise ValueError('File is not a valid PDF document.')
    if re.search(rb'/Encrypt\s+(?:\d+\s+\d+\s+R|<<)', pdf_bytes):
        raise PermissionError('PDF is password-protected.')

    objects: dict[int, bytes] = {}
    obj_order: list[int] = []
    for m in re.finditer(rb'(\d+)\s+(\d+)\s+obj\b(.*?)endobj', pdf_bytes, flags=re.DOTALL):
        obj_num = int(m.group(1))
        objects[obj_num] = m.group(3)
        obj_order.append(obj_num)

    # Decompress /Type /ObjStm object streams if present (PDF 1.5+)
    for obj_num in list(obj_order):
        body = objects[obj_num]
        if re.search(rb'/Type\s*/ObjStm\b', body):
            stm = _extract_pdf_stream_bytes(body)
            n_m = re.search(rb'/N\s+(\d+)', body)
            first_m = re.search(rb'/First\s+(\d+)', body)
            if stm and n_m and first_m:
                count = int(n_m.group(1))
                first_off = int(first_m.group(1))
                toks = stm[:first_off].split()
                pairs = []
                for idx in range(0, min(len(toks) - 1, count * 2), 2):
                    try:
                        pairs.append((int(toks[idx]), int(toks[idx + 1])))
                    except ValueError:
                        pass
                for p_idx, (sub_num, rel_off) in enumerate(pairs):
                    abs_start = first_off + rel_off
                    abs_end = (first_off + pairs[p_idx + 1][1]) if (p_idx + 1 < len(pairs)) else len(stm)
                    if sub_num not in objects and 0 <= abs_start <= abs_end <= len(stm):
                        objects[sub_num] = stm[abs_start:abs_end]
                        obj_order.append(sub_num)

    def _is_page_obj(b: bytes) -> bool:
        return bool(re.search(rb'/Type\s*/Page\b(?![A-Za-z])', b))

    def _collect_kids(node_num: int, visited: set[int]) -> list[int]:
        if node_num in visited or node_num not in objects:
            return []
        visited.add(node_num)
        body = objects[node_num]
        if _is_page_obj(body):
            return [node_num]
        kids_m = re.search(rb'/Kids\s*\[([^\]]*)\]', body, flags=re.DOTALL)
        if not kids_m:
            return []
        out_pages: list[int] = []
        for km in re.finditer(rb'(\d+)\s+\d+\s+R\b', kids_m.group(1)):
            out_pages.extend(_collect_kids(int(km.group(1)), visited))
        return out_pages

    ordered_page_objs: list[int] = []
    for onum in obj_order:
        body = objects[onum]
        if re.search(rb'/Type\s*/Catalog\b', body):
            pm = re.search(rb'/Pages\s+(\d+)\s+\d+\s+R\b', body)
            if pm:
                ordered_page_objs = _collect_kids(int(pm.group(1)), set())
                break
    if not ordered_page_objs:
        ordered_page_objs = [onum for onum in obj_order if _is_page_obj(objects[onum])]

    pages_text: list[str] = []
    for p_obj in ordered_page_objs:
        p_body = objects.get(p_obj, b'')
        content_streams: list[bytes] = []
        arr_m = re.search(rb'/Contents\s*\[([^\]]*)\]', p_body, flags=re.DOTALL)
        ref_m = re.search(rb'/Contents\s+(\d+)\s+\d+\s+R\b', p_body)
        if arr_m:
            for cm in re.finditer(rb'(\d+)\s+\d+\s+R\b', arr_m.group(1)):
                c_body = objects.get(int(cm.group(1)), b'')
                content_streams.append(_extract_pdf_stream_bytes(c_body))
        elif ref_m:
            c_body = objects.get(int(ref_m.group(1)), b'')
            content_streams.append(_extract_pdf_stream_bytes(c_body))
        elif b'stream' in p_body:
            content_streams.append(_extract_pdf_stream_bytes(p_body))

        combined = b'\n'.join(s for s in content_streams if s)
        pages_text.append(_extract_text_from_pdf_content_stream(combined) if combined else '')

    return pages_text


def extract_pdf_pages_text(
    pdf_path: Path,
    *,
    start_page: int | None = None,
    end_page: int | None = None,
) -> tuple[int, list[tuple[int, str]]]:
    """Return `(page_count, [(1_based_page, plain_text), ...])` for `pdf_path`.

    Uses `gi.repository.Poppler`, falling back to `pdftotext`, then to the
    pure-Python PDF stream extractor when neither is installed.
    """
    if not pdf_path.is_file():
        raise FileNotFoundError(f'PDF file not found: {pdf_path}')
    with pdf_path.open('rb') as fh:
        head = fh.read(1024)
    if b'%PDF-' not in head:
        raise ValueError(f'Not a valid PDF document: {pdf_path.name}')

    # 1. Poppler GI
    if _Poppler is not None:
        try:
            doc = _Poppler.Document.new_from_file(pdf_path.resolve().as_uri(), None)
        except Exception as exc:
            msg = str(exc).lower()
            if 'encrypt' in msg or 'password' in msg:
                raise PermissionError('PDF is password-protected.') from exc
            doc = None
        if doc is not None:
            total = int(doc.get_n_pages())
            if total <= 0:
                return 0, []
            s_pg = max(1, min(total, int(start_page or 1)))
            e_pg = max(s_pg, min(total, int(end_page or total)))
            out: list[tuple[int, str]] = []
            for p1 in range(s_pg, e_pg + 1):
                pg = doc.get_page(p1 - 1)
                txt = (pg.get_text() or '').strip() if pg is not None else ''
                out.append((p1, txt))
            return total, out

    # 2. Poppler `pdftotext` CLI fallback
    pdftotext_bin = shutil.which('pdftotext')
    if pdftotext_bin:
        total_pages: int | None = None
        pdfinfo_bin = shutil.which('pdfinfo')
        if pdfinfo_bin:
            info_proc = subprocess.run(
                [pdfinfo_bin, '--', str(pdf_path)],
                capture_output=True,
                text=True,
                timeout=10.0,
                check=False,
            )
            err_low = (info_proc.stderr or '').lower()
            if 'incorrect password' in err_low or 'encrypted' in err_low:
                raise PermissionError('PDF is password-protected.')
            if info_proc.returncode == 0:
                m_pg = re.search(r'(?m)^Pages:\s*(\d+)\s*$', info_proc.stdout or '')
                if m_pg:
                    total_pages = int(m_pg.group(1))

        cmd = [pdftotext_bin, '-enc', 'UTF-8']
        s_req = max(1, int(start_page or 1))
        if total_pages is not None and total_pages > 0:
            s_pg = min(total_pages, s_req)
            e_pg = max(s_pg, min(total_pages, int(end_page or total_pages)))
            cmd.extend(['-f', str(s_pg), '-l', str(e_pg)])
        else:
            s_pg = 1
            e_pg = None
        cmd.extend(['--', str(pdf_path), '-'])
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=15.0, check=False)
        stderr_low = (proc.stderr or '').lower()
        if 'incorrect password' in stderr_low or 'password' in stderr_low or 'encrypted' in stderr_low:
            raise PermissionError('PDF is password-protected.')
        if proc.returncode != 0 and re.search(rb'/Encrypt\s+(?:\d+\s+\d+\s+R|<<)', pdf_path.read_bytes()):
            raise PermissionError('PDF is password-protected.')
        if proc.returncode == 0:
            raw_out = proc.stdout or ''
            chunks = raw_out.split('\x0c')
            if raw_out.endswith('\x0c'):
                chunks = chunks[:-1]
            if total_pages is not None and total_pages > 0:
                expected = (e_pg - s_pg + 1) if e_pg is not None else total_pages
                while len(chunks) < expected:
                    chunks.append('')
                chunks = chunks[:expected]
                return total_pages, [(s_pg + idx, c.strip()) for idx, c in enumerate(chunks)]
            total = len(chunks)
            if total == 0:
                return 0, []
            s_clamped = max(1, min(total, int(start_page or 1)))
            e_clamped = max(s_clamped, min(total, int(end_page or total)))
            return total, [(p1, chunks[p1 - 1].strip()) for p1 in range(s_clamped, e_clamped + 1)]

    # 3. Pure-Python PDF fallback
    all_pages = _extract_pdf_pages_pure_python(pdf_path.read_bytes())
    total = len(all_pages)
    if total == 0:
        return 0, []
    s_pg = max(1, min(total, int(start_page or 1)))
    e_pg = max(s_pg, min(total, int(end_page or total)))
    return total, [(p1, all_pages[p1 - 1].strip()) for p1 in range(s_pg, e_pg + 1)]


def _build_pdf_search_snippet(page_text: str, start_idx: int, match_len: int, page_num: int) -> str:
    lead = max(0, start_idx - 72)
    trail = min(len(page_text), start_idx + match_len + 108)
    excerpt = re.sub(r'\s+', ' ', page_text[lead:trail]).strip()
    if lead > 0:
        excerpt = '…' + excerpt
    if trail < len(page_text):
        excerpt = excerpt + '…'
    return f'[Page {page_num}] {excerpt}'


_SUPPRESSED_READER_HTML_TAGS = frozenset({
    'script', 'style', 'iframe', 'object', 'embed', 'applet',
    'svg', 'math', 'form', 'input', 'button', 'select',
    'textarea', 'noscript', 'template', 'head', 'title',
    'canvas', 'audio', 'video',
})

_BLOCK_READER_HTML_TAGS = frozenset({
    'p', 'div', 'section', 'article', 'header', 'footer',
    'blockquote', 'pre', 'ul', 'ol', 'li', 'tr', 'table',
    'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hr',
})


class _SafeReaderHTMLStripper(HTMLParser):
    """Non-executing HTML-to-plain-text extractor mirroring `LRHTMLRenderer`."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self._suppressed_stack: list[str] = []
        self._chunks: list[str] = []

    def handle_starttag(self, tag: str, attrs) -> None:
        t = (tag or '').lower()
        if self._suppressed_stack:
            if t in _SUPPRESSED_READER_HTML_TAGS:
                self._suppressed_stack.append(t)
            return
        if t in _SUPPRESSED_READER_HTML_TAGS:
            # Self-closing suppressed tags like <input> don't stay on stack unless paired,
            # except container tags. `input` has no closing tag in HTML.
            if t != 'input':
                self._suppressed_stack.append(t)
            return
        if t == 'br':
            self._chunks.append('\n')
        elif t == 'li':
            self._chunks.append('\n• ')
        elif t in _BLOCK_READER_HTML_TAGS:
            self._chunks.append('\n\n')

    def handle_startendtag(self, tag: str, attrs) -> None:
        t = (tag or '').lower()
        if self._suppressed_stack or t in _SUPPRESSED_READER_HTML_TAGS:
            return
        if t in ('br', 'hr'):
            self._chunks.append('\n')

    def handle_endtag(self, tag: str) -> None:
        t = (tag or '').lower()
        if self._suppressed_stack:
            if t in self._suppressed_stack:
                while self._suppressed_stack:
                    popped = self._suppressed_stack.pop()
                    if popped == t:
                        break
            return
        if t in _BLOCK_READER_HTML_TAGS:
            self._chunks.append('\n')

    def handle_data(self, data: str) -> None:
        if not self._suppressed_stack and data:
            self._chunks.append(data)

    def get_text(self) -> str:
        raw = ''.join(self._chunks).replace('\r\n', '\n').replace('\r', '\n').replace('\xa0', ' ')
        lines = [re.sub(r'[ \t]+', ' ', ln).strip() for ln in raw.split('\n')]
        cleaned = '\n'.join(lines)
        cleaned = re.sub(r'\n{3,}', '\n\n', cleaned)
        return cleaned.strip()


def sanitize_reader_html_to_text(html_text: str) -> str:
    """Safely strip HTML tags and dangerous subtrees without executing markup or fetching URLs."""
    if not html_text:
        return ''
    parser = _SafeReaderHTMLStripper()
    parser.feed(str(html_text))
    parser.close()
    return parser.get_text()


def sanitize_public_http_url(raw_url: str, *, strip_query: bool = False) -> str:
    """Validate an http/https URL, dropping unsafe schemes/userinfo and optionally stripping query tokens."""
    s = (raw_url or '').strip()
    if not s or len(s) > 2048:
        return ''
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in s):
        return ''
    try:
        parts = urlsplit(s)
    except ValueError:
        return ''
    scheme = (parts.scheme or '').lower()
    if scheme not in ('http', 'https') or not parts.hostname:
        return ''
    if not strip_query and (parts.username or parts.password):
        return ''
    host = parts.hostname
    if ':' in host and not host.startswith('['):
        host = f'[{host}]'
    try:
        port = parts.port
    except ValueError:
        return ''
    netloc = f'{host}:{port}' if port else host
    path = parts.path or ''
    if strip_query:
        return f'{scheme}://{netloc}{path}'
    q = f'?{parts.query}' if parts.query else ''
    frag = f'#{parts.fragment}' if parts.fragment else ''
    return f'{scheme}://{netloc}{path}{q}{frag}'


def _reader_library_plist_path(home: Path) -> Path:
    env_dir = (os.environ.get('LUMEN_READER_DATA_DIR') or '').strip()
    base = Path(env_dir) if env_dir else (home / 'GNUstep/Library/LumenReader')
    return base / 'Library.plist'


def _format_reader_published(raw_val) -> tuple[str, float]:
    if isinstance(raw_val, datetime):
        dt = raw_val if raw_val.tzinfo else raw_val.replace(tzinfo=timezone.utc)
        dt_utc = dt.astimezone(timezone.utc)
        return dt_utc.strftime('%Y-%m-%dT%H:%M:%SZ'), float(dt_utc.timestamp())
    if isinstance(raw_val, (int, float)):
        ts = float(raw_val)
        dt_utc = datetime.fromtimestamp(ts, tz=timezone.utc)
        return dt_utc.strftime('%Y-%m-%dT%H:%M:%SZ'), ts
    return '', 0.0


def _load_offline_reader_articles(home: Path) -> dict:
    plist_path = _reader_library_plist_path(home)
    if not plist_path.is_file():
        return {'feeds': [], 'articles': [], 'unread_count': 0, 'favorite_count': 0}
    try:
        root = plistlib.loads(plist_path.read_bytes())
    except Exception:
        return {'feeds': [], 'articles': [], 'unread_count': 0, 'favorite_count': 0}
    if not isinstance(root, dict):
        return {'feeds': [], 'articles': [], 'unread_count': 0, 'favorite_count': 0}

    raw_feeds = root.get('feeds') if isinstance(root.get('feeds'), list) else []
    feeds_meta: list[dict] = []
    articles: list[dict] = []
    unread_count = 0
    favorite_count = 0

    for f_item in raw_feeds:
        if not isinstance(f_item, dict):
            continue
        fid = str(f_item.get('feedId') or '').strip()
        ftitle = str(f_item.get('title') or '').strip()
        ffolder = str(f_item.get('folderName') or 'Subscriptions').strip() or 'Subscriptions'
        safe_feed_source = sanitize_public_http_url(str(f_item.get('feedURL') or ''), strip_query=True)
        safe_site_url = sanitize_public_http_url(str(f_item.get('siteURL') or ''), strip_query=True)
        feeds_meta.append(
            {
                'feed_id': fid,
                'title': ftitle,
                'folder': ffolder,
                'feed_source': safe_feed_source,
                'site_url': safe_site_url,
            }
        )
        raw_arts = f_item.get('articles') if isinstance(f_item.get('articles'), list) else []
        for a_item in raw_arts:
            if not isinstance(a_item, dict):
                continue
            aid = str(a_item.get('articleId') or '').strip()
            title = str(a_item.get('title') or a_item.get('Headline') or 'Untitled Article').strip()
            author = str(a_item.get('author') or '').strip()
            summary = str(a_item.get('summary') or '').strip()
            html_body = str(a_item.get('contentHTML') or a_item.get('Description') or summary or '')
            plain = sanitize_reader_html_to_text(html_body if html_body.strip() else summary)
            pub_iso, pub_ts = _format_reader_published(a_item.get('publishedAt') or a_item.get('Date'))
            is_read = bool(a_item.get('read') if 'read' in a_item else a_item.get('Read', False))
            if 'favorite' in a_item:
                is_star = bool(a_item.get('favorite'))
            else:
                rating = a_item.get('Rating')
                is_star = isinstance(rating, (int, float)) and int(rating) >= 4
            if not is_read:
                unread_count += 1
            if is_star:
                favorite_count += 1
            safe_link = sanitize_public_http_url(str(a_item.get('link') or a_item.get('URL') or ''), strip_query=False)
            words = len(plain.split())
            reading_mins = max(1, (words + 199) // 200)
            articles.append(
                {
                    'article_id': aid,
                    'feed_id': fid,
                    'title': title,
                    'feed_title': ftitle,
                    'folder': ffolder,
                    'feed_source': safe_feed_source,
                    'author': author,
                    'published': pub_iso,
                    'published_timestamp': pub_ts,
                    'read': is_read,
                    'starred': is_star,
                    'reading_minutes': reading_mins,
                    'link': safe_link,
                    '_plain_text': plain,
                }
            )

    articles.sort(key=lambda a: a['published_timestamp'], reverse=True)
    return {
        'feeds': feeds_meta,
        'articles': articles,
        'unread_count': unread_count,
        'favorite_count': favorite_count,
    }


def list_offline_reader_articles(
    home: Path,
    *,
    scope: str = 'all',
    feed: str = '',
    query: str = '',
    max_results: int = 25,
) -> dict:
    st = _load_offline_reader_articles(home)
    sc = (scope or 'all').strip().lower()
    if sc not in ('all', 'unread', 'favorites'):
        raise ValueError(f'Invalid Reader scope: {scope}')
    feed_low = (feed or '').strip().casefold()
    q_low = (query or '').strip().casefold()
    limit = max(1, min(100, int(max_results or 25)))

    matched: list[dict] = []
    total_matches = 0
    for art in st['articles']:
        if sc == 'unread' and art['read']:
            continue
        if sc == 'favorites' and not art['starred']:
            continue
        if feed_low:
            if (
                feed_low not in art['feed_title'].casefold()
                and feed_low not in art['folder'].casefold()
                and feed_low != art['feed_id'].casefold()
            ):
                continue
        if q_low:
            hay = '\n'.join((art['title'], art['author'], art['feed_title'], art['_plain_text'])).casefold()
            if q_low not in hay:
                continue
        total_matches += 1
        if len(matched) < limit:
            excerpt, trunc = _bound_utf8_text(art['_plain_text'], 360)
            entry = {k: v for k, v in art.items() if k != '_plain_text'}
            entry['excerpt'] = excerpt
            entry['truncated'] = trunc
            matched.append(entry)

    return {
        'ok': True,
        'running': False,
        'scope': sc,
        'total_matches': total_matches,
        'unread_count': st['unread_count'],
        'favorite_count': st['favorite_count'],
        'articles': matched,
    }


def read_offline_reader_article(
    home: Path,
    *,
    article_id: str = '',
    query: str = '',
) -> dict | None:
    st = _load_offline_reader_articles(home)
    aid = (article_id or '').strip()
    q = (query or '').strip()
    if not aid and not q:
        raise ValueError('Provide article_id or query to reader_read_article.')

    chosen = None
    if aid:
        for art in st['articles']:
            if art['article_id'] == aid:
                chosen = art
                break

    needle = q or aid
    if chosen is None and needle:
        low = needle.casefold()
        for art in st['articles']:
            if art['title'].casefold() == low:
                chosen = art
                break
        if chosen is None:
            for art in st['articles']:
                if art['title'].casefold().startswith(low):
                    chosen = art
                    break
        if chosen is None:
            for art in st['articles']:
                if low in art['title'].casefold():
                    chosen = art
                    break
        if chosen is None:
            for art in st['articles']:
                hay = '\n'.join((art['title'], art['author'], art['feed_title'], art['_plain_text'])).casefold()
                if low in hay:
                    chosen = art
                    break

    if chosen is None:
        return None

    full_txt, trunc = _bound_utf8_text(chosen['_plain_text'], 65536)
    excerpt, _ = _bound_utf8_text(full_txt, 400)
    out = {k: v for k, v in chosen.items() if k != '_plain_text'}
    out['ok'] = True
    out['text'] = full_txt
    out['excerpt'] = excerpt
    out['truncated'] = trunc
    return out


# ---------------------------------------------------------------------------
# Offline Recorder Store (`~/GNUstep/Library/LumenRecorder/index.json`)
# ---------------------------------------------------------------------------

_RECORDER_SOURCE_LABELS: dict[str, str] = {
    'microphone': 'Microphone',
    'system': 'System Audio',
    'meeting': 'Meeting · Mic + System',
}


def _normalize_recorder_source(raw: str) -> str:
    low = (raw or '').strip().lower()
    if low in ('system', 'system_audio', 'system audio', 'monitor'):
        return 'system'
    if low in ('meeting', 'dual', 'mic+system', 'mic_and_system') or low.startswith('meeting'):
        return 'meeting'
    return 'microphone'


def _format_recorder_mmss(seconds: float) -> str:
    if not isinstance(seconds, (int, float)) or seconds < 0:
        seconds = 0.0
    total = int(seconds + 1e-6)
    hrs, rem = divmod(total, 3600)
    mins, secs = divmod(rem, 60)
    if hrs > 0:
        return f'{hrs}:{mins:02d}:{secs:02d}'
    return f'{mins:02d}:{secs:02d}'


def _recorder_data_dir(home: Path) -> Path:
    explicit = (os.environ.get('LUMEN_RECORDER_DATA_DIR') or '').strip()
    if explicit:
        return Path(explicit).expanduser()
    return home / 'GNUstep/Library/LumenRecorder'


def _load_offline_recorder_recordings(home: Path) -> list[dict]:
    data_dir = _recorder_data_dir(home)
    index_json = data_dir / 'index.json'
    plist_fallback = data_dir / 'Library.plist'
    root_obj = None

    if index_json.is_file():
        try:
            root_obj = json.loads(index_json.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            root_obj = None
    elif plist_fallback.is_file():
        try:
            root_obj = plistlib.loads(plist_fallback.read_bytes())
        except Exception:
            root_obj = None

    if isinstance(root_obj, list):
        raw_list = root_obj
    elif isinstance(root_obj, dict):
        raw_list = root_obj.get('recordings')
    else:
        raw_list = None
    if not isinstance(raw_list, list):
        return []

    parsed: list[dict] = []
    for item in raw_list:
        if not isinstance(item, dict):
            continue
        rid = str(item.get('recording_id') or '').strip()
        if not rid:
            continue
        title = str(item.get('title') or 'Voice Note').strip() or 'Voice Note'
        try:
            created_at = float(item.get('created_at') or 0.0)
        except (TypeError, ValueError):
            created_at = 0.0
        created_iso = str(item.get('created_iso') or '').strip()
        if not created_iso and created_at > 0:
            created_iso = datetime.fromtimestamp(created_at, tz=timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
        try:
            duration = max(0.0, float(item.get('duration_seconds') or 0.0))
        except (TypeError, ValueError):
            duration = 0.0
        src = _normalize_recorder_source(str(item.get('source') or 'microphone'))
        src_label = _RECORDER_SOURCE_LABELS[src]
        status = str(item.get('transcription_status') or 'completed').strip() or 'completed'

        raw_segs = item.get('segments')
        clean_segs: list[dict] = []
        speakers_seen: set[str] = set()
        if isinstance(raw_segs, list):
            for idx, seg in enumerate(raw_segs):
                if not isinstance(seg, dict):
                    continue
                txt = ' '.join(str(seg.get('text') or '').split())
                if not txt:
                    continue
                spk = str(seg.get('speaker') or 'You').strip() or 'You'
                speakers_seen.add(spk)
                try:
                    st_sec = max(0.0, float(seg.get('start_seconds') or 0.0))
                except (TypeError, ValueError):
                    st_sec = 0.0
                try:
                    en_sec = max(st_sec, float(seg.get('end_seconds') or (st_sec + 2.0)))
                except (TypeError, ValueError):
                    en_sec = st_sec + 2.0
                ts = _format_recorder_mmss(st_sec)
                clean_segs.append(
                    {
                        'segment_id': str(seg.get('segment_id') or f'seg-{idx + 1}'),
                        'start_seconds': round(st_sec, 2),
                        'end_seconds': round(en_sec, 2),
                        'timestamp': ts,
                        'speaker': spk,
                        'text': txt,
                        '_mcp_line': f'[{ts}] [{spk}] {txt}',
                    }
                )

        excerpt = ''
        if clean_segs:
            excerpt, _ = _bound_utf8_text(clean_segs[0]['_mcp_line'], 180)

        parsed.append(
            {
                'recording_id': rid,
                'title': title,
                'created_at': round(created_at, 2),
                'created_iso': created_iso,
                'duration_seconds': round(duration, 2),
                'formatted_duration': _format_recorder_mmss(duration),
                'source': src,
                'source_label': src_label,
                'transcription_status': status,
                'segment_count': len(clean_segs),
                'speakers': sorted(speakers_seen),
                'excerpt': excerpt,
                '_segments': clean_segs,
            }
        )

    parsed.sort(key=lambda r: (-r['created_at'], r['recording_id']))
    return parsed


def _recorder_matches_query(rec: dict, query: str) -> bool:
    tokens = [t for t in (query or '').strip().casefold().split() if t]
    if not tokens:
        return True
    base_hay = '\n'.join((rec['recording_id'], rec['title'], rec['source_label'])).casefold()
    seg_hay = '\n'.join(s['_mcp_line'] for s in rec.get('_segments', ())).casefold()
    for tok in tokens:
        if tok not in base_hay and tok not in seg_hay:
            return False
    return True


def read_offline_recorder_status(home: Path, runtime_dir: Path | None = None) -> dict:
    recs = _load_offline_recorder_recordings(home)
    rt = runtime_dir or default_runtime_dir()
    lease_path = rt / 'lumen-recorder-mic.json'
    lease_active = False
    if lease_path.is_file():
        try:
            lease_data = json.loads(lease_path.read_text(encoding='utf-8'))
            pid = int(lease_data.get('pid') or 0) if isinstance(lease_data, dict) else 0
            if pid > 0:
                os.kill(pid, 0)
                lease_active = True
        except (OSError, ValueError):
            lease_active = False
    out = {
        'ok': True,
        'running': False,
        'window_visible': False,
        'is_recording': False,
        'is_paused': False,
        'is_playing': False,
        'mic_privacy_lease_active': lease_active,
        'recording_count': len(recs),
        'data_directory': str(_recorder_data_dir(home)),
    }
    if recs:
        first = {k: v for k, v in recs[0].items() if not k.startswith('_')}
        out['latest_recording'] = first
    return out


def list_offline_recorder_recordings(
    home: Path,
    *,
    query: str = '',
    source: str = 'all',
    max_results: int = 25,
) -> dict:
    recs = _load_offline_recorder_recordings(home)
    src_raw = (source or 'all').strip().lower()
    if src_raw not in ('', 'all', 'microphone', 'system', 'meeting'):
        raise ValueError(f'Invalid Recorder source filter: {source}')
    src_norm = '' if src_raw in ('', 'all') else _normalize_recorder_source(src_raw)
    limit = max(1, min(100, int(max_results or 25)))

    matched: list[dict] = []
    total_matches = 0
    for rec in recs:
        if src_norm and rec['source'] != src_norm:
            continue
        if query and not _recorder_matches_query(rec, query):
            continue
        total_matches += 1
        if len(matched) < limit:
            matched.append({k: v for k, v in rec.items() if not k.startswith('_')})

    return {
        'ok': True,
        'running': False,
        'total_matches': total_matches,
        'recordings': matched,
    }


def _resolve_offline_recorder_entry(
    recs: list[dict],
    *,
    recording_id: str = '',
    query: str = '',
) -> dict | None:
    rid = (recording_id or '').strip()
    q = (query or '').strip()
    if rid:
        for rec in recs:
            if rec['recording_id'] == rid:
                return rec
    needle = q or rid
    if not needle:
        return None
    low = needle.casefold()
    for rec in recs:
        if rec['title'].casefold() == low:
            return rec
    for rec in recs:
        if rec['title'].casefold().startswith(low):
            return rec
    for rec in recs:
        if _recorder_matches_query(rec, needle):
            return rec
    return None


def read_offline_recorder_transcript(
    home: Path,
    *,
    recording_id: str = '',
    query: str = '',
    max_bytes: int = 65536,
) -> dict | None:
    rid = (recording_id or '').strip()
    q = (query or '').strip()
    if not rid and not q:
        raise ValueError('Provide recording_id or query to recorder_read_transcript.')
    recs = _load_offline_recorder_recordings(home)
    chosen = _resolve_offline_recorder_entry(recs, recording_id=rid, query=q)
    if chosen is None:
        return None

    cap = max(64, min(65536, int(max_bytes or 65536)))
    lines: list[str] = []
    out_segs: list[dict] = []
    used_bytes = 0
    truncated = False

    for seg in chosen.get('_segments', ()):
        line = seg['_mcp_line']
        piece = line if not lines else ('\n' + line)
        piece_bytes = len(piece.encode('utf-8'))
        if used_bytes + piece_bytes > cap:
            truncated = True
            if not lines:
                clipped, _ = _bound_utf8_text(line, cap)
                lines.append(clipped)
            break
        lines.append(line)
        used_bytes += piece_bytes
        out_segs.append({k: v for k, v in seg.items() if not k.startswith('_')})

    return {
        'ok': True,
        'running': False,
        'recording_id': chosen['recording_id'],
        'title': chosen['title'],
        'created_at': chosen['created_at'],
        'created_iso': chosen['created_iso'],
        'duration_seconds': chosen['duration_seconds'],
        'formatted_duration': chosen['formatted_duration'],
        'source': chosen['source'],
        'source_label': chosen['source_label'],
        'transcription_status': chosen['transcription_status'],
        'truncated': truncated,
        'transcript': '\n'.join(lines),
        'segments': out_segs,
    }


# ============================================================================
# Shell-Side MCP Broker (`MCPController`)
# ============================================================================

# ============================================================================
# Clip (Offline Screen Recording Transcripts & Trim Drafts)
# ============================================================================

# Stay inside the broker's 305-second reply limit.
_CLIP_TIMEOUT = 280.0


def _clip_file(name: str) -> Path:
    here = Path(__file__).resolve().parent
    candidates = [
        here / 'clip' / name,
        here.parent / 'opt/LumenClip.app' / name,
        here.parent / 'opt/LumenClip.app/Resources' / name,
        here.parent / 'build/LumenClip.app' / name,
        Path('/opt/LumenClip.app') / name,
        Path('/opt/LumenClip.app/Resources') / name,
    ]
    found = next((c for c in candidates if c.is_file()), None)
    if found is None:
        raise FileNotFoundError('Clip is not installed.')
    return found


def _clip_module():
    """Clip's own formatting and publication, shared with its window."""
    import importlib.util
    spec = importlib.util.spec_from_file_location('lumen_clip_helper', _clip_file('clip.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run_clip_helper(action: str, video: Path, *, stopped=lambda: False) -> dict:
    """Run one Clip request in its own process. A lock or timeout stops it and its cleanup finishes."""
    with subprocess.Popen(
        [sys.executable or 'python3', '-I', str(_clip_file('clip.py')), action, str(video)],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
    ) as proc:
        deadline = time.monotonic() + _CLIP_TIMEOUT
        out = b''
        try:
            while True:
                try:
                    out, _ = proc.communicate(timeout=0.25)
                    break
                except subprocess.TimeoutExpired:
                    if stopped():
                        raise PermissionError('LumenStep session is locked.') from None
                    if time.monotonic() > deadline:
                        raise TimeoutError('This recording takes too long to transcribe here. Open it in Clip and choose Transcribe.') from None
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.communicate(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
    lines = out.splitlines()
    event = json.loads(lines[-1]) if lines else {}
    if event.get('error') or not event:
        raise RuntimeError(event.get('error') or 'Clip could not finish. Try again.')
    return event


def _clip_range(args: dict, duration: float) -> tuple[float, float]:
    values = []
    for key, default in (('start_seconds', 0.0), ('end_seconds', duration)):
        raw = default if args.get(key) is None else args[key]
        if isinstance(raw, bool) or not isinstance(raw, (int, float)) or not 0 <= raw < float('inf'):
            raise ValueError(f'{key} must be zero or a positive number.')
        values.append(round(min(float(raw), duration), 3))
    if values[0] >= values[1]:
        raise ValueError(f'Choose a range inside the recording ({duration:.3f} seconds).')
    return values[0], values[1]


def _clip_matches(segments: list[dict], query: str) -> list[dict]:
    """Phrases holding a match, including one that runs on into the next phrase."""
    needle = ' '.join(query.split()).casefold()
    texts = [' '.join(s['text'].split()).casefold() for s in segments]
    joined = ' '.join(texts)
    hits: set[int] = set()
    spans = []
    offset = 0
    for text in texts:
        spans.append((offset, offset + len(text)))
        offset += len(text) + 1
    at = joined.find(needle)
    while at >= 0:
        hits.update(i for i, (first, last) in enumerate(spans) if first < at + len(needle) and last > at)
        at = joined.find(needle, at + 1)
    return [segments[i] for i in sorted(hits)]


def open_clip_window(video: Path, start: float | None, end: float | None, *, perform=None) -> str:
    """Show a recording in Clip. Returns 'updated' for its live window, otherwise 'launched'."""
    args: dict = {'path': str(video)}
    if start is not None:
        args['start_seconds'] = start
    if end is not None:
        args['end_seconds'] = end
    if callable(perform):
        res = perform('org.lumenstep.clip', 'set_trim_seconds' if len(args) > 1 else 'show', args)
        if isinstance(res, dict) and res.get('ok'):
            return 'updated'
        if isinstance(res, dict) and not res.get('other_recording'):
            raise RuntimeError(str(res.get('error') or 'Clip is busy. Try again.'))
    root = Path('/usr/lib/lumenstep') if os.environ.get('LUMEN_INSTALLED') else Path('/')
    env = dict(os.environ)
    if os.environ.get('LUMEN_INSTALLED'):
        env['GNUSTEP_CONFIG_FILE'] = str(root / 'runtime.conf')
    command = [str(_clip_file('LumenClip')), str(video)]
    for flag, value in (('-StartSeconds', start), ('-EndSeconds', end)):
        if value is not None:
            command += [flag, f'{value:.3f}']
    subprocess.Popen(
        [*command, '-GSBackend', 'libgnustep-wayland', '-GSTheme', str(root / 'work/build/Lumen.theme'),
         '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
         '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle'],
        env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    return 'launched'


class AppNotAnswering(RuntimeError):
    """A running app took the question and said nothing. It hangs, so a second one must not be started."""

    def __init__(self, app_bus_id: str):
        name = _APP_NAMES.get(app_bus_id.rsplit('.', 1)[-1]) or app_bus_id.rsplit('.', 1)[-1].title()
        super().__init__(f'{name} isn’t answering. Wait a moment, then try again.')


_APP_NAMES = {'music': 'Listen', 'tv': 'Watch', 'activity': 'Activity Monitor', 'projectcenter': 'ProjectCenter',
              'gorm': 'Interface Builder'}


def asks(mcp):
    """What to ask a running app with, to open something a person chose: `get_context(bus)`, `perform(bus, op, args)`.

    Both return None when the app does not run, and raise AppNotAnswering when it hangs. They wait for
    the app, so call them from a thread.
    """
    found = [getattr(mcp, name, None) for name in ('_dbus_app_mcp_get_context', '_dbus_app_mcp_perform')]
    strict = {'strict': True} if isinstance(mcp, MCPController) else {}
    return [partial(ask, **strict) if callable(ask) else lambda *_args: None for ask in found]


class MCPController:
    """Hosts `$XDG_RUNTIME_DIR/lumen-mcp.sock` and executes Desktop MCP tools safely."""

    def __init__(
        self,
        desktop=None,
        *,
        runtime_dir: Path | None = None,
        pref_path: Path | None = None,
        home_dir: Path | None = None,
        personal: bool = False,
        on_change=None,
        server: socket.socket | None = None,
    ):
        self.desktop = desktop
        self.runtime_dir = Path(runtime_dir) if runtime_dir is not None else default_runtime_dir()
        self.pref_path = Path(pref_path) if pref_path is not None else default_pref_path()
        self.home_dir = Path(home_dir) if home_dir is not None else Path.home()
        self.personal = bool(personal)
        self.on_change = on_change

        self.config = MCPConfig.load(self.pref_path, personal=self.personal)
        self.socket_path = self.runtime_dir / SOCKET_FILENAME
        self.lock_path = self.runtime_dir / 'locked'
        self._sessions_lock = threading.Lock()
        self._sessions: dict[str, dict] = {}
        # What each conversation built with the person's approval: thread, then program, then its size and hash.
        self._built: dict[str, dict[str, tuple[int, str]]] = {}
        self._privacy_leases_lock = threading.Lock()
        self._privacy_leases = 0
        self._rename_undo = None
        self._calls_lock = threading.Lock()
        self.active_tool_calls = 0
        self.last_external_call: float | None = None
        # A call that waits for the person's answer keeps its thread, and the others go on.
        self._pool = ThreadPoolExecutor(max_workers=24)
        self._recall_lock = threading.Lock()
        self._recall = None
        self._server_sock = server   # already listening when the shell held it for us
        self._server_watch = 0
        self._accept_thread: threading.Thread | None = None
        self._stopped = False

        self._start_socket()

    def is_locked(self) -> bool:
        return self.lock_path.exists()

    def _emit_change(self) -> None:
        if callable(self.on_change):
            if GLib is not None:
                GLib.idle_add(lambda: (self.on_change(), False)[1])
            else:
                self.on_change()

    def snapshot(self) -> dict:
        cmd_path = '/usr/bin/lumen-mcp'
        local_cmd = Path(__file__).resolve().parent / 'lumen-mcp'
        if not os.path.exists(cmd_path) and local_cmd.exists():
            cmd_path = str(local_cmd)
        return {
            'enabled': bool(self.config.enabled),
            'tierRead': bool(self.config.tier_read),
            'tierDraft': bool(self.config.tier_draft),
            'tierWrite': self.config.tier_write,
            'tierWriteIndex': 0 if self.config.tier_write == 'ask' else 1,
            'allowExternalCLIs': bool(self.config.allow_external_clis),
            'commandPath': cmd_path,
            'configSnippet': external_mcp_config_snippet(cmd_path),
        }

    def set_enabled(self, enabled: bool) -> None:
        """The person's own choice, in Settings or by the control in Assistant's window. Off is kept."""
        self.config.enabled = bool(enabled)
        self.config.kept_off = not enabled
        self.config.save(self.pref_path, personal=self.personal)
        self._emit_change()

    def turn_on_unless_kept_off(self) -> bool:
        """What a request in Assistant does by itself: on, unless the person turned it off. Says whether it is on."""
        if not self.config.enabled and not self.config.kept_off:
            self.config.enabled = True
            self.config.save(self.pref_path, personal=self.personal)
            self._emit_change()
        return bool(self.config.enabled)

    def set_tier_read(self, enabled: bool) -> None:
        self.config.tier_read = bool(enabled)
        self.config.save(self.pref_path, personal=self.personal)
        self._emit_change()

    def set_tier_draft(self, enabled: bool) -> None:
        self.config.tier_draft = bool(enabled)
        self.config.save(self.pref_path, personal=self.personal)
        self._emit_change()

    def set_tier_write(self, mode_or_index) -> None:
        if isinstance(mode_or_index, int) and not isinstance(mode_or_index, bool):
            chosen = 'ask' if mode_or_index == 0 else 'off'
        elif mode_or_index in ('ask', 'off'):
            chosen = str(mode_or_index)
        else:
            raise ValueError('Invalid tierWrite setting')
        self.config.tier_write = chosen
        self.config.save(self.pref_path, personal=self.personal)
        self._emit_change()

    def set_tier(self, attr: str, value) -> None:
        if attr in ('tier_read', 'tierRead'):
            self.set_tier_read(bool(value))
        elif attr in ('tier_draft', 'tierDraft'):
            self.set_tier_draft(bool(value))
        elif attr in ('tier_write', 'tierWrite'):
            self.set_tier_write(value)
        else:
            raise ValueError(f'Unknown MCP tier: {attr}')

    def set_allow_external_clis(self, enabled: bool) -> None:
        self.config.allow_external_clis = bool(enabled)
        self.config.save(self.pref_path, personal=self.personal)
        self._emit_change()

    # --- Internal Assistant Thread Session Registration ---

    def register_session(
        self,
        *,
        thread_id: str,
        mode_getter,
        folders_getter=None,
        permission_requester=None,
        question_requester=None,
        outcome_recorder=None,
    ) -> str:
        token = secrets.token_hex(24)
        with self._sessions_lock:
            self._sessions[token] = {
                'thread_id': thread_id,
                'mode_getter': mode_getter,
                'folders_getter': folders_getter,
                'permission_requester': permission_requester,
                'question_requester': question_requester,
                'outcome_recorder': outcome_recorder,
            }
        return token

    def unregister_session(self, token: str) -> None:
        if not token:
            return
        with self._sessions_lock:
            self._sessions.pop(token, None)

    @staticmethod
    def _program_as_it_is(program: str) -> tuple[int, str] | None:
        try:
            with open(program, 'rb') as handle:
                return os.fstat(handle.fileno()).st_size, hashlib.file_digest(handle, 'sha256').hexdigest()
        except OSError:
            return None

    def _program_a_call_runs(self, name: str, args: dict) -> str:
        """The program this call would start, or '' when it starts none.

        Only `projectcenter_open_project` asked to run and `projectcenter_verify_app` start one. Both take
        any folder with an `.app` in it for a built project, so what is there may be somebody else's.
        """
        import project_studio
        program = ''
        try:
            if name == 'projectcenter_verify_app':
                program = project_studio._resolve_verify_app(args.get('path'), home_dir=self.home_dir)['executable']
            elif name == 'projectcenter_open_project' and str(args.get('action') or '').strip().lower() == 'run_app':
                folder = project_studio.normalize_project_dir_arg(args.get('path'), home_dir=self.home_dir)
                program = project_studio.inspect_project_dir(folder.resolve())['executable']
        except (OSError, TypeError, ValueError):
            pass    # Nothing runs. The tool itself says what is wrong with the path.
        return os.path.realpath(program) if program else ''

    def _listen_would_keep(self, name: str, args: dict) -> str:
        """The path Listen would take into its library if this call handed it over, or ''.

        Listen plays a single audio file and forgets it. A playlist it is opened with joins its library, and so
        does an audiobook, which to Listen is a folder, an .m4b or an .m4a (`isBookPath` in music/LMViews.m).
        """
        raw = str(args.get('path') or '').strip()
        if not raw or not (name == 'listen_seek_seconds' or (
                name == 'listen_control' and str(args.get('action') or '').strip().lower() in ('play', 'open_listen'))):
            return ''
        try:
            path = Path(raw).expanduser()
            path = (path if path.is_absolute() else self.home_dir / path).resolve()
            keeps = path.is_dir() or (path.suffix.lower() in ('.m3u', '.m3u8', '.pls', '.m4b', '.m4a') and path.exists())
        except (OSError, ValueError):
            return ''
        return str(path) if keeps else ''

    def _built_here(self, sess: dict | None, program: str) -> bool:
        """Whether this conversation's own approved build made the program, and it is still that file."""
        thread = str(sess.get('thread_id') or '') if sess else ''
        made = self._built.get(thread, {}).get(program) if thread else None
        return made is not None and made == self._program_as_it_is(program)

    def _resolve_session(self, token: str | None) -> dict | None:
        if not token:
            return None
        with self._sessions_lock:
            entry = self._sessions.get(token)
            return dict(entry) if entry is not None else None

    def _global_full_access(self) -> bool:
        asst = getattr(self.desktop, 'assistant', None) if self.desktop is not None else None
        if asst is not None and hasattr(asst, 'config'):
            return bool(getattr(asst.config, 'full_access_default', False))
        return False

    # --- Hardware Privacy Pill Screen Lease ---

    @contextmanager
    def _privacy_screen_lease(self, external: bool = False):
        sharing_path = self.runtime_dir / 'sharing'
        created_by_us = False
        with self._privacy_leases_lock:
            self._privacy_leases += 1
            if self._privacy_leases == 1 and not sharing_path.exists():
                payload = json.dumps(
                    {
                        'app_id': 'org.lumenstep.assistant',
                        'app': 'External Agent (MCP)' if external else 'LumenAssistant',
                        'controllable': False,
                    }
                ).encode('utf-8')
                try:
                    _atomic_write_private(sharing_path, payload, 0o600)
                    created_by_us = True
                except OSError:
                    pass
        try:
            yield
        finally:
            with self._privacy_leases_lock:
                self._privacy_leases = max(0, self._privacy_leases - 1)
                if self._privacy_leases == 0 and created_by_us:
                    try:
                        sharing_path.unlink(missing_ok=True)
                    except OSError:
                        pass

    # --- Main-Thread GLib Dispatch Helper ---

    def _call_on_main(self, fn, timeout: float = 5.0):
        if self.desktop is None or GLib is None or threading.current_thread() is threading.main_thread():
            return fn()
        done = threading.Event()
        box: dict = {}

        def _invoke():
            try:
                box['result'] = fn()
            except Exception as exc:
                box['error'] = exc
            finally:
                done.set()
            return False

        GLib.idle_add(_invoke)
        if not done.wait(timeout):
            raise TimeoutError('Timed out waiting for desktop shell main loop.')
        if 'error' in box:
            raise box['error']
        return box.get('result')

    # --- D-Bus Native App `org.lumenstep.MCP` Client ---

    def _dbus_app_mcp_get_context(self, app_bus_id: str, *, strict: bool = False) -> dict | None:
        if Gio is None:
            return None
        obj_path = '/' + app_bus_id.replace('.', '/').replace('-', '_')
        try:
            bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            res = bus.call_sync(
                app_bus_id,
                obj_path,
                'org.lumenstep.MCP',
                'GetContext',
                None,
                GLib.VariantType('(s)'),
                Gio.DBusCallFlags.NO_AUTO_START,
                1200,
                None,
            )
            raw_json = res.unpack()[0]
            parsed = json.loads(raw_json)
            return parsed if isinstance(parsed, dict) else None
        except Exception as error:
            if strict and isinstance(error, GLib.Error) and (
                    error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.TIMED_OUT)
                    or error.matches(Gio.dbus_error_quark(), Gio.DBusError.NO_REPLY)):
                raise AppNotAnswering(app_bus_id) from None
            return None

    def _dbus_app_mcp_perform(self, app_bus_id: str, op: str, args: dict | None = None, *, auto_start: bool = False,
                              strict: bool = False) -> dict | None:
        if Gio is None:
            return None
        obj_path = '/' + app_bus_id.replace('.', '/').replace('-', '_')
        flags = Gio.DBusCallFlags.NONE if auto_start else Gio.DBusCallFlags.NO_AUTO_START
        try:
            bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            res = bus.call_sync(
                app_bus_id,
                obj_path,
                'org.lumenstep.MCP',
                'Perform',
                GLib.Variant('(ss)', (op, json.dumps(args or {}))),
                GLib.VariantType('(s)'),
                flags,
                3000,
                None,
            )
            raw_json = res.unpack()[0]
            parsed = json.loads(raw_json)
            return parsed if isinstance(parsed, dict) else None
        except Exception as error:
            if strict and isinstance(error, GLib.Error) and (
                    error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.TIMED_OUT)
                    or error.matches(Gio.dbus_error_quark(), Gio.DBusError.NO_REPLY)):
                raise AppNotAnswering(app_bus_id) from None
            return None

    # --- Authorization & Execution ---

    def list_tools_for_session(self, session_token: str | None) -> list[dict]:
        if self._stopped or self.is_locked():
            raise PermissionError('LumenStep session is locked.')
        sess = self._resolve_session(session_token)
        if sess is not None:
            mode = str(sess['mode_getter']() or 'safe')
            return public_mcp_tools(full_access=(mode == 'full_access'), include_internal=True)
        return public_mcp_tools(full_access=self._global_full_access(), include_internal=False)

    def execute_tool(self, name: str, arguments: dict | None, *, session_token: str | None = None) -> dict:
        args = dict(arguments) if isinstance(arguments, dict) else {}
        if self._stopped or self.is_locked():
            raise PermissionError('LumenStep session is locked.')

        spec = TOOL_BY_NAME.get(name)
        if spec is None:
            raise ValueError(f'Unknown tool: {name}')

        sess = self._resolve_session(session_token)
        is_external = sess is None
        if sess is not None:
            mode = str(sess['mode_getter']() or 'safe')
        else:
            mode = 'full_access' if self._global_full_access() else 'safe'

        full_access = (mode == 'full_access')
        vm_write = name in vm_mcp.MUTATIONS
        vm_operation = None
        if name == 'vm_exec' and (is_external or full_access):
            raise PermissionError('Guest commands require a Safe Mode thread with inline approval in LumenAssistant.')

        # Assistant's conversations are its own, so no switch, mode or answer opens them to a tool.
        records = named_record(args, self.home_dir)
        if records and name != 'request_permission':
            raise PermissionError(RECORDS_REFUSED)

        # Handle Claude Code's `--permission-prompt-tool mcp__lumenstep__request_permission`
        if name == 'request_permission':
            if records:
                return {'behavior': 'deny', 'message': RECORDS_REFUSED}
            if full_access:
                return {'behavior': 'allow', 'updatedInput': args.get('input') or {}}
            if sess is None or not callable(sess.get('permission_requester')):
                return {'behavior': 'deny', 'message': 'Interactive approval requires an active LumenAssistant thread.'}
            target_tool = str(args.get('tool_name') or 'Tool')
            tool_input = args.get('input') if isinstance(args.get('input'), dict) else {}
            try:
                request = assistant_approvals.request(target_tool, tool_input)
            except PermissionError as error:
                return {'behavior': 'deny', 'message': str(error)}
            if sess['permission_requester'](**request):
                return {'behavior': 'allow', 'updatedInput': tool_input}
            return {'behavior': 'deny', 'message': f'User denied {target_tool}.'}

        # Off is off in every mode. Full Access skips the questions, not the person's switch.
        if not self.config.enabled:
            raise PermissionError(TOOLS_OFF)
        # So is the switch for programs outside Assistant. Full Access is what new conversations start in,
        # and says nothing about a program that is no conversation.
        if is_external and not self.config.allow_external_clis:
            raise PermissionError(
                'External Terminal & IDE access to lumen-mcp is turned off in System Settings → Actions & AI.'
            )
        if not full_access:
            tier = spec['tier']
            # Starting a program asks, as a write does, unless this conversation built it with approval.
            program = self._program_a_call_runs(name, args)
            # So does handing Listen something it keeps in its library.
            keeps = self._listen_would_keep(name, args)
            if keeps or (program and not self._built_here(sess, program)):
                tier = TIER_WRITE
            if tier == TIER_FULL_ACCESS_ONLY:
                raise PermissionError(f'{name} requires Full Access mode. Use draft creation instead.')
            if tier == TIER_READ and not self.config.tier_read:
                raise PermissionError('Read & Inspect tier is disabled in System Settings → Actions & AI.')
            if tier == TIER_DRAFT and not self.config.tier_draft:
                raise PermissionError('Pre-filled Drafts & Window Control tier is disabled in System Settings → Actions & AI.')
            if tier == TIER_WRITE:
                if self.config.tier_write == 'off':
                    raise PermissionError('Saving items, changing settings and moving to Trash are set to Never in System Settings → Actions & AI.')
                if sess is not None and callable(sess.get('permission_requester')):
                    # The question names the place itself, not a link or a “..” that leads there.
                    args = self._paths_as_they_are(name, args, sess)
                    before = self._program_as_it_is(program) if program else None
                    if vm_write:
                        if not self.config.tier_read:
                            raise PermissionError('Enable Read & Inspect to review virtual machine changes.')
                        vm_operation = vm_mcp.prepare(name, args, lambda path: self._check_vm_source(path, sess, False),
                                                      home=self.home_dir)
                        request = vm_operation.permission(name)
                    elif program:
                        # No tool name: "Allow in Thread" must not cover the next program as well.
                        request = dict(title='Run this program?', tool_name='',
                                       detail=f'{program}\nIt was not built in this conversation, so check where it came from.')
                    elif keeps:
                        request = dict(title='Add this to Listen?', tool_name=name,
                                       detail=f'{keeps}\nListen keeps a playlist or an audiobook it is opened with in its library.')
                    else:
                        request = assistant_approvals.request(name, args, home=self.home_dir)
                    if not sess['permission_requester'](**request):
                        raise PermissionError(f'User declined {name}.')
                    # An answer can take minutes. It allows what was shown, if that is still allowed at all.
                    if self._stopped or self.is_locked():
                        raise PermissionError('LumenStep session is locked.')
                    if (not self.config.enabled or self.config.tier_write == 'off'
                            or (vm_write and not self.config.tier_read)
                            or self._resolve_session(session_token) != sess):
                        raise PermissionError('Virtual machine access changed while awaiting approval.' if vm_write
                                              else 'Access changed while awaiting approval. Nothing was done.')
                    if (self._paths_as_they_are(name, args, sess) != args
                            or (program and (self._program_a_call_runs(name, args) != program
                                             or self._program_as_it_is(program) != before))):
                        raise PermissionError('The file changed while awaiting approval. Nothing was done.')
                else:
                    raise PermissionError(
                        f'{name} modifies desktop state and requires inline approval in LumenAssistant (or Full Access mode).'
                    )

        if name == 'ask_question':
            question = str(args.get('question') or '').strip()[:400]
            if not question:
                raise ValueError('question is required.')
            raw_opts = args.get('options')
            if not isinstance(raw_opts, list):
                raise ValueError('options must be a list of 2 to 5 choices.')
            opts: list[str] = []
            seen_opts: set[str] = set()
            for item in raw_opts:
                if not isinstance(item, str):
                    continue
                cleaned = item.strip()[:120]
                key = cleaned.casefold()
                if cleaned and key not in seen_opts:
                    seen_opts.add(key)
                    opts.append(cleaned)
            if len(opts) < 2 or len(opts) > 5:
                raise ValueError('options must contain between 2 and 5 distinct choices.')
            if sess is None or not callable(sess.get('question_requester')):
                raise PermissionError('ask_question requires an active LumenAssistant thread.')
            allow_custom = bool(args.get('allow_custom', True))
            return sess['question_requester'](
                question=question,
                options=opts,
                allow_custom=allow_custom,
            )

        # Hard security invariant (docs/hig/widgets.md §6): placed widgets outlive
        # the Assistant session, so installing or updating a widget with private
        # local grants, network hosts, or executable Python NEVER inherits Full Access!
        if full_access and name in ('widgets_install', 'widgets_update'):
            wbnd = args.get('bundle') if isinstance(args.get('bundle'), dict) else {}
            wgrants = wbnd.get('grants') if isinstance(wbnd.get('grants'), dict) else {}
            wsrc = wbnd.get('source') if isinstance(wbnd.get('source'), dict) else {}
            needs_explicit_owner_grant = bool(
                args.get('source_py')
                or wsrc.get('type') == 'python'
                or wsrc.get('file')
                or wgrants.get('local_sources')
                or wgrants.get('hosts')
                or wgrants.get('paths')
                or wgrants.get('place')
                or wsrc.get('hosts')
                or wsrc.get('type') in ('calendar.next', 'files.folder', 'contact.card', 'bookmark.work', 'continuity.peer',
                                         'reader.feed', 'recorder.memo', 'mail.thread')
            )
            if needs_explicit_owner_grant:
                if sess is not None and callable(sess.get('permission_requester')):
                    if not sess['permission_requester'](**assistant_approvals.request(name, args)):
                        raise PermissionError(f'User declined persistent widget grants for {name}.')
                else:
                    raise PermissionError(
                        f'{name} requests persistent widget grants or executable code and requires explicit user approval (Full Access does not auto-approve widget grants).'
                    )

        allowed_folders = None if vm_write else self._session_folders(sess)

        with self._calls_lock:
            self.active_tool_calls += 1
            if is_external:
                self.last_external_call = time.monotonic()
        try:
            if vm_write:
                def check_source(path):
                    self._check_vm_source(path, sess, full_access)

                if vm_operation is None:
                    vm_operation = vm_mcp.prepare(name, args, check_source, home=self.home_dir)

                def check_access():
                    if self._stopped or self.is_locked():
                        raise PermissionError('LumenStep session is locked.')
                    if sess is not None and self._resolve_session(session_token) != sess:
                        raise PermissionError('Virtual machine access changed while awaiting approval.')
                    if name == 'vm_exec' and sess['mode_getter']() != mode:
                        raise PermissionError('Guest command approval requires the original Safe Mode thread.')
                    if full_access:
                        if ((sess is not None and sess['mode_getter']() != 'full_access')
                                or (is_external and not self._global_full_access())):
                            raise PermissionError('Full Access ended before the virtual machine changed.')
                    elif not self.config.enabled or self.config.tier_write == 'off' or not self.config.tier_read:
                        raise PermissionError('Virtual machine access changed while awaiting approval.')

                check_access()
                result = vm_operation.apply(check_source, check_access=check_access)
            else:
                result = self._dispatch_tool_impl(
                    name,
                    args,
                    full_access=full_access,
                    external=is_external,
                    allowed_folders=allowed_folders,
                )
                # What an app has open, a listing and a search are not named in the arguments.
                result = without_records(result, self.home_dir)
                if isinstance(result, dict) and named_record([v for v in result.values() if isinstance(v, str)], self.home_dir):
                    raise PermissionError(RECORDS_REFUSED)
        finally:
            with self._calls_lock:
                self.active_tool_calls = max(0, self.active_tool_calls - 1)
                if is_external:
                    self.last_external_call = time.monotonic()
        if name == 'projectcenter_build_project' and sess is not None and isinstance(result, dict) and result.get('ok'):
            # Reaching here in Safe Mode means the person approved this build.
            program = os.path.realpath(str(result.get('executable') or '.'))
            made = self._program_as_it_is(program)
            if made and sess.get('thread_id'):
                self._built.setdefault(str(sess['thread_id']), {})[program] = made
        if sess is not None and callable(sess.get('outcome_recorder')) and isinstance(result, dict):
            for oc in outcomes_for_mcp_tool(name, args, result):
                try:
                    sess['outcome_recorder'](oc)
                except Exception:
                    pass
        return result

    @staticmethod
    def _session_folders(sess: dict | None) -> list[Path] | None:
        if sess is None or not callable(sess.get('folders_getter')):
            return None
        raw = sess['folders_getter']()
        return [Path(p).expanduser().resolve() for p in raw if p] if isinstance(raw, (list, tuple)) else None

    _ASKED_PATHS = {
        'files_write_text': ('path',),
        'files_trash': ('paths',),
        'files_move_or_copy': ('source', 'destination'),
        'clip_export_subtitles': ('path', 'output_path'),
    }

    def _paths_as_they_are(self, name: str, args: dict, sess: dict | None) -> dict:
        """The arguments with each file resolved and checked for Safe Mode, before anyone is asked about it."""
        out = dict(args)
        folders = self._session_folders(sess)

        def checked(raw):
            return str(self._check_safe_path(raw, full_access=False, allowed_folders=folders))

        for key in self._ASKED_PATHS.get(name, ()):
            value = args.get(key)
            if isinstance(value, str) and value.strip():
                out[key] = checked(value)
            elif isinstance(value, list):
                out[key] = [checked(item) for item in value if isinstance(item, str) and item.strip()]
        return out

    def _check_vm_source(self, path: Path, sess: dict | None, full_access: bool):
        if is_protected_credential_path(path, home=self.home_dir):
            raise PermissionError('Credential files cannot be used as virtual machine images.')
        try:
            roots = []
            if not full_access and sess is not None and callable(sess.get('folders_getter')):
                folders = sess['folders_getter']()
                if isinstance(folders, (list, tuple)):
                    roots = [Path(folder).expanduser().resolve() for folder in folders if folder]
            resolved = self._check_safe_path(path, full_access=full_access, allowed_folders=roots)
        except PermissionError:
            raise PermissionError('Choose an image in this thread’s attached folders.') from None
        except (OSError, RuntimeError):
            raise ValueError('Could not verify access to the selected image.') from None
        if path != resolved:
            raise ValueError(vm_mcp.SOURCE_CHANGED)

    def _check_safe_path(
        self,
        raw_path: str | Path,
        *,
        full_access: bool,
        allowed_folders: list[Path] | None = None,
    ) -> Path:
        expanded = Path(raw_path).expanduser()
        if not expanded.is_absolute():
            expanded = (self.home_dir / expanded)
        resolved = expanded.resolve()
        # A start script hands several paths on as lines, so a line break would make two paths of one,
        # and the second was never checked. A link can hide one, so the place it leads to is looked at too.
        if any(ord(ch) < 32 or ord(ch) == 127 for text in (str(raw_path), str(resolved)) for ch in text):
            raise ValueError('A path with a line break or another control character in it is refused.')
        if is_assistant_record(resolved, self.home_dir):
            raise PermissionError(RECORDS_REFUSED)
        if not full_access:
            if is_protected_credential_path(resolved, home=self.home_dir):
                raise PermissionError('Access to credential and key directories is blocked in Safe Mode.')
            if allowed_folders is not None:
                if not any(resolved == root or root in resolved.parents for root in allowed_folders):
                    raise PermissionError(f'Path {resolved} is outside this thread’s attached folders.')
        return resolved

    _SEARCH_SECONDS = 8.0
    _SEARCH_MOST = 400_000

    def _refuse_with_credentials(self, folder: Path, *, full_access: bool) -> None:
        """Refuse to move, copy or trash a folder that has a shielded place somewhere inside."""
        if any(folder in place.parents and place.exists() for place in assistant_records(self.home_dir)):
            raise PermissionError('That folder holds Assistant’s conversations, which no agent may copy, move or remove.')
        if full_access:
            return
        home = self.home_dir.resolve()
        if any(folder in (home / rel).parents and os.path.lexists(home / rel) for rel in _PROTECTED_REL_PREFIXES):
            raise PermissionError('That folder holds sign-in files and keys, which are blocked in Safe Mode.')

    def _dispatch_tool_impl(
        self,
        name: str,
        args: dict,
        *,
        full_access: bool,
        external: bool,
        allowed_folders: list[Path] | None = None,
    ) -> dict:
        # --- Desktop & Windows ---
        if name == 'desktop_get_context':
            return self._call_on_main(self._tool_desktop_context)
        if name == 'desktop_search':
            return self._tool_desktop_search(args, full_access=full_access, allowed_folders=allowed_folders)
        if name == 'windows_list':
            return {'windows': self._call_on_main(self._tool_windows_list)}
        if name == 'windows_focus':
            return self._call_on_main(lambda: self._tool_windows_focus(args))
        if name == 'windows_arrange':
            return self._call_on_main(lambda: self._tool_windows_arrange(args))
        if name == 'windows_close':
            vid = int(args.get('view_id') or 0)
            ok = self._call_on_main(lambda: bool(self.desktop and self.desktop.switcher.close_view(vid)))
            return {'ok': ok, 'view_id': vid}
        if name == 'workspaces_list':
            return self._call_on_main(self._tool_workspaces_list)
        if name == 'workspaces_switch':
            return self._call_on_main(lambda: self._tool_workspaces_switch(args))
        if name == 'workspaces_create':
            ws_name = str(args.get('name') or '').strip() or None
            sw = bool(args.get('switch', True))
            ok = self._call_on_main(
                lambda: bool(self.desktop and self.desktop.workspaces and self.desktop.workspaces.create(ws_name, switch=sw))
            )
            return {'ok': ok, 'name': ws_name or ''}
        if name == 'appearance_set':
            return self._call_on_main(lambda: self._tool_appearance_set(str(args.get('mode') or 'toggle')))
        if name == 'app_open':
            checked = self._app_open_targets(args.get('args'), full_access=full_access, allowed_folders=allowed_folders)
            # Asking a folder that answers late what it is must not hold the shell's own loop.
            targets = [(str(path), path.is_dir()) for path in checked]
            return self._call_on_main(lambda: self._tool_app_open(args, targets))

        # --- Screen Capture & OCR ---
        if name == 'screen_list_outputs':
            return {'outputs': self._run_capture_cli(['outputs', '--json'])}
        if name == 'screen_inspect_ocr':
            cmd = ['inspect', '--json']
            if args.get('window_id'):
                cmd.extend(['--window', str(int(args['window_id']))])
            elif args.get('output'):
                cmd.extend(['--output', str(args['output'])])
            elif isinstance(args.get('region'), list) and len(args['region']) == 4:
                cmd.extend(['--region', ','.join(str(int(v)) for v in args['region'])])
            with self._privacy_screen_lease(external=external):
                return self._run_capture_cli(cmd)
        if name == 'screen_capture_image':
            temporary = bool(args.get('temporary', True))
            if temporary:
                cap_dir = self.runtime_dir / 'lumen-mcp-captures'
                cap_dir.mkdir(parents=True, exist_ok=True)
                os.chmod(cap_dir, 0o700)
                dest = cap_dir / f'capture-{int(time.time() * 1000)}.png'
            else:
                pics = self.home_dir / 'Pictures'
                pics.mkdir(parents=True, exist_ok=True)
                dest = keep_both_destination(pics / f"Screenshot-{datetime.now().strftime('%Y-%m-%d-%H%M%S')}.png")
            cmd = ['screenshot', '--json', '--file', str(dest)]
            if args.get('window_id'):
                cmd.extend(['--window', str(int(args['window_id']))])
            elif args.get('output'):
                cmd.extend(['--output', str(args['output'])])
            elif isinstance(args.get('region'), list) and len(args['region']) == 4:
                cmd.extend(['--region', ','.join(str(int(v)) for v in args['region'])])
            with self._privacy_screen_lease(external=external):
                res = self._run_capture_cli(cmd)
            if isinstance(res, dict):
                res.setdefault('path', str(dest))
                return res
            return {'ok': True, 'path': str(dest)}

        # --- Files ---
        if name == 'files_get_active_window':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.files')
            if isinstance(ctx, dict) and not full_access:
                def _hidden(p) -> bool:
                    return isinstance(p, str) and bool(p) and is_protected_credential_path(p, home=self.home_dir)
                for key in ('active_directory', 'current_path'):
                    if _hidden(ctx.get(key)):
                        ctx[key] = ''
                if isinstance(ctx.get('selected_paths'), list):
                    ctx['selected_paths'] = [p for p in ctx['selected_paths'] if not _hidden(p)]
                if isinstance(ctx.get('tabs'), list):
                    ctx['tabs'] = [t for t in ctx['tabs'] if not (isinstance(t, dict) and _hidden(t.get('path')))]
            return ctx or {'running': False, 'active_directory': '', 'selected_paths': [], 'tabs': []}
        if name == 'files_list':
            default_dir = (
                allowed_folders[0]
                if (allowed_folders and len(allowed_folders) > 0)
                else (self.home_dir / 'LumenStep' if (self.home_dir / 'LumenStep').is_dir() else self.home_dir)
            )
            target = self._check_safe_path(args.get('path') or default_dir, full_access=full_access, allowed_folders=allowed_folders)
            if not target.is_dir():
                raise FileNotFoundError(f'Not a directory: {target}')
            inc_hidden = bool(args.get('include_hidden', False))
            entries = []
            for child in sorted(target.iterdir(), key=lambda p: (not p.is_dir(), p.name.casefold())):
                if not inc_hidden and child.name.startswith('.'):
                    continue
                if not full_access and is_protected_credential_path(child, home=self.home_dir):
                    continue
                try:
                    st = child.lstat()
                    entries.append(
                        {
                            'name': child.name,
                            'path': str(child),
                            'kind': 'directory' if stat.S_ISDIR(st.st_mode) else 'file',
                            'size': int(st.st_size),
                        }
                    )
                except OSError:
                    continue
                if len(entries) >= 250:
                    break
            return {'path': str(target), 'entries': entries}
        if name == 'files_search':
            q = str(args.get('query') or '').strip()
            if not q:
                raise ValueError('query is required')
            default_search = allowed_folders[0] if allowed_folders else self.home_dir
            root = self._check_safe_path(args.get('path') or default_search, full_access=full_access, allowed_folders=allowed_folders)
            limit = max(1, min(200, int(args.get('max_results') or 50)))
            q_low = q.casefold()
            is_glob = any(ch in q for ch in ('*', '?', '['))
            hits = []
            deadline = time.monotonic() + self._SEARCH_SECONDS
            looked = 0
            for dirpath, dirnames, filenames in os.walk(root):
                looked += 1 + len(filenames)
                if looked > self._SEARCH_MOST or time.monotonic() > deadline or self._stopped or self.is_locked():
                    return {'query': q, 'matches': hits, 'complete': False,
                            'note': 'Not every folder was searched. Search a smaller folder with path.'}
                dpath = Path(dirpath)
                dirnames[:] = [
                    d for d in dirnames
                    if not d.startswith('.')
                    and (full_access or not is_protected_credential_path(dpath / d, home=self.home_dir))
                ]
                for fname in filenames:
                    if fname.startswith('.'):
                        continue
                    candidate = dpath / fname
                    if not full_access and is_protected_credential_path(candidate, home=self.home_dir):
                        continue
                    matched = fnmatch.fnmatch(fname.casefold(), q_low) if is_glob else (q_low in fname.casefold())
                    if matched:
                        hits.append(str(candidate))
                        if len(hits) >= limit:
                            return {'query': q, 'matches': hits, 'complete': False}
            return {'query': q, 'matches': hits, 'complete': True}
        if name == 'files_read_text':
            target = self._check_safe_path(args['path'], full_access=full_access, allowed_folders=allowed_folders)
            if not target.is_file():
                raise FileNotFoundError(f'File not found: {target}')
            with open(target, 'rb') as handle:
                raw = handle.read(65537)
            text = raw[:65536].decode('utf-8', errors='replace')
            return {'path': str(target), 'content': text, 'truncated': len(raw) > 65536}
        if name == 'files_write_text':
            target = self._check_safe_path(args['path'], full_access=full_access, allowed_folders=allowed_folders)
            content = str(args.get('content') or '')
            # A file that is there keeps who may read or run it. A private one must not open to everyone.
            try:
                mode = stat.S_IMODE(target.stat().st_mode)
            except FileNotFoundError:
                mode = 0o644
            _atomic_write_private(target, content.encode('utf-8'), mode)
            return {'ok': True, 'path': str(target), 'bytes': len(content.encode('utf-8'))}
        if name == 'files_reveal':
            target = self._check_safe_path(args['path'], full_access=full_access, allowed_folders=allowed_folders)
            res = self._dbus_app_mcp_perform('org.lumenstep.files', 'reveal', {'path': str(target)})
            if res is None:
                self._call_on_main(lambda: self.desktop and self.desktop.open('Files', args=['--select', str(target)]))
                return {'ok': True, 'path': str(target)}
            return res
        if name == 'files_trash':
            raw_paths = args.get('paths') or []
            checked = [
                str(self._check_safe_path(p, full_access=full_access, allowed_folders=allowed_folders))
                for p in raw_paths if isinstance(p, str) and p.strip()
            ]
            if not checked:
                raise ValueError('No valid paths to move to Trash.')
            for p in checked:
                self._refuse_with_credentials(Path(p), full_access=full_access)
            res = self._dbus_app_mcp_perform('org.lumenstep.files', 'trash', {'paths': checked})
            if res and res.get('ok'):
                return res
            trashed = []
            trash_env = (os.environ.get('LUMEN_TRASH') or '').strip()
            for p in checked:
                if trash_env:
                    tdir = Path(trash_env)
                    tdir.mkdir(parents=True, exist_ok=True)
                    dst = keep_both_destination(tdir / Path(p).name)
                    shutil.move(p, str(dst))
                    trashed.append(p)
                    continue
                if Gio is not None:
                    gfile = Gio.File.new_for_path(p)
                    if gfile.trash(None):
                        trashed.append(p)
                        continue
                proc = subprocess.run(['gio', 'trash', '--', p], capture_output=True, text=True, check=False)
                if proc.returncode == 0:
                    trashed.append(p)
            return {'ok': bool(trashed), 'trashed': trashed}
        if name == 'files_move_or_copy':
            src = self._check_safe_path(args['source'], full_access=full_access, allowed_folders=allowed_folders)
            dst_raw = self._check_safe_path(args['destination'], full_access=full_access, allowed_folders=allowed_folders)
            if not src.exists():
                raise FileNotFoundError(f'Source does not exist: {src}')
            self._refuse_with_credentials(src, full_access=full_access)
            dest = (dst_raw / src.name) if dst_raw.is_dir() else dst_raw
            dest.parent.mkdir(parents=True, exist_ok=True)
            safe_dest = keep_both_destination(dest)
            op = str(args.get('operation') or 'copy').lower()
            if op == 'move':
                shutil.move(str(src), str(safe_dest))
            else:
                if src.is_dir():
                    # A link is copied as a link. Followed, it would bring in files nobody was asked about.
                    shutil.copytree(str(src), str(safe_dest), symlinks=True)
                else:
                    shutil.copy2(str(src), str(safe_dest))
            return {'ok': True, 'operation': op, 'source': str(src), 'destination': str(safe_dest)}

        # --- Editor ---
        if name == 'editor_get_open_tabs':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.editor')
            return ctx or {'running': False, 'tabs': []}
        if name == 'editor_read_tab':
            res = self._dbus_app_mcp_perform('org.lumenstep.editor', 'read_tab', args)
            if res is None:
                raise RuntimeError('LumenEditor is not currently open.')
            return res
        if name == 'editor_open_file':
            target = self._check_safe_path(args['path'], full_access=full_access, allowed_folders=allowed_folders)
            self._call_on_main(lambda: self.desktop and self.desktop.open('Editor', args=['-LumenNoRecent', 'YES', str(target)]))
            return {'ok': True, 'path': str(target)}
        if name == 'editor_new_note_draft':
            res = self._dbus_app_mcp_perform('org.lumenstep.editor', 'new_note', args)
            if res and res.get('ok'):
                return res
            stamp = datetime.now().strftime('%Y-%m-%d %H-%M-%S')
            title = str(args.get('title') or f'Draft {stamp}').strip()
            safe_stem = re.sub(r'[^A-Za-z0-9 _.-]+', '', title)[:48].strip() or f'Draft {stamp}'
            notes_dir = self.runtime_dir / 'lumen-mcp-notes'
            notes_dir.mkdir(parents=True, exist_ok=True)
            note_file = keep_both_destination(notes_dir / f'{safe_stem}.md')
            body = str(args.get('content') or '')
            if args.get('title') and not body.startswith('#'):
                body = f"# {args['title']}\n\n{body}"
            _atomic_write_private(note_file, body.encode('utf-8'), 0o600)
            self._call_on_main(lambda: self.desktop and self.desktop.open('Editor', args=['-LumenNoRecent', 'YES', str(note_file)]))
            return {'ok': True, 'path': str(note_file)}
        if name == 'editor_edit_tab':
            tabs = (self._dbus_app_mcp_get_context('org.lumenstep.editor') or {}).get('tabs')
            if tabs is None:
                raise RuntimeError('LumenEditor is not currently open.')
            tab_id, path = str(args.get('tab_id') or ''), str(args.get('path') or '')
            tab = next((t for t in tabs if isinstance(t, dict) and t.get('tab_id') and (
                t['tab_id'] == tab_id if tab_id else t.get('path') == path if path else t.get('active'))), None)
            if tab is None:
                raise ValueError('No such tab is open in Editor. editor_get_open_tabs lists them.')
            # Any open tab may be edited: the change is a draft in a tab the person sees, and Editor leaves
            # saving it to them. Editor is told which tab was meant, so one that closed is not swapped for another.
            edit = {key: args[key] for key in ('text', 'mode') if key in args}
            res = self._dbus_app_mcp_perform('org.lumenstep.editor', 'edit_tab', dict(edit, tab_id=tab['tab_id']))
            if res is None:
                raise RuntimeError('LumenEditor is not currently open.')
            return res

        # --- Preview (PDF & Image Viewer, Page-Jump Citations) ---
        if name == 'preview_get_active_window':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.preview')
            return ctx or {
                'running': False,
                'tabs': [],
                'tab_count': 0,
                'path': '',
                'filename': '',
                'kind': '',
                'page_count': 0,
                'current_page': 0,
                'locked': False,
            }
        if name == 'preview_read_pdf_pages':
            target = self._check_safe_path(args['path'], full_access=full_access, allowed_folders=allowed_folders)
            req_start = max(1, int(args.get('start_page') or 1))
            req_end_raw = args.get('end_page')
            req_end = int(req_end_raw) if req_end_raw is not None else (req_start + 4)
            if req_end < req_start:
                req_end = req_start
            # Enforce max 15 pages per call
            req_end = min(req_end, req_start + 14)
            if args.get('ocr_fallback') is True:
                import preview_ocr

                return preview_ocr.read_pdf_pages_with_ocr_fallback(
                    target,
                    start_page=req_start,
                    end_page=req_end,
                    ocr_fallback=True,
                    language=str(args.get('language') or 'eng'),
                    home_dir=self.home_dir,
                )
            page_count, extracted = extract_pdf_pages_text(target, start_page=req_start, end_page=req_end)
            pages_out: list[dict] = []
            budget_left = 65536
            truncated = False
            for pg_num, pg_txt in extracted:
                header = f'[Page {pg_num}]'
                formatted = f'{header}\n{pg_txt}' if pg_txt else header
                if budget_left <= 0:
                    truncated = True
                    break
                bounded_txt, was_trunc = _bound_utf8_text(formatted, budget_left)
                budget_left -= len(bounded_txt.encode('utf-8'))
                if was_trunc:
                    truncated = True
                pages_out.append(
                    {
                        'page': pg_num,
                        'citation': header,
                        'text': bounded_txt,
                    }
                )
                if was_trunc:
                    break
            return {
                'ok': True,
                'path': str(target),
                'filename': target.name,
                'page_count': page_count,
                'start_page': pages_out[0]['page'] if pages_out else req_start,
                'end_page': pages_out[-1]['page'] if pages_out else min(req_end, max(1, page_count)),
                'truncated': truncated,
                'pages': pages_out,
            }
        if name == 'preview_search_pdf':
            target = self._check_safe_path(args['path'], full_access=full_access, allowed_folders=allowed_folders)
            q = str(args.get('query') or '').strip()
            if not q:
                raise ValueError('query is required for preview_search_pdf.')
            limit = max(1, min(100, int(args.get('max_results') or 20)))
            page_count, all_pages = extract_pdf_pages_text(target)
            q_low = q.casefold()
            matches: list[dict] = []
            total_hits = 0
            for pg_num, pg_txt in all_pages:
                if not pg_txt:
                    continue
                low_txt = pg_txt.casefold()
                pos = 0
                while pos < len(low_txt):
                    idx = low_txt.find(q_low, pos)
                    if idx == -1:
                        break
                    total_hits += 1
                    if len(matches) < limit:
                        matches.append(
                            {
                                'page': pg_num,
                                'citation': f'[Page {pg_num}]',
                                'snippet': _build_pdf_search_snippet(pg_txt, idx, len(q), pg_num),
                            }
                        )
                    pos = idx + max(1, len(q_low))
            return {
                'ok': True,
                'path': str(target),
                'filename': target.name,
                'page_count': page_count,
                'query': q,
                'total_matches': total_hits,
                'matches': matches,
            }
        if name == 'preview_open_page':
            raw_path = str(args.get('path') or '').strip()
            target_path: Path | None = None
            if raw_path:
                target_path = self._check_safe_path(raw_path, full_access=full_access, allowed_folders=allowed_folders)
                if not target_path.is_file():
                    raise FileNotFoundError(f'File not found: {target_path}')
            page = max(1, int(args.get('page') or 1))
            find_q = str(args.get('find') or '').strip()
            open_beside = bool(args.get('open_beside', False))

            perform_args: dict = {'page': page}
            if target_path is not None:
                perform_args['path'] = str(target_path)
            if find_q:
                perform_args['find'] = find_q

            res = self._dbus_app_mcp_perform('org.lumenstep.preview', 'open_page', perform_args)
            if res is None:
                if target_path is None:
                    raise ValueError('Provide path when LumenPreview is not already open.')
                cli_args = ['-Document', str(target_path), '-Page', str(page), '-LumenNoRecent', 'YES']
                if find_q:
                    cli_args.extend(['-Find', find_q])
                self._launch_native_app('Preview', cli_args, fallback_script='preview/start')
                res = {
                    'ok': True,
                    'path': str(target_path),
                    'filename': target_path.name,
                    'page': page,
                    'find': find_q,
                }
            if open_beside and res.get('ok'):
                res['open_beside'] = True
                res['tiled_beside'] = self._call_on_main(lambda: self._tile_app_beside_assistant('LumenPreview'))
            return res

        # --- Reader (RSS / Atom Offline Articles) ---
        if name == 'reader_get_active_window':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.reader')
            if ctx is not None:
                return ctx
            st = _load_offline_reader_articles(self.home_dir)
            return {
                'running': False,
                'scope': 'all',
                'selected_folder': '',
                'selected_feed_title': '',
                'unread_count': st['unread_count'],
                'favorite_count': st['favorite_count'],
                'total_count': len(st['articles']),
            }
        if name == 'reader_list_articles':
            res = self._dbus_app_mcp_perform('org.lumenstep.reader', 'list_articles', args)
            if res is not None:
                return res
            return list_offline_reader_articles(
                self.home_dir,
                scope=str(args.get('scope') or 'all'),
                feed=str(args.get('feed') or ''),
                query=str(args.get('query') or ''),
                max_results=int(args.get('max_results') or 25),
            )
        if name == 'reader_read_article':
            aid = str(args.get('article_id') or '').strip()
            q = str(args.get('query') or '').strip()
            if not aid and not q:
                live_ctx = self._dbus_app_mcp_get_context('org.lumenstep.reader')
                if isinstance(live_ctx, dict) and isinstance(live_ctx.get('selected_article'), dict):
                    aid = str(live_ctx['selected_article'].get('article_id') or '').strip()
            if not aid and not q:
                raise ValueError('Provide article_id or query to reader_read_article.')
            res = self._dbus_app_mcp_perform('org.lumenstep.reader', 'read_article', {'article_id': aid, 'query': q})
            if res is not None:
                if res.get('ok') is False:
                    raise FileNotFoundError(str(res.get('error') or 'Article not found in Reader.'))
                return res
            offline_art = read_offline_reader_article(self.home_dir, article_id=aid, query=q)
            if offline_art is None:
                raise FileNotFoundError(f"Article not found in LumenReader Library.plist: {aid or q}")
            return offline_art
        if name == 'reader_open_article':
            aid = str(args.get('article_id') or '').strip()
            q = str(args.get('query') or '').strip()
            if not aid and not q:
                raise ValueError('Provide article_id or query to reader_open_article.')
            res = self._dbus_app_mcp_perform('org.lumenstep.reader', 'open_article', {'article_id': aid, 'query': q})
            if res is not None:
                return res
            matched = read_offline_reader_article(self.home_dir, article_id=aid, query=q)
            selector = matched['article_id'] if (matched and matched.get('article_id')) else (aid or q)
            self._launch_native_app('Reader', ['-SelectArticle', selector], fallback_script='reader/start')
            out = {'ok': True, 'article_id': selector}
            if matched:
                out['article'] = {k: v for k, v in matched.items() if k not in ('ok', 'text')}
            elif q:
                out['title'] = q
            return out

        # --- Recorder (Voice Memos & Dual-Channel Meeting Transcripts) ---
        if name == 'recorder_get_status':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.recorder')
            if ctx is not None:
                return ctx
            return read_offline_recorder_status(self.home_dir, runtime_dir=self.runtime_dir)
        if name == 'recorder_list_recordings':
            res = self._dbus_app_mcp_perform('org.lumenstep.recorder', 'list_recordings', args)
            if res is not None:
                return res
            return list_offline_recorder_recordings(
                self.home_dir,
                query=str(args.get('query') or ''),
                source=str(args.get('source') or 'all'),
                max_results=int(args.get('max_results') or 25),
            )
        if name == 'recorder_read_transcript':
            rid = str(args.get('recording_id') or '').strip()
            q = str(args.get('query') or '').strip()
            if not rid and not q:
                live_ctx = self._dbus_app_mcp_get_context('org.lumenstep.recorder')
                if isinstance(live_ctx, dict) and isinstance(live_ctx.get('selected_recording'), dict):
                    rid = str(live_ctx['selected_recording'].get('recording_id') or '').strip()
            if not rid and not q:
                raise ValueError('Provide recording_id or query to recorder_read_transcript.')
            res = self._dbus_app_mcp_perform('org.lumenstep.recorder', 'read_transcript', {'recording_id': rid, 'query': q})
            if res is not None:
                if res.get('ok') is False:
                    raise FileNotFoundError(str(res.get('error') or 'Recording not found in Recorder.'))
                return res
            offline_tx = read_offline_recorder_transcript(self.home_dir, recording_id=rid, query=q)
            if offline_tx is None:
                raise FileNotFoundError(f'Recording not found in LumenRecorder index: {rid or q}')
            return offline_tx
        if name == 'recorder_open_recording':
            rid = str(args.get('recording_id') or '').strip()
            q = str(args.get('query') or '').strip()
            raw_seek = args.get('seek_seconds')
            has_seek = isinstance(raw_seek, (int, float)) and not isinstance(raw_seek, bool)
            seek_sec = max(0.0, float(raw_seek)) if has_seek else None
            if not rid and not q and not has_seek:
                raise ValueError('Provide recording_id, query, or seek_seconds to recorder_open_recording.')
            perf_args: dict = {}
            if rid:
                perf_args['recording_id'] = rid
            if q:
                perf_args['query'] = q
            if seek_sec is not None:
                perf_args['seek_seconds'] = seek_sec
            res = self._dbus_app_mcp_perform('org.lumenstep.recorder', 'open_recording', perf_args)
            if res is not None:
                return res
            recs = _load_offline_recorder_recordings(self.home_dir)
            matched = _resolve_offline_recorder_entry(recs, recording_id=rid, query=q) if (rid or q) else (recs[0] if recs else None)
            selector = matched['recording_id'] if matched else (rid or q)
            cli_args: list[str] = []
            if selector:
                cli_args.extend(['-SelectRecording', selector])
            if seek_sec is not None:
                cli_args.extend(['-SeekSeconds', f'{seek_sec:.2f}'])
            self._launch_native_app('Recorder', cli_args, fallback_script='recorder/start')
            out = {'ok': True}
            if selector:
                out['recording_id'] = selector
            if seek_sec is not None:
                out['position_seconds'] = round(seek_sec, 2)
            if matched:
                out['title'] = matched['title']
                out['recording'] = {k: v for k, v in matched.items() if not k.startswith('_')}
            elif q:
                out['title'] = q
            return out
        if name == 'recorder_start_recording':
            raw_src = str(args.get('source') or '').strip().lower()
            if raw_src and raw_src not in ('microphone', 'system', 'meeting'):
                raise ValueError(f'Invalid Recorder capture source: {raw_src}')
            src = _normalize_recorder_source(raw_src) if raw_src else 'meeting'
            perf_args = {'source': src} if raw_src else {}
            res = self._dbus_app_mcp_perform('org.lumenstep.recorder', 'start_recording', perf_args)
            if res is not None:
                return res
            ctx = self._ensure_recorder_running()
            if ctx is not None:
                res = self._dbus_app_mcp_perform('org.lumenstep.recorder', 'start_recording', perf_args)
                if res is not None:
                    return res
            cli_args = ['-CaptureSource', src, '-StartRecordingOnLaunch']
            launched = self._launch_native_app('Recorder', cli_args, fallback_script='recorder/start')
            return {
                'ok': bool(launched),
                'is_recording': bool(launched),
                'launched': bool(launched),
                'source': src,
                'source_label': _RECORDER_SOURCE_LABELS[src],
            }
        if name == 'recorder_stop_recording':
            res = self._dbus_app_mcp_perform('org.lumenstep.recorder', 'stop_recording', args)
            if res is not None:
                return res
            return {
                'ok': False,
                'is_recording': False,
                'error': 'Lumen Recorder has no active recording session.',
            }

        # --- Clip (Offline Transcripts, Subtitles & Trim Drafts) ---
        if name.startswith('clip_'):
            return self._dispatch_clip_tool(name, args, full_access=full_access, allowed_folders=allowed_folders)

        # --- Calendar ---
        if name == 'calendar_get_active_window':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.calendar')
            return ctx or {'running': False}
        if name == 'calendar_list_events':
            today = date.today()
            start_d = date.fromisoformat(str(args['start_date'])) if args.get('start_date') else today
            end_d = date.fromisoformat(str(args['end_date'])) if args.get('end_date') else (start_d + timedelta(days=7))
            events = self._read_calendar_range(start_d, end_d)
            return {'start_date': start_d.isoformat(), 'end_date': end_d.isoformat(), 'events': events}
        if name == 'calendar_find_free_slots':
            target_d = date.fromisoformat(str(args['date']))
            dur = max(15, min(480, int(args.get('duration_minutes') or 30)))
            w_start = max(0, min(23, int(args.get('work_start_hour', 9))))
            w_end = max(w_start + 1, min(24, int(args.get('work_end_hour', 17))))
            events = self._read_calendar_range(target_d, target_d)
            busy: list[tuple[int, int]] = []
            for ev in events:
                if ev.get('all_day'):
                    continue
                st_s = ev.get('start') or ''
                en_s = ev.get('end') or ''
                try:
                    st_dt = datetime.fromisoformat(st_s)
                    en_dt = datetime.fromisoformat(en_s) if en_s else (st_dt + timedelta(minutes=60))
                    b0 = max(0, (st_dt.hour * 60 + st_dt.minute) if st_dt.date() == target_d else 0)
                    b1 = min(1440, (en_dt.hour * 60 + en_dt.minute) if en_dt.date() == target_d else 1440)
                    if b1 > b0:
                        busy.append((b0, b1))
                except ValueError:
                    continue
            busy.sort()
            cursor = w_start * 60
            day_end = w_end * 60
            free = []
            for b0, b1 in busy:
                if b1 <= cursor:
                    continue
                if b0 > cursor and (b0 - cursor) >= dur:
                    free.append({'start': f'{cursor // 60:02d}:{cursor % 60:02d}', 'end': f'{min(b0, day_end) // 60:02d}:{min(b0, day_end) % 60:02d}'})
                cursor = max(cursor, b1)
                if cursor >= day_end:
                    break
            if day_end > cursor and (day_end - cursor) >= dur:
                free.append({'start': f'{cursor // 60:02d}:{cursor % 60:02d}', 'end': f'{day_end // 60:02d}:{day_end % 60:02d}'})
            return {'date': target_d.isoformat(), 'duration_minutes': dur, 'free_slots': free}
        if name == 'calendar_open_event':
            if args.get('date'):
                date.fromisoformat(str(args['date']))
            return self._open_record('open_calendar', args, 'event_id')
        if name == 'calendar_open_event_draft':
            q_parts = [f"date={quote(str(args['date']).strip())}", f"title={quote(str(args['title']).strip())}"]
            if args.get('time'):
                t_parts = str(args['time']).strip().split(':')
                if len(t_parts) >= 2 and t_parts[0].isdigit() and t_parts[1].isdigit():
                    minute = int(t_parts[0]) * 60 + int(t_parts[1])
                    if 0 <= minute < 1440:
                        q_parts.append(f'minute={minute}')
            if args.get('duration_minutes'):
                q_parts.append(f"duration={int(args['duration_minutes'])}")
            if args.get('location'):
                q_parts.append(f"location={quote(str(args['location']))}")
            if args.get('notes'):
                q_parts.append(f"notes={quote(str(args['notes']))}")
            if args.get('all_day'):
                q_parts.append('all_day=1')
            uri = 'lumen-calendar-draft:new?' + '&'.join(q_parts)
            self._call_on_main(lambda: self.desktop and self.desktop.open('Calendar', args=[uri]))
            return {'ok': True, 'draft_uri': uri}
        if name == 'calendar_save_event':
            saved = append_local_ics_event(
                self.home_dir,
                title=str(args['title']),
                event_date=str(args['date']),
                start_time=str(args.get('time') or ''),
                duration_minutes=int(args.get('duration_minutes') or 60),
                location=str(args.get('location') or ''),
                notes=str(args.get('notes') or ''),
                all_day=bool(args.get('all_day', False)),
                calendar_name=str(args.get('calendar') or 'Personal'),
            )
            self._dbus_app_mcp_perform('org.lumenstep.calendar', 'reload_stores', {})
            return {'ok': True, **saved}

        # --- Contacts ---
        if name == 'contacts_get_active_window':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.contacts')
            return ctx or {'running': False}
        if name == 'contacts_search':
            return {'contacts': search_contacts_stores(self.home_dir, str(args.get('query') or ''))}
        if name == 'contacts_open_contact':
            return self._open_record('open_contacts', args, 'contact_id')
        if name == 'contacts_open_draft':
            q_parts = [f"name={quote(str(args['name']).strip())}"]
            for key in ('email', 'phone', 'organization', 'job_title', 'note'):
                if args.get(key):
                    param = 'org' if key == 'organization' else ('title' if key == 'job_title' else key)
                    q_parts.append(f"{param}={quote(str(args[key]).strip())}")
            uri = 'lumen-contact-draft:new?' + '&'.join(q_parts)
            self._call_on_main(lambda: self.desktop and self.desktop.open('Contacts', args=[uri]))
            return {'ok': True, 'draft_uri': uri}
        if name == 'contacts_save_person':
            saved = save_local_contact_vcard(
                self.home_dir,
                first_name=str(args['first_name']),
                last_name=str(args.get('last_name') or ''),
                email_addr=str(args.get('email') or ''),
                phone=str(args.get('phone') or ''),
                organization=str(args.get('organization') or ''),
                job_title=str(args.get('job_title') or ''),
                note=str(args.get('note') or ''),
            )
            self._dbus_app_mcp_perform('org.lumenstep.contacts', 'reload_contacts', {})
            return {'ok': True, **saved}

        # --- Mail ---
        if name == 'mail_get_active_window':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.mail')
            return ctx or {'running': False}
        if name == 'mail_list_folders':
            return {'folders': list_mail_folders(self.home_dir)}
        if name == 'mail_search_messages':
            return {
                'messages': search_mail_stores(
                    self.home_dir,
                    query=str(args.get('query') or ''),
                    folder=str(args.get('folder') or ''),
                    max_results=max(1, min(50, int(args.get('max_results') or 20))),
                )
            }
        if name == 'mail_read_message':
            msg = read_mail_message_by_id(self.home_dir, str(args['message_id']))
            if msg is None:
                raise FileNotFoundError(f"Message not found: {args['message_id']}")
            return msg
        if name == 'mail_open_message':
            return self._open_record('open_mail', args, 'message_id')
        if name == 'mail_open_compose_draft':
            to_addr = str(args.get('to') or '').strip()
            params = []
            for k in ('cc', 'subject', 'body'):
                if args.get(k):
                    params.append(f"{k}={quote(str(args[k]))}")
            uri = f'mailto:{quote(to_addr)}' + (('?' + '&'.join(params)) if params else '')
            self._call_on_main(lambda: self.desktop and self.desktop.open('Mail', args=[uri]))
            return {'ok': True, 'draft_uri': uri}
        if name == 'mail_open_reply_draft':
            res = self._dbus_app_mcp_perform('org.lumenstep.mail', 'open_reply_draft', {'body': str(args.get('body') or '')})
            if res is None:
                raise RuntimeError('LumenMail is not open with a selected message.')
            return res
        if name == 'mail_send_message':
            if not full_access:
                raise PermissionError('Direct sending requires Full Access mode.')
            res = self._dbus_app_mcp_perform(
                'org.lumenstep.mail',
                'send_message',
                {
                    'to': str(args['to']),
                    'subject': str(args['subject']),
                    'body': str(args['body']),
                    'full_access_authorized': True,
                },
            )
            if res is None:
                raise RuntimeError('Open LumenMail with a configured sending account before sending.')
            return res

        # --- Watch (IPTV, XMLTV Guide & DVR) ---
        if name == 'watch_get_status':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.tv')
            return ctx or read_offline_watch_status(self.home_dir)
        if name == 'watch_search_channels':
            res = self._dbus_app_mcp_perform('org.lumenstep.tv', 'search_channels', args)
            if res is not None:
                return res
            return search_offline_watch_channels(
                self.home_dir,
                query=str(args.get('query') or ''),
                scope=str(args.get('scope') or 'all'),
                group=str(args.get('group') or ''),
                language=str(args.get('language') or ''),
                favorites_only=bool(args.get('favorites_only', False)),
                max_results=int(args.get('max_results') or 30),
            )
        if name == 'watch_get_schedule':
            res = self._dbus_app_mcp_perform('org.lumenstep.tv', 'get_schedule', args)
            if res is not None:
                return res
            return {
                'ok': False,
                'running': False,
                'error': 'Open Lumen Watch to query live XMLTV program guide schedules.',
            }
        if name == 'watch_list_recordings':
            res = self._dbus_app_mcp_perform('org.lumenstep.tv', 'list_recordings', {})
            if res is not None:
                return res
            return list_offline_watch_recordings(self.home_dir)
        if name == 'watch_play_channel':
            if not any(args.get(k) for k in ('channel_id', 'channel_number', 'query', 'recording_id')):
                raise ValueError('Provide channel_id, channel_number, query, or recording_id to watch_play_channel.')
            self._ensure_watch_running()
            res = self._dbus_app_mcp_perform('org.lumenstep.tv', 'play_channel', args)
            if res is None:
                raise RuntimeError('Lumen Watch is not responding on the session D-Bus.')
            wait_ms = max(0, min(5000, int(args.get('wait_ms') or 0)))
            if res.get('ok') and wait_ms > 0:
                deadline = time.monotonic() + (wait_ms / 1000.0)
                while time.monotonic() < deadline:
                    time.sleep(0.10)
                    ctx = self._dbus_app_mcp_get_context('org.lumenstep.tv')
                    if not isinstance(ctx, dict):
                        break
                    pstate = str(ctx.get('player_state') or '')
                    frames = int(ctx.get('frames_rendered') or 0)
                    if pstate in ('error', 'stopped', 'paused') or (pstate == 'playing' and frames > 0):
                        for k in (
                            'player_state',
                            'error_message',
                            'frames_rendered',
                            'video_width',
                            'video_height',
                            'audio_tracks',
                            'subtitle_tracks',
                        ):
                            if k in ctx:
                                res[k] = ctx[k]
                        break
                    if pstate != 'connecting':
                        res['player_state'] = pstate
                        res['error_message'] = str(ctx.get('error_message') or '')
                        break
            return res
        if name == 'watch_control_playback':
            act = str(args.get('action') or '').strip().lower()
            if act in ('play', 'raise', 'set_view_mode'):
                self._ensure_watch_running()
            res = self._dbus_app_mcp_perform('org.lumenstep.tv', 'control_playback', args)
            if res is None:
                raise RuntimeError('Lumen Watch is not currently open.')
            return res
        if name == 'watch_record_stream':
            act = str(args.get('action') or 'start').strip().lower()
            if act == 'start':
                self._ensure_watch_running()
            res = self._dbus_app_mcp_perform('org.lumenstep.tv', 'record_stream', args)
            if res is None:
                raise RuntimeError('Lumen Watch is not currently open.')
            return res

        # --- Focus Sessions & Listen (Audio / MPRIS2) ---
        if name == 'focus_get_status':
            return self._call_on_main(lambda: self._get_focus_controller().status())
        if name == 'focus_start':
            dur = int(args.get('duration_minutes')) if args.get('duration_minutes') is not None else 25
            if isinstance(args.get('duration_minutes'), bool):
                raise ValueError('duration_minutes must be an integer between 1 and 240.')
            title = str(args.get('title') or '')
            scene = str(args.get('scene') or '')
            quiet = bool(args['quiet']) if 'quiet' in args and args['quiet'] is not None else True
            play_music = bool(args.get('play_music', False))
            return self._call_on_main(
                lambda: self._get_focus_controller().start(
                    duration_minutes=dur,
                    title=title,
                    scene_name=scene,
                    quiet=quiet,
                    play_music=play_music,
                )
            )
        if name == 'focus_stop':
            undo_sc = bool(args.get('undo_scene', False))
            return self._call_on_main(lambda: self._get_focus_controller().stop(undo_scene=undo_sc))
        if name == 'listen_get_status':
            return self._tool_listen_get_status()
        if name == 'listen_control':
            return self._tool_listen_control(args, full_access=full_access, allowed_folders=allowed_folders)

        # --- Settings & Notifications ---
        if name == 'settings_get_status':
            return self._tool_settings_status()
        if name == 'settings_open_page':
            page = str(args.get('page') or 'actions').strip().lower()
            self._call_on_main(lambda: self.desktop and self.desktop.settings and self.desktop.settings.show(page))
            return {'ok': True, 'page': page}
        if name == 'settings_set_preference':
            key = str(args['key'])
            if key not in _SAFE_SETTINGS_KEYS:
                raise ValueError(f'Preference {key} is not modifiable via MCP.')
            val = args['value']
            self._call_on_main(lambda: self.desktop and self.desktop.settings and self.desktop.settings.apply_preference(key, val))
            return {'ok': True, 'key': key, 'value': val}
        if name == 'notifications_list':
            return self._call_on_main(self._tool_notifications_list)
        if name == 'notifications_post':
            return self._tool_notifications_post(str(args['title']), str(args.get('body') or ''))

        # --- Personal Apps ---
        if name.startswith('apps_'):
            return self._dispatch_personal_apps_tool(name, args)

        # --- Desktop Widgets ---
        if name.startswith('widgets_'):
            return self._dispatch_widgets_tool(
                name,
                args,
                full_access=full_access,
                allowed_folders=allowed_folders,
            )

        # --- Files archives & batch rename, Activity Monitor, Store ---
        if name.startswith(('files_inspect_', 'files_batch_', 'activity_', 'store_')):
            return self._dispatch_system_tool(
                name,
                args,
                full_access=full_access,
                allowed_folders=allowed_folders,
            )

        if name.startswith('notes_'):
            if self._stopped or self.is_locked():
                raise PermissionError('LumenStep session is locked.')
            result = notes_mcp.dispatch(name, args)
            if self._stopped or self.is_locked():
                raise PermissionError('LumenStep session is locked.')
            return result

        if name.startswith('vm_'):
            if self._stopped or self.is_locked():
                raise PermissionError('LumenStep session is locked.')
            return vm_mcp.dispatch(name, args)

        # --- Terminal Scrollback & Draft Command Staging ---
        if name.startswith('terminal_'):
            import terminal_mcp

            return terminal_mcp.dispatch_terminal_mcp_tool(
                name,
                args,
                dbus_get_context=self._dbus_app_mcp_get_context,
                dbus_perform=self._dbus_app_mcp_perform,
                lock_path=self.lock_path,
                home_dir=self.home_dir,
                allowed_roots=None if full_access else allowed_folders,
                full_access=full_access,
            )

        # --- Preview Offline Scanned-PDF OCR & Listen Offline Transcripts ---
        if name == 'preview_ocr_pdf_pages':
            import preview_ocr

            return preview_ocr.dispatch_preview_ocr_mcp_tool(
                name,
                args,
                home_dir=self.home_dir,
                check_path=lambda p: self._check_safe_path(
                    p, full_access=full_access, allowed_folders=allowed_folders
                ),
                get_context=self._dbus_app_mcp_get_context,
                is_locked=self.is_locked,
            )

        if name in ('listen_transcribe_media', 'listen_seek_seconds'):
            import listen_mcp

            listen_folders = None
            if allowed_folders is not None:
                xdg_data = Path(os.environ.get('XDG_DATA_HOME') or (self.home_dir / '.local' / 'share'))
                listen_folders = [
                    *allowed_folders,
                    (xdg_data / 'lumen-music' / 'Downloads').resolve(),
                    (self.home_dir / '.local' / 'share' / 'lumen-music' / 'Downloads').resolve(),
                ]
            return listen_mcp.dispatch_listen_mcp_tool(
                name,
                args,
                home_dir=self.home_dir,
                check_path=lambda p: self._check_safe_path(
                    p, full_access=full_access, allowed_folders=listen_folders
                ),
                get_context=self._dbus_app_mcp_get_context,
                perform=self._dbus_app_mcp_perform,
                launch=lambda argv: self._launch_native_app(
                    'Listen', argv, fallback_script='music/start'
                ),
                is_locked=self.is_locked,
            )

        # --- Camera Offline Photo Library, OCR & Loupe Navigation ---
        if name.startswith('camera_'):
            import camera_mcp

            return camera_mcp.dispatch_camera_mcp_tool(
                name,
                args,
                home_dir=self.home_dir,
                check_path=lambda p: self._check_safe_path(
                    p, full_access=full_access, allowed_folders=allowed_folders
                ),
                get_context=self._dbus_app_mcp_get_context,
                perform=self._dbus_app_mcp_perform,
                launch=lambda argv: self._launch_native_app(
                    'Camera', argv, fallback_script='camera/start'
                ),
                full_access=full_access,
                allowed_roots=None if full_access else allowed_folders,
                is_locked=self.is_locked,
            )

        # --- Interface Builder (.gorm) Synthesis & Live Bridge ---
        if name in ('projectcenter_compose_gorm', 'gorm_get_active_window', 'gorm_open_interface'):
            import project_studio

            return project_studio.dispatch_gorm_studio_tool(
                name,
                args,
                home_dir=self.home_dir,
                check_path=lambda p: self._check_safe_path(
                    p, full_access=full_access, allowed_folders=allowed_folders
                ),
                get_context=self._dbus_app_mcp_get_context,
                perform=self._dbus_app_mcp_perform,
                launch=lambda argv: self._launch_native_app(
                    'Interface Builder', argv, fallback_script='gorm/start'
                ),
                is_locked=self.is_locked,
            )

        # --- Dictionary & Fonts Offline Reference Bridges ---
        if name.startswith(('dictionary_', 'fonts_')):
            import reference_mcp

            return reference_mcp.dispatch_reference_mcp_tool(
                name,
                args,
                get_context=self._dbus_app_mcp_get_context,
                perform=self._dbus_app_mcp_perform,
                launch=lambda app, argv: self._launch_native_app(
                    app, argv, fallback_script=f'{app.lower()}/start'
                ),
                is_locked=self.is_locked,
            )

        # --- ProjectCenter Personal Software Studio ---
        if name.startswith('projectcenter_'):
            return self._dispatch_projectcenter_tool(
                name,
                args,
                full_access=full_access,
                allowed_folders=allowed_folders,
            )

        raise ValueError(f'Unhandled tool: {name}')

    def _dispatch_clip_tool(
        self,
        name: str,
        args: dict,
        *,
        full_access: bool,
        allowed_folders: list[Path] | None,
    ) -> dict:
        def checked(raw) -> Path:
            return self._check_safe_path(str(raw), full_access=full_access, allowed_folders=allowed_folders)

        if not str(args.get('path') or '').strip():
            raise ValueError('path is required.')
        video = checked(args['path'])
        if not video.is_file():
            raise FileNotFoundError(f'File not found: {video}')
        if video.suffix.lower() != '.mp4':
            raise ValueError('Clip opens local MP4 screen recordings.')

        def helper(action: str) -> dict:
            return run_clip_helper(action, video, stopped=lambda: self._stopped or self.is_locked())

        if name == 'clip_open_trim_draft':
            info = helper('open')
            duration = round(info['frames'] / info['fps'], 3)
            start, end = _clip_range(args, duration)
            ranged = args.get('start_seconds') is not None or args.get('end_seconds') is not None
            opened = open_clip_window(video, start if ranged else None, end if ranged else None,
                                      perform=self._dbus_app_mcp_perform)
            return {'ok': True, 'path': str(video), 'opened': opened, 'duration_seconds': duration,
                    **({'start_seconds': start, 'end_seconds': end} if ranged else {})}

        if name == 'clip_export_subtitles':
            fmt = str(args.get('format') or '').lower()
            target = checked(args['output_path']) if args.get('output_path') else checked(video.with_suffix(f'.{fmt or "vtt"}'))
            fmt = fmt or target.suffix.lower()[1:]
            if fmt not in ('vtt', 'srt') or target.suffix.lower() != f'.{fmt}':
                raise ValueError('Save subtitles as .vtt or .srt, matching format.')
            overwrite = args.get('overwrite') is True
            if target.exists() and not overwrite:
                raise FileExistsError(f'{target} already exists. Choose another output_path or set overwrite.')
            _clip_range(args, float('1e9'))  # reject a bad range before the long work

        found = helper('transcribe')
        if self._stopped or self.is_locked():
            raise PermissionError('LumenStep session is locked.')
        duration = round(found['duration_seconds'], 3)
        segments = found['segments']
        clip = _clip_module()

        if name == 'clip_export_subtitles':
            if not segments:
                raise ValueError(found['note'])
            start, end = _clip_range(args, duration)
            text = clip.format_subtitles(segments, fmt, start * 1000, end * 1000)
            cues = text.count(' --> ')
            if not cues:
                raise ValueError('No phrases between start_seconds and end_seconds.')
            clip.write_text(target, text, overwrite=overwrite)
            return {'ok': True, 'path': str(target), 'source_path': str(video), 'format': fmt, 'cues': cues,
                    'start_seconds': start, 'end_seconds': end}

        query = str(args.get('query') or '').strip()
        chapters, cut = _bound_utf8_text(clip.format_chapters(segments), 16384)
        result: dict = {'ok': True, 'path': str(video), 'duration_seconds': duration, 'audio': found['audio'],
                        'segments': [], 'chapters_markdown': chapters}
        if found.get('note'):
            result['note'] = found['note']
        if query:
            segments = _clip_matches(segments, query)
            result.update(query=query, total_matches=len(segments))
        size = len(json.dumps({**result, 'truncated': False}, ensure_ascii=False).encode('utf-8'))
        for item in segments:
            size += len(json.dumps(item, ensure_ascii=False).encode('utf-8')) + 2
            if size > 65536:
                cut = True
                break
            result['segments'].append(item)
        result['truncated'] = cut
        return result

    def _dispatch_system_tool(
        self,
        name: str,
        args: dict,
        *,
        full_access: bool,
        allowed_folders: list[Path] | None,
    ) -> dict:
        import system_mcp

        # An approval can wait for minutes. The session may have locked in the meantime.
        if self.is_locked():
            raise PermissionError('LumenStep session is locked.')

        def _check(path) -> Path:
            return self._check_safe_path(path, full_access=full_access, allowed_folders=allowed_folders)

        if name == 'files_inspect_archive':
            entry = str(args.get('entry_path') or '')
            if entry and not full_access:
                # A backup can carry the same keys that the credential shield covers on disk.
                parts = [p for p in entry.replace('\\', '/').split('/') if p not in ('', '.', '..')]
                if any(is_protected_credential_path(self.home_dir.joinpath(*parts[i:]), home=self.home_dir)
                       for i in range(len(parts))):
                    raise PermissionError('Reading credential and key files from an archive is blocked in Safe Mode.')
            return system_mcp.inspect_archive(_check(args['path']), entry_path=entry)

        if name in ('files_batch_rename_preview', 'files_batch_rename'):
            if self._rename_undo is None:
                # Preview sessions leave nothing behind, so their receipt stays in memory.
                self._rename_undo = system_mcp.RenameUndoStore(
                    system_mcp.rename_undo_path(self.home_dir) if self.personal else None
                )
            options = {k: args[k] for k in _BATCH_RENAME_PROPS if args.get(k) is not None}
            return system_mcp.batch_rename_files(
                **options,
                dry_run=True if name == 'files_batch_rename_preview' else args.get('dry_run'),
                home_dir=self.home_dir,
                check_path=_check,
                undo_store=self._rename_undo,
            )

        if name == 'activity_get_snapshot':
            limit = args.get('limit')
            snap = system_mcp.get_activity_snapshot(10 if limit is None else limit, query=args.get('query'))
            snap['activity_monitor'] = self._dbus_app_mcp_get_context('org.lumenstep.activity') or {'running': False}
            return snap

        if name == 'store_search_packages':
            limit = args.get('limit')
            return system_mcp.search_apt_packages(args.get('query'), 20 if limit is None else limit)
        if name == 'store_inspect_package':
            return system_mcp.inspect_apt_package(args.get('package'))
        if name == 'store_open_package':
            pkg = system_mcp.check_package_name(args.get('package'))
            res = self._dbus_app_mcp_perform('org.lumenstep.store', 'open_package', {'package': pkg})
            if res is None:
                self._launch_native_app('Store', ['-Package', pkg], fallback_script='store/start')
                res = {'ok': True}
            return {**res, 'package': pkg}

        raise ValueError(f'Unhandled tool: {name}')

    def _dispatch_projectcenter_tool(
        self,
        name: str,
        args: dict,
        *,
        full_access: bool,
        allowed_folders: list[Path] | None,
    ) -> dict:
        import project_studio

        eff_allowed = None if full_access else allowed_folders

        if name == 'projectcenter_list_templates':
            extra_roots: list[Path] | None = None
            if args.get('path'):
                raw_checked = project_studio.reject_symlinks_in_path(args['path'], home_dir=self.home_dir)
                safe_root = self._check_safe_path(raw_checked, full_access=full_access, allowed_folders=allowed_folders)
                extra_roots = [safe_root]
            return project_studio.list_templates_and_projects(
                home_dir=self.home_dir,
                allowed_folders=eff_allowed,
                extra_roots=extra_roots,
            )

        if name == 'projectcenter_get_active_window':
            ctx = self._dbus_app_mcp_get_context('org.lumenstep.projectcenter')
            if isinstance(ctx, dict):
                if not full_access:
                    for key in ('project_paths', 'open_files', 'dirty_files'):
                        if isinstance(ctx.get(key), list):
                            ctx[key] = [
                                p for p in ctx[key]
                                if isinstance(p, str) and not is_protected_credential_path(p, home=self.home_dir)
                            ]
                    for s_key in ('active_project_path', 'active_file', 'active_tab_path'):
                        val = ctx.get(s_key)
                        if isinstance(val, str) and val and is_protected_credential_path(val, home=self.home_dir):
                            ctx[s_key] = ''
                return ctx
            return {
                'ok': True,
                'running': False,
                'project_paths': [],
                'active_project_path': '',
                'active_project_name': '',
                'active_file': '',
                'open_files': [],
                'gorm_files': [],
                'dirty_files': [],
                'phase': 'idle',
                'building': False,
                'app_running': False,
                'status': 'Closed',
                'error_count': 0,
                'warning_count': 0,
                'issues': [],
            }

        if name == 'projectcenter_create_project':
            clean_name = project_studio.validate_project_name(args.get('project_name'))
            if args.get('directory'):
                raw_parent = project_studio.reject_symlinks_in_path(args['directory'], home_dir=self.home_dir)
            else:
                def_root = project_studio.default_project_root(home_dir=self.home_dir, allowed_folders=eff_allowed)
                raw_parent = project_studio.reject_symlinks_in_path(def_root, home_dir=self.home_dir)
            safe_parent = self._check_safe_path(raw_parent, full_access=full_access, allowed_folders=allowed_folders)
            return project_studio.create_lumenkit_project(
                clean_name,
                template=str(args.get('template') or 'form'),
                parent_dir=safe_parent,
                app_controller_h=args.get('app_controller_h'),
                app_controller_m=args.get('app_controller_m'),
                overwrite=False,
                keep_both=bool(args.get('keep_both', False)),
                home_dir=self.home_dir,
                allowed_folders=eff_allowed,
            )

        if name == 'projectcenter_build_project':
            raw_pdir = project_studio.normalize_project_dir_arg(args['path'], home_dir=self.home_dir)
            safe_pdir = self._check_safe_path(raw_pdir, full_access=full_access, allowed_folders=allowed_folders)
            return project_studio.build_lumenkit_project(
                safe_pdir,
                clean=bool(args.get('clean', False)),
                timeout=45.0,
                home_dir=self.home_dir,
            )

        if name == 'projectcenter_open_project':
            action = str(args.get('action') or 'open_ide').strip().lower()
            if action not in ('open_ide', 'run_app'):
                raise ValueError(f'Unsupported projectcenter_open_project action: {action}')
            raw_target = project_studio.reject_symlinks_in_path(args['path'], home_dir=self.home_dir)
            self._check_safe_path(raw_target, full_access=full_access, allowed_folders=allowed_folders)
            raw_pdir = project_studio.normalize_project_dir_arg(raw_target, home_dir=self.home_dir)
            safe_pdir = self._check_safe_path(raw_pdir, full_access=full_access, allowed_folders=allowed_folders)
            if not safe_pdir.is_dir():
                raise FileNotFoundError(f'Project directory not found: {safe_pdir}')

            if action == 'run_app':
                res = project_studio.launch_lumenkit_app(safe_pdir, home_dir=self.home_dir)
                if args.get('open_beside') and res.get('ok'):
                    res['open_beside'] = True
                    res['tiled_beside'] = self._call_on_main(
                        lambda: self._tile_app_beside_assistant(str(res.get('project_name') or ''))
                    )
                return res

            info = project_studio.inspect_project_dir(safe_pdir)
            opt_file_raw = str(args.get('file') or '').strip()
            resolved_file: Path | None = None
            raw_ln = args.get('line')
            line = max(0, int(raw_ln)) if isinstance(raw_ln, (int, float)) and not isinstance(raw_ln, bool) else 0
            raw_col = args.get('column')
            col = max(1, int(raw_col)) if isinstance(raw_col, (int, float)) and not isinstance(raw_col, bool) else 1
            if opt_file_raw:
                cand_file = Path(opt_file_raw)
                full_raw = cand_file if cand_file.is_absolute() else (safe_pdir / cand_file)
                checked_file = project_studio.reject_symlinks_in_path(full_raw, home_dir=self.home_dir)
                resolved_file = self._check_safe_path(checked_file, full_access=full_access, allowed_folders=allowed_folders)
                if not resolved_file.is_file():
                    raise FileNotFoundError(f'Source file not found: {resolved_file}')

            perform_args: dict = {'path': str(safe_pdir)}
            if resolved_file is not None:
                perform_args['file'] = str(resolved_file)
                if line > 0:
                    perform_args['line'] = line
                    perform_args['column'] = col

            res = self._dbus_app_mcp_perform('org.lumenstep.projectcenter', 'open_project', perform_args)
            if res is not None and resolved_file is not None and line > 0:
                line_res = self._dbus_app_mcp_perform(
                    'org.lumenstep.projectcenter',
                    'open_file_line',
                    {'path': str(resolved_file), 'line': line, 'column': col},
                )
                if isinstance(line_res, dict) and line_res.get('ok'):
                    res = line_res
            if res is None:
                launched = self._launch_native_app('ProjectCenter', [str(safe_pdir)], fallback_script='projectcenter/start')
                if (
                    launched
                    and resolved_file is not None
                    and line > 0
                    and Gio is not None
                    and os.environ.get('WAYLAND_DISPLAY')
                    and threading.current_thread() is not threading.main_thread()
                ):
                    deadline = time.monotonic() + 3.0
                    while time.monotonic() < deadline:
                        time.sleep(0.12)
                        line_res = self._dbus_app_mcp_perform(
                            'org.lumenstep.projectcenter',
                            'open_file_line',
                            {'path': str(resolved_file), 'line': line, 'column': col},
                        )
                        if isinstance(line_res, dict) and line_res.get('ok'):
                            break

            out = {
                'ok': True,
                'action': 'open_ide',
                'project_name': info['name'],
                'project_path': str(safe_pdir),
                'pcproj': info['pcproj'],
                'built': info['built'],
                'app_bundle': info['app_bundle'],
                'executable': info['executable'],
                'file': str(resolved_file) if resolved_file is not None else '',
                'line': line,
            }
            if args.get('open_beside'):
                out['open_beside'] = True
                out['tiled_beside'] = self._call_on_main(lambda: self._tile_app_beside_assistant('ProjectCenter'))
            return out

        if name == 'projectcenter_verify_app':
            raw_target = project_studio.reject_symlinks_in_path(args['path'], home_dir=self.home_dir)
            self._check_safe_path(raw_target, full_access=full_access, allowed_folders=allowed_folders)
            raw_pdir = project_studio.normalize_project_dir_arg(raw_target, home_dir=self.home_dir)
            safe_pdir = self._check_safe_path(raw_pdir, full_access=full_access, allowed_folders=allowed_folders)
            # Building stays behind projectcenter_build_project and its approval.
            try:
                return project_studio.verify_lumenkit_app(
                    raw_target,
                    out_dir=project_studio.verification_out_dir(self.runtime_dir, safe_pdir),
                    home_dir=self.home_dir,
                    cancelled=self.is_locked,
                )
            except InterruptedError as exc:
                raise PermissionError('LumenStep session is locked.') from exc

        if name == 'projectcenter_inspect_gorm':
            raw_target = project_studio.reject_symlinks_in_path(args['path'], home_dir=self.home_dir)
            self._check_safe_path(raw_target, full_access=full_access, allowed_folders=allowed_folders)
            # The inspector also reads the enclosing project's sources.
            for folder in project_studio.resolve_gorm_target(raw_target, home_dir=self.home_dir):
                self._check_safe_path(folder, full_access=full_access, allowed_folders=allowed_folders)
            return project_studio.inspect_gorm_interface(raw_target, home_dir=self.home_dir)

        raise ValueError(f'Unknown ProjectCenter tool: {name}')

    def _get_focus_controller(self):
        if self.desktop is not None and getattr(self.desktop, 'focus_session', None) is not None:
            return self.desktop.focus_session
        if getattr(self, '_headless_focus_controller', None) is None:
            from focus_session import FocusSessionController
            self._headless_focus_controller = FocusSessionController(
                self.desktop,
                runtime_dir=self.runtime_dir,
                config_home=self.pref_path.parent,
                home_dir=self.home_dir,
            )
        return self._headless_focus_controller

    def _discover_mpris_players(self) -> list[dict]:
        if self.desktop is not None:
            mk = getattr(self.desktop, 'media_keys', None)
            mpris = getattr(mk, 'mpris', None)
            if mpris is not None and callable(getattr(mpris, 'discover_players', None)):
                try:
                    return [p for p in self._call_on_main(mpris.discover_players) if p.get('can_control', True)]
                except Exception:
                    return []
        if Gio is None or GLib is None:
            return []
        try:
            from media_keys import MprisController
            client = MprisController(bus_getter=lambda: Gio.bus_get_sync(Gio.BusType.SESSION, None))
            return [p for p in client.discover_players() if p.get('can_control', True)]
        except Exception:
            return []

    @staticmethod
    def _pick_listen_mpris_player(players: list[dict]) -> dict | None:
        if not players:
            return None
        for p in players:
            bname = str(p.get('bus_name') or '')
            ident = str(p.get('identity') or '')
            if bname == 'org.mpris.MediaPlayer2.LumenListen' or ident.casefold() == 'listen':
                return p
        playing = [p for p in players if p.get('status') == 'Playing']
        return playing[0] if playing else players[0]

    def _invoke_mpris_player(self, owner: str, method: str) -> bool:
        if self.desktop is not None:
            mk = getattr(self.desktop, 'media_keys', None)
            mpris = getattr(mk, 'mpris', None)
            if mpris is not None and callable(getattr(mpris, '_call', None)) and callable(getattr(mpris, '_bus', None)):
                try:
                    def _do_call():
                        bus = mpris._bus()
                        if bus is None:
                            return False
                        mpris._call(bus, owner, '/org/mpris/MediaPlayer2', 'org.mpris.MediaPlayer2.Player', method)
                        return True
                    return bool(self._call_on_main(_do_call))
                except Exception:
                    return False
        if Gio is None:
            return False
        try:
            bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            bus.call_sync(
                owner,
                '/org/mpris/MediaPlayer2',
                'org.mpris.MediaPlayer2.Player',
                method,
                None,
                None,
                Gio.DBusCallFlags.NONE,
                800,
                None,
            )
            return True
        except Exception:
            return False

    def _tool_listen_get_status(self) -> dict:
        lib = read_offline_listen_library(self.home_dir)
        players = self._discover_mpris_players()
        chosen = self._pick_listen_mpris_player(players)
        if chosen is None:
            return {
                'ok': True,
                'running': False,
                'active_player': 'Listen',
                'playback_status': 'Stopped',
                'current_track': lib.get('saved_track'),
                'can_play': bool(lib.get('queue_count') or lib.get('playlists')),
                'can_pause': False,
                'can_next': False,
                'can_previous': False,
                'library': lib,
            }
        caps = chosen.get('capabilities') if isinstance(chosen.get('capabilities'), dict) else {}
        meta = caps.get('Metadata') if isinstance(caps.get('Metadata'), dict) else {}
        length_us = meta.get('mpris:length', 0)
        pos_us = caps.get('Position', 0)
        dur_sec = round(float(length_us) / 1e6, 1) if isinstance(length_us, (int, float)) and length_us > 0 else 0.0
        pos_sec = round(max(0.0, float(pos_us)) / 1e6, 1) if isinstance(pos_us, (int, float)) and pos_us > 0 else 0.0
        album_raw = meta.get('xesam:album')
        album = redact_listen_text(str(album_raw).strip())[:160] if isinstance(album_raw, str) else ''
        title = redact_listen_text(str(chosen.get('title') or '').strip())[:160]
        artist = redact_listen_text(str(chosen.get('artist') or '').strip())[:160]
        cur_track = (
            {
                'title': title,
                'artist': artist,
                'album': album,
                'duration_seconds': dur_sec,
                'position_seconds': pos_sec,
            }
            if (title or artist)
            else lib.get('saved_track')
        )
        return {
            'ok': True,
            'running': True,
            'active_player': redact_listen_text(str(chosen.get('identity') or 'Listen'))[:80],
            'playback_status': str(chosen.get('status') or 'Stopped'),
            'current_track': cur_track,
            'can_play': bool(caps.get('CanPlay', True)),
            'can_pause': bool(caps.get('CanPause', True)),
            'can_next': bool(caps.get('CanGoNext', False)),
            'can_previous': bool(caps.get('CanGoPrevious', False)),
            'library': lib,
        }

    def _tool_listen_control(
        self,
        args: dict,
        *,
        full_access: bool,
        allowed_folders: list[Path] | None,
    ) -> dict:
        action = str(args.get('action') or '').strip().lower()
        if action not in ('play', 'pause', 'toggle', 'next', 'previous', 'open_listen'):
            raise ValueError(f'Unsupported listen_control action: {action}')

        target_path: Path | None = None
        if args.get('path'):
            target_path = self._check_safe_path(
                args['path'],
                full_access=full_access,
                allowed_folders=allowed_folders,
            )
            if not target_path.exists():
                raise FileNotFoundError(f'Audio file or playlist not found: {target_path}')
        elif args.get('playlist'):
            want_pl = str(args['playlist']).strip().casefold()
            lib = read_offline_listen_library(self.home_dir)
            matched_pl = next(
                (
                    pl for pl in lib.get('playlists', ())
                    if str(pl.get('name') or '').casefold() == want_pl
                    or want_pl in str(pl.get('name') or '').casefold()
                ),
                None,
            )
            if matched_pl is None or not matched_pl.get('path'):
                raise FileNotFoundError(f"Playlist not found: {args['playlist']}")
            cand = Path(matched_pl['path']).resolve()
            if not cand.is_file():
                raise FileNotFoundError(f"Playlist file missing: {matched_pl['path']}")
            target_path = cand

        if action == 'open_listen':
            extra = [str(target_path)] if target_path is not None else None
            if self.desktop is not None:
                self._call_on_main(lambda: self.desktop.open('Listen', args=extra))
            return {
                'ok': True,
                'action': 'open_listen',
                'path': str(target_path) if target_path is not None else '',
            }

        if target_path is not None and action == 'play':
            if self.desktop is not None:
                self._call_on_main(lambda: self.desktop.open('Listen', args=[str(target_path)]))
            players = self._discover_mpris_players()
            chosen = self._pick_listen_mpris_player(players)
            if chosen is not None and chosen.get('status') != 'Playing':
                self._invoke_mpris_player(chosen['owner'], 'Play')
            return {'ok': True, 'action': 'play', 'path': str(target_path)}

        players = self._discover_mpris_players()
        chosen = self._pick_listen_mpris_player(players)
        if chosen is None:
            if action == 'pause':
                return {'ok': True, 'action': 'pause', 'playback_status': 'Stopped'}
            if action in ('play', 'toggle') and self.desktop is not None:
                self._call_on_main(lambda: self.desktop.open('Listen'))
                if threading.current_thread() is not threading.main_thread():
                    deadline = time.monotonic() + 1.5
                    while time.monotonic() < deadline:
                        time.sleep(0.10)
                        players = self._discover_mpris_players()
                        chosen = self._pick_listen_mpris_player(players)
                        if chosen is not None:
                            self._invoke_mpris_player(chosen['owner'], 'Play')
                            return {'ok': True, 'action': action, 'launched': True, 'playback_status': 'Playing'}
                return {'ok': True, 'action': action, 'launched': True}
            raise RuntimeError('No active media player is running. Use open_listen or play with Listen available.')

        cur_status = str(chosen.get('status') or 'Stopped')
        if action == 'play':
            if cur_status != 'Playing':
                if not self._invoke_mpris_player(chosen['owner'], 'Play'):
                    raise RuntimeError('Failed to start MPRIS2 playback.')
            next_status = 'Playing'
        elif action == 'pause':
            if cur_status == 'Playing':
                if not self._invoke_mpris_player(chosen['owner'], 'Pause'):
                    raise RuntimeError('Failed to pause MPRIS2 playback.')
            next_status = 'Paused' if cur_status == 'Playing' else cur_status
        elif action == 'toggle':
            if not self._invoke_mpris_player(chosen['owner'], 'PlayPause'):
                raise RuntimeError('Failed to toggle MPRIS2 playback.')
            next_status = 'Paused' if cur_status == 'Playing' else 'Playing'
        elif action == 'next':
            if not self._invoke_mpris_player(chosen['owner'], 'Next'):
                raise RuntimeError('Failed to skip to next track.')
            next_status = cur_status
        else:
            if not self._invoke_mpris_player(chosen['owner'], 'Previous'):
                raise RuntimeError('Failed to return to previous track.')
            next_status = cur_status

        return {
            'ok': True,
            'action': action,
            'player': redact_listen_text(str(chosen.get('identity') or 'Listen'))[:80],
            'playback_status': next_status,
        }

    def _get_widget_broker(self):
        if self.desktop is not None and getattr(self.desktop, 'widgets', None) is not None:
            return self.desktop.widgets
        if getattr(self, '_headless_widget_broker', None) is None:
            import widgets as widgets_mod
            os.environ.setdefault('LUMEN_WIDGETS_NO_SPAWN', '1')
            self._headless_widget_broker = widgets_mod.WidgetBroker(
                None,
                personal=self.personal,
                widgets_dir=self.home_dir / '.local' / 'share' / 'lumenstep' / 'widgets',
                runtime_dir=self.runtime_dir,
            )
        return self._headless_widget_broker

    def _dispatch_personal_apps_tool(self, name: str, args: dict) -> dict:
        import app_builder_backend
        import personal_apps
        if name == 'apps_list':
            return {
                'ok': True,
                'apps_dir': str(personal_apps.apps_root()),
                'apps': personal_apps.list_personal_apps(),
                'templates': [
                    {'id': t['id'], 'title': t['title'], 'description': t['description']}
                    for t in personal_apps.starter_templates()
                ],
            }
        if name == 'apps_validate':
            return personal_apps.validate_personal_app(args['manifest'], str(args['app_py']), origin='local')
        if name == 'apps_run':
            return app_builder_backend.launch_or_reload_app(str(args['name_or_path']))
        if name == 'apps_create':
            return personal_apps.create_personal_app(
                str(args['name']),
                template_id=str(args.get('template_id') or 'tracker'),
                manifest=args.get('manifest') if isinstance(args.get('manifest'), dict) else None,
                source_py=str(args['app_py']) if isinstance(args.get('app_py'), str) else None,
            )
        if name == 'apps_update':
            return app_builder_backend.handle_rpc({
                'op': 'save',
                'path': str(args['name_or_path']),
                'manifest': args['manifest'],
                'app_py': str(args['app_py']),
            })
        if name == 'apps_export':
            return personal_apps.export_lumenapp(str(args['name_or_path']), str(args['destination']))
        raise ValueError(f'Unknown personal apps tool: {name}')

    def _dispatch_widgets_tool(
        self,
        name: str,
        args: dict,
        *,
        full_access: bool,
        allowed_folders: list[Path] | None,
    ) -> dict:
        import widgets as widgets_mod
        wb = self._get_widget_broker()

        if name == 'widgets_catalog':
            snap = self._call_on_main(wb.snapshot_for_ui)
            return {
                'primitives': sorted(widgets_mod.PRIMITIVE_TYPES),
                'time_format': widgets_mod.TIME_FORMAT_HINT,
                'sources': sorted(widgets_mod._all_sources()),
                'sizes': widgets_mod.SIZE_DIMENSIONS,
                'size_labels': widgets_mod.SIZE_LABELS,
                'visibility_scopes': sorted(widgets_mod.VISIBILITY_SCOPES),
                'categories': snap.get('categories', []),
                'templates': snap.get('catalog', []),
                'placed': snap.get('widgets', []),
            }

        if name == 'widgets_validate':
            sheet_p = None
            if args.get('contact_sheet_path'):
                sheet_p = self._check_safe_path(
                    args['contact_sheet_path'],
                    full_access=full_access,
                    allowed_folders=allowed_folders,
                )
            val = widgets_mod.validate_widget_bundle(
                args.get('bundle'),
                source_code=args.get('source_py'),
                contact_sheet_path=sheet_p,
            )
            if isinstance(val, dict) and val.get('valid') is True and isinstance(args.get('bundle'), dict):
                bnd = args['bundle']
                png = _render_widget_outcome_preview(
                    bnd,
                    size_name=str(args.get('size') or bnd.get('preferred_size') or 'wide'),
                )
                if png:
                    val['preview_image'] = png
            return val

        if name == 'widgets_preview':
            prompt = str(args.get('prompt') or '').strip()
            if prompt and not isinstance(args.get('bundle'), dict):
                res = self._call_on_main(
                    lambda: wb.generate_studio_draft(prompt, refine=bool(args.get('refine')), use_connected_agent=False)
                )
                if args.get('open_studio'):
                    self._call_on_main(lambda: wb.show_studio(mode='create'))
                if isinstance(res, dict) and res.get('ok') is False and res.get('error') in (
                        widgets_mod.NO_ASSISTANT, widgets_mod.NO_ASSISTANT_CHANGE):
                    res['error'] = ('No ready-made widget matches this request. Write the widget.json (and source.py '
                                    'if it needs one) and pass it as `bundle`; widgets_catalog lists what it may use.')
                if isinstance(res, dict) and res.get('ok') is not False:
                    bnd = res.get('bundle') if isinstance(res.get('bundle'), dict) else getattr(wb, '_draft_bundle', None)
                    if isinstance(bnd, dict):
                        res.setdefault('name', str(bnd.get('name') or 'Widget'))
                        png = _render_widget_outcome_preview(
                            bnd,
                            size_name=str(args.get('size') or bnd.get('preferred_size') or 'wide'),
                        )
                        if png:
                            res['preview_image'] = png
                return res
            bnd = args.get('bundle')
            src = args.get('source_py') if isinstance(args.get('source_py'), str) else None
            val = widgets_mod.validate_widget_bundle(bnd, source_code=src)
            if not val['valid']:
                return {'ok': False, 'validation': val}
            self._call_on_main(lambda: wb.load_into_studio_draft(
                bnd, src, stamp='Desktop MCP', note='An agent drafted this widget. Review it before you add it.'))
            if args.get('open_studio'):
                self._call_on_main(lambda: wb.show_studio(mode='create'))
            out = {'ok': True, 'validation': val, 'draft': bnd, 'name': str(bnd.get('name') or 'Widget')}
            png = _render_widget_outcome_preview(
                bnd,
                size_name=str(args.get('size') or bnd.get('preferred_size') or 'wide'),
            )
            if png:
                out['preview_image'] = png
            return out

        if name == 'widgets_install':
            bnd = args['bundle']
            src = args.get('source_py') if isinstance(args.get('source_py'), str) else None
            res = self._call_on_main(
                lambda: wb.install_widget(
                    bnd,
                    source_py=src,
                    size=args.get('size'),
                    x=args.get('x'),
                    y=args.get('y'),
                )
            )
            if isinstance(res, dict) and res.get('ok') is not False and isinstance(bnd, dict):
                res.setdefault('name', str(bnd.get('name') or 'Widget'))
                png = _render_widget_outcome_preview(
                    bnd,
                    size_name=str(res.get('size') or args.get('size') or bnd.get('preferred_size') or 'wide'),
                )
                if png:
                    res['preview_image'] = png
            return res

        if name == 'widgets_update':
            wid = str(args['widget_id'])
            bnd = args['bundle']
            src = args.get('source_py') if isinstance(args.get('source_py'), str) else None
            res = self._call_on_main(
                lambda: wb.install_widget(
                    bnd,
                    source_py=src,
                    widget_id=wid,
                    size=args.get('size'),
                    settings=args.get('settings') if isinstance(args.get('settings'), dict) else None,
                )
            )
            if isinstance(res, dict) and res.get('ok') is not False and isinstance(bnd, dict):
                res.setdefault('name', str(bnd.get('name') or 'Widget'))
                png = _render_widget_outcome_preview(
                    bnd,
                    size_name=str(res.get('size') or args.get('size') or bnd.get('preferred_size') or 'wide'),
                )
                if png:
                    res['preview_image'] = png
            return res

        if name == 'widgets_remove':
            return self._call_on_main(lambda: wb.remove_widget(str(args['widget_id'])))

        raise ValueError(f'Unknown widget tool: {name}')

    def _ensure_watch_running(self, timeout: float = 4.0) -> dict | None:
        ctx = self._dbus_app_mcp_get_context('org.lumenstep.tv')
        if ctx is not None:
            return ctx
        if self.desktop is not None:
            self._call_on_main(lambda: self.desktop and self.desktop.open('Watch'))
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                time.sleep(0.12)
                ctx = self._dbus_app_mcp_get_context('org.lumenstep.tv')
                if ctx is not None:
                    return ctx
        return None

    def _ensure_recorder_running(self, timeout: float = 3.0) -> dict | None:
        ctx = self._dbus_app_mcp_get_context('org.lumenstep.recorder')
        if ctx is not None:
            return ctx
        if self.desktop is not None and Gio is not None and os.environ.get('WAYLAND_DISPLAY'):
            self._call_on_main(lambda: self.desktop and self.desktop.open('Recorder'))
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                time.sleep(0.10)
                ctx = self._dbus_app_mcp_get_context('org.lumenstep.recorder')
                if ctx is not None:
                    return ctx
        return None

    def _launch_native_app(self, app_name: str, cli_args: list[str], *, fallback_script: str) -> bool:
        if self.desktop is not None:
            self._call_on_main(lambda: self.desktop and self.desktop.open(app_name, args=cli_args))
            return True
        bin_name = f'lumen-{app_name.lower()}'
        if shutil.which(bin_name):
            subprocess.Popen(
                [bin_name, *cli_args],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        repo_script = Path(__file__).resolve().parent.parent / fallback_script
        if repo_script.is_file():
            subprocess.Popen(
                ['bash', str(repo_script), *cli_args],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        return False

    def _open_record(self, action: str, args: dict, key: str) -> dict:
        import recall
        outcome = {name: str(args.get(name) or '').strip() for name in (key, 'query', 'date', 'folder')}
        if not outcome[key] and not outcome['query']:
            raise ValueError(f'Provide {key} or query.')
        result = recall.activate_deep_link_outcome({'action': action, **outcome}, desktop=self.desktop, mcp=self)
        if not result['ok']:
            raise FileNotFoundError(result['error'])
        return result

    def _tile_app_beside_assistant(self, target_app_id: str) -> bool:
        if self.desktop is None:
            return False
        sw = getattr(self.desktop, 'switcher', None)
        if sw is None:
            return False
        needle = target_app_id.casefold()
        short_needle = needle[5:] if needle.startswith('lumen') and len(needle) > 5 else needle

        def _matches_target(w: dict) -> bool:
            aid = str(w.get('app_id') or '').casefold()
            return needle in aid or (bool(short_needle) and short_needle in aid)

        wins = self._tool_windows_list()
        asst_win = next(
            (w for w in wins if 'assistant' in w['app_id'].casefold() or 'assistant' in w['title'].casefold()),
            None,
        )
        tgt_win = next((w for w in wins if _matches_target(w)), None)
        if not os.environ.get('WAYLAND_DISPLAY'):
            if tgt_win and tgt_win.get('view_id') and hasattr(sw, 'focus_view'):
                sw.focus_view(tgt_win['view_id'])
            return bool((asst_win or tgt_win) and hasattr(sw, 'send_command') and sw.send_command('arrange_windows'))
        tiled = False
        if asst_win and asst_win.get('view_id'):
            self._tool_windows_arrange({'view_id': asst_win['view_id'], 'placement': 'left'})
            tiled = True
        if tgt_win and tgt_win.get('view_id'):
            self._tool_windows_arrange({'view_id': tgt_win['view_id'], 'placement': 'right'})
            tiled = True
        elif GLib is not None:
            attempts = {'left': 25}

            def _retry_tile_right() -> bool:
                if self.desktop is None or attempts['left'] <= 0:
                    return False
                attempts['left'] -= 1
                cur_wins = self._tool_windows_list()
                found = next((w for w in cur_wins if _matches_target(w) and w.get('view_id')), None)
                if found is None:
                    return True
                self._tool_windows_arrange({'view_id': found['view_id'], 'placement': 'right'})
                return False

            GLib.timeout_add(150, _retry_tile_right)
            tiled = True
        return tiled

    # --- Shell Helper Implementations ---

    def _read_calendar_range(self, start_d: date, end_d: date) -> list[dict]:
        if clock_calendar is None:
            return []
        local_evs = clock_calendar.read_local_events_in_range(start_d, end_d, home=self.home_dir)
        online_evs = clock_calendar.fetch_online_events_in_range(start_d, end_d, runtime_dir=self.runtime_dir, home=self.home_dir)
        uids = local_event_uids(self.home_dir) if local_evs else {}
        out = []
        for ev in [*local_evs, *online_evs]:
            st, en = ev.get('start'), ev.get('end')
            if en is None and hasattr(st, 'isoformat') and ev.get('durationMinutes'):
                en = st + timedelta(minutes=ev['durationMinutes'])
            row = {
                'title': str(ev.get('title') or ''),
                'calendar': str(ev.get('calendar') or ''),
                'all_day': bool(ev.get('all_day') or ev.get('allDay')),
                'start': st.isoformat() if hasattr(st, 'isoformat') else str(st or ''),
                'end': en.isoformat() if hasattr(en, 'isoformat') else str(en or ''),
                'location': str(ev.get('location') or ''),
            }
            uid = str(ev.get('uid') or '') or _matching_uid(uids, row, st)
            if uid:
                row['uid'] = uid
            out.append(row)
        out.sort(key=lambda e: e['start'])
        return out

    def _run_capture_cli(self, cli_args: list[str]) -> dict:
        script = Path(__file__).resolve().parent / 'capture_cli.py'
        cmd = [sys.executable, str(script), *cli_args]
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=20.0, check=False)
        raw = (proc.stdout or '').strip()
        if proc.returncode != 0:
            err = (proc.stderr or raw or 'Capture command failed.').strip()
            raise RuntimeError(err)
        try:
            parsed = json.loads(raw)
            return parsed if isinstance(parsed, (dict, list)) else {'result': parsed}
        except ValueError:
            return {'text': raw}

    def _tool_desktop_search(self, args: dict, *, full_access: bool, allowed_folders: list[Path] | None) -> dict:
        import recall
        query = str(args.get('query') or '').strip()
        if not query:
            raise ValueError('query is required for desktop_search.')
        kinds = args.get('kinds') or []
        if not isinstance(kinds, list) or any(kind not in recall.KINDS for kind in kinds):
            raise ValueError(f"kinds must be a list drawn from: {', '.join(recall.KINDS)}.")
        raw_limit = args.get('limit')
        with self._recall_lock:
            if self._recall is None:
                notices = getattr(self.desktop, 'notifications', None)
                self._recall = recall.RecallIndex(
                    home_dir=self.home_dir, runtime_dir=self.runtime_dir, personal=self.personal,
                    private=notices.private if notices is not None else None)
        results = self._recall.search(
            query,
            kinds=kinds,
            limit=max(1, min(20, int(8 if raw_limit is None else raw_limit))),
            allowed_roots=None if full_access else allowed_folders,
            safe_mode=not full_access,
            semantic=False,  # Keep related topics and filing suggestions on local surfaces.
        )
        return {'ok': True, 'query': query, 'complete': self._recall.complete, 'results': results}

    def _tool_desktop_context(self) -> dict:
        wins = self._tool_windows_list()
        focused = next((w for w in wins if w.get('focused')), None)
        scheme = 'light'
        try:
            scheme = self.desktop.settings.appearance.effective_scheme()
        except Exception:
            pass
        ws = self._tool_workspaces_list()
        return {
            'appearance': scheme,
            'focused_window': focused,
            'window_count': len(wins),
            'workspaces': ws,
            'mcp': self.snapshot(),
        }

    def _tool_windows_list(self) -> list[dict]:
        sw = getattr(self.desktop, 'switcher', None) if self.desktop is not None else None
        if sw is None:
            return []
        out = []
        for w in getattr(sw, 'live_windows', None) or ():
            if not isinstance(w, dict):
                continue
            out.append(
                {
                    'view_id': int(w.get('id') or 0),
                    'app_id': str(w.get('app_id') or ''),
                    'title': str(w.get('title') or ''),
                    'workspace': int(w.get('workspace', 0) or 0),
                    'focused': bool(w.get('focused')),
                    'minimized': bool(w.get('minimized')),
                    'maximized': bool(w.get('maximized')),
                    'output': str(w.get('output') or ''),
                }
            )
        return out

    def _tool_windows_focus(self, args: dict) -> dict:
        wins = self._tool_windows_list()
        vid = int(args.get('view_id') or 0)
        if not vid and args.get('query'):
            q = str(args['query']).casefold()
            for w in wins:
                if q in w['title'].casefold() or q in w['app_id'].casefold():
                    vid = w['view_id']
                    break
        if not vid:
            raise ValueError('No matching window found.')
        ok = bool(self.desktop and self.desktop.switcher.focus_view(vid))
        return {'ok': ok, 'view_id': vid}

    def _tool_windows_arrange(self, args: dict) -> dict:
        placement = str(args.get('placement') or 'palette').lower()
        vid = int(args.get('view_id') or 0)
        sw = getattr(self.desktop, 'switcher', None) if self.desktop is not None else None
        if sw is None:
            return {'ok': False}
        if vid:
            sw.focus_view(vid)
        if placement == 'minimize':
            target_id = vid or next((w['view_id'] for w in self._tool_windows_list() if w['focused']), 0)
            return {'ok': bool(target_id and sw.minimize_view(target_id)), 'placement': placement}
        if placement == 'palette':
            return {'ok': sw.send_command('arrange_windows'), 'placement': placement}
        key_map = {'left': 'Left', 'right': 'Right', 'maximize': 'Up', 'restore': 'Down'}
        wkey = key_map.get(placement)
        if wkey and shutil.which('wtype'):
            subprocess.Popen(
                ['wtype', '-M', 'logo', '-k', wkey, '-m', 'logo'],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return {'ok': True, 'placement': placement}
        return {'ok': sw.send_command('arrange_windows'), 'placement': placement}

    def _tool_workspaces_list(self) -> dict:
        ws = getattr(self.desktop, 'workspaces', None) if self.desktop is not None else None
        if ws is None:
            return {'active': 0, 'workspaces': []}
        return ws.snapshot_state()

    def _tool_workspaces_switch(self, args: dict) -> dict:
        ws = getattr(self.desktop, 'workspaces', None) if self.desktop is not None else None
        if ws is None:
            return {'ok': False}
        if args.get('direction') in ('next', 'prev'):
            ok = ws.switch_relative(1 if args['direction'] == 'next' else -1)
            return {'ok': ok, 'direction': args['direction']}
        idx = int(args.get('index', 0))
        ok = ws.switch(index=idx)
        return {'ok': ok, 'index': idx}

    def _tool_appearance_set(self, mode: str) -> dict:
        if self.desktop is None or getattr(self.desktop, 'settings', None) is None:
            return {'ok': False}
        mode = mode.lower()
        if mode == 'toggle':
            if hasattr(self.desktop, 'toggle_scheme'):
                self.desktop.toggle_scheme()
        else:
            idx_map = {'light': 0, 'dark': 1, 'auto': 2}
            if mode not in idx_map:
                raise ValueError(f'Unknown appearance mode: {mode}')
            self.desktop.settings.apply_preference('mode', idx_map[mode])
        cur = self.desktop.settings.appearance.effective_scheme()
        return {'ok': True, 'effective_appearance': cur}

    def _app_open_targets(self, raw, *, full_access: bool, allowed_folders: list[Path] | None) -> list[Path]:
        """What `app_open` may hand an app: files and folders, each as a whole checked path.

        The words come from a model and the tool asks nobody, so they must not mean anything
        to the app but "show this". A word that starts with a hyphen is an option, and Terminal
        runs what follows `-e`. An address makes the app fetch it, which sends words of the
        model's choosing off the computer. Both are refused in every mode. See "Open, don't
        run" in docs/hig/assistant.md.
        """
        if raw is None:
            return []
        if not isinstance(raw, (list, tuple)):
            raise ValueError('app_open takes a list of file or folder paths.')
        refusal = 'app_open opens files and folders only. Options, commands and addresses are refused.'
        if len(raw) > self._APP_OPEN_MOST:
            raise ValueError(f'app_open takes at most {self._APP_OPEN_MOST} paths.')
        targets = []
        for item in raw:
            if not isinstance(item, str) or not item.strip():
                raise ValueError(refusal)
            text = item.strip()
            if text[:7].casefold() == 'file://':
                parts = urlsplit(text)
                if parts.netloc not in ('', 'localhost') or parts.query or parts.fragment:
                    raise ValueError(refusal)
                text = unquote(parts.path)
            elif text.startswith('-') or re.match(r'[A-Za-z][A-Za-z0-9+.-]*:', text):
                raise ValueError(refusal)
            if not text:
                raise ValueError(refusal)
            # The checked path is absolute, so it can never read as an option.
            targets.append(self._check_safe_path(text, full_access=full_access, allowed_folders=allowed_folders))
        return targets

    # The apps that only show what they are handed. Calendar, Contacts and Reader take a file in,
    # Fonts installs one, Listen and Watch fetch what a playlist names, and each has a tool of its own.
    _APP_OPEN_SHOWS = ('Files', 'Editor', 'Preview')
    _APP_OPEN_MOST = 16

    def _tool_app_open(self, args: dict, targets: list[tuple[str, bool]]) -> dict:
        if self.desktop is None:
            return {'ok': False}
        want = str(args.get('app_name') or '').strip()
        if want.lower() in ('settings', 'system settings', 'preferences'):
            self.desktop.settings.show()
            return {'ok': True, 'app': 'System Settings'}
        if want.lower() in ('assistant', 'lumenassistant'):
            if getattr(self.desktop, 'assistant', None) is not None:
                self.desktop.assistant.show()
                return {'ok': True, 'app': 'Assistant'}
        import shell
        matched = None
        for prog_name in shell.PROGRAMS:
            if prog_name.casefold() == want.casefold():
                matched = prog_name
                break
        if matched is None:
            for prog_name in shell.PROGRAMS:
                if want.casefold() in prog_name.casefold():
                    matched = prog_name
                    break
        if matched is None:
            raise ValueError(f'Unknown application: {want}')
        handed = [path for path, _ in targets]
        if handed and matched not in self._APP_OPEN_SHOWS:
            raise ValueError(f'app_open can hand a file or folder to Files, Editor or Preview only, not to {matched}. '
                             'Open the app with no args, or use its own tool.')
        if matched == 'Files' and not all(folder for _, folder in targets):
            # Files steps into a disk image or an archive it is handed. Selected, a file is shown and nothing opens.
            handed = ['--select', *handed]
        self.desktop.open(matched, args=handed or None)
        return {'ok': True, 'app': matched}

    def _tool_settings_status(self) -> dict:
        def on_main():
            try:
                scheme = self.desktop.settings.appearance.effective_scheme()
            except Exception:
                scheme = 'light'
            return {'appearance': scheme, 'mcp': self.snapshot()}
        # UPower answers when it likes, so it is asked on this request's own thread.
        pwr = {}
        try:
            import power
            pwr = power.read_power_state()
        except Exception:
            pass
        return {**self._call_on_main(on_main), 'power': pwr}

    def _tool_notifications_list(self) -> dict:
        counts = {}
        notif = getattr(self.desktop, 'notifications', None) if self.desktop is not None else None
        if notif is not None and hasattr(notif, 'store'):
            try:
                counts = notif.store.counts()
            except Exception:
                pass
        acts = []
        act_ctrl = getattr(self.desktop, 'activities', None) if self.desktop is not None else None
        if act_ctrl is not None and hasattr(act_ctrl, 'items_snapshot'):
            try:
                acts = act_ctrl.items_snapshot()
            except Exception:
                pass
        return {'counts': counts, 'activities': acts}

    def _tool_notifications_post(self, title: str, body: str) -> dict:
        if Gio is not None:
            try:
                bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
                bus.call_sync(
                    'org.freedesktop.Notifications',
                    '/org/freedesktop/Notifications',
                    'org.freedesktop.Notifications',
                    'Notify',
                    GLib.Variant(
                        '(susssasa{sv}i)',
                        ('Assistant', 0, 'org.lumenstep.assistant', title[:120], body[:400], [], {}, 5000),
                    ),
                    GLib.VariantType('(u)'),
                    Gio.DBusCallFlags.NONE,
                    1500,
                    None,
                )
                return {'ok': True, 'title': title}
            except Exception:
                pass
        if shutil.which('notify-send'):
            subprocess.run(['notify-send', '-a', 'Assistant', title[:120], body[:400]],
                           check=False, timeout=3)
            return {'ok': True, 'title': title}
        return {'ok': False, 'error': 'Notification service unavailable.'}

    # --- Private Local UNIX Domain Socket (`lumen-mcp.sock`) ---

    def _start_socket(self) -> None:
        try:
            srv = self._server_sock = self._server_sock or listening(self.socket_path, 16)
            if self.desktop is not None and GLib is not None:
                srv.setblocking(False)
                self._server_watch = GLib.io_add_watch(
                    srv.fileno(),
                    GLib.PRIORITY_DEFAULT,
                    GLib.IO_IN,
                    self._on_glib_accept,
                )
            else:
                srv.settimeout(0.25)
                self._accept_thread = threading.Thread(target=self._accept_loop_headless, daemon=True)
                self._accept_thread.start()
        except OSError:
            self._server_sock = None

    def _verify_peer_uid(self, conn: socket.socket) -> bool:
        try:
            creds = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
            _pid, uid, _gid = struct.unpack('3i', creds)
            return uid == os.getuid()
        except OSError:
            return False

    def _on_glib_accept(self, *_args) -> bool:
        if self._server_sock is None or self._stopped:
            return False
        try:
            conn, _ = self._server_sock.accept()
        except OSError:
            return True
        if not self._verify_peer_uid(conn):
            conn.close()
            return True
        self._pool.submit(self._serve_client, conn)
        return True

    def _accept_loop_headless(self) -> None:
        while not self._stopped and self._server_sock is not None:
            try:
                conn, _ = self._server_sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            if not self._verify_peer_uid(conn):
                conn.close()
                continue
            self._pool.submit(self._serve_client, conn)

    def _serve_client(self, conn: socket.socket) -> None:
        try:
            conn.setblocking(True)
            conn.settimeout(10.0)  # to send the request; the answer to an approval may take longer
            buf = b''
            while b'\n' not in buf and len(buf) <= _MAX_REQUEST_BYTES:
                chunk = conn.recv(16384)
                if not chunk:
                    break
                buf += chunk
            line = buf.split(b'\n', 1)[0].strip()
            if not line:
                return
            if len(line) > _MAX_REQUEST_BYTES:
                raise ValueError('This request is too large. Send at most 1 MB at a time.')
            req = json.loads(line.decode('utf-8'))
            if not isinstance(req, dict):
                return
            op = str(req.get('op') or '')
            token = req.get('session_token')
            token_str = str(token) if isinstance(token, str) and token else None
            if op == 'list_tools':
                reply = {'ok': True, 'tools': self.list_tools_for_session(token_str)}
            elif op == 'call_tool':
                tname = str(req.get('name') or '')
                targs = req.get('arguments') if isinstance(req.get('arguments'), dict) else {}
                result = self.execute_tool(tname, targs, session_token=token_str)
                reply = {'ok': True, 'result': result}
            else:
                reply = {'ok': False, 'error': f'Unknown op: {op}'}
        except Exception as exc:
            reply = {'ok': False, 'error': str(exc) or 'MCP tool execution failed.'}
        try:
            conn.sendall((json.dumps(reply, ensure_ascii=False) + '\n').encode('utf-8'))
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def shutdown(self) -> None:
        self._stopped = True
        if getattr(self, '_headless_focus_controller', None) is not None:
            try:
                self._headless_focus_controller.shutdown()
            except Exception:
                pass
            self._headless_focus_controller = None
        if self._server_watch and GLib is not None:
            GLib.source_remove(self._server_watch)
            self._server_watch = 0
        if self._server_sock is not None:
            try:
                self._server_sock.close()
            except OSError:
                pass
            self._server_sock = None
        try:
            self.socket_path.unlink(missing_ok=True)
        except OSError:
            pass
        try:
            (self.runtime_dir / 'sharing').unlink(missing_ok=True)
        except OSError:
            pass
        self._pool.shutdown(wait=False)
        if self._recall is not None:
            self._recall.close()


# ============================================================================
# Standard MCP `stdio` JSON-RPC 2.0 Server (`/usr/bin/lumen-mcp`)
# ============================================================================

def _broker_exchange(payload: dict, *, socket_path: Path | None = None, timeout: float = 305.0) -> dict:
    spath = socket_path or (default_runtime_dir() / SOCKET_FILENAME)
    if not spath.exists():
        return {'ok': False, 'error': 'LumenStep Desktop MCP service is not running in this session.'}
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(timeout)
        sock.connect(str(spath))
        sock.sendall((json.dumps(payload, separators=(',', ':')) + '\n').encode('utf-8'))
        buf = b''
        while b'\n' not in buf:
            chunk = sock.recv(65536)
            if not chunk:
                break
            buf += chunk
    raw = buf.split(b'\n', 1)[0].strip()
    if not raw:
        return {'ok': False, 'error': 'Empty response from LumenStep MCP broker.'}
    return json.loads(raw.decode('utf-8'))


def handle_mcp_jsonrpc_message(
    msg: dict,
    *,
    session_token: str | None = None,
    socket_path: Path | None = None,
) -> dict | None:
    """Process one MCP JSON-RPC 2.0 message; returns None for notifications."""
    method = msg.get('method')
    msg_id = msg.get('id')
    is_notification = 'id' not in msg

    if is_notification or not isinstance(method, str):
        return None

    def _ok(result: dict) -> dict:
        return {'jsonrpc': '2.0', 'id': msg_id, 'result': result}

    def _err(code: int, message: str) -> dict:
        return {'jsonrpc': '2.0', 'id': msg_id, 'error': {'code': code, 'message': message}}

    if method == 'initialize':
        params = msg.get('params') if isinstance(msg.get('params'), dict) else {}
        client_proto = str(params.get('protocolVersion') or MCP_PROTOCOL_VERSION)
        supported = client_proto if client_proto in ('2024-11-05', '2025-03-26', '2025-06-18') else MCP_PROTOCOL_VERSION
        return _ok(
            {
                'protocolVersion': supported,
                'capabilities': {'tools': {'listChanged': False}},
                'serverInfo': {'name': SERVER_NAME, 'version': SERVER_VERSION},
            }
        )

    if method == 'ping':
        return _ok({})

    if method in ('resources/list',):
        return _ok({'resources': []})

    if method in ('prompts/list',):
        return _ok({'prompts': []})

    if method == 'tools/list':
        reply = _broker_exchange({'op': 'list_tools', 'session_token': session_token}, socket_path=socket_path)
        if reply.get('ok') and isinstance(reply.get('tools'), list):
            return _ok({'tools': reply['tools']})
        return _ok({'tools': public_mcp_tools(full_access=False)})

    if method == 'tools/call':
        params = msg.get('params') if isinstance(msg.get('params'), dict) else {}
        tname = str(params.get('name') or '')
        targs = params.get('arguments') if isinstance(params.get('arguments'), dict) else {}
        request = {'op': 'call_tool', 'name': tname, 'arguments': targs, 'session_token': session_token}
        if tname == 'vm_exec' or tname in vm_mcp.COPY_TOOLS:
            timeout = 340.0 if tname == 'vm_exec' else 7200.0
            try:
                reply = _broker_exchange(request, socket_path=socket_path, timeout=timeout)
            except OSError:
                reply = {'ok': False, 'error': 'Could not confirm the change. Check Virtual Machines before trying again.'}
        else:
            reply = _broker_exchange(request, socket_path=socket_path)
        if reply.get('ok'):
            res_obj = reply.get('result')
            if tname == 'notes_render_region' and isinstance(res_obj, dict) and res_obj.get('png'):
                # Keep the image out of the text context and let vision clients see it directly.
                metadata = {k: v for k, v in res_obj.items() if k != 'png'}
                return _ok({'content': [{'type': 'text', 'text': json.dumps(metadata)},
                                        {'type': 'image', 'mimeType': 'image/png', 'data': res_obj['png']}],
                            'isError': False})
            text = json.dumps(res_obj, indent=2, ensure_ascii=False) if not isinstance(res_obj, str) else res_obj
            return _ok({'content': [{'type': 'text', 'text': text}], 'isError': False})
        err_text = str(reply.get('error') or 'Tool execution failed.')
        return _ok({'content': [{'type': 'text', 'text': err_text}], 'isError': True})

    return _err(-32601, f'Method not found: {method}')


def run_stdio_server(in_stream=None, out_stream=None) -> int:
    """Serve MCP JSON-RPC 2.0 over stdin/stdout (supports NDJSON and Content-Length framing)."""
    stdin = in_stream if in_stream is not None else sys.stdin.buffer
    stdout = out_stream if out_stream is not None else sys.stdout.buffer
    session_token = (os.environ.get('LUMEN_MCP_SESSION_TOKEN') or '').strip() or None
    sock_override = (os.environ.get('LUMEN_MCP_SOCKET') or '').strip()
    socket_path = Path(sock_override) if sock_override else None

    use_content_length = False

    while True:
        first_line = stdin.readline()
        if not first_line:
            break
        stripped = first_line.strip()
        if not stripped:
            continue

        if stripped.lower().startswith(b'content-length:'):
            use_content_length = True
            length = int(stripped.split(b':', 1)[1].strip())
            while True:
                hdr = stdin.readline()
                if not hdr or hdr in (b'\r\n', b'\n'):
                    break
            body = stdin.read(length)
            if not body:
                break
            raw_bytes = body
        else:
            raw_bytes = stripped

        try:
            msg = json.loads(raw_bytes.decode('utf-8'))
        except (UnicodeDecodeError, ValueError):
            continue
        if not isinstance(msg, dict):
            continue

        resp = handle_mcp_jsonrpc_message(msg, session_token=session_token, socket_path=socket_path)
        if resp is None:
            continue
        encoded = json.dumps(resp, separators=(',', ':'), ensure_ascii=False).encode('utf-8')
        try:
            if use_content_length:
                stdout.write(f'Content-Length: {len(encoded)}\r\n\r\n'.encode('ascii') + encoded)
            else:
                stdout.write(encoded + b'\n')
            stdout.flush()
        except BrokenPipeError:
            break
    return 0


if __name__ == '__main__':
    raise SystemExit(run_stdio_server())
