# SPDX-License-Identifier: GPL-2.0-or-later
"""LumenStep Assistant Session Broker (`assistant_broker.py`).

Owns:
- Subscription CLI provider catalog, custom ACP profiles, and official CLI
  sign-in launcher (opening `LumenTerminal` with zero API keys stored).
- Multi-thread persistence (`~/.local/share/lumenstep/assistant/threads.json`,
  mode `0600`, memory-only in Preview sessions), per-thread isolated scratch
  workspaces (`~/LumenStep/Assistant/<id>`), attached project folders, and
  Safe Mode vs. Full Access (Unsupervised) mode state.
- Live Activities reporting over `$XDG_RUNTIME_DIR/lumen-activities.sock`
  (top-panel Live Update Pill, `Super+N` inline Review/Show/Stop, and Dock ring).
- Private UNIX socket (`$XDG_RUNTIME_DIR/lumen-assistant.sock`, `0600`,
  `SO_PEERCRED`) serving the native Objective-C/LumenKit `LumenAssistant.app`.
"""
from __future__ import annotations

from collections import deque
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
import base64
import hashlib
import html
from io import BytesIO
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import socket
import stat
import struct
import subprocess
import tempfile
import threading
import time
import uuid

try:
    from gi.repository import Gio, GLib
except ImportError:  # pragma: no cover
    Gio = None
    GLib = None

import assistant_approvals
import assistant_drivers
import assistant_streams
import assistant_titles
import assistant_usage
import console_library
import launch_origin
from doors import listening
from assistant_drivers import (
    BUILTIN_PROVIDERS,
    INFERENCE_PROVIDERS,
    BaseTurnHandle,
    TurnCallbacks,
    TurnRequest,
    execute_provider_turn,
    format_effort_label,
    probe_provider_status,
    read_image_info,
    read_png_dimensions,
    resolve_lumen_mcp_command,
)
from assistant_checkpoints import CheckpointActions, TurnCheckpoints, public_message
import assistant_timeline
from assistant_timeline import Call, StepActions, StepDetails
import protected_paths
from assistant_links import LinkActions
from assistant_mentions import MAX_AUDIO_FILE_BYTES, MentionCatalog, VoicePrompt
from assistant_playbooks import PlaybookCatalog, default_playbooks_dir


CONFIG_FILENAME = 'lumenstep-assistant.json'
THREADS_REL_PATH = 'lumenstep/assistant/threads.json'
SOCKET_FILENAME = 'lumen-assistant.sock'
MAX_REPLY_CHARS = 2_000_000  # about a thousand pages
MAX_UNREAD_HISTORIES = 3   # kept under another name
# The quiet line under a reply made while the person keeps desktop tools off.
TOOLS_OFF_LINE = 'Looking things up in your apps is turned off. Turn it on in System Settings → Actions & AI.'
TRIGGER_FILENAME = 'show-assistant'

FOLDER_MODES: tuple[str, ...] = ('scratch', 'home', 'custom')
FOLDER_MODE_LABELS: tuple[str, ...] = (
    'Private Folder (Recommended)',
    'Home Folder (~/)',
    'Custom Folder…',
)

MAX_EXTERNAL_MCP_SERVERS = 16
EXTERNAL_MCP_ID_RE = re.compile(r'^[a-zA-Z0-9_-]{1,32}$')
RESERVED_EXTERNAL_MCP_IDS = frozenset({'lumenstep'})

IMAGE_EXTENSIONS = frozenset({'png', 'jpg', 'jpeg', 'webp'})
TEXT_EXTENSIONS = frozenset({
    'md', 'txt', 'py', 'm', 'h', 'c', 'cpp', 'js', 'ts', 'json', 'yaml', 'yml',
    'toml', 'sh', 'csv', 'html', 'css', 'rs', 'go',
})
ATTACHMENT_EXTENSIONS = (*sorted(IMAGE_EXTENSIONS), 'pdf', *sorted(TEXT_EXTENSIONS))
MAX_ATTACHMENTS = 8
MAX_IMAGE_BYTES = 16 * 1024 * 1024
MAX_IMAGE_PIXELS = 64_000_000
# Base64 grows a file by a third. Keep each image under the 5 MB providers accept.
IMAGE_TARGET_BYTES = 3_750_000
IMAGE_EDGES = (2560, 2048, 1568, 1024)
OPEN_SAY_AFTER = 0.6    # seconds before a chip says that its app takes long
MAX_PDF_BYTES = 64 * 1024 * 1024
MAX_PDF_PAGES = 15
MAX_PDF_TEXT_BYTES = 64 * 1024
MAX_TEXT_BYTES = 128 * 1024
MAX_HISTORY_BYTES = 48 * 1024


def _local_mcp_capable() -> bool:
    """Whether the drivers can run Desktop MCP tools for the managed offline model."""
    return (Path(__file__).resolve().parent / 'local_agent.py').is_file()


def _has_control_chars(text: str) -> bool:
    return any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in text)


def slugify_external_mcp_id(raw_name: str) -> str:
    cleaned = re.sub(r'[^a-zA-Z0-9_-]+', '-', (raw_name or '').strip().lower()).strip('-_')
    return cleaned[:32]


def validate_external_mcp_entry(
    entry: dict,
    *,
    fallback_id: str = '',
    allow_derive_id: bool = False,
) -> dict:
    """Validate and normalize one external stdio MCP server definition."""
    if not isinstance(entry, dict):
        raise ValueError('MCP server entry must be a JSON object.')
    raw_id = entry.get('id')
    if raw_id is None or (isinstance(raw_id, str) and not raw_id.strip()):
        if fallback_id:
            sid = str(fallback_id).strip()
        elif allow_derive_id and isinstance(entry.get('name'), str):
            sid = slugify_external_mcp_id(entry['name'])
        else:
            raise ValueError('MCP server ID is required.')
    elif isinstance(raw_id, str):
        sid = raw_id.strip()
    else:
        raise ValueError('MCP server ID must be a string.')

    if _has_control_chars(sid) or not EXTERNAL_MCP_ID_RE.fullmatch(sid):
        raise ValueError('MCP server ID must use 1–32 letters, digits, hyphens, or underscores.')
    if sid.lower() in RESERVED_EXTERNAL_MCP_IDS:
        raise ValueError("The 'lumenstep' MCP server ID is reserved for Desktop MCP.")

    raw_cmd = entry.get('command')
    if not isinstance(raw_cmd, str):
        raise ValueError(f"MCP server '{sid}' is missing a stdio executable command.")
    if _has_control_chars(raw_cmd):
        raise ValueError(f"MCP server '{sid}' command contains unsafe control characters.")
    cmd = raw_cmd.strip()
    if not cmd or len(cmd) > 512:
        raise ValueError(f"MCP server '{sid}' command must not be empty.")

    raw_args = entry.get('args', [])
    if raw_args is None:
        args_list: list[str] = []
    elif isinstance(raw_args, str):
        if _has_control_chars(raw_args):
            raise ValueError(f"MCP server '{sid}' arguments contain unsafe control characters.")
        try:
            args_list = shlex.split(raw_args) if raw_args.strip() else []
        except ValueError as exc:
            raise ValueError(f"Invalid argument quoting for MCP server '{sid}': {exc}") from exc
    elif isinstance(raw_args, list):
        if len(raw_args) > 64:
            raise ValueError(f"MCP server '{sid}' has too many arguments (max 64).")
        args_list = []
        for item in raw_args:
            if not isinstance(item, str):
                raise ValueError(f"MCP server '{sid}' arguments must all be strings.")
            if _has_control_chars(item) or len(item) > 512:
                raise ValueError(f"MCP server '{sid}' arguments contain unsafe or oversized values.")
            args_list.append(item)
    else:
        raise ValueError(f"MCP server '{sid}' args must be a list of strings.")

    raw_name = entry.get('name')
    if raw_name is None or (isinstance(raw_name, str) and not raw_name.strip()):
        disp_name = sid
    elif isinstance(raw_name, str):
        if _has_control_chars(raw_name):
            raise ValueError(f"MCP server '{sid}' display name contains control characters.")
        disp_name = raw_name.strip()[:80]
    else:
        raise ValueError(f"MCP server '{sid}' name must be a string.")

    raw_enabled = entry.get('enabled', True)
    if not isinstance(raw_enabled, bool):
        raise ValueError(f"MCP server '{sid}' enabled flag must be a boolean.")

    return {
        'id': sid,
        'name': disp_name,
        'command': cmd,
        'args': args_list,
        'enabled': raw_enabled,
    }


def parse_external_mcp_json_entries(raw_json: str) -> tuple[list[dict], bool]:
    """Parse either `{"mcpServers": {...}}` or a single server object.

    Returns `(validated_entries, skipped_reserved_lumenstep)`.
    """
    if not isinstance(raw_json, str) or not raw_json.strip():
        raise ValueError('Clipboard does not contain MCP server JSON.')
    text_in = raw_json.strip()
    if len(text_in) > 131072:
        raise ValueError('MCP JSON snippet is too large.')
    try:
        parsed = json.loads(text_in)
    except ValueError:
        if text_in.startswith('"mcpServers"'):
            try:
                parsed = json.loads('{' + text_in.rstrip(',') + '}')
            except ValueError as exc:
                raise ValueError('Invalid MCP server JSON syntax.') from exc
        else:
            raise ValueError('Invalid MCP server JSON syntax.') from None

    if not isinstance(parsed, dict):
        raise ValueError('MCP config must be a JSON object.')

    skipped_lumenstep = False
    validated: list[dict] = []
    seen_lower: set[str] = set()

    if 'mcpServers' in parsed:
        servers_map = parsed.get('mcpServers')
        if not isinstance(servers_map, dict) or not servers_map:
            raise ValueError('mcpServers must be a non-empty JSON object.')
        for key, spec in servers_map.items():
            if not isinstance(key, str):
                raise ValueError('MCP server keys must be strings.')
            clean_key = key.strip()
            if clean_key.lower() in RESERVED_EXTERNAL_MCP_IDS:
                skipped_lumenstep = True
                continue
            if not isinstance(spec, dict):
                raise ValueError(f"MCP server '{clean_key}' definition must be an object.")
            merged = dict(spec)
            merged['id'] = clean_key
            item = validate_external_mcp_entry(merged)
            low = item['id'].lower()
            if low in seen_lower:
                raise ValueError(f"Duplicate MCP server ID '{item['id']}' in JSON.")
            seen_lower.add(low)
            validated.append(item)
    else:
        cand_id = str(parsed.get('id') or '').strip()
        cand_name = str(parsed.get('name') or '').strip()
        if cand_id.lower() in RESERVED_EXTERNAL_MCP_IDS or (not cand_id and slugify_external_mcp_id(cand_name) in RESERVED_EXTERNAL_MCP_IDS):
            skipped_lumenstep = True
        else:
            validated.append(validate_external_mcp_entry(parsed, allow_derive_id=True))

    if len(validated) > MAX_EXTERNAL_MCP_SERVERS:
        raise ValueError(f'At most {MAX_EXTERNAL_MCP_SERVERS} external MCP servers can be configured.')
    return validated, skipped_lumenstep


def _file_label(name: str, limit: int = 60) -> str:
    """A one-line file name that keeps its extension when shortened."""
    clean = ''.join(ch if ch.isprintable() else ' ' for ch in name).strip() or 'File'
    if len(clean) <= limit:
        return clean
    tail = Path(clean).suffix[:12]
    return clean[:limit - len(tail) - 1].rstrip() + '…' + tail


def _tagged(tag: str, body: str, **attrs: str) -> str:
    """Wrap untrusted text for the prompt. The text cannot close its own block."""
    body = re.sub(rf'</(?={tag})', r'<\\/', body, flags=re.IGNORECASE)
    head = ''.join(f' {key}="{html.escape(value)}"' for key, value in attrs.items())
    return f'<{tag}{head}>\n{body}\n</{tag}>'


def _plain_mentions(prompt: str, attachments: list, quote: str = '"') -> str:
    """Write each attached `@Name` as a quoted name. Agent CLIs read `@` as a file path of their own."""
    names = {str(a.get('mention_ref') or '') for a in attachments if isinstance(a, dict)} - {''}
    for name in sorted(names, key=len, reverse=True):
        prompt = re.sub(rf'(?<!\S)@{re.escape(name)}(?!\w)', lambda _m, n=name: f'{quote}{n}{quote}', prompt)
    return prompt


def _short_title(text: str, limit: int = 200) -> str:
    """One line for a title. The window shortens it again to the room it has."""
    return text if len(text) <= limit else text[:limit - 1].rstrip() + '…'


def _only_mentions(prompt: str, attachments: list) -> bool:
    """Whether the prompt is nothing but the names of its own attachments."""
    marked = _plain_mentions(prompt, attachments, '\0')
    return '\0' in marked and not re.sub(r'\0[^\0]*\0', '', marked).strip()


def _clip_utf8(text: str, limit: int) -> str:
    return text.encode('utf-8')[:limit].decode('utf-8', errors='ignore')


def read_attachable_file(path: str | Path, *, home: Path) -> tuple[str, bytes]:
    """Read one regular file the user picked. Return its extension and bytes.

    Links are refused. Credential paths are checked again on the open descriptor,
    so replacing the file after the first check gains nothing.
    """
    from lumen_mcp import is_protected_credential_path

    source = Path(path).expanduser()
    label = f'“{_file_label(source.name)}”'
    ext = source.suffix.lower().lstrip('.')
    if is_protected_credential_path(source, home=home):
        raise PermissionError(f'{label} is in a protected credential location and cannot be attached.')
    if ext in IMAGE_EXTENSIONS:
        limit, size = MAX_IMAGE_BYTES, '16 MB'
    elif ext == 'wav':
        limit, size = MAX_AUDIO_FILE_BYTES, '24 MB'
    elif ext == 'pdf':
        limit, size = MAX_PDF_BYTES, '64 MB'
    elif ext in TEXT_EXTENSIONS:
        limit, size = MAX_TEXT_BYTES, '128 KB'
    else:
        raise ValueError(f'{label} is not a supported type. Attach an image, PDF, WAV, text or code file.')
    try:
        fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except OSError as exc:
        reason = 'is a link. Attach the original file.' if source.is_symlink() else 'could not be opened.'
        raise ValueError(f'{label} {reason}') from exc
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f'{label} is not a regular file.')
        if is_protected_credential_path(os.readlink(f'/proc/self/fd/{fd}'), home=home):
            raise PermissionError(f'{label} is in a protected credential location and cannot be attached.')
        with os.fdopen(fd, 'rb', closefd=False) as handle:
            raw = handle.read(limit + 1) if info.st_size <= limit else b''
    finally:
        os.close(fd)
    if info.st_size > limit or len(raw) > limit:
        raise ValueError(f'{label} is larger than {size}.')
    if not raw:
        raise ValueError(f'{label} is empty.')
    return ext, raw


def normalize_image(raw: bytes) -> tuple[bytes, str, int, int]:
    """Return `(bytes, format, width, height)`, as PNG whenever Pillow is available.

    A PNG that already fits is kept byte for byte. Other images are re-encoded,
    which also drops camera and location metadata.
    """
    kind, width, height = read_image_info(raw)
    if not kind or width <= 0 or height <= 0:
        raise ValueError('is not a valid PNG, JPEG or WebP image.')
    if width * height > MAX_IMAGE_PIXELS:
        raise ValueError('is larger than 64 megapixels.')
    if kind == 'PNG' and len(raw) <= IMAGE_TARGET_BYTES:
        return raw, kind, width, height
    try:
        from PIL import Image, ImageOps
    except ImportError:
        return raw, kind, width, height
    try:
        with Image.open(BytesIO(raw), formats=[kind.upper()]) as opened:
            image = ImageOps.exif_transpose(opened)
            alpha = 'A' in image.getbands() or 'transparency' in image.info
            image = image.convert('RGBA' if alpha else 'RGB')
        image.info.clear()
        out = BytesIO()
        for edge in IMAGE_EDGES:
            image.thumbnail((edge, edge), Image.Resampling.LANCZOS)
            out = BytesIO()
            image.save(out, 'PNG')
            if out.tell() <= IMAGE_TARGET_BYTES:
                break
        return out.getvalue(), 'PNG', image.width, image.height
    except (OSError, SyntaxError, ValueError, Image.DecompressionBombError) as exc:
        raise ValueError('is damaged or not a supported image.') from exc


def _local_png(raw, edge):
    """Decode a single still and strip metadata before preview or local inference."""
    from PIL import Image, ImageOps
    try:
        with Image.open(BytesIO(raw), formats=['PNG', 'JPEG', 'WEBP']) as source:
            if source.width * source.height > MAX_IMAGE_PIXELS or getattr(source, 'is_animated', False):
                raise ValueError
            source.thumbnail((edge, edge), Image.Resampling.LANCZOS)
            still = ImageOps.exif_transpose(source).convert('RGBA')
            picture = Image.new('RGB', still.size, 'white')
            picture.paste(still, mask=still.getchannel('A'))
            out = BytesIO()
            picture.save(out, 'PNG')
            return out.getvalue()
    except (OSError, SyntaxError, ValueError, Image.DecompressionBombError) as exc:
        raise ValueError('Choose a valid still image up to 64 megapixels.') from exc


def _run_clipboard(args: list[str], limit: int) -> bytes:
    """Read `wl-paste` output, bounded in size and time."""
    exe = shutil.which('wl-paste') or 'wl-paste'
    proc = subprocess.Popen([exe, *args], stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    timer = threading.Timer(3.0, proc.kill)
    timer.start()
    try:
        return proc.stdout.read(limit + 1)
    finally:
        timer.cancel()
        proc.kill()
        proc.stdout.close()
        proc.wait()


def read_clipboard_image() -> bytes:
    """Return clipboard image bytes, or `b''` when the clipboard has text or no image."""
    try:
        types = _run_clipboard(['--list-types'], 65536).decode('utf-8', errors='replace').split('\n')
        if any(t.startswith('text/plain') or t in ('UTF8_STRING', 'STRING', 'TEXT') for t in types):
            return b''
        mime = next((m for m in ('image/png', 'image/jpeg', 'image/webp') if m in types), '')
        return _run_clipboard(['--no-newline', '--type', mime], MAX_IMAGE_BYTES) if mime else b''
    except OSError:
        return b''


def default_pref_path() -> Path:
    cfg = os.environ.get('XDG_CONFIG_HOME')
    base = Path(cfg) if cfg else (Path.home() / '.config')
    return base / CONFIG_FILENAME


def default_threads_path() -> Path:
    return protected_paths.assistant_history(Path.home()) / Path(THREADS_REL_PATH).name


def default_runtime_dir() -> Path:
    run = os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
    if run:
        return Path(run)
    return Path(f'/tmp/lumen-runtime-{os.getuid()}')


def starter_prompts_for_thread(
    thread: dict,
    open_app_ids: list[str] | tuple[str, ...] | set[str] = (),
    *,
    home_dir: Path | None = None,
    meeting_help: bool = False,
) -> list[str]:
    """Compute 3 deterministic, zero-token starter prompts from local thread & desktop context."""
    atts = thread.get('attachments') if isinstance(thread, dict) else None
    folders = [str(f).strip() for f in (thread.get('attached_folders') or ()) if str(f).strip()] if isinstance(thread, dict) else []

    if atts and isinstance(atts[0], dict) and atts[0].get('file_kind') == 'note':
        return ['Summarize this note', 'List the unfinished tasks', 'What questions are still open?']

    if isinstance(thread, dict) and thread.get('provider') in INFERENCE_PROVIDERS:
        if (meeting_help and thread.get('provider') == 'local'
                and any(a.get('file_kind') in ('recording', 'transcript') or a.get('kind') == 'transcript'
                        for a in atts or () if isinstance(a, dict))):
            return ['Summarize the meeting and decisions', 'List assigned tasks and stated deadlines',
                    'Which questions are still open?']
        if thread.get('local_vision') and any(a.get('kind') == 'image' for a in atts or ()):
            return ['Describe this image', 'What stands out in this picture?', 'Explain the layout']
        if atts and isinstance(atts[0], dict) and atts[0].get('kind') == 'image':
            return ['Extract and summarize text from this image', 'List key details, dates and codes',
                    'Explain what this capture says']
        if atts:
            return ['Summarize the attached text', 'List key details and action items',
                    'Explain this in plain language']
        return ['Help me draft a message', 'Explain a topic step by step', 'Make a checklist for a project']

    if isinstance(atts, list) and atts:
        first = atts[0] if isinstance(atts[0], dict) else {}
        kind = str(first.get('kind') or '').strip().lower()
        if kind == 'terminal_error':
            return [
                'Explain the root cause and suggest a safe fix',
                'Find where this error originates in the attached folder' if folders else 'Show step-by-step troubleshooting commands',
                'Draft a concise bug note in Editor',
            ]
        if kind == 'file' and first.get('file_kind') == 'pdf':
            return [
                'Summarize this document with page references',
                'List the key dates, figures and action items',
                'Draft a one-page brief in a new Editor note',
            ]
        if kind == 'file' and first.get('file_kind') == 'recording':
            return [
                'Summarize key takeaways and action items with [MM:SS] timestamps',
                'Draft a structured meeting note in Editor',
                'List the open questions and who raised them',
            ]
        if kind == 'file' and first.get('file_kind') == 'event':
            return [
                'Help me prepare for this event',
                'Draft an agenda in a new Editor note',
                'Draft a short message to the people attending',
            ]
        if kind == 'file' and first.get('file_kind') == 'window':
            return [
                'Summarize what this window shows',
                'Explain any errors or problems here',
                'Draft next steps in a new Editor note',
            ]
        if kind == 'file':
            return [
                'Explain what this file does or says',
                'Review this file and point out problems',
                'Draft a short summary in a new Editor note',
            ]
        if kind == 'image' and not str(first.get('title') or '').startswith('Screen Inspect'):
            return [
                'Describe what is shown in this image',
                'Turn this chart or diagram into a Markdown table',
                'Extract the text from this image into a new Editor note',
            ]
        if kind == 'image':
            if str(first.get('text') or '').strip():
                return [
                    'Summarize this screen capture and extract key details',
                    'Turn any table or chart in this capture into Markdown',
                    'Explain any errors, UI controls, or code in this image',
                ]
            return [
                'Describe what is shown in this screen capture',
                'Turn this chart or diagram into a Markdown table',
                'Explain the UI, equation, or visual details in this image',
            ]
        if kind == 'ocr':
            return [
                'Summarize this screen capture',
                'Extract the text and key details into a new Editor note',
                'Explain any errors, commands, or links in this capture',
            ]
        if kind == 'transcript':
            return [
                'Summarize key takeaways and action items with [MM:SS] timestamps',
                'Draft a structured meeting note in Editor',
                'Draft a follow-up Mail summary from these action items',
            ]
        return [
            'Summarize and explain this selection',
            'Rewrite this selection clearly in a new Editor draft',
            'Draft a follow-up Mail reply from this selection',
        ]

    if folders:
        base_home = (home_dir or Path.home()).resolve()
        try:
            first_path = Path(folders[0]).expanduser().resolve()
        except OSError:
            first_path = Path(folders[0])
        if first_path == base_home:
            return [
                'Organize recent files in ~/Downloads and ~/Documents',
                'Summarize my open Editor notes',
                "Check today's Calendar and unread Mail",
            ]
        folder_name = first_path.name or str(first_path)
        return [
            f'Summarize the architecture of {folder_name}',
            f'Find recent changes and open TODOs in {folder_name}',
            f'Run or inspect tests in {folder_name} and explain any failures',
        ]

    apps = {str(a).lower() for a in (open_app_ids or ()) if a}
    has_editor = any('editor' in a for a in apps)
    has_files = any('files' in a for a in apps)
    has_watch = any('watch' in a or 'lumenstep.tv' in a or 'lumentv' in a for a in apps)

    if has_watch and not has_editor:
        first_prompt = 'Check what is playing in Watch and show upcoming programs'
    elif has_files and not has_editor:
        first_prompt = 'Inspect the active Files folder and summarize its contents'
    else:
        first_prompt = 'Summarize my open Editor notes'

    second_prompt = (
        'Check what is playing in Watch and show upcoming programs'
        if (has_watch and first_prompt != 'Check what is playing in Watch and show upcoming programs')
        else "Check today's Calendar and unread Mail"
    )

    third_prompt = (
        'Inspect the active Files folder and summarize its contents'
        if (has_files and first_prompt != 'Inspect the active Files folder and summarize its contents')
        else 'Inspect open windows and tile Editor beside Assistant'
    )
    return [first_prompt, second_prompt, third_prompt]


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


@dataclass
class AssistantConfig:
    default_provider: str = 'claude'
    default_folder_mode: str = 'scratch'  # 'scratch' | 'home' | 'custom'
    custom_default_folder: str = ''
    full_access_default: bool = False
    auto_remove_worktrees: bool = True
    custom_agents: list[dict] = field(default_factory=list)
    external_mcp_servers: list[dict] = field(default_factory=list)

    @classmethod
    def load(cls, path: Path | None = None, *, personal: bool = True) -> 'AssistantConfig':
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
        if isinstance(data.get('defaultProvider'), str) and data['defaultProvider'].strip():
            cfg.default_provider = data['defaultProvider'].strip()
        if data.get('defaultFolderMode') in FOLDER_MODES:
            cfg.default_folder_mode = data['defaultFolderMode']
        if isinstance(data.get('customDefaultFolder'), str):
            cfg.custom_default_folder = data['customDefaultFolder'].strip()
        if isinstance(data.get('fullAccessDefault'), bool):
            cfg.full_access_default = data['fullAccessDefault']
        if 'autoRemoveWorktrees' in data:
            cfg.auto_remove_worktrees = data['autoRemoveWorktrees'] is True
        raw_custom = data.get('customAgents')
        if isinstance(raw_custom, list):
            cleaned = []
            for entry in raw_custom:
                if not isinstance(entry, dict):
                    continue
                cid = str(entry.get('id') or '').strip()
                cname = str(entry.get('name') or '').strip()
                ccmd = str(entry.get('command') or '').strip()
                if cid and cname and ccmd:
                    cleaned.append(
                        {
                            'id': cid if cid.startswith('custom:') else f'custom:{cid}',
                            'name': cname[:60],
                            'command': ccmd[:240],
                            'args': str(entry.get('args') or '').strip()[:240],
                            'protocol': 'acp',
                        }
                    )
            cfg.custom_agents = cleaned
        raw_ext_mcp = data.get('externalMcpServers')
        if not isinstance(raw_ext_mcp, list):
            raw_ext_mcp = data.get('external_mcp_servers')
        if isinstance(raw_ext_mcp, list):
            cleaned_mcp: list[dict] = []
            seen_ids: set[str] = set()
            for entry in raw_ext_mcp:
                if len(cleaned_mcp) >= MAX_EXTERNAL_MCP_SERVERS:
                    break
                try:
                    valid = validate_external_mcp_entry(entry)
                except ValueError:
                    continue
                low_id = valid['id'].lower()
                if low_id in seen_ids:
                    continue
                seen_ids.add(low_id)
                cleaned_mcp.append(valid)
            cfg.external_mcp_servers = cleaned_mcp
        return cfg

    def save(self, path: Path | None = None, *, personal: bool = True) -> bool:
        if not personal:
            return True
        target = path or default_pref_path()
        payload = json.dumps(
            {
                'defaultProvider': self.default_provider,
                'defaultFolderMode': self.default_folder_mode,
                'customDefaultFolder': self.custom_default_folder,
                'fullAccessDefault': bool(self.full_access_default),
                'autoRemoveWorktrees': self.auto_remove_worktrees,
                'customAgents': self.custom_agents,
                'externalMcpServers': self.external_mcp_servers,
            },
            indent=2,
        ).encode('utf-8') + b'\n'
        try:
            _atomic_write_private(target, payload, 0o600)
            return True
        except OSError:
            return False


class _AssistantActivitiesBridge:
    """Publishes running and approval-paused Assistant turns to `lumen-activities.sock`."""

    def __init__(self, runtime_dir: Path, *, on_show_thread=None, on_stop_thread=None):
        self.runtime_dir = runtime_dir
        self.on_show_thread = on_show_thread
        self.on_stop_thread = on_stop_thread
        self._sock: socket.socket | None = None
        self._watch_id = 0
        self._rx_buf = b''
        self._lock = threading.Lock()

    def _socket_path(self) -> Path:
        override = (os.environ.get('LUMEN_ACTIVITIES_SOCKET') or '').strip()
        if override:
            return Path(override)
        return self.runtime_dir / 'lumen-activities.sock'

    def _ensure_connected_locked(self) -> bool:
        if self._sock is not None:
            return True
        spath = self._socket_path()
        if not spath.exists():
            return False
        try:
            st = os.stat(spath)
            if not stat.S_ISSOCK(st.st_mode):
                return False
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.settimeout(0.4)
            sock.connect(str(spath))
            sock.setblocking(False)
            self._sock = sock
            if GLib is not None:
                self._watch_id = GLib.io_add_watch(
                    sock.fileno(),
                    GLib.PRIORITY_DEFAULT,
                    GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                    self._on_readable,
                )
            return True
        except OSError:
            self._close_locked()
            return False

    def _on_readable(self, _fd, cond) -> bool:
        with self._lock:
            sock = self._sock
        if sock is None:
            self._watch_id = 0
            return False
        if cond & GLib.IO_IN:
            try:
                chunk = sock.recv(4096)
            except BlockingIOError:
                return True
            except OSError:
                chunk = b''
            if not chunk:
                self.close()
                return False
            self._rx_buf += chunk
            while b'\n' in self._rx_buf:
                raw, self._rx_buf = self._rx_buf.split(b'\n', 1)
                try:
                    msg = json.loads(raw.decode('utf-8'))
                except (UnicodeDecodeError, ValueError):
                    continue
                if not isinstance(msg, dict):
                    continue
                act_id = str(msg.get('id') or '')
                if not act_id.startswith('assistant-'):
                    continue
                tid = act_id[len('assistant-'):]
                cmd = msg.get('cmd')
                if cmd == 'show' and callable(self.on_show_thread):
                    self.on_show_thread(tid)
                elif cmd == 'stop' and callable(self.on_stop_thread):
                    self.on_stop_thread(tid)
        if cond & (GLib.IO_HUP | GLib.IO_ERR):
            self.close()
            return False
        return True

    def upsert(self, thread_id: str, title: str, status: str) -> None:
        payload = {
            'op': 'upsert',
            'id': f'assistant-{thread_id}',
            'app_id': 'org.lumenstep.assistant.desktop',
            'app_name': 'Assistant',
            'kind': 'job',
            'title': _short_title(title, 60),
            'status': status[:120],
            'completed': 0,
            'total': 0,
            'can_stop': True,
        }
        self._send(payload)

    def remove(self, thread_id: str) -> None:
        self._send({'op': 'remove', 'id': f'assistant-{thread_id}'})

    def _send(self, payload: dict) -> None:
        raw = (json.dumps(payload, separators=(',', ':')) + '\n').encode('utf-8')
        with self._lock:
            if not self._ensure_connected_locked() or self._sock is None:
                return
            try:
                self._sock.sendall(raw)
            except OSError:
                self._close_locked()

    def _close_locked(self) -> None:
        if self._watch_id and GLib is not None:
            GLib.source_remove(self._watch_id)
        self._watch_id = 0
        if self._sock is not None:
            try:
                self._sock.close()
            except OSError:
                pass
        self._sock = None
        self._rx_buf = b''

    def close(self) -> None:
        with self._lock:
            self._close_locked()



class _WindowFeed:
    """Sends one connected window what it should show, on a thread of its own.

    A window that has stopped reading holds up only itself: the shell's main thread and the
    agents' threads leave a note here and go on. A window that is behind gets the newest state,
    not each one it missed.
    """

    PAUSE = 0.05  # a reply that streams is drawn about this often
    MOST_REPLIES = 256

    def __init__(self, broker, conn: socket.socket):
        self.broker = broker
        self.conn = conn
        self.keeps_messages = False  # the window said it can go on showing messages it already has
        self._sent: dict[str, bytes] = {}
        self._replies: deque[bytes] = deque()
        self._due = True
        self._raise = False
        self._closed = False
        self._wake = threading.Condition()
        threading.Thread(target=self._run, name='assistant-window', daemon=True).start()

    def show(self, *, raise_window: bool = False) -> None:
        with self._wake:
            self._due = True
            self._raise |= raise_window
            self._wake.notify()

    def reply(self, payload: dict) -> None:
        raw = _wire(payload)
        with self._wake:
            self._replies.append(raw)
            behind = len(self._replies) > self.MOST_REPLIES
            self._wake.notify()
        if behind:
            self.close()

    def close(self) -> None:
        with self._wake:
            self._closed = True
            self._wake.notify()
        try:
            self.conn.shutdown(socket.SHUT_RDWR)  # also ends a send that is stuck
        except OSError:
            pass

    def _state(self, raise_window: bool) -> bytes | None:
        state = self.broker.ui_state_payload(raise_window=raise_window)
        sent = {}
        for thread in state['threads']:
            digest = hashlib.sha256(_wire(thread['messages'])).digest()
            if self.keeps_messages and self._sent.get(thread['id']) == digest:
                thread.pop('messages')
                thread['messages_kept'] = True
            sent[thread['id']] = digest
        raw = _wire(state)
        # This snapshot may have been built before Restore Privacy.
        if state['hide_conversations'] != self.broker._presentation_hidden:
            return None
        self._sent = sent
        return raw

    def _run(self) -> None:
        pause = 0.0
        try:
            while True:
                with self._wake:
                    self._wake.wait_for(lambda: self._closed or self._replies or self._due)
                    if self._closed:
                        return
                    replies, self._replies = self._replies, deque()
                    due, raising = self._due, self._raise
                    self._due = self._raise = False
                for raw in replies:
                    self.conn.sendall(raw)
                if due:
                    started = time.monotonic()
                    try:
                        raw = self._state(raising)
                    except (RuntimeError, ValueError):  # a reply grew while it was written out
                        raw = None
                    if raw is None:
                        time.sleep(0.02)
                        self.show(raise_window=raising)
                        continue
                    self.conn.sendall(raw)
                    # Long conversations take longer to write out. Leave most of the time free.
                    pause = max(self.PAUSE, 3 * (time.monotonic() - started))
                    with self._wake:
                        self._wake.wait_for(lambda: self._closed or self._replies, timeout=min(pause, 1.0))
        except OSError:
            self.close()


def _wire(payload) -> bytes:
    return (json.dumps(payload, separators=(',', ':'), ensure_ascii=False) + '\n').encode('utf-8', 'replace')


class AssistantBroker(CheckpointActions, LinkActions, StepActions):
    """Desktop service managing `LumenAssistant.app`, agent turns, and Settings state."""

    def __init__(
        self,
        desktop=None,
        *,
        root: Path | None = None,
        out_dir: Path | None = None,
        runtime_dir: Path | None = None,
        pref_path: Path | None = None,
        threads_path: Path | None = None,
        home_dir: Path | None = None,
        theme: str = '',
        personal: bool = False,
        on_change=None,
        server: socket.socket | None = None,
    ):
        self.desktop = desktop
        self.root = Path(root) if root is not None else (Path('/usr/lib/lumenstep') if os.getenv('LUMEN_INSTALLED') else Path('/'))
        self.runtime_dir = Path(runtime_dir) if runtime_dir is not None else default_runtime_dir()
        self.out_dir = Path(out_dir) if out_dir is not None else Path(os.getenv('LUMEN_OUT', str(self.runtime_dir)))
        self.pref_path = Path(pref_path) if pref_path is not None else default_pref_path()
        self.threads_path = Path(threads_path) if threads_path is not None else default_threads_path()
        self.home_dir = Path(home_dir) if home_dir is not None else Path.home()
        self.theme = theme
        self.personal = bool(personal)
        self.on_change = on_change

        self.config = AssistantConfig.load(self.pref_path, personal=self.personal)
        self.playbooks = PlaybookCatalog(default_playbooks_dir(self.home_dir), personal=self.personal)
        self.socket_path = self.runtime_dir / SOCKET_FILENAME
        self.trigger_path = self.out_dir / TRIGGER_FILENAME
        self.lock_path = self.runtime_dir / 'locked'

        self._lock = threading.RLock()
        self._asked = threading.Condition(self._lock)  # an approval or a question was settled
        self.threads: list[dict] = []
        self.active_thread_id: str = ''
        self._turn_handles: dict[str, BaseTurnHandle] = {}
        self._opening = 0       # the newest chip that was opened
        self._approval_waiters: dict[str, tuple[threading.Event, dict]] = {}
        self._question_waiters: dict[str, tuple[threading.Event, dict]] = {}
        self._mcp_tokens: dict[str, str] = {}
        self._clients: dict[socket.socket, _WindowFeed] = {}
        self._presentation_hidden = False
        self._resume_deferred = False
        self._git_slots = threading.BoundedSemaphore(2)
        self.mentions = MentionCatalog(
            home_dir=self.home_dir, runtime_dir=self.runtime_dir, personal=self.personal, desktop=desktop)
        self.voice = VoicePrompt(
            self.runtime_dir, personal=self.personal, desktop=desktop, on_main=self._run_on_desktop_main,
            on_change=self._broadcast_state, on_text=self._append_voice_text, on_error=self._show_status)
        self._pool = ThreadPoolExecutor(max_workers=6)
        self._provider_cache: list[dict] | None = None
        self._last_note = ''
        self._last_error = ''
        self._ui_proc: subprocess.Popen | None = None
        self._server_sock = server   # already listening when the shell held it for us
        self._server_watch = 0
        self._trigger_monitor = None
        self._auth_monitors: list = []
        self._watched_auth_dirs: set[Path] = set()
        self._auth_refresh_timer = 0
        self._poll_timer = 0
        self._stopped = False
        self.usage = assistant_usage.Usage(
            protected_paths.assistant_usage(self.home_dir, self.runtime_dir, personal=self.personal),
            agents=self._usage_agents, home=self.home_dir, runtime_dir=self.runtime_dir,
            on_battery=self._on_battery, changed=self._emit_change)

        self.activities = _AssistantActivitiesBridge(
            self.runtime_dir,
            on_show_thread=lambda tid: self.show(thread_id=tid),
            on_stop_thread=self.stop_turn,
        )

        self.titles = assistant_titles.Writer(self)
        self.step_details = StepDetails(home_dir=self.home_dir, runtime_dir=self.runtime_dir, personal=self.personal)
        self._history_unread = False   # there is a history, and nothing may take its place
        self._history_notice = ''
        loaded = self._load_threads()
        self.checkpoints = TurnCheckpoints(
            home_dir=self.home_dir, runtime_dir=self.runtime_dir, personal=self.personal,
            exclude=(self.home_dir / 'LumenStep/Assistant', self.threads_path, self.pref_path))
        if loaded:
            self.checkpoints.retain_threads(t['id'] for t in self.threads)
            self.step_details.sweep(self.threads)
        if not self.active_thread_id:
            first = self._create_thread_locked()
            first['status'] = self._history_notice or first['status']
        self._ensure_thread_models_locked()
        self._start_socket()
        if GLib is not None:
            self._start_trigger_watcher()
            self._start_auth_watchers()
            self._schedule_timer = GLib.timeout_add_seconds(30, self._tick)

    def _tick(self) -> bool:
        self.usage.tick()
        return assistant_streams.tick(self)

    # --- Usage and limits ---

    def _usage_agents(self) -> list[dict]:
        """The signed-in online agents, for assistant_usage. It starts no program: a list not made yet is empty."""
        if not self.personal and not assistant_drivers.test_mode_enabled():
            return []   # a preview has nobody's accounts
        with self._lock:
            rows, active = self._provider_cache or (), self._find_thread_locked(self.active_thread_id)
            chosen = (active or {}).get('provider') or self.config.default_provider
            return [dict(id=p['id'], name=p['name'], binary=p.get('binaryPath') or '', chosen=p['id'] == chosen)
                    for p in rows if p.get('authState') == 'signed_in' and p.get('protocol') != 'inference'
                    and p['id'] not in INFERENCE_PROVIDERS]

    def _on_battery(self) -> bool:
        manager = getattr(getattr(self.desktop, 'settings', None), 'power_manager', None)
        return getattr(manager, 'source', None) == 'battery'

    def show_usage(self, shown: bool) -> None:
        """The Usage tab of System Settings is showing, or no longer is."""
        self.usage.watch('settings', shown)
        if shown:
            self.usage.opened()

    # --- Provider Catalog & Auth Probing ---

    def all_provider_specs(self) -> list[dict]:
        return [*BUILTIN_PROVIDERS, *self.config.custom_agents]

    def _inference_rows(self) -> list[dict]:
        if not self.personal:
            return []
        import local_models
        rows = list(local_models.providers())
        # Keep the destination visible even if a model was removed between turns.
        with self._lock:
            pinned = {'local', self.config.default_provider, *(t.get('provider') for t in self.threads)}
        available = {p['id'] for p in rows}
        for pid, name in INFERENCE_PROVIDERS.items():
            if pid in pinned and pid not in available:
                rows.append(dict(id=pid, name=name, protocol='inference', installed=False,
                                 authState='unavailable', statusLabel='Unavailable', models=[],
                                 summarySubtitle='Check System Settings → Actions & AI.'))
        return rows

    def refresh_inference(self) -> None:
        rows = self._inference_rows()
        with self._lock:
            updated = [p for p in self.providers_snapshot() if p['id'] not in INFERENCE_PROVIDERS] + rows
            if self._provider_cache == updated:
                return
            self._provider_cache = updated
            self._ensure_thread_models_locked()
        self._emit_change()

    def refresh_providers(self) -> list[dict]:
        rows = [probe_provider_status(spec, home=self.home_dir) for spec in self.all_provider_specs()]
        rows.extend(self._inference_rows())
        with self._lock:
            self._provider_cache = rows
            self._ensure_thread_models_locked()
        for row in rows:
            if row.get('authState') == 'needs_login':
                self.usage.forget(row['id'])   # signed out, here or in a terminal
        if GLib is not None and not self._stopped:
            GLib.idle_add(lambda: (self._start_auth_watchers(), False)[1])
        return rows

    def providers_snapshot(self) -> list[dict]:
        with self._lock:
            if self._provider_cache is not None:
                return list(self._provider_cache)
        return self.refresh_providers()

    def _provider_status_locked(self, provider_id: str) -> dict:
        for p in self.providers_snapshot():
            if p['id'] == provider_id:
                return p
        return {}

    def _resolve_model_and_effort_locked(
        self,
        provider_id: str,
        requested_model: str = '',
        requested_effort: str = '',
    ) -> tuple[str, str, str]:
        p = self._provider_status_locked(provider_id)
        models = p.get('models') or []
        if provider_id in INFERENCE_PROVIDERS and requested_model and not any(
                m['id'] == requested_model for m in models):
            return requested_model, requested_model + ' (unavailable)', ''
        if not models:
            return '', '', ''
        model_obj = next((m for m in models if m['id'] == requested_model), None)
        if model_obj is None:
            def_mid = str(p.get('defaultModel') or models[0]['id'])
            model_obj = next((m for m in models if m['id'] == def_mid), models[0])
        mid = str(model_obj['id'])
        mlabel = str(model_obj.get('label') or mid)
        efforts = model_obj.get('efforts') or []
        if not efforts:
            eff = ''
        elif requested_effort and requested_effort in efforts:
            eff = requested_effort
        else:
            def_eff = str(model_obj.get('defaultEffort') or p.get('defaultEffort') or '')
            eff = def_eff if def_eff in efforts else efforts[0]
        return mid, mlabel, eff

    def _ensure_thread_models_locked(self) -> None:
        for t in self.threads:
            mid, mlabel, eff = self._resolve_model_and_effort_locked(
                str(t.get('provider') or 'claude'),
                str(t.get('model') or ''),
                str(t.get('effort') or ''),
            )
            t['model'] = mid
            t['model_label'] = mlabel
            t['effort'] = eff

    def _provider_spec(self, provider_id: str) -> dict:
        if provider_id in INFERENCE_PROVIDERS:
            return dict(id=provider_id, name=INFERENCE_PROVIDERS[provider_id], protocol='inference')
        specs = self.all_provider_specs()
        for s in specs:
            if s['id'] == provider_id:
                return s
        return dict(BUILTIN_PROVIDERS[0])

    # --- External MCP Hub & Settings Snapshot ---

    def external_mcp_snapshot(self) -> list[dict]:
        """Return configured external MCP servers with binary resolution status."""
        rows: list[dict] = []
        with self._lock:
            entries = [dict(e, args=list(e.get('args') or ())) for e in self.config.external_mcp_servers]
        for entry in entries:
            resolved = assistant_drivers.find_cli_binary(str(entry.get('command') or ''))
            available = bool(resolved)
            enabled = bool(entry.get('enabled', True))
            args_list = [str(a) for a in (entry.get('args') or ())]
            args_text = ' '.join(shlex.quote(a) if (' ' in a or not a) else a for a in args_list)
            cmd_summary = f"{entry['command']} {args_text}".strip()[:160]
            if not self.personal:
                status_label = 'Disabled in Preview'
            elif not enabled:
                status_label = 'Off'
            elif available:
                status_label = 'Ready'
            else:
                status_label = 'Command not found'
            rows.append(
                {
                    'id': entry['id'],
                    'name': entry['name'],
                    'command': entry['command'],
                    'args': args_list,
                    'argsText': args_text,
                    'commandSummary': cmd_summary,
                    'enabled': enabled,
                    'available': available,
                    'binaryPath': resolved or '',
                    'statusLabel': status_label,
                }
            )
        return rows

    def active_external_mcp_servers(self) -> list[dict]:
        """Return external MCP servers active for agent turns (always empty in Preview sessions)."""
        if not self.personal:
            return []
        with self._lock:
            active: list[dict] = []
            for entry in self.config.external_mcp_servers:
                if not entry.get('enabled', True):
                    continue
                sid = str(entry.get('id') or '').strip()
                if not sid or sid.lower() in RESERVED_EXTERNAL_MCP_IDS:
                    continue
                active.append(
                    {
                        'id': sid,
                        'name': str(entry.get('name') or sid),
                        'command': str(entry.get('command') or ''),
                        'args': [str(a) for a in (entry.get('args') or ())],
                        'enabled': True,
                    }
                )
            return active

    def add_external_mcp_server(
        self,
        name: str,
        command: str,
        args: str | list[str] = '',
        *,
        server_id: str | None = None,
        enabled: bool = True,
    ) -> dict:
        """Validate and add or update an external stdio MCP server."""
        with self._lock:
            raw_name = (name or '').strip() if isinstance(name, str) else ''
            if server_id is not None:
                candidate_id = server_id.strip() if isinstance(server_id, str) else server_id
            else:
                base_slug = slugify_external_mcp_id(raw_name)
                if not base_slug:
                    raise ValueError('Enter a valid server name (letters, digits, hyphens, or underscores).')
                if base_slug.lower() in RESERVED_EXTERNAL_MCP_IDS:
                    raise ValueError("The 'lumenstep' MCP server ID is reserved for Desktop MCP.")
                existing_lows = {str(s.get('id') or '').lower() for s in self.config.external_mcp_servers}
                candidate_id = base_slug
                suffix = 2
                while candidate_id.lower() in existing_lows:
                    stem = base_slug[: max(1, 32 - len(f'-{suffix}'))]
                    candidate_id = f'{stem}-{suffix}'
                    suffix += 1

            valid = validate_external_mcp_entry(
                {
                    'id': candidate_id,
                    'name': raw_name or candidate_id,
                    'command': command,
                    'args': args,
                    'enabled': enabled,
                }
            )
            existing_idx = next(
                (i for i, s in enumerate(self.config.external_mcp_servers) if str(s.get('id') or '').lower() == valid['id'].lower()),
                -1,
            )
            if existing_idx >= 0:
                valid['id'] = self.config.external_mcp_servers[existing_idx]['id']
                self.config.external_mcp_servers[existing_idx] = valid
            else:
                if len(self.config.external_mcp_servers) >= MAX_EXTERNAL_MCP_SERVERS:
                    raise ValueError(f'At most {MAX_EXTERNAL_MCP_SERVERS} external MCP servers can be configured.')
                self.config.external_mcp_servers.append(valid)
            self.config.save(self.pref_path, personal=self.personal)
            self._last_note = f"Added external MCP server “{valid['name']}”."
            self._last_error = ''
        self._emit_change()
        return dict(valid, args=list(valid['args']))

    def set_external_mcp_enabled(self, server_id: str, enabled: bool) -> bool:
        clean_id = (server_id or '').strip()
        if not clean_id:
            return False
        with self._lock:
            target = next((s for s in self.config.external_mcp_servers if s.get('id') == clean_id), None)
            if target is None:
                return False
            target['enabled'] = bool(enabled)
            self.config.save(self.pref_path, personal=self.personal)
            state_word = 'Enabled' if target['enabled'] else 'Disabled'
            self._last_note = f"{state_word} external MCP server “{target['name']}”."
            self._last_error = ''
        self._emit_change()
        return True

    def remove_external_mcp_server(self, server_id: str) -> bool:
        clean_id = (server_id or '').strip()
        if not clean_id:
            return False
        with self._lock:
            removed = next((s for s in self.config.external_mcp_servers if s.get('id') == clean_id), None)
            if removed is None:
                return False
            self.config.external_mcp_servers = [s for s in self.config.external_mcp_servers if s.get('id') != clean_id]
            self.config.save(self.pref_path, personal=self.personal)
            self._last_note = f"Removed external MCP server “{removed['name']}”."
            self._last_error = ''
        self._emit_change()
        return True

    def import_external_mcp_json(self, raw_json: str) -> list[dict]:
        """Import external stdio MCP server definitions from a JSON config snippet."""
        parsed_entries, skipped_lumenstep = parse_external_mcp_json_entries(raw_json)
        if not parsed_entries:
            if skipped_lumenstep:
                raise ValueError("Skipped reserved 'lumenstep' server; no external MCP servers found to import.")
            raise ValueError('No external MCP servers found in JSON.')
        with self._lock:
            updated_list = [dict(s, args=list(s.get('args') or ())) for s in self.config.external_mcp_servers]
            imported_out: list[dict] = []
            for item in parsed_entries:
                hit_idx = next(
                    (i for i, s in enumerate(updated_list) if str(s.get('id') or '').lower() == item['id'].lower()),
                    -1,
                )
                if hit_idx >= 0:
                    item = dict(item, id=updated_list[hit_idx]['id'])
                    updated_list[hit_idx] = item
                else:
                    if len(updated_list) >= MAX_EXTERNAL_MCP_SERVERS:
                        raise ValueError(f'At most {MAX_EXTERNAL_MCP_SERVERS} external MCP servers can be configured.')
                    updated_list.append(item)
                imported_out.append(dict(item, args=list(item['args'])))
            self.config.external_mcp_servers = updated_list
            self.config.save(self.pref_path, personal=self.personal)
            names = ', '.join(x['name'] for x in imported_out)
            self._last_note = f'Imported {len(imported_out)} external MCP server(s): {names}.'
            self._last_error = ''
        self._emit_change()
        return imported_out

    def snapshot(self) -> dict:
        provs = self.providers_snapshot()
        prov_ids = [p['id'] for p in provs]
        def_id = self.config.default_provider if self.config.default_provider in prov_ids else (prov_ids[0] if prov_ids else 'claude')
        def_idx = prov_ids.index(def_id) if def_id in prov_ids else 0
        f_idx = FOLDER_MODES.index(self.config.default_folder_mode) if self.config.default_folder_mode in FOLDER_MODES else 0
        ext_snap = self.external_mcp_snapshot()
        active_ext = self.active_external_mcp_servers()
        return {
            'providers': provs,
            'providerNames': [p['name'] for p in provs],
            'defaultProvider': def_id,
            'defaultProviderIndex': def_idx,
            'defaultFolderMode': self.config.default_folder_mode,
            'defaultFolderModeIndex': f_idx,
            'folderModeNames': list(FOLDER_MODE_LABELS),
            'customDefaultFolder': self.config.custom_default_folder,
            'fullAccessDefault': bool(self.config.full_access_default),
            'externalMcpServers': ext_snap,
            'activeExternalMcpCount': len(active_ext),
            'activeExternalMcpNames': [s['name'] for s in active_ext],
            'playbooks': self.playbooks.all(),
            'usage': self.usage.public(),
            'note': self._last_note,
            'error': self._last_error,
        }

    def _emit_change(self) -> None:
        if callable(self.on_change):
            if GLib is not None:
                GLib.idle_add(lambda: (self.on_change(), False)[1])
            else:
                self.on_change()
        self._broadcast_state()

    def set_default_provider(self, id_or_index) -> None:
        provs = self.providers_snapshot()
        if isinstance(id_or_index, int) and not isinstance(id_or_index, bool):
            if not 0 <= id_or_index < len(provs):
                raise ValueError('Invalid provider index')
            chosen = provs[id_or_index]['id']
        elif isinstance(id_or_index, str) and any(p['id'] == id_or_index for p in provs):
            chosen = id_or_index
        else:
            raise ValueError('Unknown Assistant provider')
        with self._lock:
            self.config.default_provider = chosen
            active = self._find_thread_locked(self.active_thread_id)
            if (chosen in INFERENCE_PROVIDERS and active and not active.get('messages')
                    and not active.get('attachments') and not active.get('draft_text')
                    and not active.get('running') and not active.get('attached_folders')):
                self._choose_provider_locked(active, chosen)
                self._save_threads_locked()
        self.config.save(self.pref_path, personal=self.personal)
        self._emit_change()

    def set_default_folder_mode(self, mode_or_index, custom_path: str | None = None) -> None:
        if isinstance(mode_or_index, int) and not isinstance(mode_or_index, bool):
            if not 0 <= mode_or_index < len(FOLDER_MODES):
                raise ValueError('Invalid folder mode index')
            mode = FOLDER_MODES[mode_or_index]
        elif mode_or_index in FOLDER_MODES:
            mode = str(mode_or_index)
        else:
            raise ValueError('Invalid folder mode')
        self.config.default_folder_mode = mode
        if custom_path is not None:
            self.config.custom_default_folder = str(custom_path).strip()
        self.config.save(self.pref_path, personal=self.personal)
        self._emit_change()

    def set_full_access_default(self, enabled: bool) -> None:
        self.config.full_access_default = bool(enabled)
        self.config.save(self.pref_path, personal=self.personal)
        if enabled:
            # Full Access skips the questions. It does not undo a switch the person turned off.
            mcp = getattr(self.desktop, 'mcp', None) if self.desktop is not None else None
            if mcp is not None and not mcp.config.enabled:
                mcp.turn_on_unless_kept_off()
        self._emit_change()

    def add_custom_agent(self, name: str, command: str, args: str = '') -> dict:
        clean_name = (name or '').strip()[:60]
        clean_cmd = (command or '').strip()[:240]
        if not clean_name or not clean_cmd:
            raise ValueError('Enter both an agent name and an ACP executable command.')
        cid = f'custom:{uuid.uuid4().hex[:8]}'
        entry = {'id': cid, 'name': clean_name, 'command': clean_cmd, 'args': (args or '').strip()[:240], 'protocol': 'acp'}
        self.config.custom_agents.append(entry)
        self.config.save(self.pref_path, personal=self.personal)
        self.refresh_providers()
        self._last_note = f'Added Custom ACP Agent “{clean_name}”.'
        self._last_error = ''
        self._emit_change()
        return entry

    def remove_custom_agent(self, agent_id: str) -> bool:
        before = len(self.config.custom_agents)
        self.config.custom_agents = [a for a in self.config.custom_agents if a.get('id') != agent_id]
        if len(self.config.custom_agents) == before:
            return False
        if self.config.default_provider == agent_id:
            self.config.default_provider = 'claude'
        self.config.save(self.pref_path, personal=self.personal)
        self.refresh_providers()
        self._emit_change()
        return True

    def _open_terminal(self, shell_script: str, *, pause: bool = True):
        """Run a script in the user's terminal. Return the launcher process when there is one."""
        held = f'{shell_script}; echo ""; echo "Press Enter to close…"; read _' if pause else shell_script
        if shutil.which('xdg-terminal-exec'):
            return subprocess.Popen(['xdg-terminal-exec', 'bash', '-lc', held])
        if self.desktop is not None:
            self.desktop.open('Terminal', args=['-e', 'bash', '-lc', held])
            return None
        return subprocess.Popen(['bash', '-lc', shell_script])

    def _refresh_after(self, wait) -> None:
        """Probe the providers again once `wait` returns, off the main thread."""
        def run():
            try:
                wait()
            except Exception:
                pass
            if not self._stopped:
                self.refresh_providers()
                self._emit_change()
                self._broadcast_state()

        threading.Thread(target=run, daemon=True).start()

    def launch_provider_login(self, provider_id: str) -> bool:
        """Open `LumenTerminal` running the official CLI browser sign-in flow."""
        spec = self._provider_spec(provider_id)
        bin_name = str(spec.get('binary') or spec.get('command') or '')
        bin_path = assistant_drivers.find_cli_binary(bin_name)
        if not bin_path:
            self._last_error = f"{spec.get('name', 'CLI')} is not installed yet."
            self._emit_change()
            return False
        was_signed_in = self._provider_status_locked(provider_id).get('authState') == 'signed_in'
        login_argv = [bin_path, *list(spec.get('login_cmd') or [bin_path, 'login'])[1:]]
        try:
            proc = self._open_terminal(shlex.join(login_argv))
        except OSError as exc:
            self._last_error = assistant_drivers.words(exc, 'Terminal could not be opened to sign in. Try again.')
            self._emit_change()
            return False
        opened_note = f"Opened {spec['name']} sign-in in Terminal."
        self._last_note = opened_note
        self._last_error = ''
        def signed_in():
            self._wait_for_login(spec, was_signed_in=was_signed_in, proc=proc, opened_note=opened_note)
            self.usage.signed_in(provider_id)
        self.usage.signing_in(provider_id)
        self._refresh_after(signed_in)
        self._emit_change()
        return True

    def _wait_for_login(
        self,
        spec: dict,
        *,
        was_signed_in: bool = False,
        proc=None,
        opened_note: str = '',
        timeout: float = 300.0,
        interval: float = 2.0,
    ) -> None:
        """Wait for CLI sign-in to complete even when the terminal launcher detaches immediately."""
        deadline = time.monotonic() + timeout
        if was_signed_in:
            if proc is not None:
                try:
                    proc.wait(timeout=timeout)
                except Exception:
                    pass
            else:
                time.sleep(min(5.0, timeout))
            return
        while not self._stopped and time.monotonic() < deadline:
            try:
                st = probe_provider_status(spec, home=self.home_dir)
                if st.get('authState') == 'signed_in':
                    if self._last_note == opened_note:
                        self._last_note = f"{spec['name']} is connected."
                    return
            except Exception:
                pass
            time.sleep(interval)

    def launch_provider_install(self, provider_id: str) -> bool:
        """Open `LumenTerminal` running the vendor's official per-user installer for a built-in CLI."""
        spec = self._provider_spec(provider_id)
        name = str(spec.get('name') or 'This agent')
        bin_name = str(spec.get('binary') or '')
        command = assistant_drivers.provider_install_command(spec) if spec.get('id') == provider_id else ''
        note = error = ''
        if not command:
            error = 'Only the built-in agents have a one-step installer.'
        elif not self.personal or assistant_drivers.test_mode_enabled():
            error = f'{name} can be installed from a signed-in LumenStep session, not from a preview.'
        elif assistant_drivers.find_cli_binary(bin_name):
            self.refresh_providers()
            note = f'{name} is already installed.'
        elif not shutil.which('curl'):
            error = f'The {name} installer needs curl. Install the curl package, then try again.'
        else:
            quote = shlex.quote
            script = '; '.join((
                'set -o pipefail',
                f'echo {quote(f"Installing {name} with its official installer:")}',
                f'echo {quote("  " + command)}',
                'echo ""',
                f'if {command}',
                f'then echo ""; echo {quote(f"{name} is installed. Choose Sign In in Actions & AI to connect your account.")}',
                f'else echo ""; echo {quote(f"{name} was not installed. Check the messages above, then try again.")}',
                'fi',
            ))
            try:
                self._open_terminal(script)
            except OSError as exc:
                error = assistant_drivers.words(exc, 'Terminal could not be opened for the installer. Try again.')
            else:
                note = f'Opened the {name} installer in Terminal.'
                self._refresh_after(lambda: self._wait_for_cli(bin_name))
        self._last_note, self._last_error = note, error
        self._emit_change()
        return not error

    def _wait_for_cli(self, bin_name: str, *, timeout: float = 900.0, interval: float = 2.0) -> None:
        """Return when a CLI appears on the search path. A terminal may outlive or detach from its launcher."""
        deadline = time.monotonic() + timeout
        while not self._stopped and time.monotonic() < deadline:
            if assistant_drivers.find_cli_binary(bin_name):
                time.sleep(min(interval, 1.0))
                return
            time.sleep(interval)

    # --- Thread Lifecycle & Persistence ---

    def _scratch_root(self) -> Path:
        base = self.home_dir / 'LumenStep/Assistant'
        base.mkdir(parents=True, exist_ok=True)
        return base

    def _inspect_stage_dir_locked(self, thread_id: str) -> Path:
        if self.personal:
            stage_dir = self._scratch_root() / thread_id
        else:
            preview_root = self.runtime_dir / 'lumen-assistant-preview'
            preview_root.mkdir(parents=True, exist_ok=True)
            try:
                os.chmod(preview_root, 0o700)
            except OSError:
                pass
            stage_dir = preview_root / thread_id
        stage_dir.mkdir(parents=True, exist_ok=True)
        try:
            os.chmod(stage_dir, 0o700)
        except OSError:
            pass
        return stage_dir

    def _unlink_staged_attachment_locked(self, att: dict) -> bool:
        if not isinstance(att, dict):
            return False
        resolved = self._staged_path(att)
        try:
            if resolved is not None and resolved.is_file():
                resolved.unlink()
                return True
        except OSError:
            pass
        return False

    def _staged_path(self, att: dict) -> Path | None:
        """Resolve an attachment's private copy, or None for anything we did not stage."""
        raw_path = str(att.get('image_path') or att.get('file_path') or '').strip()
        if not raw_path:
            return None
        try:
            candidate = Path(raw_path)
            if candidate.is_symlink():
                return None
            resolved = candidate.resolve()
            allowed_roots = [
                (self.home_dir / 'LumenStep/Assistant').resolve(),
                (self.runtime_dir / 'lumen-assistant-preview').resolve(),
            ]
        except OSError:
            return None
        ours = resolved.name.startswith(('inspect-', 'attach-')) and any(r in resolved.parents for r in allowed_roots)
        return resolved if ours else None

    def _read_staged(self, att: dict, limit: int) -> bytes:
        path = self._staged_path(att)
        try:
            if path is None:
                raise FileNotFoundError
            flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK
            with os.fdopen(os.open(path, flags), 'rb') as handle:
                if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                    raise ValueError
                raw = handle.read(limit + 1)
            if len(raw) > limit or (att.get('sha256') and hashlib.sha256(raw).hexdigest() != att['sha256']):
                raise ValueError
            return raw
        except (OSError, ValueError) as exc:
            raise ValueError(f'“{att.get("title") or "File"}” is no longer available or changed. Remove it and attach it again.') from exc

    def _read_staged_text(self, att: dict) -> str:
        return self._read_staged(att, MAX_TEXT_BYTES + 1024).decode('utf-8')

    def _preview(self, att: dict) -> dict:
        text = att.get('text', '')
        preview = {}
        try:
            if att.get('kind') == 'file':
                text = self._read_staged_text(att)
            elif att.get('kind') == 'image':
                png = _local_png(self._read_staged(att, MAX_IMAGE_BYTES), 320)
                preview['preview_png'] = base64.b64encode(png).decode('ascii')
        except ValueError:
            pass  # Keep the chip removable. Send rechecks the private copy.
        if text:
            preview['preview_text'] = text[:2048] + ('…' if len(text) > 2048 else '')
        return preview

    def _use_ocr(self, tid, attachment_id):
        with self._lock:
            thread = self._find_thread_locked(tid)
            if not thread or thread['provider'] != 'local' or self.lock_path.exists():
                return
            for att in thread.get('attachments', []):
                if att.get('id') == attachment_id and att.get('kind') == 'image' and att.get('text'):
                    self._unlink_staged_attachment_locked(att)
                    text = att['text']
                    att.clear()
                    att.update(id=attachment_id, kind='ocr', title='Recognized text', text=text)
                    thread.pop('_previews', None)
                    self._save_threads_locked()
                    break
        self._broadcast_state()

    def _extract_pdf(self, raw: bytes) -> tuple[str, int, int]:
        """Return page-marked text, the pages read and the page total. Works offline."""
        from lumen_mcp import extract_pdf_pages_text

        locked = 'is password-protected. Export an unlocked copy, then attach that.'
        if not raw[:1024].lstrip().startswith(b'%PDF-'):
            raise ValueError('is not a valid PDF.')
        if re.search(rb'/Encrypt\s*(?:\d+\s+\d+\s+R|<<)', raw):
            raise ValueError(locked)
        try:
            # Read a pinned private copy. The original can change underneath us.
            with tempfile.NamedTemporaryFile(prefix='lumen-attach-', suffix='.pdf', dir=self.runtime_dir) as copy:
                copy.write(raw)
                copy.flush()
                total, pages = extract_pdf_pages_text(Path(copy.name), start_page=1, end_page=MAX_PDF_PAGES)
        except PermissionError as exc:
            raise ValueError(locked) from exc
        except (OSError, subprocess.SubprocessError) as exc:
            raise ValueError('could not be read.') from exc
        if not any(text for _, text in pages):
            raise ValueError('has no selectable text. Use Screen Inspect to read a scanned page.')
        text = '\n\n'.join(f'--- Page {number} ---\n{body}' for number, body in pages).replace('\0', '')
        clipped = _clip_utf8(text, MAX_PDF_TEXT_BYTES)
        if clipped != text:
            clipped += '\n[Text cut at 64 KB]'
        if total > len(pages):
            clipped += f'\n[Pages {len(pages) + 1}–{total} not included]'
        return clipped, len(pages), total

    def _stage_locked(self, thread_id: str | None, att: dict, payload: bytes, suffix: str) -> dict:
        """Write one private 0600 copy and add its chip to the composer."""
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        thread = self._find_thread_locked(thread_id or self.active_thread_id)
        if thread is None:
            raise ValueError('Conversation closed.')
        if thread.get('archived'):
            raise ValueError('Restore this conversation before adding an attachment.')
        attachments = thread.setdefault('attachments', [])
        if len(attachments) >= MAX_ATTACHMENTS:
            raise ValueError(f'A message can carry up to {MAX_ATTACHMENTS} attachments.')
        path = self._inspect_stage_dir_locked(thread['id']) / f'attach-{uuid.uuid4().hex[:12]}.{suffix}'
        _atomic_write_private(path, payload, 0o600)
        att = {'id': f'att-{uuid.uuid4().hex[:8]}', **att, 'size_bytes': len(payload), 'sha256': hashlib.sha256(payload).hexdigest(),
               'image_path' if att['kind'] == 'image' else 'file_path': str(path)}
        attachments.append(att)
        if not thread.get('running'):
            thread['status'] = ''
        self._save_threads_locked()
        return {'ok': True, 'thread_id': thread['id'], 'attachment': dict(att)}

    def _stage_image(self, raw: bytes, name: str, thread_id: str | None, **extra) -> dict:
        payload, kind, width, height = normalize_image(raw)
        title = f'{name} ({width}×{height})'
        att = {'kind': 'image', 'title': title, 'label': f'{title} · {kind}', 'format': kind,
               'width': width, 'height': height, 'text': '', **extra}
        with self._lock:
            return self._stage_locked(thread_id, att, payload, kind.lower())

    def stage_file_attachment(self, path: str | Path, *, thread_id: str | None = None, open_ui: bool = False,
                              **extra) -> dict:
        """Stage a private copy of an image, PDF or text file. Nothing leaves the device before Send.

        `extra` fields are kept with the attachment.
        """
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        ext, raw = read_attachable_file(path, home=self.home_dir)
        name = _file_label(Path(path).name)
        if ext == 'wav':
            with self._lock:
                thread = self._find_thread_locked(thread_id or self.active_thread_id)
                if not thread or thread['provider'] != 'local' or not self.personal:
                    raise ValueError('Choose On This Device to transcribe a WAV file.')
                if len(thread['attachments']) >= MAX_ATTACHMENTS:
                    raise ValueError('Remove an attachment before adding a recording.')
                tid = thread['id']
            self.voice.transcribe_file(tid, name, raw, self._stage_transcript)
            return {'ok': True, 'thread_id': tid, 'transcribing': True}
        try:
            if ext in IMAGE_EXTENSIONS:
                result = self._stage_image(raw, name, thread_id, **extra)
            else:
                if ext == 'pdf':
                    text, read, total = self._extract_pdf(raw)
                    pages = f'{total}p' if read == total else f'{read} of {total}p'
                    att = {'file_kind': 'pdf', 'pages': total, 'label': f'{name} · PDF ({pages})'}
                else:
                    text = raw.decode('utf-8-sig')
                    if '\0' in text:
                        raise ValueError('is a binary file.')
                    count = len(text.splitlines())
                    att = {'file_kind': 'text', 'lines': count,
                           'label': f'{name} · {count} line{"" if count == 1 else "s"}'}
                with self._lock:
                    result = self._stage_locked(
                        thread_id, {'kind': 'file', 'title': name, **att, **extra}, text.encode('utf-8'), 'txt')
        except UnicodeDecodeError as exc:
            raise ValueError(f'“{name}” is not UTF-8 text.') from exc
        except ValueError as exc:
            message = str(exc)
            # Reasons from the readers above start in lower case and need the file name.
            raise ValueError(f'“{name}” {message}' if message[:1].islower() else message) from exc
        return self._finish_staging(result, open_ui)

    def stage_clipboard_image(self, png_bytes: bytes | None = None, *, thread_id: str | None = None,
                              open_ui: bool = False) -> dict:
        """Stage a copied image. Without `png_bytes`, read it from the Wayland clipboard."""
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        raw = bytes(png_bytes) if png_bytes is not None else read_clipboard_image()
        if not raw:
            raise ValueError('The clipboard has no image to paste.')
        if len(raw) > MAX_IMAGE_BYTES:
            raise ValueError('The copied image is larger than 16 MB.')
        try:
            result = self._stage_image(raw, 'Clipboard Image', thread_id)
        except ValueError as exc:
            message = str(exc)
            raise ValueError(f'The copied image {message}' if message[:1].islower() else message) from exc
        return self._finish_staging(result, open_ui)

    def _finish_staging(self, result: dict, open_ui: bool) -> dict:
        if open_ui:
            self.show(thread_id=result['thread_id'])
        else:
            self._broadcast_state()
        return result

    def stage_mention(self, mention_id: str, *, thread_id: str) -> dict:
        """Stage the item picked from the `@` list. Nothing is sent."""
        found = self.mentions.snapshot(mention_id)
        extra = {'mention_id': mention_id, 'mention_ref': found['reference']}
        if 'path' in found:
            result = self.stage_file_attachment(found['path'], thread_id=thread_id, **extra)
        else:
            att = {'kind': 'file', 'file_kind': found['file_kind'], 'title': found['title'],
                   'label': found['label'], **extra}
            with self._lock:
                result = self._stage_locked(thread_id, att, found['text'].encode('utf-8'), 'txt')
        # Picking an item again refreshes it instead of attaching a second copy.
        with self._lock:
            thread = self._find_thread_locked(result['thread_id'])
            for att in list(thread['attachments']) if thread else ():
                if att.get('mention_id') == mention_id and att['id'] != result['attachment']['id']:
                    self._unlink_staged_attachment_locked(att)
                    thread['attachments'].remove(att)
                    self._save_threads_locked()
        return self._finish_staging(result, False)

    def _append_voice_text(self, thread_id: str, text: str) -> None:
        """Add a voice transcript to the end of the draft for review. Never sends it."""
        with self._lock:
            t = self._find_thread_locked(thread_id)
            if t is None or self.lock_path.exists():
                return
            draft = str(t.get('draft_text') or '')
            t['draft_text'] = draft + ('' if not draft or draft[-1].isspace() else ' ') + text
            t['draft_revision'] = int(t.get('draft_revision') or 0) + 1
            if not t.get('running'):
                t['status'] = ''
            self._save_threads_locked()
        self._broadcast_state()

    def _stage_transcript(self, thread_id, name, text):
        """Finish only in the original local conversation. Audio never enters the draft."""
        try:
            with self._lock:
                thread = self._find_thread_locked(thread_id)
                if not thread or self.lock_path.exists():
                    return
                if thread['provider'] != 'local':
                    raise ValueError('Destination changed. Choose On This Device and attach the WAV again.')
                self._stage_locked(thread_id, dict(kind='file', file_kind='transcript', title=name,
                                                   label=f'{name} · Transcript'), text.encode(), 'txt')
        except (ValueError, OSError, RuntimeError) as exc:
            self._show_status(thread_id, str(exc))
            return
        self._broadcast_state()

    def stage_files(self, paths: list[str], *, thread_id: str) -> None:
        """Stage each dropped or chosen file, then name any that could not be attached."""
        errors = []
        for path in paths:
            try:
                self.stage_file_attachment(path, thread_id=thread_id)
            except (OSError, RuntimeError, ValueError) as exc:
                errors.append(str(exc))
                if len(errors) == MAX_ATTACHMENTS:
                    break
        if errors:
            more = f' {len(errors) - 1} more could not be attached.' if len(errors) > 1 else ''
            raise ValueError(errors[0] + more)

    def stage_inspect_attachment(
        self,
        *,
        png_bytes: bytes | None = None,
        ocr_text: str = '',
        width: int = 0,
        height: int = 0,
        region_label: str = '',
        prompt: str | None = None,
        thread_id: str | None = None,
        new_thread: bool = False,
        open_ui: bool = True,
    ) -> dict:
        """Stage a private 0600 cropped Screen Inspect PNG + OCR text locally without network activity."""
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        clean_ocr = (ocr_text or '').strip()
        has_png = isinstance(png_bytes, (bytes, bytearray)) and len(png_bytes) > 0
        if not has_png and not clean_ocr:
            raise ValueError('Nothing to attach from Screen Inspect.')
        if has_png and len(png_bytes) > 16 * 1024 * 1024:
            raise ValueError('Inspected image exceeds maximum size.')

        w, h = int(width or 0), int(height or 0)
        if has_png and (w <= 0 or h <= 0):
            w, h = read_png_dimensions(png_bytes)

        with self._lock:
            target_t = None
            if thread_id:
                target_t = self._find_thread_locked(thread_id)
                if target_t and target_t.get('archived'):
                    raise ValueError('Restore this conversation before adding a screenshot.')
            if target_t is None:
                if new_thread or (self.threads and (self.threads[0]['messages'] or self.threads[0].get('running'))):
                    target_t = self._create_thread_locked()
                else:
                    if not self.threads:
                        self._create_thread_locked()
                    target_t = self._find_thread_locked(self.active_thread_id) or self.threads[0]
            if len(target_t.get('attachments', [])) >= MAX_ATTACHMENTS:
                raise ValueError('Remove an attachment before adding a screenshot.')
            tid = target_t['id']
            self.active_thread_id = tid
            att_id = f'att-{uuid.uuid4().hex[:8]}'

            if has_png:
                stage_dir = self._inspect_stage_dir_locked(tid)
                token = uuid.uuid4().hex[:12]
                img_path = stage_dir / f'inspect-{token}.png'
                _atomic_write_private(img_path, bytes(png_bytes), 0o600)
                os.chmod(img_path, 0o600)
                dim_label = (region_label or '').strip() or (f'{w}×{h}' if (w > 0 and h > 0) else '')
                title = f'Screen Inspect ({dim_label})' if dim_label else 'Screen Inspect'
                att = {
                    'id': att_id,
                    'kind': 'image',
                    'title': title,
                    'image_path': str(img_path),
                    'width': w,
                    'height': h,
                    'size_bytes': len(png_bytes),
                    'sha256': hashlib.sha256(png_bytes).hexdigest(),
                    'text': clean_ocr,
                }
            else:
                att = {
                    'id': att_id,
                    'kind': 'ocr',
                    'title': 'Screen Inspect OCR',
                    'text': clean_ocr,
                }

            target_t.setdefault('attachments', []).append(att)
            if prompt:
                target_t['draft_text'] = prompt
            self._save_threads_locked()

        if open_ui:
            self.show(thread_id=tid)
        else:
            self._broadcast_state()
        return {'ok': True, 'thread_id': tid, 'attachment': dict(att)}

    def remove_attachment(
        self,
        thread_id: str,
        attachment_id: str = '',
        index: int = -1,
    ) -> bool:
        """Remove a staged attachment from `thread_id`, unlinking any staged scratch PNG."""
        removed_any = False
        with self._lock:
            t = self._find_thread_locked(thread_id)
            if t is None:
                return False
            atts = list(t.get('attachments') or ())
            if not atts:
                return False
            to_remove: list[dict] = []
            clean_aid = str(attachment_id or '').strip()
            if clean_aid:
                hit_idx = next((i for i, a in enumerate(atts) if isinstance(a, dict) and a.get('id') == clean_aid), -1)
                if hit_idx >= 0:
                    to_remove.append(atts.pop(hit_idx))
            elif 0 <= int(index) < len(atts):
                to_remove.append(atts.pop(int(index)))
            else:
                to_remove.extend(a for a in atts if isinstance(a, dict))
                atts = []
            if not to_remove:
                return False
            for item in to_remove:
                self._unlink_staged_attachment_locked(item)
            t['attachments'] = atts
            t.pop('_previews', None)
            removed_any = True
            self._save_threads_locked()
        if removed_any:
            self._broadcast_state()
        return removed_any

    removeAttachment = remove_attachment

    def _default_thread_cwd_and_folders(self, thread_id: str, full_access: bool) -> tuple[str, list[str]]:
        scratch = self._scratch_root() / thread_id
        scratch.mkdir(parents=True, exist_ok=True)
        if full_access or self.config.default_folder_mode == 'home':
            return str(self.home_dir), [str(self.home_dir)]
        if self.config.default_folder_mode == 'custom' and self.config.custom_default_folder:
            cp = Path(self.config.custom_default_folder).expanduser()
            if cp.is_dir():
                return str(cp), [str(cp)]
        return str(scratch), []

    def _create_thread_locked(
        self,
        *,
        title: str = 'New Thread',
        provider: str | None = None,
        attachment: dict | None = None,
        scratch: bool = False,
        initial: dict | None = None,
        tools: bool = False,
        persist: bool = True,
    ) -> dict:
        """Add a thread. A `scratch` thread starts outside the Assistant window.

        Terminal comparisons create those after promising `No tools or folders` for every text
        model, so On This Device gets no tools in one unless the caller passes `tools`, or until
        the user writes in it from Assistant.
        """
        tid = f't-{uuid.uuid4().hex[:8]}'
        prov = provider or self.config.default_provider or 'claude'
        inference = prov in INFERENCE_PROVIDERS
        full_acc = not scratch and not inference and bool(self.config.full_access_default)
        if scratch or inference:
            path = self._scratch_root() / tid
            path.mkdir(parents=True, exist_ok=True)
            cwd, attached = str(path), []
        else:
            cwd, attached = self._default_thread_cwd_and_folders(tid, full_acc)
        mid, mlabel, eff = self._resolve_model_and_effort_locked(prov)
        t = {
            'id': tid,
            'numeric_id': int(time.time() * 1000) % 2000000000 + len(self.threads) + 1,
            'title': title,
            'provider': prov,
            'model': mid,
            'model_label': mlabel,
            'effort': eff,
            'mode': 'full_access' if full_acc else 'safe',
            'cwd': cwd,
            'attached_folders': attached,
            'remote_session_id': '',
            'messages': [],
            'attachments': [attachment] if isinstance(attachment, dict) else [],
            'pending_approval': None,
            'pending_question': None,
            'running': False,
            'archived': False,
            'status': '',
            'draft_text': '',
            'updated_at': time.time(),
        }
        if initial and scratch:
            for key in ('model', 'model_label', 'effort', 'messages', 'branch_parent'):
                if key in initial:
                    t[key] = initial[key]
        if scratch and inference and not tools:
            t['text_only'] = True
        self.threads.insert(0, t)
        if not scratch:
            self.active_thread_id = tid
        if persist:
            self._save_threads_locked()
        return t

    def _read_history(self) -> dict | None:
        """The saved conversations. Empty when there is no history yet, and None when there is one that cannot be read."""
        for wait in (0.05, 0.2, None):
            try:
                data = json.loads(self.threads_path.read_bytes())
                threads = data.get('threads') if isinstance(data, dict) else None
                whole = isinstance(threads, list) and all(
                    isinstance(t.get('messages', []), list) for t in threads if isinstance(t, dict))
                return data if whole else None
            except FileNotFoundError:
                return {}
            except (ValueError, RecursionError):
                return None
            except OSError:   # a disk or a share may be back in a moment
                if wait:
                    time.sleep(wait)
        return None

    def _set_history_aside(self) -> None:
        """Keep a history that cannot be read under another name. The next save would replace it."""
        aside = self.threads_path.with_name(f'threads-unread-{time.strftime("%Y%m%d-%H%M%S")}.json')
        kept = sorted(self.threads_path.parent.glob('threads-unread-*.json'))
        try:
            if os.path.lexists(aside):
                raise FileExistsError(aside)
            os.rename(self.threads_path, aside)
            self._history_notice = f'Earlier conversations could not be read. They are kept in “{aside}”.'
        except OSError:
            self._history_unread = True
            self._history_notice = ('Earlier conversations could not be read. New ones are not saved until Assistant '
                                    'can read them again.')
        else:
            for old in kept[:-(MAX_UNREAD_HISTORIES - 1)]:   # the names sort by time
                try:
                    old.unlink()
                except OSError:
                    pass
        print('Assistant could not read its conversations.', flush=True)

    def _load_threads(self) -> bool:
        """Return whether the history was there and each of its entries was taken in.

        Only then does a folder that belongs to no conversation belong to one that is gone.
        """
        if not self.personal:
            return True
        data = self._read_history()
        if data is None:
            self._set_history_aside()
            return False
        if not data:
            return False
        try:
            saved_at = self.threads_path.stat().st_mtime
        except OSError:
            saved_at = time.time()
        loaded, complete = [], True
        for idx, raw in enumerate(data['threads']):
            if not isinstance(raw, dict) or not raw.get('id'):
                complete = False
                continue
            item = dict(raw)
            item['running'] = False
            item['pending_approval'] = None
            item['pending_question'] = None
            item['status'] = ''
            if str(item.get('ci_status', '')).endswith(('Watching', 'Actions…')):
                item['ci_status'] = 'CI watch ended with the previous session.'
            item.setdefault('numeric_id', idx + 1)
            item.setdefault('attached_folders', [])
            item.setdefault('attachments', [])
            item.setdefault('messages', [])
            # Earlier releases used the first line verbatim. Only migrate clear
            # matches longer than any name a person could have entered.
            if len(item.get('title', '')) > 64 and not item.get('title_pending'):
                opener = next((m['text'] for m in item['messages'] if m.get('role') == 'user' and m.get('text')), '')
                if opener and _short_title(opener.splitlines()[0].strip()) == item['title']:
                    item['title_pending'] = item['title']
            item['archived'] = bool(item.get('archived', False))
            item.setdefault('mode', 'safe')
            readable = [m for m in item['messages'] if isinstance(m, dict)]
            complete = complete and isinstance(raw['id'], str) and 'messages' in raw and len(readable) == len(item['messages'])
            item['messages'] = readable
            # `restore` ends what was under way, and whether something was decides if the turn may go on.
            unfinished = bool(readable) and assistant_timeline.unfinished(readable[-1])
            for message in readable:
                assistant_timeline.restore(message, saved_at)
            assistant_streams.recover_turn(item, was_running=bool(raw.get('running')), unfinished=unfinished)
            loaded.append(item)
        if loaded:
            self.threads = loaded
            saved_active = str(data.get('active_thread_id') or '')
            active = next((t for t in loaded if t['id'] == saved_active and not t['archived']), None)
            active = active or next((t for t in loaded if not t['archived']), None)
            self.active_thread_id = active['id'] if active else ''
        return complete

    def _save_threads_locked(self) -> bool | None:
        for t in self.threads:
            assistant_streams.note_activity(t)
        if not self.personal:
            return
        if self._history_unread:
            return False
        serializable = []
        for t in self.threads:
            copy_t = {
                k: v
                for k, v in t.items()
                if k not in ('pending_approval', 'pending_question') and not k.startswith('_')
            }
            serializable.append(copy_t)
        payload = json.dumps(
            {'active_thread_id': self.active_thread_id, 'threads': serializable},
            indent=2,
            ensure_ascii=False,
        ).encode('utf-8', 'replace') + b'\n'
        try:
            _atomic_write_private(self.threads_path, payload, 0o600)
        except OSError:
            return False
        return True

    def _find_thread_locked(self, thread_id: str) -> dict | None:
        for t in self.threads:
            if t['id'] == thread_id or str(t.get('numeric_id')) == str(thread_id):
                return t
        return None

    def open_thread_count(self) -> int:
        return sum(not t.get('archived') for t in self.threads)

    def _checkout_busy_locked(self, thread):
        for path in getattr(self, '_updating_checkouts', ()):
            for folder in [thread.get('cwd') or '', *thread.get('attached_folders', ())]:
                if folder == path or folder.startswith(path + '/'):
                    return True
        return False

    def _thread_busy_locked(self, thread: dict) -> bool:
        tid = str(thread.get('id') or '')
        voice = self.voice.snapshot(refresh=False)
        return bool(self._checkout_busy_locked(thread) or thread.get('running') or tid in self._turn_handles or thread.get('_recognizing')
                    or thread.get('pending_question') or thread.get('pending_approval')
                    or (voice.get('thread_id') == tid and voice.get('state') in ('recording', 'transcribing')))

    def _remove_thread_locked(self, thread: dict) -> None:
        previous_active = self.active_thread_id
        index = self.threads.index(thread)
        self.threads.pop(index)
        replacement = None
        if thread['id'] == previous_active:
            active = next((t for t in self.threads if not t.get('archived')), None)
            if active:
                self.active_thread_id = active['id']
            else:
                replacement = self._create_thread_locked(persist=False)
        if self._save_threads_locked() is False:
            if replacement:
                self.threads.remove(replacement)
            self.threads.insert(index, thread)
            self.active_thread_id = previous_active
            thread['status'] = 'Could not delete this conversation. Check available space.'
            return
        # Remove private copies only after the new conversation list is durable.
        for attachment in thread.get('attachments') or ():
            if isinstance(attachment, dict):
                self._unlink_staged_attachment_locked(attachment)
        if thread.get('_retry_draft'):
            for attachment in thread['_retry_draft'][1]:
                self._unlink_staged_attachment_locked(attachment)
        self.checkpoints.forget_thread(thread['id'])
        self.step_details.forget_thread(thread['id'])

    def active_turn_count(self) -> int:
        with self._lock:
            return sum(1 for t in self.threads if t.get('running'))

    # --- Branching & Export ---

    @staticmethod
    def _history_block(messages: list[dict]) -> str:
        """Quote the copied conversation for an agent session that has not seen it. Newest turns win."""
        parts: list[str] = []
        budget = MAX_HISTORY_BYTES
        for message in reversed(messages):
            text = str(message.get('text') or '').strip()
            if message.get('attached_count'):
                text += f'\n[{message["attached_count"]} attachment(s) not included]'
            if not text:
                continue
            entry = f'{"User" if message.get("role") == "user" else "Assistant"}:\n{text}'
            size = len(entry.encode('utf-8'))
            if size > budget:
                if not parts:
                    parts.append(_clip_utf8(entry, budget) + ' … [cut]')
                parts.append('[Earlier messages not included]')
                break
            parts.append(entry)
            budget -= size
        return _tagged('earlier_conversation', '\n\n'.join(reversed(parts))) if parts else ''

    def branch_thread(self, thread_id: str, message_index: int | None = None) -> dict:
        """Copy a conversation through `message_index` into a new Safe Mode thread and select it.

        Tool results, outcome actions, permission grants, attachments, drafts and the
        provider session stay behind. No request is made until the user sends.
        """
        with self._lock:
            if self.lock_path.exists():
                raise RuntimeError('Session is locked.')
            source = self._find_thread_locked(thread_id)
            if source is None:
                raise ValueError('Conversation closed.')
            messages = source['messages']
            end = len(messages) - 1 if message_index is None else message_index
            if not messages:
                raise ValueError('Send a message before branching this conversation.')
            if isinstance(end, bool) or not isinstance(end, int) or not 0 <= end < len(messages):
                raise ValueError('That message is no longer in this conversation.')
            if source.get('running') and end >= len(messages) - 2:
                raise ValueError('Wait for the current reply before branching.')
            if self.personal and self.open_thread_count() >= 40:
                raise ValueError('Archive an unused conversation before branching.')
            copied = []
            for message in messages[:end + 1]:
                item = {k: message[k] for k in (
                    'role', 'text', 'provider', 'model', 'model_label', 'effort', 'effort_label', 'error',
                    'error_kind', 'error_limit', 'stopped', 'attached_count', 'attached_image', 'attached_titles', 'provenance') if k in message}
                item['id'] = f'm-{uuid.uuid4().hex[:8]}'
                item['tools'] = [{'id': f'tc-{n}', 'label': t.get('label', ''), 'state': t.get('state', '')}
                                 for n, t in enumerate(assistant_timeline.tools_of(message))]
                item.update(assistant_timeline.for_branch(message))
                if item.get('role') == 'assistant':
                    item['copied'] = True
                copied.append(item)
            branch = self._create_thread_locked(
                title=f'{source["title"]} (Branch)', provider=source['provider'], scratch=True, tools=True,
                initial={k: source[k] for k in ('model', 'model_label', 'effort') if k in source}
                | {'messages': copied, 'branch_parent': source['id']})
            folders = list(source.get('attached_folders') or ())
            if folders:
                branch['attached_folders'] = folders
                branch['cwd'] = source['cwd'] if source.get('cwd') in folders else folders[0]
            branch['carry_history'] = True
            branch['status'] = 'New branch in Safe Mode. Your next message includes this conversation.'
            self.active_thread_id = branch['id']
            self._save_threads_locked()
        self._broadcast_state(raise_window=True)
        return {'ok': True, 'thread_id': branch['id'], 'title': branch['title'], 'message_count': len(copied)}

    def _thread_markdown(self, thread: dict) -> str:
        def one_line(text) -> str:
            return ' '.join(str(text or '').split())

        def agent(entry: dict) -> str:
            name = self._provider_spec(str(entry.get('provider') or thread['provider'])).get('name', 'Assistant')
            effort = format_effort_label(str(entry.get('effort') or ''))
            return ' · '.join(p for p in (name, one_line(entry.get('model_label')), effort) if p)

        out = [
            f'# {one_line(thread["title"])}',
            '\n'.join((
                f'- Exported: {time.strftime("%Y-%m-%d %H:%M")}',
                f'- Agent: {agent(thread)}',
                f'- Access: {"Full Access" if thread.get("mode") == "full_access" else "Safe Mode"}',
                f'- Messages: {len(thread["messages"])}',
            )),
        ]
        for number, message in enumerate(thread['messages'], 1):
            text = str(message.get('text') or '').strip()
            if message.get('role') == 'user':
                out.append('## You')
                names = message.get('attached_titles') or ()
                if names:
                    out.append(f'*Attached: {", ".join(one_line(n) for n in names)}*')
                    if text == f'({str(names[0]).strip()})':
                        text = ''  # stands in for an empty message
                elif message.get('attached_count'):
                    out.append(f'*Attached items: {message["attached_count"]}*')
            else:
                out += ['## Assistant', f'*{agent(message)}*']
            if message.get('provenance'):
                out.append(f'*{one_line(message["provenance"])}*')
            words = {'done': 'done', 'error': 'failed', 'cancelled': 'stopped'}
            parts = assistant_timeline.for_export(message) if message.get('role') == 'assistant' else []
            if not any(isinstance(part, str) for part in parts) and text:
                parts.append(text)   # only “Stopped.”
            for part in parts:
                out.append(part if isinstance(part, str) else '**Tools**\n\n' + '\n'.join(
                    f'- {one_line(label) or "Tool"}{f" (×{count})" if count > 1 else ""} — {words.get(state, "running")}'
                    for label, state, count in part))
            if message.get('error'):
                out.append(f'> Failed: {one_line(message["error"])}')
            elif message.get('stopped') and text != 'Stopped.':
                out.append('> Stopped before the reply finished.')
            elif thread.get('running') and number == len(thread['messages']):
                out.append('> Still responding when exported.')
        return '\n\n'.join(out) + '\n'

    def _drafts_dir(self) -> Path:
        if not self.personal:
            return self.runtime_dir / 'lumen-assistant-preview/drafts'
        state = os.environ.get('XDG_STATE_HOME') or ''
        return (Path(state) if state.startswith('/') else self.home_dir / '.local/state') / 'lumenstep/drafts'

    def export_thread_markdown(self, thread_id: str) -> dict:
        """Save the visible conversation as a private Markdown draft and open it in Editor."""
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        with self._lock:
            thread = self._find_thread_locked(thread_id)
            if thread is None:
                raise ValueError('Conversation closed.')
            if not thread['messages']:
                raise ValueError('There is nothing to export yet.')
            markdown = self._thread_markdown(thread)
            slug = re.sub(r'[^a-z0-9]+', '-', thread['title'].lower()).strip('-')[:40].strip('-') or 'thread'
        folder = self._drafts_dir()
        folder.mkdir(parents=True, exist_ok=True)
        os.chmod(folder, 0o700)
        stem = f'assistant-{slug}-{time.strftime("%Y%m%d-%H%M%S")}'
        path, suffix = folder / f'{stem}.md', 2
        while os.path.lexists(path):
            path, suffix = folder / f'{stem}-{suffix}.md', suffix + 1
        _atomic_write_private(path, markdown.encode('utf-8'), 0o600)
        self._run_on_desktop_main(
            lambda: hasattr(self.desktop, 'open') and self.desktop.open('Editor', args=[str(path)]))
        return {'ok': True, 'path': str(path), 'markdown': markdown}

    # --- Agent Turn Execution & Inline Approvals ---

    def _choose_provider_locked(self, thread, provider):
        if thread.get('running'):
            raise ValueError('Wait for the current reply before switching providers.')
        if not self._provider_status_locked(provider):
            raise ValueError('Provider unavailable. Check System Settings → Actions & AI.')
        if (thread['provider'] == 'local' and provider != 'local' and
                any(a.get('file_kind') == 'transcript' for a in thread.get('attachments', []))):
            raise ValueError('Remove the local WAV transcript before changing providers.')
        if (thread['provider'] != provider and thread.get('messages')
                and (thread['provider'] in INFERENCE_PROVIDERS or provider in INFERENCE_PROVIDERS)):
            raise ValueError('Start a new conversation to change providers without sharing this history.')
        if provider in INFERENCE_PROVIDERS:
            folders = list(thread.get('attached_folders') or ()) if provider == 'local' else []
            if thread.get('mode') == 'full_access':
                # Full Access added the Home folder on its own. Safe Mode needs a fresh grant.
                folders = [f for f in folders if f != str(self.home_dir)]
            cwd = thread.get('cwd') if thread.get('cwd') in folders else (
                folders[0] if folders else str(self._scratch_root() / thread['id']))
            thread.update(mode='safe', attached_folders=folders, cwd=cwd)
        model, label, effort = self._resolve_model_and_effort_locked(provider)
        thread.update(provider=provider, model=model, model_label=label, effort=effort,
                      remote_session_id='', status='')

    @staticmethod
    def _inference_history(messages):
        # Only completed text pairs. Never replay tools, hidden reasoning,
        # staged file content or failed/cancelled responses on the next turn.
        history = []
        budget = MAX_HISTORY_BYTES
        for i in range(len(messages) - 1, 0, -1):
            user, reply = messages[i-1], messages[i]
            if (user.get('role') != 'user' or reply.get('role') != 'assistant'
                    or reply.get('error') or reply.get('stopped') or not reply.get('text')):
                continue
            pair = [dict(role=m['role'], content=m['text']) for m in (user, reply)]
            budget -= sum(len(m['content'].encode()) for m in pair)
            if budget < 0:
                break
            history.append(pair)
        return [m for pair in reversed(history) for m in pair]

    def _vision(self, thread):
        return (thread['provider'] == 'local' and
                thread.get('model') in self._provider_status_locked('local').get('vision_models', ()))

    def _pictures_only(self, thread):
        """Whether this model on this device sees pictures but cannot use tools or folders."""
        return (thread['provider'] == 'local' and
                thread.get('model') in self._provider_status_locked('local').get('picture_only_models', ()))

    def _local_tools(self, thread, mcp) -> bool:
        """Whether On This Device can reach Desktop MCP and this thread's folders."""
        return (thread['provider'] == 'local' and not self._pictures_only(thread) and not thread.get('text_only') and _local_mcp_capable()
                and isinstance(getattr(mcp, 'socket_path', None), (str, Path)))

    def _console_scope_locked(self, thread):
        """Bind a terminal review to this exact thread, provider, context and grants."""
        import console_policy
        provider = thread['provider']
        spec = self._provider_spec(provider)
        local_only = console_policy.local_only()
        managed = console_policy.managed(spec.get('id'), spec.get('protocol'))
        status = self._provider_status_locked(provider)
        model, label, effort = self._resolve_model_and_effort_locked(
            provider, thread.get('model'), thread.get('effort'))
        mcp = getattr(self.desktop, 'mcp', None)
        messages = thread['messages']
        problem = ''
        if thread.get('archived'):
            problem = 'Restore this conversation in Assistant before sending here.'
        elif local_only and not managed:
            problem = console_policy.BLOCKED
        elif thread.get('mode') != 'safe':
            problem = 'Full Access thread. Switch to Safe Mode in Assistant before sending here.'
        elif thread.get('draft_text') or thread.get('attachments'):
            problem = 'Finish the existing draft or attachments in Assistant first.'
        elif thread.get('carry_history') and not thread.get('remote_session_id'):
            # The first message carries the copied conversation, which this review cannot show.
            problem = 'Send the first message of this branch in Assistant.'
        elif (spec.get('id') != provider or status.get('id') != provider
              or status.get('authState') != 'signed_in'):
            problem = (console_policy.UNAVAILABLE if local_only else
                       'Connect this provider in System Settings → Actions & AI.')
        inference = provider in INFERENCE_PROVIDERS
        if inference and not problem and not any(m['id'] == model for m in status.get('models', [])):
            problem = 'Choose an installed model.'
        tools = not local_only and (not inference or self._local_tools(thread, mcp))
        mcp_on = bool(tools and mcp and mcp.config.enabled)
        if not inference or mcp_on:
            folders = self._get_thread_allowed_folders(thread['id'])
        else:  # without tools nothing reads a folder, but a grant is still disclosed
            folders = list(thread.get('attached_folders') or ()) if provider == 'local' else []
        ext_mcp = [] if inference else self.active_external_mcp_servers()
        ext_names = [s['name'] for s in ext_mcp]
        ext_ids = [s['id'] for s in ext_mcp]
        scope = dict(id=thread['id'], title=thread['title'], provider=provider,
                     name=spec['name'] if spec.get('id') == provider else provider,
                     model=model, label=label, effort=effort, mode=thread.get('mode'),
                     vision=(spec.get('protocol') in ('claude_stream', 'codex_app_server', 'acp') or
                             (provider == 'local' and model in status.get('vision_models', ()))),
                     folders=folders,
                     mcp=mcp_on,
                     external_mcp_count=len(ext_mcp),
                     external_mcp_names=ext_names,
                     external_mcp_ids=ext_ids,
                     problem=problem,
                     location=('On this device' if managed else
                               'External service' if inference else
                               'On this device · test agent' if assistant_drivers.test_mode_enabled() else 'Online'),
                     last=messages[-1]['id'] if messages else '')
        context = [scope, spec, thread.get('remote_session_id'), thread.get('cwd'),
                   thread.get('attached_folders'), status.get('binaryPath'),
                   thread.get('model'), thread.get('effort'), ext_mcp]
        scope['revision'] = hashlib.sha256(json.dumps(context, sort_keys=True).encode()).hexdigest()
        # Pin the route and grants across turns without binding future runs to the last reply.
        access = [spec, thread.get('cwd'), thread.get('attached_folders'), status.get('binaryPath'), ext_mcp]
        scope['access_revision'] = hashlib.sha256(json.dumps(access, sort_keys=True).encode()).hexdigest()
        return scope

    def console_chat(self, target, *, details=False, preferred=None):
        """Expose bounded tool summaries. Never export raw tool payloads, thinking or drafts."""
        import console_policy
        import console_tools
        with self._lock:
            if target == 'new':
                if preferred:
                    pid, model, effort = preferred
                    catalog = self._console_choices_locked()
                    if not self._console_has_model(catalog, pid, model, effort):
                        if catalog['localOnly']:
                            raise ValueError('Local Only is on. Choose an installed model in /preferences → New chats.')
                        raise ValueError('Preferred model unavailable. Update /preferences before starting a chat.')
                    _, label, _ = self._resolve_model_and_effort_locked(pid, model, effort)
                    thread = self._create_thread_locked(scratch=True, tools=True, provider=pid, initial=dict(
                        model=model, model_label=label, effort=effort))
                else:
                    # Only unpinned new chats adopt the console default. Existing
                    # conversations and explicit preferences never change targets.
                    provider = 'local' if console_policy.local_only() else None
                    thread = self._create_thread_locked(scratch=True, tools=True, provider=provider)
            else:
                thread = self._find_thread_locked(target or self.active_thread_id)
            if thread is None:
                raise ValueError('Conversation closed. Choose a thread with /assistant list.')
            view = self._console_scope_locked(thread)
            rows = []
            budget = 30000
            for message in reversed(thread['messages'][-12:]):
                row = {key: message.get(key, '') for key in
                       ('role', 'provider', 'model_label', 'effort', 'text')}
                row['failed'] = bool(message.get('error') or message.get('stopped'))
                if message.get('copied'):
                    row['copied'] = True
                if message.get('attached_count'):
                    row['attached'] = True
                    if message.get('attached_image'):
                        row['image'] = True
                row.update(console_tools.summarize(message, details,
                           tid=thread['id'] if thread.get('mode') == 'safe' else None))
                row['chars'] = len(str(row['text'] or ''))
                # Bound by wire size even for JSON-escaped Unicode replies.
                text = str(row['text'] or '')
                if len(text) > budget or len(json.dumps(text)) > budget:
                    text = '…' + text[-(budget // 12):]
                row['text'] = text
                rows.append(row)
                budget -= len(json.dumps(row))
                if budget < 256:
                    break
            # Provider tool labels and status strings may contain raw arguments.
            status = thread.get('status')
            if (status not in ('Starting…', 'Responding…', 'Working…', 'Question skipped')
                    and not str(status).startswith('Summarizing section ')):
                status = 'Working…' if thread['running'] else ''
            view.update(messages=rows[::-1], older=len(rows) < len(thread['messages']),
                        running=thread['running'], status=status, parent=thread.get('branch_parent', ''),
                        approval=(thread.get('pending_approval') or {}).get('id', ''))
            if thread.get('pending_question'):
                try:
                    view['question'] = self._console_question_locked(thread, view)
                except ValueError:
                    view['question_blocked'] = True
            if not rows and not view['problem'] and not view['running']:
                notifications = getattr(self.desktop, 'notifications', None)
                if not notifications or not notifications.private():
                    view['starters'] = starter_prompts_for_thread(
                        thread, self._open_desktop_app_ids(), home_dir=self.home_dir)
        if target == 'new':
            self._broadcast_state()
        return view

    @staticmethod
    def _console_has_model(catalog, pid, model, effort):
        return any(a['id'] == pid and m['id'] == model and effort in (m['efforts'] or [''])
                   for a in catalog['agents'] for m in a['models'])

    def _console_choices_locked(self, thread=None):
        import console_policy
        if thread and (thread['running'] or thread['mode'] != 'safe'):
            raise ValueError('Choose an agent in an idle Safe Mode conversation.')
        if thread and (thread.get('draft_text') or thread.get('attachments')):
            raise ValueError('Finish the existing draft or attachments in Assistant first.')
        choices = []
        local_only = console_policy.local_only()
        context = [self._console_scope_locked(thread)['revision'] if thread else '', local_only]
        for status in self.providers_snapshot():
            pid = status['id']
            spec = self._provider_spec(pid)
            if status.get('authState') != 'signed_in' or spec.get('id') != pid:
                continue
            if local_only and not console_policy.managed(pid, spec.get('protocol')):
                continue
            models = [dict(id=m['id'], label=m.get('label') or m['id'],
                           efforts=m.get('efforts') or [], default=m.get('defaultEffort') or '')
                      for m in status.get('models') or []]
            if models:
                choices.append(dict(id=pid, name=spec['name'], models=models, default=status.get('defaultModel')))
                context.append([spec, status.get('binaryPath')])
        if not choices:
            if local_only:
                raise ValueError(console_policy.UNAVAILABLE)
            raise ValueError('Connect an agent in System Settings → Actions & AI.')
        revision = hashlib.sha256(json.dumps([context, choices], sort_keys=True).encode()).hexdigest()
        return dict(agents=choices, revision=revision, threadRevision=context[0], localOnly=local_only)

    def _console_permission_locked(self, thread, approval_id):
        pending = thread.get('pending_approval') or {}
        waiter = self._approval_waiters.get(approval_id)
        handle = self._turn_handles.get(thread['id'])
        if (not thread['running'] or not handle or handle._cancel_event.is_set()
                or approval_id != pending.get('id') or not waiter or waiter[0].is_set()
                or handle is not waiter[1]['turn'] or not thread['messages']
                or thread['messages'][-1].get('provider') != thread['provider']):
            raise ValueError('Permission request ended or changed. Refresh the conversation.')
        scope = self._console_scope_locked(thread)
        if scope['problem']:
            raise ValueError('Review this request in Assistant with Ctrl+O.')
        # Never offer to approve a clipped request or text whose controls would disappear on
        # screen. A line break is fine: the console gives each line a row of its own.
        detail = pending['detail']
        fields = [pending['title'], pending['tool_name'], *detail.split('\n')]
        if (not detail.strip() or len(detail) > 4096 or assistant_approvals.HIDDEN in detail
                or any(not value.isprintable() or len(value) > 1024 for value in fields)):
            raise ValueError('Review this request in Assistant with Ctrl+O.')
        if detail.lstrip().startswith(('{', '[')):
            try:
                json.loads(detail)
            except (ValueError, RecursionError):
                raise ValueError('Incomplete tool details. Review in Assistant with Ctrl+O.') from None
        context = [scope['revision'], pending]
        revision = hashlib.sha256(json.dumps(context, sort_keys=True).encode()).hexdigest()
        return dict(request=pending.copy(), revision=revision)

    def _console_question_locked(self, thread, scope):
        pending = thread.get('pending_question') or {}
        waiter = self._question_waiters.get(pending.get('id'))
        turn = self._turn_handles.get(thread['id'])
        options = pending.get('options') or []
        if (scope['problem'] or not thread['running'] or not turn or turn._cancel_event.is_set()
                or not waiter or waiter[0].is_set() or waiter[1]['turn'] is not turn
                or time.monotonic() >= waiter[1]['expires'] or not thread['messages']
                or thread['messages'][-1].get('provider') != thread['provider']
                or options != waiter[1]['options'] or not 2 <= len(options) <= 5
                or pending['allow_custom'] != waiter[1]['allow_custom']
                or any(not v or not v.isprintable() for v in [pending['question'], *options])):
            raise ValueError('Question unavailable. Refresh or open Assistant with Ctrl+O.')
        context = [scope['revision'], pending]
        revision = hashlib.sha256(json.dumps(context, sort_keys=True).encode()).hexdigest()
        return dict(question=pending['question'], options=list(options),
                    allow_custom=pending['allow_custom'], revision=revision)

    def console_request(self, args):
        """Private interactive requests. Review and apply against the same locked state."""
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        if args[:1] == ['team']:
            import console_team
            return console_team.request(self, args)
        if args[:1] == ['comparisons']:
            import console_comparisons
            return console_comparisons.request(self, args)
        if args[:1] == ['compare']:
            import console_compare
            return console_compare.request(self, args)
        if args[:1] == ['library']:
            return console_library.request(self, args)
        if args == ['catalog']:
            with self._lock:
                return self._console_choices_locked()
        if args[:1] == ['new'] and len(args) == 4:
            return self.console_chat('new', preferred=args[1:])
        if len(args) == 1:
            return self.console_chat(args[0])
        if len(args) < 2:
            raise ValueError('Invalid conversation request.')
        action, tid, *values = args
        if action == 'details' and not values:
            return self.console_chat(tid, details=True)
        if action == 'outcome' and len(values) == 2:
            import console_tools
            return console_tools.activate(self, tid, *values)
        if action in ('branches', 'branch-preview', 'branch'):
            import console_branch
            if action == 'branches' and len(values) == 1:
                return console_branch.choices(self, tid, *values)
            if action == 'branch-preview' and len(values) == 2:
                return console_branch.preview(self, tid, *values)
            if action == 'branch' and len(values) == 3:
                return console_branch.create(self, tid, *values)
            raise ValueError('Invalid branch request.')
        if action == 'send' and len(values) in (2, 3) and isinstance(values[0], str):
            return self.send_prompt(tid, values[1], console_revision=values[0],
                                    console_attachment=values[2] if len(values) == 3 else None)
        if action == 'stop' and len(values) == 1:
            if not self.stop_turn(tid, expected_message=values[0]):
                raise ValueError('That turn has already ended.')
            return dict(ok=True)
        with self._lock:
            thread = self._find_thread_locked(tid)
            if thread is None or thread['id'] != tid:
                raise ValueError('Conversation closed.')
            if action == 'respond' and len(values) == 3:
                revision, kind, value = values
                current = self._console_question_locked(thread, self._console_scope_locked(thread))
                if revision != current['revision']:
                    raise ValueError('Question changed. Review it again.')
                if kind == 'option' and value in ('0', '1', '2', '3', '4'):
                    answer = dict(option_index=int(value))
                elif kind == 'custom' and value.isprintable() and 0 < len(value.strip()) <= 1000:
                    answer = dict(custom_text=value.strip())
                elif kind == 'skip' and not value:
                    answer = dict(cancel=True)
                else:
                    raise ValueError('Choose an answer or skip this question.')
                if not self.resolve_question(tid, thread['pending_question']['id'], **answer):
                    raise ValueError('Answer unavailable. Refresh the conversation.')
                return dict(ok=True)
            if action == 'permission' and len(values) == 2:
                if self._console_scope_locked(thread)['revision'] != values[0]:
                    raise ValueError('Conversation changed. Refresh before reviewing.')
                return self._console_permission_locked(thread, values[1])
            if action == 'answer' and len(values) == 3:
                revision, approval_id, decision = values
                current = self._console_permission_locked(thread, approval_id)
                if (current['revision'] != revision or decision not in ('allow_once', 'deny')
                        or not self.resolve_approval(tid, approval_id, decision)):
                    raise ValueError('Permission request changed or invalid. No decision sent.')
                return dict(ok=True)
            if action == 'choices' and not values:
                return self._console_choices_locked(thread)
            if action != 'choose' or len(values) != 4:
                raise ValueError('Invalid conversation request.')
            revision, pid, model, effort = values
            current = self._console_choices_locked(thread)
            if current['revision'] != revision or not self._console_has_model(current, pid, model, effort):
                raise ValueError('Conversation or available agents changed. Choose again.')
            if thread['provider'] != pid:
                self._choose_provider_locked(thread, pid)
            _, label, _ = self._resolve_model_and_effort_locked(pid, model, effort)
            thread.update(provider=pid, model=model, model_label=label, effort=effort)
            self._save_threads_locked()
        self._broadcast_state()
        return dict(ok=True)

    def _require_model_locked(self, thread: dict) -> None:
        status = self._provider_status_locked(thread['provider'])
        if (not self.personal or status.get('authState') != 'signed_in'
                or not any(m['id'] == thread.get('model') for m in status.get('models', []))):
            raise ValueError('Model unavailable. Choose an installed model in System Settings → Actions & AI.')

    def _recognize_images(self, thread_id: str, target) -> dict[str, str]:
        """Read text and codes from the images staged for a text model, keyed by staged path.

        Recognition can take seconds, so it runs before the turn and without the lock.
        """
        with self._lock:
            thread = self._find_thread_locked(thread_id)
            if (thread is None or thread['provider'] not in INFERENCE_PROVIDERS or thread.get('running')
                    or (target is not None and target != [thread['provider'], thread.get('model', '')])):
                return {}  # send_prompt reports why
            if self._vision(thread):
                return {}  # Vision takes the selected pixels directly. Never start OCR implicitly.
            if thread.get('_recognizing'):
                raise RuntimeError('Still reading the attached image. Send again when it is done.')
            pending = [str(a['image_path']) for a in thread.get('attachments') or ()
                       if isinstance(a, dict) and a.get('kind') == 'image' and a.get('image_path')
                       and not str(a.get('text') or '').strip()]
            if not pending:
                return {}
            self._require_model_locked(thread)
            thread['_recognizing'] = True
            thread['status'] = 'Reading text in the image on this device…'
        self._broadcast_state()
        found = {}
        try:
            import camera_mcp
            for path in pending:
                try:
                    result = camera_mcp.extract_photo_text_and_codes(Path(path), home_dir=self.home_dir)
                except FileNotFoundError as exc:
                    raise ValueError('The attached image is no longer available. Remove it and attach it again.') from exc
                codes = '\n'.join(f"{c['type']}: {c['data']}" for c in result.get('codes') or ())
                found[path] = '\n\n'.join(filter(None, (str(result.get('text') or '').strip(), codes)))
                if not found[path] and not result.get('ocr_available', True):
                    raise RuntimeError('Text recognition needs the tesseract-ocr package.')
        finally:
            with self._lock:
                thread.pop('_recognizing', None)
                thread['status'] = ''
        return found

    def _inference_sources(self, attachments: list, recognized: dict[str, str], *, asked: bool, vision: bool = False) -> tuple[list, bool]:
        """Return attachments as text for a text model, and whether any of it was read from an image."""
        from local_context import Source

        sources, from_image, empty = [], False, False
        for att in attachments:
            if not isinstance(att, dict):
                continue
            kind, text = str(att.get('kind') or '').strip().lower(), str(att.get('text') or '')
            title = str(att.get('title') or '')
            if kind == 'image' and vision:
                if text.strip():
                    sources.append(Source('recognized_ocr_text', title or 'Image', text, 'image', {}))
                    from_image = True
            elif kind == 'image':
                if att.get('sha256'):
                    self._read_staged(att, MAX_IMAGE_BYTES)
                path = str(att.get('image_path') or '').strip()
                if not text.strip() and not path:
                    raise ValueError('This model accepts text only. Remove the image and attach text instead.')
                if not text.strip() and path not in recognized:
                    raise ValueError('The attached images changed. Review them and send again.')
                text = text.strip() or recognized[path]
                from_image = from_image or bool(text)
                empty = empty or not text
                sources.append(Source(
                    'attached_image', title or 'Image',
                    text or '[No recognizable text or barcodes were found in this image on this device.]',
                    'image', {'name': title or 'Image', 'recognized': 'on-device'}))
            elif kind == 'file':
                from_image |= att.get('source') == 'ocr'
                file_kind = str(att.get('file_kind') or 'text')
                sources.append(Source('attached_file', title or 'File', self._read_staged_text(att), file_kind,
                                      {'name': title or 'File', 'kind': file_kind}))
            elif text:
                from_image |= kind == 'ocr'
                label = title or kind or 'Context'
                sources.append(Source('attached_context', label, text, kind, {'title': label}))
        if empty and not asked and not from_image and all(s.tag == 'attached_image' for s in sources):
            raise ValueError('No recognizable text or codes were found in the attached image. '
                             'Add a prompt or choose a vision-capable agent.')
        return sources, from_image

    def send_prompt(self, thread_id: str, prompt_text: str, *, console_revision=None,
                    console_attachment=None, console_image=None, target=None) -> dict:
        if console_image is not None and (console_revision is None or console_attachment is not None):
            raise ValueError('Review a single image before sending.')
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        mcp = getattr(self.desktop, 'mcp', None) if self.desktop is not None else None
        # A terminal message carries at most one text attachment of its own.
        recognized = self._recognize_images(thread_id, target) if console_revision is None else {}
        with self._lock:
            thread = self._find_thread_locked(thread_id)
            if thread is not None and thread.get('archived'):
                raise ValueError('Restore this conversation before sending a message.')
            if console_revision is not None:
                if thread is None or thread['id'] != thread_id:
                    raise ValueError('Conversation closed. Nothing sent.')
                scope = self._console_scope_locked(thread)
                if scope['problem']:
                    raise ValueError(scope['problem'])
                if scope['revision'] != console_revision:
                    raise ValueError('Conversation or access changed. Review again before sending.')
                if console_image is not None and not scope['vision']:
                    raise ValueError('This agent accepts text only. Use local OCR or choose another agent.')
                # A terminal reply never opts the desktop into MCP.
                if not scope['mcp']:
                    mcp = None
            elif thread is None:
                raise ValueError('Conversation closed. Nothing sent.')
            tid = thread['id']
            if target is not None and target != [thread['provider'], thread.get('model', '')]:
                raise ValueError('The destination changed. Check the provider and model before sending.')
            if self._checkout_busy_locked(thread):
                raise RuntimeError('Wait for the worktree update to finish.')
            if thread.get('running'):
                raise RuntimeError('This thread is already running a turn.')
            voice = self.voice.snapshot(refresh=False)
            if voice['thread_id'] == tid and voice['state'] == 'transcribing':
                raise ValueError('Wait for the transcript or cancel it before sending.')
            clean_prompt = (prompt_text or '').strip()
            attachments = list(thread.get('attachments') or ())
            if console_attachment is not None and console_revision is not None:
                import console_attachments
                attachments = [console_attachments.unpack(console_attachment)]
            if not clean_prompt and not attachments and not console_image:
                raise ValueError('Enter a prompt first.')

            prov_spec = self._provider_spec(thread['provider'])
            if prov_spec['id'] != thread['provider']:
                raise ValueError('Provider unavailable. Nothing sent.')
            inference = thread['provider'] in INFERENCE_PROVIDERS
            asked = bool(clean_prompt) and not _only_mentions(clean_prompt, attachments)
            full_prompt_parts = []
            messages = []
            pixels = console_image or b''
            sources: list = []
            from_image = False
            vision = False
            if inference:
                self._require_model_locked(thread)
                vision = self._vision(thread)
                if pixels and not vision:
                    raise ValueError('Choose a model that supports pictures, or use OCR.')
                if vision:
                    images = [a for a in attachments if a.get('kind') == 'image']
                    if len(images) + bool(pixels) > 1:
                        raise ValueError('Send one picture at a time on this device.')
                    if images:
                        pixels = self._read_staged(images[0], MAX_IMAGE_BYTES)
                        if not pixels:
                            raise ValueError('Choose a valid picture.')
                    if pixels:
                        pixels = _local_png(pixels, 1024)
                messages = self._inference_history(thread['messages'])
                sources, from_image = self._inference_sources(attachments, recognized, asked=asked, vision=vision)
                full_prompt_parts = [_tagged(s.tag, s.text, **s.attrs) for s in sources]
                if console_revision is None:
                    thread.pop('text_only', None)
                if pixels or not self._local_tools(thread, mcp):
                    mcp = None  # a model on this device answers about a picture without tools
            elif thread.get('carry_history') and not thread.get('remote_session_id'):
                history = self._history_block(thread['messages'])
                if history:
                    full_prompt_parts.append(history)
            image_paths: list[str] = []
            for att in () if inference else attachments:
                if not isinstance(att, dict):
                    continue
                att_kind = str(att.get('kind') or '').strip().lower()
                img_path = str(att.get('image_path') or '').strip()
                if att_kind == 'image' and img_path:
                    image_paths.append(img_path)
                    w = int(att.get('width') or 0)
                    h = int(att.get('height') or 0)
                    if w <= 0 or h <= 0:
                        w, h = read_png_dimensions(img_path)
                    sz = int(att.get('size_bytes') or 0)
                    label = str(att.get('title') or (f'Screen Inspect ({w}×{h})' if (w and h) else 'Screen Inspect'))
                    meta_bits = [f'{label} · {att.get("format") or "PNG"}']
                    if sz > 0:
                        meta_bits.append(f'({sz} bytes)')
                    body_lines = [' '.join(meta_bits)]
                    ocr_txt = str(att.get('text') or '').strip()
                    if ocr_txt:
                        body_lines.append(f'Recognized OCR text:\n{ocr_txt}')
                    full_prompt_parts.append(_tagged(
                        'attached_image', '\n'.join(body_lines), path=img_path, width=str(w), height=str(h)))
                elif att_kind == 'file':
                    full_prompt_parts.append(_tagged(
                        'attached_file', self._read_staged_text(att),
                        name=str(att.get('title') or 'File'), kind=str(att.get('file_kind') or 'text')))
                elif att.get('text'):
                    label = str(att.get('title') or att.get('kind') or 'Context')
                    full_prompt_parts.append(_tagged('attached_context', str(att['text']), title=label))
            if asked:
                full_prompt_parts.append(_plain_mentions(clean_prompt, attachments))
            elif inference and pixels:
                full_prompt_parts.append('Describe this image.')
            elif from_image:
                full_prompt_parts.append('Review the attached image text and help with what it says.')
            elif image_paths:
                full_prompt_parts.append('Inspect the attached image and help with what is shown.')
            elif any(isinstance(a, dict) and a.get('file_kind') in ('window', 'event', 'recording', 'note')
                     for a in attachments):
                full_prompt_parts.append('Review the attached context and help with what it contains.')
            elif any(isinstance(a, dict) and a.get('kind') == 'file' for a in attachments):
                full_prompt_parts.append('Review the attached file and help with what it contains.')
            elif inference:
                full_prompt_parts.append('Review the attached context and help with what it contains.')
            full_prompt = '\n\n'.join(full_prompt_parts)
            prov_name = prov_spec.get('name', 'Assistant')

            # A request in Assistant turns desktop tools on, until the person has turned them off.
            # Then they stay off and the reply says so. A model on this computer is offered none;
            # an agent keeps its thread, which its own approvals need, and is refused each tool.
            tools_off = False
            if console_revision is None and mcp is not None and not mcp.config.enabled:
                tools_off = not mcp.turn_on_unless_kept_off()
                if tools_off and inference:
                    mcp = None

            # Console users reviewed exactly one request. Keep those titles offline.
            if not thread['messages'] and console_revision is None:
                status = self._provider_status_locked(thread['provider'])
                thread['title_origin'] = self.titles.origin(prov_spec, status)
            if thread['title'] == 'New Thread':
                if clean_prompt:
                    first_line = _plain_mentions(clean_prompt, attachments, '').splitlines()[0].strip()
                    thread['title'] = _short_title(first_line, 42) or 'New Thread'
                    if first_line:
                        thread['title_pending'] = thread['title']
                elif attachments and isinstance(attachments[0], dict) and attachments[0].get('title'):
                    att_t = str(attachments[0]['title']).strip()
                    thread['title'] = _short_title(att_t, 42)
                    thread['title_pending'] = thread['title']

            fallback_user_label = '(Attached context)'
            if not clean_prompt and attachments and isinstance(attachments[0], dict):
                first_title = str(attachments[0].get('title') or '').strip()
                if first_title:
                    fallback_user_label = f'({first_title})'

            if inference:
                thread.pop('carry_history', None)
            thread['attachments'] = []
            thread.pop('_previews', None)
            thread['draft_text'] = ''
            thread['messages'].append(
                {
                    'id': f'm-{uuid.uuid4().hex[:8]}',
                    'role': 'user',
                    'text': clean_prompt or fallback_user_label,
                    'attached_count': len(attachments) + int(bool(console_image)),
                    'attached_image': bool(pixels or image_paths or any(
                        s.tag == 'attached_image' for s in sources)),
                    'attached_titles': [str(a.get('title') or 'Context') for a in attachments if isinstance(a, dict)],
                    'tools': [],
                }
            )
            mid, mlabel, eff = self._resolve_model_and_effort_locked(
                thread['provider'],
                str(thread.get('model') or ''),
                str(thread.get('effort') or ''),
            )
            thread['model'] = mid
            thread['model_label'] = mlabel
            thread['effort'] = eff
            asst_msg = {
                'id': f'm-{uuid.uuid4().hex[:8]}',
                'role': 'assistant',
                'provider': thread['provider'],
                'model': mid,
                'model_label': mlabel,
                'effort': eff,
                'effort_label': format_effort_label(eff),
                'text': '',
                'thinking': '',
                'tools': [],
                'outcomes': [],
                'error': '',
            }
            if from_image or (inference and pixels):
                import local_context
                asst_msg['provenance'] = local_context.provenance(
                    recognized=from_image, vision=bool(pixels), offline=thread['provider'] == 'local')
            if tools_off:
                asst_msg['provenance'] = ' · '.join(filter(None, (asst_msg.get('provenance'), TOOLS_OFF_LINE)))
            thread['messages'].append(assistant_timeline.begin(asst_msg))
            # Keep the local draft for retry until the worker completes.
            # Console attachments have a separate lifetime and review flow.
            if console_revision is None:
                thread['_retry_draft'] = (prompt_text, attachments)
            thread['running'] = True
            thread['status'] = 'Starting…'
            assistant_streams.doing(thread, 'starting')
            thread['updated_at'] = time.time()

            handle = BaseTurnHandle()
            self._turn_handles[tid] = handle

            thread_title = thread['title']

            mcp_token, mcp_sock = self._register_turn_tools_locked(mcp, tid, asst_msg['id'], handle)

            full_acc = not inference and thread.get('mode') == 'full_access'
            cwd = str(self.home_dir) if full_acc else str(thread.get('cwd') or (self._scratch_root() / tid))
            Path(cwd).mkdir(parents=True, exist_ok=True)
            attached_dirs = list(thread.get('attached_folders') or ())
            if full_acc and str(self.home_dir) not in attached_dirs:
                attached_dirs = [str(self.home_dir), *attached_dirs]
            for img_p in image_paths:
                img_dir = str(Path(img_p).parent)
                if img_dir and img_dir != cwd and img_dir not in attached_dirs:
                    attached_dirs.append(img_dir)
                staged_dirs = thread.setdefault('_staged_image_dirs', [])
                if img_dir and img_dir not in staged_dirs:
                    staged_dirs.append(img_dir)

            ext_servers = [] if inference else self.active_external_mcp_servers()
            if ext_servers:
                asst_msg['external_mcp_ids'] = [s['id'] for s in ext_servers]
            extra = {}
            if 'open_app_ids' in TurnRequest.__dataclass_fields__:
                extra['open_app_ids'] = self._open_desktop_app_ids()
            turn_req = TurnRequest(
                prompt=full_prompt,
                from_console=console_revision is not None,
                image=pixels,
                cwd=cwd,
                history=messages,
                attached_folders=attached_dirs if not inference or (thread['provider'] == 'local' and not pixels
                                                                 and not self._pictures_only(thread)) else [],
                full_access=full_acc,
                mcp_command='' if inference and not mcp_token else resolve_lumen_mcp_command(),
                mcp_session_token=mcp_token,
                mcp_socket_path=mcp_sock,
                remote_session_id=str(thread.get('remote_session_id') or ''),
                model=mid,
                effort=eff,
                image_paths=image_paths,
                external_mcp_servers=ext_servers,
                **extra,
            )
            thread.pop('turn_recovery', None)
            if self.personal and console_revision is None and not ext_servers and not image_paths:
                if not (thread.get('schedule') or {}).get('awaiting_result'):
                    scope = self._recovery_scope_locked(thread, prov_spec, turn_req)
                    if scope:
                        thread['turn_recovery'] = dict(message=asst_msg['id'], scope=scope)
            # Text models get the attachments again as sources, to fit them into a small context.
            fit = dict(sources=sources, request=full_prompt_parts[-1], recognized=from_image) if inference else {}
            self._save_threads_locked()
            name_chat = bool(thread.get('title_pending'))

        self.activities.upsert(tid, f'{prov_name} · {thread_title}', 'Working…')
        self._broadcast_state()
        self._pool.submit(self._run_turn_worker, tid, prov_spec, turn_req, handle, asst_msg['id'], **fit)
        if name_chat:
            self.titles.request()
        return {'ok': True, 'thread_id': tid}

    def _register_turn_tools_locked(self, mcp, tid, message_id, handle):
        if mcp is None:
            return '', ''
        token = mcp.register_session(
            thread_id=tid,
            mode_getter=lambda: self._get_thread_mode(tid),
            folders_getter=lambda: self._get_thread_allowed_folders(tid),
            permission_requester=lambda title, detail='', tool_name='': self._request_recovery_permission(
                tid, title, detail, tool_name, handle),
            question_requester=lambda question, options, allow_custom=True: self._recovery_question(
                tid, question, options, allow_custom, handle),
            outcome_recorder=lambda outcome: self._record_turn_outcome(tid, message_id, outcome),
        )
        self._mcp_tokens[tid] = token
        return token, str(mcp.socket_path)

    def _block_turn_recovery(self, tid, handle):
        with self._lock:
            thread = self._find_thread_locked(tid)
            if thread and self._turn_handles.get(tid) is handle and thread.get('turn_recovery'):
                thread['turn_recovery']['blocked'] = True
                return self._save_threads_locked() is not False
        return True

    def _request_recovery_permission(self, tid, title, detail, tool_name, handle):
        if not self._block_turn_recovery(tid, handle):
            return False
        return self._request_thread_permission(tid, title, detail, tool_name, turn=handle)

    def _recovery_question(self, tid, question, options, allow_custom, handle):
        if not self._block_turn_recovery(tid, handle):
            return {'answered': False, 'cancelled': True}
        return self._request_thread_question(
            tid, question=question, options=options, allow_custom=allow_custom, turn=handle)

    def _recovery_scope_locked(self, thread, spec, req):
        """Bind continuation to the provider, account, model, mode, folders and tools."""
        provider = thread['provider']
        if spec['id'] != provider or provider not in assistant_streams.RECOVERY_CREDENTIALS:
            return ''
        status = self._provider_status_locked(provider)
        if status.get('authState') != 'signed_in' or not status.get('binaryPath'):
            return ''
        account = assistant_streams.recovery_account(self.home_dir, provider)
        if not account and not assistant_drivers.test_mode_enabled():
            return ''
        folders = []
        for directory in dict.fromkeys((req.cwd, *req.attached_folders)):
            try:
                path = Path(directory).resolve(strict=True)
                identity = path.stat()
                if not path.is_dir():
                    return ''
                folders.append([directory, str(path), identity.st_dev, identity.st_ino])
            except (OSError, RuntimeError):
                return ''
        mcp = getattr(self.desktop, 'mcp', None) if self.desktop is not None else None
        tools = dict(vars(mcp.config)) if mcp is not None else {}
        scope = [spec, status['binaryPath'], status.get('version'), account, req.model, req.effort,
                 req.full_access, folders, req.mcp_command, self.config.full_access_default, tools,
                 thread.get('mode'), thread.get('cwd'), thread.get('attached_folders'),
                 thread.get('model'), thread.get('effort')]
        return hashlib.sha256(json.dumps(scope, sort_keys=True).encode()).hexdigest()

    def _resume_interrupted_turns(self):
        with self._lock:
            self._resume_deferred = False
            if self._stopped or not self._clients:
                return
            if self._presentation_hidden or self.lock_path.exists():
                self._resume_deferred = True
                return
            for thread in self.threads:
                recovery = thread.get('turn_recovery')
                if not isinstance(recovery, dict) or not recovery.get('paused'):
                    continue
                if thread.get('running'):
                    # Quit is still settling. The worker retries after its process and tools exit.
                    thread['_resume_when_paused'] = True
                    continue
                resumed = self._resume_turn_locked(thread, recovery)
                if not resumed:
                    thread.pop('turn_recovery', None)
                    assistant_streams.show_interrupted(thread)
                    self._save_threads_locked()
        self._broadcast_state()

    def _resume_turn_locked(self, thread, recovery):
        import console_policy

        tid = thread['id']
        messages = thread['messages']
        if (self._thread_busy_locked(thread) or thread.get('archived') or not messages
                or messages[-1]['id'] != recovery.get('message') or recovery.get('blocked')
                or recovery.get('claimed') or not recovery.get('sid')
                or recovery['sid'] != thread.get('remote_session_id')
                or assistant_streams.live_agent(recovery.get('process'))
                or self.active_external_mcp_servers() or console_policy.local_only()):
            return False
        spec = self._provider_spec(thread['provider'])
        mcp = getattr(self.desktop, 'mcp', None) if self.desktop is not None else None
        full_access = thread.get('mode') == 'full_access'
        cwd = str(self.home_dir) if full_access else str(thread.get('cwd') or (self._scratch_root() / tid))
        folders = list(thread.get('attached_folders') or ())
        if full_access and str(self.home_dir) not in folders:
            folders.insert(0, str(self.home_dir))
        req = TurnRequest(
            prompt=assistant_streams.RECOVERY_PROMPT, cwd=cwd, attached_folders=folders,
            full_access=full_access, mcp_command=resolve_lumen_mcp_command(),
            remote_session_id=recovery['sid'], model=thread.get('model', ''), effort=thread.get('effort', ''),
            open_app_ids=self._open_desktop_app_ids(), recovering=True,
        )
        if not recovery.get('scope') or recovery['scope'] != self._recovery_scope_locked(thread, spec, req):
            return False

        previous = messages[-1]
        message = {key: previous[key] for key in
                   ('role', 'provider', 'model', 'model_label', 'effort', 'effort_label') if key in previous}
        message.update(id=f'm-{uuid.uuid4().hex[:8]}', text='', thinking='', tools=[], outcomes=[], error='')
        assistant_timeline.begin(message)
        # Commit the claim before dispatch. A crash during continuation must never replay it.
        thread['turn_recovery'] = dict(recovery, paused=False, claimed=True, message=message['id'])
        messages.append(message)
        thread.update(running=True, status='Resuming…', updated_at=time.time())
        assistant_streams.doing(thread, 'resuming')
        if self._save_threads_locked() is False:
            messages.pop()
            thread.update(running=False, turn_recovery=recovery)
            return False

        handle = BaseTurnHandle()
        self._turn_handles[tid] = handle
        req.mcp_session_token, req.mcp_socket_path = self._register_turn_tools_locked(
            mcp, tid, message['id'], handle)
        self.activities.upsert(tid, f'{spec["name"]} · {thread["title"]}', 'Resuming…')
        self._pool.submit(self._run_turn_worker, tid, spec, req, handle, message['id'])
        return True

    def _get_thread_mode(self, thread_id: str) -> str:
        with self._lock:
            t = self._find_thread_locked(thread_id)
            if t is not None:
                return str(t.get('mode') or 'safe')
        return 'full_access' if self.config.full_access_default else 'safe'

    def _get_thread_allowed_folders(self, thread_id: str) -> list[str]:
        with self._lock:
            t = self._find_thread_locked(thread_id)
            if t is not None:
                roots = []
                cwd = str(t.get('cwd') or '').strip()
                if cwd:
                    roots.append(cwd)
                for f in t.get('attached_folders') or ():
                    if isinstance(f, str) and f.strip() and f not in roots:
                        roots.append(f)
                for f in t.get('_staged_image_dirs') or ():
                    if isinstance(f, str) and f.strip() and f not in roots:
                        roots.append(f)
                return roots
        return []

    def _wait_to_ask_locked(self, thread_id: str, turn: BaseTurnHandle) -> dict | None:
        """The conversation once nothing else is being asked in it, or None when the turn is over.

        An agent may ask for several things at once. Each question waits for the one before it.
        """
        while True:
            t = self._find_thread_locked(thread_id)
            if (t is None or not t.get('running') or turn is not self._turn_handles.get(thread_id)
                    or turn._cancel_event.is_set()):
                return None
            if not t.get('pending_approval') and not t.get('pending_question'):
                return t
            self._asked.wait(0.5)  # also notices a turn that was stopped

    def _attention_notice(self, tid, request, *, approval=False, clear=False):
        """Keep protected chat text, filenames and commands out of notification history."""
        store = getattr(self.desktop, 'notifications', None)
        if not callable(getattr(store, 'shell_notice', None)):
            return
        key = 'assistant:' + request
        if clear:
            self._run_on_desktop_main(lambda: store.clear_notice(key))
            return

        def waiting():
            with self._lock:
                waiter = (self._approval_waiters if approval else self._question_waiters).get(request)
                return (waiter and not self._stopped and not waiter[0].is_set()
                        and time.monotonic() < waiter[1]['expires']
                        and self._turn_handles.get(tid) is waiter[1]['turn']
                        and not waiter[1]['turn']._cancel_event.is_set())

        def open_chat():
            if waiting() and not self._presentation_hidden and not self.lock_path.exists():
                self.show(thread_id=tid)

        def post():
            from notifications import ASSISTANT
            if waiting():
                store.shell_notice(key, source=ASSISTANT, level='attention', action='Open Chat',
                                   summary='Approval needed' if approval else 'Question for you',
                                   body='Open the chat to review the request.' if approval else
                                        'Your answer is needed to continue.', opens=open_chat)

        self._run_on_desktop_main(post)

    def _request_thread_permission(self, thread_id: str, title: str, detail: str = '',
                                   tool_name: str = '', *, turn: BaseTurnHandle) -> bool:
        with self._lock:
            t = self._wait_to_ask_locked(thread_id, turn)
            if t is None:
                return False
            if t.get('mode') == 'full_access':
                return True
            allowed_tools: set[str] = t.setdefault('_thread_allowed_tools', set())
            if tool_name and tool_name in allowed_tools:
                return True
            req_id = f'perm-{uuid.uuid4().hex}'
            ev = threading.Event()
            box = dict(turn=turn, expires=time.monotonic() + 300)
            self._approval_waiters[req_id] = (ev, box)
            t['pending_approval'] = {
                'id': req_id,
                'title': title,
                'detail': detail,
                'tool_name': tool_name,
                'asked_at': time.time(),  # the row's age while it waits, whatever else happens
            }
            t['status'] = 'Needs approval'
            self._save_threads_locked()  # the row's age is that of the request, restart or not
            prov_name = self._provider_spec(t['provider']).get('name', 'Assistant')
            t_title = t['title']

        self.activities.upsert(thread_id, f'{prov_name} · {t_title}', 'Needs approval')
        self._broadcast_state()

        self._attention_notice(thread_id, req_id, approval=True)
        approved = False
        if ev.wait(300.0):
            decision = str(box.get('decision') or 'deny')
            approved = decision in ('allow_once', 'allow_thread')
            if decision == 'allow_thread' and tool_name:
                with self._lock:
                    t2 = self._find_thread_locked(thread_id)
                    if t2 is not None:
                        t2.setdefault('_thread_allowed_tools', set()).add(tool_name)

        with self._lock:
            self._approval_waiters.pop(req_id, None)
            self._asked.notify_all()
            t3 = self._find_thread_locked(thread_id)
            if t3 is not None and (t3.get('pending_approval') or {}).get('id') == req_id:
                t3['pending_approval'] = None
                t3['status'] = 'Working…' if approved else 'Permission denied'
                assistant_streams.doing(t3, 'working' if approved else 'denied')
                self._save_threads_locked()
                prov_name = self._provider_spec(t3['provider']).get('name', 'Assistant')
                self.activities.upsert(thread_id, f'{prov_name} · {t3["title"]}', t3['status'])
        self._attention_notice(thread_id, req_id, clear=True)
        self._broadcast_state()
        return approved

    def resolve_approval(self, thread_id: str, approval_id: str, decision: str) -> bool:
        with self._lock:
            t = self._find_thread_locked(thread_id)
            waiter = self._approval_waiters.get(approval_id)
            if (t is None or (t.get('pending_approval') or {}).get('id') != approval_id
                    or waiter is None or waiter[0].is_set() or time.monotonic() >= waiter[1]['expires']
                    or waiter[1]['turn'] is not self._turn_handles.get(t['id'])
                    or decision not in ('allow_once', 'allow_thread', 'deny')):
                return False
            ev, box = waiter
            box['decision'] = decision
            ev.set()
            return True

    def _request_thread_question(
        self,
        thread_id: str,
        *,
        question: str,
        options: list[str],
        allow_custom: bool = True,
        turn: BaseTurnHandle,
    ) -> dict:
        clean_q = str(question or '').strip()[:400]
        clean_opts = [str(o).strip()[:120] for o in (options or ()) if str(o).strip()][:5]
        if not clean_q or len(clean_opts) < 2:
            return {'answered': False, 'cancelled': True}
        with self._lock:
            t = self._wait_to_ask_locked(thread_id, turn)
            if t is None:
                return {'answered': False, 'cancelled': True}
            q_id = f'ask-{uuid.uuid4().hex}'
            ev = threading.Event()
            box = dict(
                turn=turn,
                expires=time.monotonic() + 300,
                options=clean_opts,
                allow_custom=bool(allow_custom),
            )
            self._question_waiters[q_id] = (ev, box)
            t['pending_question'] = {
                'id': q_id,
                'question': clean_q,
                'options': clean_opts,
                'allow_custom': bool(allow_custom),
                'asked_at': time.time(),
            }
            t['status'] = 'Needs answer'
            self._save_threads_locked()
            prov_name = self._provider_spec(t['provider']).get('name', 'Assistant')
            t_title = t['title']

        self.activities.upsert(thread_id, f'{prov_name} · {t_title}', 'Needs answer')
        self._broadcast_state()

        self._attention_notice(thread_id, q_id)
        result: dict = {'answered': False, 'cancelled': True}
        if ev.wait(300.0) and box.get('answered'):
            result = {
                'answered': True,
                'answer': str(box.get('answer') or ''),
                'custom': bool(box.get('custom', False)),
            }
            if not result['custom'] and 'selected_index' in box:
                result['selected_index'] = int(box['selected_index'])

        with self._lock:
            self._question_waiters.pop(q_id, None)
            self._asked.notify_all()
            t3 = self._find_thread_locked(thread_id)
            if t3 is not None and (t3.get('pending_question') or {}).get('id') == q_id:
                t3['pending_question'] = None
                t3['status'] = 'Working…' if result.get('answered') else 'Question skipped'
                assistant_streams.doing(t3, 'working' if result.get('answered') else 'skipped')
                self._save_threads_locked()
                prov_name = self._provider_spec(t3['provider']).get('name', 'Assistant')
                self.activities.upsert(thread_id, f'{prov_name} · {t3["title"]}', t3['status'])
        self._attention_notice(thread_id, q_id, clear=True)
        self._broadcast_state()
        return result

    def resolve_question(
        self,
        thread_id: str,
        question_id: str,
        *,
        option_index: int | None = None,
        custom_text: str | None = None,
        cancel: bool = False,
    ) -> bool:
        with self._lock:
            t = self._find_thread_locked(thread_id)
            waiter = self._question_waiters.get(question_id)
            if (t is None or (t.get('pending_question') or {}).get('id') != question_id
                    or waiter is None or waiter[0].is_set() or time.monotonic() >= waiter[1]['expires']
                    or waiter[1]['turn'] is not self._turn_handles.get(t['id'])):
                return False
            ev, box = waiter
            opts = list(box.get('options') or ())
            if cancel:
                box['answered'] = False
            elif option_index is not None and 0 <= int(option_index) < len(opts):
                idx = int(option_index)
                box['answered'] = True
                box['answer'] = opts[idx]
                box['selected_index'] = idx
                box['custom'] = False
            elif custom_text is not None and box.get('allow_custom', True) and str(custom_text).strip():
                box['answered'] = True
                box['answer'] = str(custom_text).strip()[:1000]
                box['custom'] = True
            else:
                return False
            ev.set()
            return True

    def _record_turn_outcome(self, thread_id: str, msg_id: str, outcome: dict) -> None:
        if not isinstance(outcome, dict) or not outcome.get('label') or not outcome.get('action'):
            return
        changed = False
        with self._lock:
            t = self._find_thread_locked(thread_id)
            if t is None:
                return
            for m in reversed(t['messages']):
                if m['id'] != msg_id:
                    continue
                outcomes = m.setdefault('outcomes', [])
                # One Clip chip per recording. It opens the latest cited range.
                clip = next((x for x in outcomes if x['action'] == 'open_clip' and x['path'] == outcome.get('path')),
                            None) if outcome['action'] == 'open_clip' else None
                if clip is not None:
                    cited = {k: outcome[k] for k in ('start_seconds', 'end_seconds') if k in outcome}
                    changed = any(clip.get(k) != v for k, v in cited.items())
                    clip.update(cited)
                    break
                if len(outcomes) >= 4:
                    break
                dedup_key = (
                    str(outcome.get('action') or ''),
                    str(outcome.get('app') or ''),
                    str(outcome.get('path') or ''),
                    str(outcome.get('page') or ''),
                    str(
                        outcome.get('article_id')
                        or outcome.get('recording_id')
                        or outcome.get('note_id')
                        or outcome.get('event_id')
                        or outcome.get('contact_id')
                        or outcome.get('message_id')
                        or outcome.get('session_id')
                        or outcome.get('word')
                        or outcome.get('family')
                        or outcome.get('timestamp')
                        or outcome.get('package')
                        or outcome.get('query')
                        or ''
                    ),
                )
                already = any(
                    (
                        str(x.get('action') or ''),
                        str(x.get('app') or ''),
                        str(x.get('path') or ''),
                        str(x.get('page') or ''),
                        str(
                            x.get('article_id')
                            or x.get('recording_id')
                            or x.get('note_id')
                            or x.get('event_id')
                            or x.get('contact_id')
                            or x.get('message_id')
                            or x.get('session_id')
                            or x.get('word')
                            or x.get('family')
                            or x.get('package')
                            or x.get('query')
                            or ''
                        ),
                    ) == dedup_key
                    for x in outcomes
                )
                if not already:
                    entry = dict(outcome)
                    entry['id'] = f'out-{len(outcomes) + 1}'
                    outcomes.append(entry)
                    changed = True
                break
        if changed:
            self._broadcast_state()

    def _run_on_desktop_main(self, fn) -> None:
        if self.desktop is None:
            return
        if GLib is not None and threading.current_thread() is not threading.main_thread():
            GLib.idle_add(lambda: (fn(), False)[1])
        else:
            fn()

    def activate_outcome(self, thread_id: str, outcome: dict) -> dict:
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        if not isinstance(outcome, dict):
            return {'ok': False, 'error': 'Invalid outcome action.'}
        from lumen_mcp import asks

        mcp = getattr(self.desktop, 'mcp', None)
        get_context, perform = asks(mcp)
        action = str(outcome.get('action') or '').strip()
        raw_path = str(outcome.get('path') or '').strip()

        if action in ('open_editor', 'open_preview', 'reveal_file', 'open_files'):
            if not raw_path or not Path(raw_path).exists():
                msg = f"File is no longer at {Path(raw_path).name if raw_path else 'that location'}."
                return {'ok': False, 'error': msg}
            if action == 'open_editor':
                self._run_on_desktop_main(lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('Editor', args=[raw_path]))
                return {'ok': True, 'action': action, 'path': raw_path}
            if action == 'open_preview':
                raw_pg = outcome.get('page')
                pg = int(raw_pg) if isinstance(raw_pg, (int, float)) and int(raw_pg) > 0 else 0
                find_q = str(outcome.get('find') or '').strip()
                if pg > 0 or find_q:
                    perf_args = {'path': raw_path, 'user_open': True}
                    if pg > 0:
                        perf_args['page'] = pg
                    if find_q:
                        perf_args['find'] = find_q
                    res = perform('org.lumenstep.preview', 'open_page', perf_args)
                    if isinstance(res, dict) and res.get('ok'):
                        return {'ok': True, 'action': action, 'path': raw_path, 'page': pg}
                if pg > 0 or find_q:
                    cli_args = ['-Document', raw_path]
                    if pg > 0:
                        cli_args.extend(['-Page', str(pg)])
                    if find_q:
                        cli_args.extend(['-Find', find_q])
                    self._run_on_desktop_main(
                        lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('Preview', args=cli_args)
                    )
                    return {'ok': True, 'action': action, 'path': raw_path, 'page': pg}
                self._run_on_desktop_main(lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('Preview', args=[raw_path]))
                return {'ok': True, 'action': action, 'path': raw_path}
            if action == 'open_files':
                res = perform('org.lumenstep.files', 'open_folder', {'path': raw_path})
                if isinstance(res, dict) and res.get('ok'):
                    if outcome.get('names'):
                        perform('org.lumenstep.files', 'select_items', {'names': outcome['names']})
                    return {'ok': True, 'action': action, 'path': raw_path}
                self._run_on_desktop_main(lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('Files', args=[raw_path]))
                return {'ok': True, 'action': action, 'path': raw_path}
            res = perform('org.lumenstep.files', 'reveal', {'path': raw_path})
            if isinstance(res, dict) and res.get('ok'):
                return {'ok': True, 'action': action, 'path': raw_path}
            self._run_on_desktop_main(lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('Files', args=['--select', raw_path]))
            return {'ok': True, 'action': action, 'path': raw_path}

        if action == 'open_note':
            import notes_mcp
            try:
                return notes_mcp.dispatch('notes_open', {'id': outcome.get('note_id')})
            except (OSError, RuntimeError, ValueError) as error:
                return {'ok': False, 'error': str(error)}

        if action == 'open_activity':
            q = str(outcome.get('query') or '').strip()
            if q:
                res = perform('org.lumenstep.activity', 'set_filter', {'query': q})
                if isinstance(res, dict) and res.get('ok'):
                    return {'ok': True, 'action': action, 'query': q}
            self._run_on_desktop_main(
                lambda: self.desktop and hasattr(self.desktop, 'open')
                and self.desktop.open('Activity Monitor', args=(['-Search', q] if q else None))
            )
            return {'ok': True, 'action': action, 'query': q}

        if action == 'open_store':
            from system_mcp import check_package_name

            try:
                pkg = check_package_name(outcome.get('package'))
            except ValueError as exc:
                return {'ok': False, 'error': str(exc)}
            res = perform('org.lumenstep.store', 'open_package', {'package': pkg})
            if isinstance(res, dict):
                if not res.get('ok'):
                    raise RuntimeError(str(res.get('error') or 'Store could not open this package.'))
                return {'ok': True, 'action': action, 'package': pkg}
            self._run_on_desktop_main(
                lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('Store', args=['-Package', pkg])
            )
            return {'ok': True, 'action': action, 'package': pkg}

        if action == 'open_reader':
            aid = str(outcome.get('article_id') or '').strip()
            q = str(outcome.get('query') or outcome.get('title') or '').strip()
            if aid or q:
                res = perform('org.lumenstep.reader', 'open_article', {'article_id': aid, 'query': q})
                if isinstance(res, dict) and res.get('ok'):
                    return {'ok': True, 'action': action, 'article_id': aid or q}
            sel = aid or q
            self._run_on_desktop_main(
                lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('Reader', args=(['-SelectArticle', sel] if sel else None))
            )
            return {'ok': True, 'action': action, 'article_id': sel}

        if action == 'open_recorder':
            rid = str(outcome.get('recording_id') or '').strip()
            q = str(outcome.get('query') or outcome.get('title') or '').strip()
            raw_seek = outcome.get('seek_seconds')
            has_seek = isinstance(raw_seek, (int, float)) and not isinstance(raw_seek, bool)
            if rid or q or has_seek:
                perf_args: dict = {}
                if rid:
                    perf_args['recording_id'] = rid
                if q:
                    perf_args['query'] = q
                if has_seek:
                    perf_args['seek_seconds'] = float(raw_seek)
                res = perform('org.lumenstep.recorder', 'open_recording', perf_args)
                if isinstance(res, dict) and res.get('ok'):
                    return {'ok': True, 'action': action, 'recording_id': rid or q}
            sel = rid or q
            cli_args: list[str] = []
            if sel:
                cli_args.extend(['-SelectRecording', sel])
            if has_seek:
                cli_args.extend(['-SeekSeconds', f'{max(0.0, float(raw_seek)):.2f}'])
            self._run_on_desktop_main(
                lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('Recorder', args=(cli_args or None))
            )
            return {'ok': True, 'action': action, 'recording_id': sel}

        if action == 'open_clip':
            from lumen_mcp import is_protected_credential_path, open_clip_window

            error = ''
            if not raw_path or not Path(raw_path).is_file():
                error = f"File is no longer at {Path(raw_path).name if raw_path else 'that location'}."
            elif is_protected_credential_path(raw_path, home=self.home_dir):
                return {'ok': False, 'error': 'Access to credential directories is blocked.'}
            else:
                start, end = (
                    float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and 0 <= v < float('inf') else None
                    for v in (outcome.get('start_seconds'), outcome.get('end_seconds'))
                )
                try:
                    open_clip_window(Path(raw_path).resolve(), start, end, perform=perform)
                except (OSError, RuntimeError) as exc:
                    error = str(exc)
            if error:
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = error
                self._broadcast_state()
                return {'ok': False, 'error': error}
            return {'ok': True, 'action': action, 'path': raw_path}

        if action in ('open_calendar', 'open_contacts', 'open_mail'):
            import recall

            class _MainDesktopProxy:
                def __init__(self, broker):
                    self._broker = broker
                    self.mcp = mcp

                def open(self, app_name, args=None):
                    self._broker._run_on_desktop_main(
                        lambda: self._broker.desktop
                        and hasattr(self._broker.desktop, 'open')
                        and self._broker.desktop.open(app_name, args=args)
                    )

            res = recall.activate_deep_link_outcome(
                outcome,
                desktop=_MainDesktopProxy(self) if self.desktop is not None else None,
                mcp=mcp,
                lock_path=self.lock_path,
            )
            if not res.get('ok') and res.get('error'):
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = str(res['error'])
                self._broadcast_state()
            return res

        if action == 'open_terminal':
            import terminal_mcp

            class _TerminalDesktopProxy:
                def __init__(self, broker):
                    self._broker = broker

                def open(self, app_name, args=None):
                    self._broker._run_on_desktop_main(
                        lambda: self._broker.desktop
                        and hasattr(self._broker.desktop, 'open')
                        and self._broker.desktop.open(app_name, args=args)
                    )

            res = terminal_mcp.activate_terminal_outcome(
                outcome,
                desktop=_TerminalDesktopProxy(self) if self.desktop is not None else None,
                mcp=mcp,
            )
            if not res.get('ok') and res.get('error'):
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = str(res['error'])
                self._broadcast_state()
            return res

        if action == 'open_listen_timestamp':
            import listen_mcp
            from lumen_mcp import is_protected_credential_path

            if raw_path and is_protected_credential_path(raw_path, home=self.home_dir):
                return {'ok': False, 'error': 'Access to credential directories is blocked.'}
            res = listen_mcp.activate_listen_outcome(
                outcome,
                get_context=get_context,
                perform=perform,
                launch=lambda argv: self._run_on_desktop_main(
                    lambda: self.desktop
                    and hasattr(self.desktop, 'open')
                    and self.desktop.open('Listen', args=argv)
                ),
                home_dir=self.home_dir,
                is_locked=lambda: self.lock_path.exists(),
            )
            if not res.get('ok') and res.get('error'):
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = str(res['error'])
                self._broadcast_state()
            return res

        if action == 'open_camera':
            import camera_mcp
            from lumen_mcp import is_protected_credential_path

            if raw_path and is_protected_credential_path(raw_path, home=self.home_dir):
                return {'ok': False, 'error': 'Access to credential directories is blocked.'}
            res = camera_mcp.activate_camera_outcome(
                outcome,
                get_context=get_context,
                perform=perform,
                launch=lambda argv: self._run_on_desktop_main(
                    lambda: self.desktop
                    and hasattr(self.desktop, 'open')
                    and self.desktop.open('Camera', args=argv)
                ),
                is_locked=lambda: self.lock_path.exists(),
            )
            if not res.get('ok') and res.get('error'):
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = str(res['error'])
                self._broadcast_state()
            return res

        if action == 'open_gorm':
            from lumen_mcp import is_protected_credential_path
            import project_studio

            if raw_path and is_protected_credential_path(raw_path, home=self.home_dir):
                return {'ok': False, 'error': 'Access to credential directories is blocked.'}

            def _launch_gorm(argv):
                if mcp is not None and hasattr(mcp, '_launch_native_app'):
                    return mcp._launch_native_app('Interface Builder', argv, fallback_script='gorm/start')
                if self.desktop is not None and hasattr(self.desktop, 'open'):
                    self._run_on_desktop_main(lambda: self.desktop.open('Interface Builder', args=argv))
                    return True
                return False

            res = project_studio.activate_gorm_outcome(
                outcome,
                get_context=get_context,
                perform=perform,
                launch=_launch_gorm,
                home_dir=self.home_dir,
                is_locked=lambda: self.lock_path.exists(),
            )
            if not res.get('ok') and res.get('error'):
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = str(res['error'])
                self._broadcast_state()
            return res

        if action in ('open_dictionary', 'open_fonts'):
            import reference_mcp

            def _launch_ref(app_name, argv):
                if mcp is not None and hasattr(mcp, '_launch_native_app'):
                    return mcp._launch_native_app(app_name, argv, fallback_script=f'{app_name.lower()}/start')
                if self.desktop is not None and hasattr(self.desktop, 'open'):
                    self._run_on_desktop_main(lambda: self.desktop.open(app_name, args=(argv or None)))
                    return True
                return False

            res = reference_mcp.activate_reference_outcome(
                outcome,
                perform=perform,
                launch=_launch_ref,
                is_locked=lambda: self.lock_path.exists(),
            )
            if not res.get('ok') and res.get('error'):
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = str(res['error'])
                self._broadcast_state()
            return res

        if action == 'focus_app':
            app_name = str(outcome.get('app') or '').strip()
            allowed_apps = {
                'Editor': ('LumenEditor', 'org.lumenstep.editor'),
                'Notes': ('LumenNotes', 'org.lumenstep.notes'),
                'Files': ('LumenFiles', 'org.lumenstep.files'),
                'Mail': ('LumenMail', 'org.lumenstep.mail'),
                'Calendar': ('LumenCalendar', 'org.lumenstep.calendar'),
                'Contacts': ('LumenContacts', 'org.lumenstep.contacts'),
                'Preview': ('LumenPreview', 'org.lumenstep.preview'),
                'Listen': ('LumenListen', 'org.lumenstep.music'),
                'Reader': ('LumenReader', 'org.lumenstep.reader'),
                'Recorder': ('LumenRecorder', 'org.lumenstep.recorder'),
                'Watch': ('LumenWatch', 'org.lumenstep.tv'),
                'Terminal': ('LumenTerminal', 'org.lumenstep.terminal'),
                'ProjectCenter': ('ProjectCenter', 'org.lumenstep.projectcenter'),
                'Interface Builder': ('InterfaceBuilder', 'org.lumenstep.gorm'),
                'Camera': ('LumenCamera', 'org.lumenstep.camera'),
                'Dictionary': ('LumenDictionary', 'org.lumenstep.dictionary'),
                'Fonts': ('LumenFonts', 'org.lumenstep.fonts'),
            }
            if app_name not in allowed_apps:
                return {'ok': False, 'error': f'Unsupported app target: {app_name}'}

            def _focus_or_open():
                if self.desktop is None:
                    return
                if hasattr(self.desktop, '_running_windows') and hasattr(self.desktop, 'focus_window'):
                    for aid in allowed_apps[app_name]:
                        wins = self.desktop._running_windows(aid)
                        if isinstance(wins, list) and wins:
                            pick = getattr(self.desktop, '_pick_window', None)
                            target = pick(wins) if callable(pick) else wins[0]
                            if target is not None:
                                self.desktop.focus_window(target)
                                return
                if hasattr(self.desktop, 'open'):
                    self.desktop.open(app_name)

            self._run_on_desktop_main(_focus_or_open)
            return {'ok': True, 'action': action, 'app': app_name}

        if action == 'open_projectcenter':
            from lumen_mcp import is_protected_credential_path
            import project_studio

            if not raw_path or not Path(raw_path).exists():
                msg = f"Project is no longer at {Path(raw_path).name if raw_path else 'that location'}."
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = msg
                self._broadcast_state()
                return {'ok': False, 'error': msg}
            try:
                checked = project_studio.normalize_project_dir_arg(raw_path, home_dir=self.home_dir)
            except ValueError as exc:
                return {'ok': False, 'error': str(exc)}
            if is_protected_credential_path(checked, home=self.home_dir):
                return {'ok': False, 'error': 'Access to credential directories is blocked.'}
            opt_file = str(outcome.get('file') or '').strip()
            raw_ln = outcome.get('line')
            ln = int(raw_ln) if isinstance(raw_ln, (int, float)) and not isinstance(raw_ln, bool) and int(raw_ln) > 0 else 0
            perf_args: dict = {'path': str(checked)}
            if opt_file:
                perf_args['file'] = opt_file
            if ln > 0:
                perf_args['line'] = ln
            res = perform('org.lumenstep.projectcenter', 'open_project', perf_args)
            if isinstance(res, dict) and res.get('ok'):
                return {'ok': True, 'action': action, 'path': str(checked)}
            self._run_on_desktop_main(
                lambda: self.desktop and hasattr(self.desktop, 'open') and self.desktop.open('ProjectCenter', args=[str(checked)])
            )
            return {'ok': True, 'action': action, 'path': str(checked)}

        if action == 'launch_project_app':
            from lumen_mcp import is_protected_credential_path
            import project_studio

            target_str = raw_path or str(outcome.get('project_path') or '').strip()
            if not target_str or not Path(target_str).exists():
                msg = f"Application binary is no longer at {Path(target_str).name if target_str else 'that location'}."
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = msg
                self._broadcast_state()
                return {'ok': False, 'error': msg}
            try:
                checked = project_studio.reject_symlinks_in_path(target_str, home_dir=self.home_dir)
            except ValueError as exc:
                return {'ok': False, 'error': str(exc)}
            if is_protected_credential_path(checked, home=self.home_dir):
                return {'ok': False, 'error': 'Access to credential directories is blocked.'}
            try:
                launch_res = project_studio.launch_lumenkit_app(checked, home_dir=self.home_dir)
            except FileNotFoundError as exc:
                msg = str(exc)
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    if t is not None:
                        t['status'] = msg
                self._broadcast_state()
                return {'ok': False, 'error': msg}
            return {
                'ok': True,
                'action': action,
                'path': str(checked),
                'launched': bool(launch_res.get('launched')),
            }

        if action == 'show_focus':
            def _open_focus():
                if self.desktop is None:
                    return
                focus_ctrl = getattr(self.desktop, 'focus_session', None)
                if focus_ctrl is not None and callable(getattr(focus_ctrl, '_show_focus_controls', None)):
                    if focus_ctrl._show_focus_controls():
                        return
                notif = getattr(self.desktop, 'notifications', None)
                if notif is not None and callable(getattr(notif, 'toggle', None)):
                    notif.toggle(focus_activities=True)

            self._run_on_desktop_main(_open_focus)
            return {'ok': True, 'action': action}

        if action == 'open_settings_page':
            page = str(outcome.get('page') or 'actions').strip().lower() or 'actions'
            self._run_on_desktop_main(
                lambda: self.desktop and getattr(self.desktop, 'settings', None) and self.desktop.settings.show(page)
            )
            return {'ok': True, 'action': action, 'page': page}

        return {'ok': False, 'error': f'Unsupported outcome action: {action}'}

    def stop_turn(self, thread_id: str, *, expected_message=None, pause=False) -> bool:
        with self._lock:
            t = self._find_thread_locked(thread_id)
            if t is None:
                return False
            if expected_message is not None and (not t.get('running') or not t['messages']
                                                  or t['messages'][-1]['id'] != expected_message):
                return False
            tid = t['id']
            handle = self._turn_handles.get(tid)
            if handle is not None:
                if pause:
                    t['_pausing_turn'] = True
                    recovery = t.get('turn_recovery')
                    if recovery and not recovery.get('claimed'):
                        recovery['paused'] = True
                else:
                    t.pop('_pausing_turn', None)
                    t.pop('turn_recovery', None)
                    t['_explicit_stop'] = True
                    if t['messages'] and t['messages'][-1].get('role') == 'assistant':
                        t['messages'][-1]['stop_requested'] = True
                handle._cancel_event.set()  # first, so a question that waits its turn is not asked now
                self._save_threads_locked()
            pending = t.get('pending_approval')
            if isinstance(pending, dict):
                waiter = self._approval_waiters.get(pending.get('id', ''))
                if waiter is not None and not waiter[0].is_set():
                    waiter[1]['decision'] = 'deny'
                    waiter[0].set()
            pending_q = t.get('pending_question')
            if isinstance(pending_q, dict):
                q_waiter = self._question_waiters.get(pending_q.get('id', ''))
                if q_waiter is not None and not q_waiter[0].is_set():
                    q_waiter[1]['answered'] = False
                    q_waiter[0].set()
        if handle is not None:
            handle.cancel()
            return True
        return False

    def _fit_inference_turn(self, thread_id: str, prov_spec: dict, turn_req: TurnRequest, handle: BaseTurnHandle,
                            msg_id: str, sources: list, request: str, recognized: bool) -> None:
        """Rewrite the prompt and history of `turn_req` to fit the model's context.

        Summarizing a long attachment asks the model for notes on each section first.
        A stopped turn returns early, and the caller sends nothing more.
        """
        import local_context
        import local_models

        offline = prov_spec['id'] == 'local'
        tools = bool(turn_req.mcp_session_token)
        vision = bool(turn_req.image)
        room = dict(tools=tools, vision=vision, context=local_models.context(prov_spec['id'], turn_req.model))
        plan = local_context.plan_turn(sources, request, turn_req.history, _tagged, **room)

        def show(status: str, kind: str, *, stamp: bool = False, **numbers: int) -> None:
            with self._lock:
                t = self._find_thread_locked(thread_id)
                if t is None:
                    return
                t['status'] = status
                assistant_streams.doing(t, kind, **numbers)
                self.activities.upsert(thread_id, f'{prov_spec["name"]} · {t["title"]}', status)
                message = next((m for m in t['messages'] if m['id'] == msg_id), None)
                if stamp and message is not None:  # send_prompt already noted recognized images
                    message['provenance'] = local_context.provenance(
                        plan, recognized=recognized, offline=offline, vision=vision)
            self._broadcast_state()

        if plan.mode == 'summary':
            notes = []
            count = len(plan.sections)
            for number, section in enumerate(plan.sections, 1):
                if handle._cancel_event.is_set():
                    return
                show(f'Summarizing section {number} of {count}' + (' · On this device…' if offline else '…'),
                     'summarizing', part=number, of=count)
                heard: list[str] = []
                try:
                    note = local_models.generate(
                        prov_spec['id'], turn_req.model,
                        local_context.section_messages(section, number, count, request),
                        heard.append, handle._cancel_event.is_set)
                except RuntimeError:
                    # A small model can write notes up to its output limit. What it wrote is still useful.
                    note = ''.join(heard).strip()
                    if not note or handle._cancel_event.is_set():
                        raise
                    note += ' … [cut]'
                notes.append(note or '')
            if handle._cancel_event.is_set():
                return
            turn_req.prompt, turn_req.history = local_context.synthesis_turn(
                notes, plan, request, _tagged, **room)
        else:
            turn_req.prompt, turn_req.history = plan.prompt, plan.history
        if plan.mode != 'full':
            show('Responding…', 'responding', stamp=True)

    def _run_turn_worker(
        self,
        thread_id: str,
        prov_spec: dict,
        turn_req: TurnRequest,
        handle: BaseTurnHandle,
        msg_id: str,
        *,
        sources: list | None = None,
        recognized: bool = False,
        request: str = '',
    ) -> None:
        prov_name = prov_spec.get('name', 'Assistant')
        last_bcast = [0.0]
        written = [0]
        recorder = assistant_timeline.Recorder(
            self.step_details, thread_id, msg_id, cwd=turn_req.cwd)
        last_saved = 0.0
        last_try = time.monotonic()   # the message was saved when it was sent

        def save_progress(t, *, force=False):
            """`force` is for what the recovery of a turn depends on. Any other turn is saved now and then."""
            nonlocal last_saved, last_try
            now = time.monotonic()
            if t.get('turn_recovery'):
                if force or now - last_saved >= 1.0:
                    if self._save_threads_locked() is not False:
                        last_saved = time.monotonic()
            elif now - last_try >= 1.0:
                self._save_threads_locked()
                last_try = time.monotonic()   # a save that failed or took long waits as well
        def current():
            """The conversation and the reply of this turn, while both are there. Needs the lock."""
            t = self._find_thread_locked(thread_id)
            return t, next((m for m in reversed(t['messages']) if m['id'] == msg_id), None) if t is not None else None

        def live(callback, otherwise=None):
            """Once the turn is over, nothing that its agent still sends counts."""
            def call(*args):
                with recorder.gate:
                    return otherwise if recorder.done else callback(*args)
            return call

        def _maybe_bcast(force: bool = False):
            now = time.monotonic()
            if force or (now - last_bcast[0]) >= 0.08:
                last_bcast[0] = now
                self._broadcast_state()

        def count(delta: str) -> None:
            written[0] += len(delta)
            if written[0] > MAX_REPLY_CHARS:
                raise RuntimeError(f'{prov_name} kept writing without an end, so Assistant stopped it. '
                                   'What it wrote is kept.')

        def on_text(delta: str):
            count(delta)
            with self._lock:
                t, m = current()
                if m is None:
                    return
                recorder.text(m, delta)
                t['status'] = 'Responding…'
                assistant_streams.doing(t, 'responding')
                save_progress(t)
            _maybe_bcast()

        def on_think(delta: str):
            count(delta)
            with self._lock:
                t, m = current()
                if m is None:
                    return
                recorder.thinking(m, delta)
                save_progress(t)
            _maybe_bcast()

        def on_note(text: str):
            with self._lock:
                t, m = current()
                if m is None:
                    return
                recorder.note(m, text)
                save_progress(t)
            _maybe_bcast()

        def on_tool(tc_id: str, label: str, state: str, detail: str, call: Call | None = None):
            quiet = call is not None and call.quiet
            tc_id, label = assistant_timeline.short_id(tc_id), assistant_timeline.tool_label(label)
            change = None
            try:
                change = recorder.observe(tc_id, label, state, call)
            except Exception as exc:   # an agent's odd arguments must not end its turn
                print(f'Assistant step skipped: {type(exc).__name__}', flush=True)
            with self._lock:
                t, m = current()
                if m is None:
                    return
                if change is not None:
                    state = 'error' if state == 'done' and tc_id in recorder.failed else state
                    label, state = change['label'], recorder.apply(m, change) or state
                    self.step_details.turn_off(t, change['dropped'])
                tools = m.setdefault('tools', [])
                tool = next((x for x in reversed(tools) if tc_id and x.get('id') == tc_id), None)
                listed = tool is not None or len(tools) < assistant_timeline.MAX_STEPS
                if not quiet and listed:
                    if tool is None:
                        tool = {'id': tc_id or uuid.uuid4().hex[:8], 'label': 'Tool', 'state': 'running'}
                        tools.append(tool)
                    tool.update(label=label or tool['label'], state=state or tool['state'])
                    # The terminal says how much a tool found. What it found is with the step.
                    if found := assistant_timeline.counted(call.output if call is not None and call.output else detail):
                        tool['found'] = found
                assistant_streams.doing(t, 'working')  # a running tool outranks it
                starts = state == 'running' and bool(label)
                if starts and not quiet:
                    t['status'] = label
                    self.activities.upsert(thread_id, f'{prov_name} · {t["title"]}', label)
                # After a crash the turn may go on by itself only if every action that began can be seen on disk.
                if t.get('turn_recovery') and (change is None or change['action'] is None or not quiet and not listed):
                    t['turn_recovery']['blocked'] = True
                # So the start of a quiet action is saved too, the one save that turns did not make before steps.
                save_progress(t, force=starts or not quiet)
            _maybe_bcast(force=True)

        def on_perm(title: str, detail: str, tool_name: str) -> bool:
            if recorder.done:
                return False
            return self._request_recovery_permission(thread_id, title, detail, tool_name, handle)

        def on_remote_sid(sid: str):
            sid = assistant_timeline.whole(sid)
            with self._lock:
                t = self._find_thread_locked(thread_id)
                if t is not None and not handle._cancel_event.is_set():
                    t['remote_session_id'] = sid
                    recovery = t.get('turn_recovery')
                    if recovery and not recovery.get('claimed') and recovery.get('sid') != sid:
                        recovery['sid'] = sid
                        save_progress(t, force=True)

        def on_adopt(proc):
            with self._lock:
                t = self._find_thread_locked(thread_id)
                recovery = t.get('turn_recovery') if t is not None else None
                if recovery:
                    recovery['process'] = assistant_streams.agent_identity(proc.pid)
                    save_progress(t, force=True)

        told = []   # whether the agent gave a figure of its limits

        def on_limits(said: dict):
            told.append(self.usage.heard(prov_spec['id'], said))

        handle.on_adopt = live(on_adopt)
        usage = {}
        cb = TurnCallbacks(
            on_usage=live(usage.update),
            on_text_delta=live(on_text),
            on_thinking_delta=live(on_think),
            on_tool_event=live(on_tool),
            on_step=live(on_tool),
            on_note=live(on_note),
            on_permission_request=on_perm,
            on_remote_session=live(on_remote_sid),
            on_limits=live(on_limits),
        )

        err_msg, err_limit = '', None
        self._begin_checkpoint(thread_id, msg_id)
        try:
            if sources is not None:
                # Long attachments can start inference during preprocessing.
                assistant_drivers.check_console_route(prov_spec, turn_req)
                self._fit_inference_turn(thread_id, prov_spec, turn_req, handle, msg_id, sources, request, recognized)
            if turn_req.recovering:
                with self._lock:
                    t = self._find_thread_locked(thread_id)
                    scope = (t or {}).get('turn_recovery', {}).get('scope')
                    if (not handle._cancel_event.is_set()
                            and (not t or self._stopped or self._presentation_hidden or self.lock_path.exists()
                                 or self.active_external_mcp_servers()
                                 or scope != self._recovery_scope_locked(t, self._provider_spec(t['provider']), turn_req))):
                        raise RuntimeError('Access changed. Review the conversation before asking to continue.')
            if not handle._cancel_event.is_set():
                execute_provider_turn(prov_spec, turn_req, cb, handle, self.runtime_dir)
        except Exception as exc:
            if not handle._cancel_event.is_set():
                if turn_req.image and prov_spec['id'] != 'local':
                    # A provider error can echo the request body.
                    err_msg = f'{prov_name} could not process this image. Check image support or use local OCR.'
                else:
                    err_msg = assistant_timeline.whole(
                        assistant_drivers.words(exc, f'{prov_name} stopped before it finished. Try again.'))
                if isinstance(exc, assistant_drivers.LimitReached):
                    err_limit = self.usage.reached(prov_spec['id'], exc.facts, turn_req.model)
        finally:
            recorder.finish()
            if not handle._cancel_event.is_set():
                self._block_turn_recovery(thread_id, handle)
            self._finish_checkpoint(thread_id, msg_id)
            mcp = getattr(self.desktop, 'mcp', None) if self.desktop is not None else None
            resume = False
            with self._lock:
                tok = self._mcp_tokens.pop(thread_id, '')
                self._turn_handles.pop(thread_id, None)
                if mcp is not None and tok:
                    mcp.unregister_session(tok)
                self.activities.remove(thread_id)
                t = self._find_thread_locked(thread_id)
                if t is not None:
                    t['running'] = False
                    t['pending_approval'] = None
                    t['pending_question'] = None
                    t['status'] = ''
                    draft = t.pop('_retry_draft', None)
                    if draft:
                        # After Stop, only a model on this device gives the message back. It answers from
                        # that message alone, while an agent remembers what it was sent.
                        on_device = prov_spec['id'] == 'local'
                        back = err_msg or (on_device and handle._cancel_event.is_set())
                        if back and not t.get('draft_text') and not t.get('attachments'):
                            t['draft_text'], t['attachments'] = draft
                        elif on_device:  # an agent may open its files again in a later turn
                            for att in draft[1]:
                                self._unlink_staged_attachment_locked(att)
                    pausing = bool(t.pop('_pausing_turn', False))
                    for m in reversed(t['messages']):
                        if m['id'] == msg_id:
                            m.pop('stop_requested', None)
                            if pausing:
                                break  # classify unfinished tools before changing their status
                            if err_msg:
                                m['error'] = err_msg
                                if err_limit:
                                    m.update(error_kind='limit', error_limit=err_limit)
                            elif handle._cancel_event.is_set():
                                m['stopped'] = True
                                if not m['text']:
                                    m['text'] = 'Stopped.'
                            elif usage:
                                m['usage'] = usage
                            for tl in m.get('tools') or ():
                                if tl.get('state') == 'running':
                                    failed = err_msg or tl.get('id') in recorder.failed and not m.get('stopped')
                                    tl['state'] = 'error' if failed else 'cancelled' if m.get('stopped') else 'done'
                            assistant_timeline.close(m, 'error' if err_msg else 'cancelled' if m.get('stopped') else 'done')
                            break
                    t['unread'] = msg_id
                    t.pop('_explicit_stop', None)
                    if pausing:
                        assistant_streams.recover_turn(t, was_running=True)
                        resume = bool(t.pop('_resume_when_paused', False))
                    else:
                        t.pop('turn_recovery', None)
                        assistant_streams.turn_finished(t, err_msg or (
                            'The automatic prompt was stopped.' if handle._cancel_event.is_set() else ''))
                    # Drop non-JSON transient set before persisting
                    t.pop('_thread_allowed_tools', None)
                    self._save_threads_locked()
            assistant_streams.advance(self, thread_id, msg_id)
            if resume:
                self._resume_interrupted_turns()
            self._broadcast_state()
            self.usage.turn_ended(prov_spec['id'], told=any(told), limited=bool(err_limit))
            if t and t.get('title_pending') and not pausing:
                self.titles.request()
            if (t and t.get('worktree_cleanup_identity') and not err_msg
                    and not handle._cancel_event.is_set() and not self._stopped):
                import assistant_git
                assistant_git.auto_cleanup(self, thread_id, msg_id)

    # --- Launching / Focusing Native `LumenAssistant.app` ---

    def _assistant_binary(self) -> Path | None:
        candidates = [
            self.root / 'opt/LumenAssistant.app/LumenAssistant',
            Path('/opt/LumenAssistant.app/LumenAssistant'),
            Path(__file__).resolve().parent.parent / 'build/LumenAssistant.app/LumenAssistant',
        ]
        for c in candidates:
            if c.is_file() and os.access(c, os.X_OK):
                return c
        return None

    def _running_assistant_windows(self) -> list[dict]:
        desk = self.desktop
        if desk is None or not hasattr(desk, '_running_windows'):
            return []
        wins = list(desk._running_windows('LumenAssistant'))
        for w in desk._running_windows('org.lumenstep.assistant'):
            if w not in wins:
                wins.append(w)
        return wins

    def _dismiss_transient_overlays(self) -> None:
        desk = self.desktop
        if desk is None:
            return
        workspace = getattr(desk, 'workspace', None)
        if workspace is not None and hasattr(workspace, 'skip_prompt'):
            workspace.skip_prompt()
        clip = getattr(desk, 'clipboard', None)
        if clip is not None:
            if hasattr(clip, 'dismiss_quick_insert'):
                clip.dismiss_quick_insert()
            actions = getattr(clip, 'actions', None)
            if actions is not None and hasattr(actions, 'dismiss'):
                actions.dismiss()
        for attr in ('clock_popover', 'workspaces', 'privacy'):
            pop = getattr(desk, attr, None)
            if pop is not None and hasattr(pop, 'hide'):
                pop.hide()
        launcher = getattr(desk, 'launcher', None)
        if launcher is not None and hasattr(launcher, 'close_stack'):
            launcher.close_stack()

    def _focus_assistant_window(self) -> bool:
        """Raise, unminimize, and focus an existing `LumenAssistant` Wayland window."""
        desk = self.desktop
        wins = self._running_assistant_windows()
        if wins and desk is not None and hasattr(desk, 'focus_window'):
            pick = getattr(desk, '_pick_window', None)
            target = pick(wins) if callable(pick) else wins[0]
            if target is not None:
                desk.focus_window(target)
                return True
        try:
            subprocess.Popen(
                ['wlrctl', 'toplevel', 'focus', 'app_id:LumenAssistant'],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            return True
        except OSError:
            return False

    def show(
        self,
        *,
        thread_id: str | None = None,
        prompt: str | None = None,
        attachment: dict | None = None,
        auto_send: bool = False,
        new_thread: bool = False,
        provider: str | None = None,
        model: str | None = None,
    ) -> bool:
        if self.lock_path.exists():
            return False
        self._dismiss_transient_overlays()
        self.refresh_providers()
        target_tid = ''
        with self._lock:
            if thread_id:
                t = self._find_thread_locked(thread_id)
                if t is not None:
                    if t.get('archived'):
                        return False
                    self.active_thread_id = t['id']
                    target_tid = t['id']
            if not target_tid and provider and model:
                existing = next(
                    (t for t in self.threads if not t.get('archived') and not t.get('messages')
                     and not t.get('running') and t.get('provider') == provider and t.get('model') == model),
                    None,
                )
                if existing is not None:
                    self.active_thread_id = existing['id']
                    target_tid = existing['id']
                else:
                    created = self._create_thread_locked(provider=provider, attachment=attachment)
                    prov_spec = next((p for p in self._provider_list_locked() if p.get('id') == provider), None)
                    model_entry = next((m for m in (prov_spec or {}).get('models') or () if m.get('id') == model), None)
                    if model_entry is not None:
                        created['model'] = model_entry['id']
                        created['model_label'] = model_entry.get('label') or model_entry['id']
                    target_tid = created['id']
            if not target_tid:
                if new_thread or ((prompt or attachment) and self.threads and self.threads[0]['messages']):
                    created = self._create_thread_locked(attachment=attachment)
                    target_tid = created['id']
                else:
                    if not self.threads:
                        self._create_thread_locked()
                    active = self._find_thread_locked(self.active_thread_id) or self.threads[0]
                    target_tid = active['id']
                    if isinstance(attachment, dict):
                        active.setdefault('attachments', []).append(attachment)
            active_t = self._find_thread_locked(target_tid)
            if active_t is not None and prompt and not auto_send:
                active_t['draft_text'] = prompt
            has_client = bool(self._clients)
            self._save_threads_locked()

        has_window = bool(self._running_assistant_windows())
        proc_alive = self._ui_proc is not None and self._ui_proc.poll() is None

        self._broadcast_state(raise_window=True)

        token = '' if has_window else launch_origin.begin(self.desktop, 'org.lumenstep.assistant', 'LumenAssistant')
        if has_window or proc_alive or has_client:
            self._focus_assistant_window()
            if not has_window and GLib is not None:
                # Process was alive with 0 mapped windows; focus as soon as raise_window maps it.
                GLib.timeout_add(120, lambda: (self._focus_assistant_window(), False)[1])
        else:
            binary = self._assistant_binary()
            if binary is not None:
                env = os.environ.copy()
                env['XDG_ACTIVATION_TOKEN'] = token
                env['LUMEN_APP_ID'] = 'org.lumenstep.assistant'
                env['LUMEN_ASSISTANT_SOCKET'] = str(self.socket_path)
                if os.getenv('LUMEN_INSTALLED'):
                    env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
                cmd = [
                    str(binary),
                    '-GSBackend', 'libgnustep-wayland',
                    '-GSSuppressAppIcon', 'YES',
                    '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
                ]
                if self.theme:
                    cmd.extend(['-GSTheme', self.theme])
                try:
                    self._ui_proc = subprocess.Popen(
                        cmd,
                        env=env,
                        stdin=subprocess.DEVNULL,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )
                except OSError:
                    self._ui_proc = None

        if prompt and auto_send and target_tid:
            try:
                self.send_prompt(target_tid, prompt)
            except Exception:
                pass
        return True

    # --- Trigger File & Lock Health ---

    def _start_trigger_watcher(self) -> None:
        if Gio is None:
            return
        try:
            self.out_dir.mkdir(parents=True, exist_ok=True)
            self._trigger_monitor = Gio.File.new_for_path(str(self.trigger_path)).monitor_file(
                Gio.FileMonitorFlags.NONE, None
            )
            self._trigger_monitor.connect('changed', lambda *_a: self._consume_trigger())
        except Exception:
            self._trigger_monitor = None
            self._poll_timer = GLib.timeout_add(300, self._poll_tick)
        else:
            GLib.idle_add(self._consume_trigger)

    def _start_auth_watchers(self) -> None:
        if Gio is None or GLib is None:
            return
        watch_dirs = [
            self.home_dir,
            self.home_dir / '.config',
            self.home_dir / '.local/bin',
            self.home_dir / '.claude',
            self.home_dir / '.codex',
            self.home_dir / '.grok',
            self.home_dir / '.copilot',
            self.home_dir / '.gemini',
            self.home_dir / '.gemini/antigravity-cli',
            self.home_dir / '.config/antigravity',
            self.home_dir / '.config/antigravity-cli',
            Path('/usr/local/bin'),
        ]
        for d in watch_dirs:
            if d in self._watched_auth_dirs or not d.is_dir():
                continue
            try:
                mon = Gio.File.new_for_path(str(d)).monitor_directory(Gio.FileMonitorFlags.NONE, None)
                mon.connect('changed', self._on_auth_fs_changed)
                self._auth_monitors.append(mon)
                self._watched_auth_dirs.add(d)
            except Exception:
                pass

    def _on_auth_fs_changed(self, _mon, file_obj, other_obj, _event) -> None:
        if GLib is None or self._stopped:
            return
        names = [
            obj.get_basename()
            for obj in (file_obj, other_obj)
            if obj is not None and obj.get_basename()
        ]
        auth_dirs = ('.claude', '.codex', '.grok', '.copilot', '.gemini', 'antigravity', 'antigravity-cli')
        auth_files = (
            'claude', 'codex', 'agy', 'grok', 'copilot',
            'auth.json', '.credentials.json', 'antigravity-oauth-token',
            'credential-user-scope', 'models_cache.json', 'settings.json',
            'config.json', 'config.toml',
        )
        if any(n in auth_dirs for n in names):
            self._start_auth_watchers()
        if any(n in auth_files or n in auth_dirs or n.startswith('.claude') for n in names):
            if self._auth_refresh_timer:
                return
            self._auth_refresh_timer = GLib.timeout_add(450, self._run_debounced_auth_refresh)

    def _run_debounced_auth_refresh(self) -> bool:
        self._auth_refresh_timer = 0
        if not self._stopped:
            self.refresh_providers()
            self._emit_change()
        return False

    def _consume_trigger(self) -> None:
        if not self._stopped and self.trigger_path.exists():
            try:
                self.trigger_path.unlink(missing_ok=True)
            except OSError:
                pass
            self.show()

    def _poll_tick(self) -> bool:
        if self._stopped:
            return False
        self._consume_trigger()
        return True

    def on_lock(self) -> None:
        self.drop_links()
        self.voice.cancel()
        self.mentions.clear()
        with self._lock:
            for t in self.threads:
                if t.get('mode') == 'full_access' and not self.config.full_access_default:
                    t['mode'] = 'safe'
        self._broadcast_state()

    # --- UI Client Socket (`lumen-assistant.sock`) ---

    def _open_desktop_app_ids(self) -> list[str]:
        sw = getattr(self.desktop, 'switcher', None) if self.desktop is not None else None
        wins = getattr(sw, 'live_windows', None) if sw is not None else None
        if not isinstance(wins, (list, tuple)):
            return []
        return [str(w.get('app_id') or '') for w in wins if isinstance(w, dict) and w.get('app_id')]

    def set_presentation_hidden(self, hidden):
        if hidden != self._presentation_hidden:
            self._presentation_hidden = hidden
            self.drop_links()
            self._broadcast_state()
            if not hidden:
                self.titles.request()

    def ui_state_payload(self, *, raise_window: bool = False) -> dict:
        mcp = getattr(self.desktop, 'mcp', None) if self.desktop is not None else None
        mcp_snap = mcp.snapshot() if mcp is not None else {'enabled': False}
        open_apps = self._open_desktop_app_ids()
        assistance = getattr(self.desktop, 'ambient', None)
        meeting_help = bool(self.personal and assistance and assistance.allowed('meetings'))
        active_ext = self.active_external_mcp_servers()
        ext_names = [s['name'] for s in active_ext]
        with self._lock:
            threads_out, signed_in = [], {agent['id'] for agent in self._usage_agents()}
            for t in self.threads:
                # Only the sidebar needs archived threads. Restore sends the full history again.
                if t.get('archived'):
                    threads_out.append(dict(id=t['id'], numeric_id=t['numeric_id'], title=t.get('title', ''),
                                            archived=True, messages=[]))
                    continue
                pub_t = {k: assistant_timeline.copied(v) for k, v in t.items() if not str(k).startswith('_')
                         and k not in ('messages', 'turn_recovery', 'worktree_cleanup_identity', 'title_pending', 'title_origin', 'group_title_stamp', 'activity_seen')}
                pub_t.update(assistant_streams.row_facts(t))
                pub_t['library_revision'] = console_library._revision(t)
                pub_t['watching_ci'] = bool(t.get('_ci'))
                pub_t['busy'] = self._thread_busy_locked(t)
                if t.get('_recognizing'):
                    pub_t['draft_text'] = ''  # already sent, so the emptied composer must not refill
                if t.get('provider') == 'local':
                    pub_t['local_vision'] = self._vision(t)
                    pub_t['local_pictures_only'] = self._pictures_only(t)
                    if not self._presentation_hidden and not self.lock_path.exists():
                        cache = t.setdefault('_previews', {})
                        pub_t['attachments'] = []
                        for att in t.get('attachments', ()):
                            key = att.get('id')
                            if key and key not in cache:
                                cache[key] = self._preview(att)
                            preview = cache[key] if key else self._preview(att)
                            pub_t['attachments'].append({**att, **preview})
                pub_t['starters'] = starter_prompts_for_thread(
                    pub_t, open_apps, home_dir=self.home_dir, meeting_help=meeting_help)
                pub_t['messages'] = [public_message(assistant_timeline.public(m)) for m in t['messages']]
                names = [] if t.get('provider') in INFERENCE_PROVIDERS else list(ext_names)
                pub_t['external_mcp_count'] = len(names)
                pub_t['external_mcp_names'] = names
                alert = pub_t.get('provider') in signed_in and self.usage.alert(
                    t['provider'], str(t.get('model') or ''), str(t.get('model_label') or ''))
                if alert:
                    pub_t['usage_alert'] = alert
                threads_out.append(pub_t)
            active_id = self.active_thread_id or next(
                (t['id'] for t in threads_out if not t.get('archived')), '')
        return {
            'op': 'state',
            'raise_window': bool(raise_window),
            'hide_conversations': self._presentation_hidden,
            'auto_remove_worktrees': self._auto_remove_worktrees_enabled(),
            'active_thread_id': active_id,
            'threads': threads_out,
            'providers': self.providers_snapshot(),
            'default_provider': self.config.default_provider,
            'mcp_enabled': bool(mcp_snap.get('enabled')),
            'external_mcp_count': len(active_ext),
            'external_mcp_names': ext_names,
            'playbooks': self.playbooks.all(),
            'attachment_types': [*ATTACHMENT_EXTENSIONS, 'wav'],
            'voice': self.voice.snapshot(),
            'usage': self.usage.public(),
        }

    def _reply(self, conn: socket.socket | None, payload: dict) -> None:
        """Answer the one client that asked."""
        if conn is not None:
            with self._lock:
                feed = self._clients.get(conn)
            if feed is not None:
                feed.reply(payload)

    def _broadcast_state(self, *, raise_window: bool = False) -> None:
        with self._lock:
            feeds = list(self._clients.values())
        for feed in feeds:
            feed.show(raise_window=raise_window)

    def _start_socket(self) -> None:
        try:
            srv = self._server_sock = self._server_sock or listening(self.socket_path)
            if GLib is not None:
                srv.setblocking(False)
                self._server_watch = GLib.io_add_watch(
                    srv.fileno(),
                    GLib.PRIORITY_DEFAULT,
                    GLib.IO_IN,
                    self._on_client_accept,
                )
            else:
                srv.settimeout(0.25)
                threading.Thread(target=self._accept_loop_headless, daemon=True).start()
        except OSError:
            self._server_sock = None

    def _verify_peer_uid(self, conn: socket.socket) -> bool:
        try:
            creds = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
            _pid, uid, _gid = struct.unpack('3i', creds)
            return uid == os.getuid()
        except OSError:
            return False

    def _on_client_accept(self, *_args) -> bool:
        if self._server_sock is None or self._stopped:
            return False
        try:
            conn, _ = self._server_sock.accept()
        except OSError:
            return True
        if not self._verify_peer_uid(conn):
            conn.close()
            return True
        threading.Thread(target=self._handle_ui_client, args=(conn,), daemon=True).start()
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
            threading.Thread(target=self._handle_ui_client, args=(conn,), daemon=True).start()

    def _handle_ui_client(self, conn: socket.socket) -> None:
        conn.setblocking(True)
        with self._lock:
            self._clients[conn] = feed = _WindowFeed(self, conn)  # sends the first state by itself
        try:
            buf = b''
            while not self._stopped:
                chunk = conn.recv(16384)
                if not chunk:
                    break
                buf += chunk
                while b'\n' in buf:
                    line, buf = buf.split(b'\n', 1)
                    if not line.strip():
                        continue
                    try:
                        msg = json.loads(line.decode('utf-8'))
                    except (UnicodeDecodeError, ValueError):
                        continue
                    if isinstance(msg, dict):
                        self._dispatch_ui_op(msg, conn)
        except OSError:
            pass
        finally:
            with self._lock:
                self._clients.pop(conn, None)
                unattended = not self._clients
            self.usage.watch(conn, False)
            feed.close()
            try:
                conn.close()
            except OSError:
                pass
            if unattended:
                self.voice.cancel()  # no window is left to show that the microphone is on

    def _show_status(self, thread_id: str, message: str) -> None:
        with self._lock:
            t = self._find_thread_locked(thread_id)
            if t is not None:
                t['status'] = message
        self._broadcast_state()

    def _open_for(self, thread_id: str, app: str, action) -> None:
        """Open what a chip names. The app may hang, so ask it away from the window's own messages, such as Stop.

        The line beside the composer says that it waits, then why nothing opened. A later chip takes it over.
        """
        waiting = f'Waiting for {app} to answer…'
        with self._lock:
            self._opening += 1
            turn = self._opening

        def say(message: str, only_after: str | None = None) -> None:
            with self._lock:
                t = self._find_thread_locked(thread_id)
                if turn != self._opening or t is None or only_after not in (None, t.get('status')):
                    return
                t['status'] = message
            self._broadcast_state()

        def work() -> None:
            finished = threading.Event()

            def slow() -> None:
                if not finished.wait(OPEN_SAY_AFTER):
                    say(waiting)
            watch = threading.Thread(target=slow, daemon=True)
            watch.start()
            error = ''
            try:
                reply = action()
                if isinstance(reply, dict) and not reply.get('ok'):
                    error = str(reply.get('error') or '')
            except Exception as exc:
                error = str(exc)
            finished.set()
            watch.join()
            say(error, None if error else waiting)
        threading.Thread(target=work, name='assistant-open', daemon=True).start()

    def _report_failure(self, thread_id: str, action) -> bool:
        """Run one user command and show why it failed beside the composer."""
        try:
            action()
        except Exception as exc:
            self._show_status(thread_id, str(exc))
            return False
        return True

    def _auto_remove_worktrees_enabled(self):
        return self.config.auto_remove_worktrees

    def _worktree_removed(self, tid, path):
        """Retain the conversation, but retire the old checkout and provider context."""
        with self._lock:
            t = self._find_thread_locked(tid)
            if not t:
                return
            t['attached_folders'] = [folder for folder in t['attached_folders']
                                     if folder != path and not folder.startswith(path + '/')]
            if t.get('cwd') == path:
                scratch = self._scratch_root() / tid
                scratch.mkdir(parents=True, exist_ok=True)
                t['cwd'] = str(scratch)
            for field in ('project_root', 'worktree_branch', 'worktree_origin_thread_id', 'worktree_cleanup_identity', 'schedule',
                          '_ci', '_ci_offer', 'ci_status', 'ci_outcome'):
                t.pop(field, None)
            t.update(mode='safe', remote_session_id='', status='Worktree removed. The branch and chat are kept.')
            assistant_streams.recover(t)
            if self._save_threads_locked() is False:
                t['status'] = 'Worktree removed. Could not save the updated chat. Check available space.'

    def _git_folder_allowed(self, tid: str, path: str) -> bool:
        from lumen_mcp import is_protected_credential_path
        with self._lock:
            thread = self._find_thread_locked(tid)
            if (not thread or thread.get('archived') or self._presentation_hidden
                    or self.lock_path.exists() or path not in thread.get('attached_folders', ())):
                return False
        return not is_protected_credential_path(path, self.home_dir) and str(Path(path).resolve(strict=True)) == path

    def _inspect_git(self, conn, tid: str, path: str, request: int) -> None:
        """Only report the requested checkout to its window, never to a provider."""
        refused = dict(ok=False, error='Choose an attached Git project folder.')
        result = refused
        try:
            from assistant_git import inspect_repository
            if self._git_folder_allowed(tid, path):
                snapshot = inspect_repository(path)
                if self._git_folder_allowed(tid, path):
                    result = snapshot
                    if snapshot.get('ok') and Path('/usr/bin/gh').is_file():
                        from console_project import _ci
                        try:
                            command = _ci(Path(path))
                            offer = dict(path=path, repo=command[command.index('--repo')+1],
                                         commit=command[command.index('--commit')+1])
                            with self._lock:
                                thread = self._find_thread_locked(tid)
                                if thread and not thread.get('_ci') and self._git_folder_allowed(tid, path):
                                    thread['_ci_offer'] = offer
                                    result = dict(snapshot, ci_offer=offer)
                        except (OSError, ValueError):
                            pass
        except (OSError, RuntimeError, ValueError, ImportError):
            pass
        finally:
            self._git_slots.release()
        self._reply(conn, dict(op='git_status', request=request, thread_id=tid, path=path, **result))

    def _open_worktrees(self, tid: str, path: str) -> None:
        if not self._git_folder_allowed(tid, path) or self.desktop is None:
            raise ValueError('Choose an attached Git project folder.')
        # Use a fixed argument vector. The console rechecks the checkout before every operation.
        def launch():
            with self._lock:
                thread = self._find_thread_locked(tid)
                if (self._presentation_hidden or self.lock_path.exists() or not thread
                        or thread.get('archived') or path not in thread.get('attached_folders', ())):
                    return
            self._report_failure(tid, lambda: self.desktop.open(
                'Terminal', args=['-e', '/usr/bin/lumen', 'dev', 'git', 'worktrees', path]))
        self._run_on_desktop_main(launch)

    def _dispatch_ui_op(self, msg: dict, conn: socket.socket | None = None) -> None:
        op = str(msg.get('op') or '')
        tid = str(msg.get('thread_id') or self.active_thread_id)

        if op == 'keeps_messages':
            with self._lock:
                feed = self._clients.get(conn)
            if feed is not None and not feed.keeps_messages:
                feed.keeps_messages = True
                self._resume_interrupted_turns()
                self.titles.request()
        elif op == 'usage_watch':   # the window came on screen, or was minimized or covered
            self.usage.watch(conn, msg.get('on') is True)
        elif op == 'check_usage':
            self.usage.opened() if msg.get('opened') is True else self.usage.check()
        elif op == 'use_early_reset':
            self.usage.early_reset(str(msg.get('agent') or ''))
        elif op == 'search_archive':
            query = str(msg.get('query') or '').strip().casefold()
            ids = []
            with self._lock:
                if 0 < len(query) <= 256 and not self._presentation_hidden and not self.lock_path.exists():
                    ids = [t['id'] for t in self.threads if t.get('archived') and (
                        query in str(t.get('group_title') or t.get('auto_group_title', '')).casefold()
                        or console_library._matches(t, query))]
            self._reply(conn, dict(op='archive_matches', request=msg.get('request'), ids=ids))
        elif op in ('group_with', 'new_group', 'label_group', 'leave_group', 'dissolve_group',
                    'mark_read', 'organize'):
            self._report_failure(tid, lambda: assistant_streams.organize(self, tid, msg))
        elif op == 'watch_ci':
            self._report_failure(tid, lambda: assistant_streams.watch_ci(self, tid, msg))
        elif op == 'schedule_review':
            self._report_failure(tid, lambda: assistant_streams.review_schedule(self, tid, msg, conn))
        elif op in ('queue', 'schedule'):
            self._report_failure(tid, lambda: assistant_streams.plan(self, tid, msg))
        elif op == 'team' and isinstance(msg.get('args'), list) and msg['args'][:1] == ['coding']:
            import console_coding
            self._pool.submit(console_coding.dispatch, self, tid, msg, conn)
        elif op == 'team':
            assistant_streams.team(self, tid, msg, conn)
        elif op in ('worktree_choices', 'worktree_review', 'create_worktree',
                    'worktree_action_review', 'worktree_action_apply'):
            import assistant_git
            self._pool.submit(self._report_failure, tid, lambda: assistant_git.dispatch_worktree(self, msg, conn))
        elif op == 'set_auto_remove_worktrees':
            enabled = msg.get('enabled')
            with self._lock:
                if not isinstance(enabled, bool) or self._presentation_hidden or self.lock_path.exists():
                    return
                previous = self.config.auto_remove_worktrees
                self.config.auto_remove_worktrees = enabled
                if not self.config.save(self.pref_path, personal=self.personal):
                    self.config.auto_remove_worktrees = previous
                    thread = self._find_thread_locked(tid)
                    if thread:
                        thread['status'] = 'Could not save the worktree preference. Check available space.'
            self._broadcast_state()
        elif op == 'new_thread':
            with self._lock:
                group = msg.get('group')
                member = next((t for t in self.threads if group and not t.get('archived')
                               and t.get('group_id') == group), None)
                thread = self._create_thread_locked(provider=str(msg.get('provider') or '') or None, persist=False)
                if member:
                    thread.update(group_id=group, group_title=member.get('group_title', ''),
                                  auto_group_title=member.get('auto_group_title', ''),
                                  group_title_stamp=member.get('group_title_stamp', ''))
                self._save_threads_locked()
            self._broadcast_state()
        elif op == 'select_thread':
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and not t.get('archived'):
                    # Choosing a chat is not yet seeing it: the window sends mark_read
                    # once it shows the reply with the keyboard.
                    self.active_thread_id = t['id']
                    self._save_threads_locked()
            self._broadcast_state()
        elif op == 'set_archived':
            archived = msg.get('archived')
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and isinstance(archived, bool) and bool(t.get('archived')) != archived:
                    if not self._thread_busy_locked(t):
                        previous_active = self.active_thread_id
                        created = None
                        t['archived'] = archived
                        if archived and self.active_thread_id == t['id']:
                            next_active = next((other for other in self.threads
                                                if other is not t and not other.get('archived')), None)
                            if next_active:
                                self.active_thread_id = next_active['id']
                            else:
                                self.active_thread_id = ''
                                created = self._create_thread_locked(persist=False)
                        elif not archived:
                            self.active_thread_id = t['id']
                        save_failed = self.personal and self._save_threads_locked() is False
                        if save_failed:
                            if created is not None:
                                self.threads.remove(created)
                            t['archived'] = not archived
                            self.active_thread_id = previous_active
                            t['status'] = 'Could not save this conversation change.'
            self._broadcast_state()
            self.titles.request()
        elif op == 'close_thread':
            idle_only = msg.get('idle_only') is True
            if not idle_only:
                self.stop_turn(tid)
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and idle_only and self._thread_busy_locked(t):
                    t['status'] = 'Wait for this conversation to finish before deleting it.'
                    t = None
                if t is not None:
                    self._remove_thread_locked(t)
            if t is not None:
                if t['id'] == self.voice.snapshot(refresh=False)['thread_id']:
                    self.voice.cancel()
                self.activities.remove(t['id'])
            self._broadcast_state()
            self.titles.request()
        elif op == 'set_provider':
            prov = str(msg.get('provider') or '')
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and prov and not self._thread_busy_locked(t):
                    try:
                        self._choose_provider_locked(t, prov)
                        self._save_threads_locked()
                    except ValueError as exc:
                        t['status'] = str(exc)
            self._broadcast_state()
        elif op == 'set_model':
            model_req = str(msg.get('model') or '')
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and model_req and not self._thread_busy_locked(t):
                    mid, mlabel, eff = self._resolve_model_and_effort_locked(
                        str(t.get('provider') or 'claude'),
                        model_req,
                        str(t.get('effort') or ''),
                    )
                    t['model'] = mid
                    t['model_label'] = mlabel
                    t['effort'] = eff
                    self._save_threads_locked()
            self._broadcast_state()
        elif op == 'set_effort':
            eff_req = str(msg.get('effort') or '').strip().lower()
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and not self._thread_busy_locked(t):
                    mid, mlabel, eff = self._resolve_model_and_effort_locked(
                        str(t.get('provider') or 'claude'),
                        str(t.get('model') or ''),
                        eff_req,
                    )
                    t['model'] = mid
                    t['model_label'] = mlabel
                    t['effort'] = eff
                    self._save_threads_locked()
            self._broadcast_state()
        elif op == 'set_mode':
            mode = 'full_access' if msg.get('mode') == 'full_access' else 'safe'
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and t['provider'] not in INFERENCE_PROVIDERS:
                    t['mode'] = mode
                    self._save_threads_locked()
            self._broadcast_state()
        elif op == 'open_worktrees':
            path = str(msg.get('path') or '')
            self._open_for(tid, 'Terminal', lambda: self._open_worktrees(tid, path))
        elif op == 'git_status':
            path = str(msg.get('path') or '')
            request = msg.get('request')
            if not isinstance(request, int):
                return
            if self._git_slots.acquire(blocking=False):
                threading.Thread(target=self._inspect_git, args=(conn, tid, path, request),
                                 daemon=True, name='assistant-git').start()
            else:
                self._reply(conn, dict(op=op, request=request, thread_id=tid, path=path,
                                       ok=False, error='Still checking other folders. Try again in a moment.'))
        elif op == 'attach_folder':
            folder = str(msg.get('path') or '').strip()
            if folder:
                resolved = str(Path(folder).expanduser().resolve())
                if os.path.isdir(resolved):
                    with self._lock:
                        t = self._find_thread_locked(tid)
                        if (t is not None and t['provider'] in INFERENCE_PROVIDERS
                                and (t['provider'] != 'local' or self._pictures_only(t))):
                            t['status'] = 'Attach a text file instead. This model cannot read folders.'
                        elif t is not None and resolved not in t['attached_folders']:
                            t['attached_folders'].append(resolved)
                            if len(t['attached_folders']) == 1:
                                t['cwd'] = resolved
                            self._save_threads_locked()
                    self._broadcast_state()
        elif op == 'remove_folder':
            folder = str(msg.get('path') or '').strip()
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and folder in t['attached_folders']:
                    t['attached_folders'].remove(folder)
                    if (t.get('_ci') or {}).get('path') == folder:
                        t.pop('_ci', None)
                        t.pop('ci_status', None)
                        t.pop('ci_outcome', None)
                    t.pop('_ci_offer', None)
                    if t.get('cwd') == folder:
                        t.pop('project_root', None)
                        t.pop('worktree_branch', None)
                        t.pop('worktree_origin_thread_id', None)
                        t.pop('worktree_cleanup_identity', None)
                    if t.get('cwd') == folder or not t['attached_folders']:
                        t['cwd'] = next(iter(t['attached_folders']), str(self._scratch_root() / t['id']))
                    self._save_threads_locked()
            self._broadcast_state()
        elif op in ('removeAttachment', 'remove_attachment', 'clear_attachment'):
            raw_idx = msg.get('index', -1)
            idx = int(raw_idx) if isinstance(raw_idx, int) and not isinstance(raw_idx, bool) else -1
            self.remove_attachment(
                tid,
                attachment_id=str(msg.get('attachment_id') or ''),
                index=idx,
            )
        elif op == 'save_draft':
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None:
                    t['draft_text'] = str(msg.get('text') or '')
                    if not t.get('running') and not msg.get('keep_notice'):
                        t['status'] = ''  # the composer hides its notice on the next edit
                    self._save_threads_locked()
        elif op == 'attach_files':
            raw_paths = msg.get('paths')
            paths = [p for p in raw_paths if isinstance(p, str) and p] if isinstance(raw_paths, list) else []
            self._report_failure(tid, lambda: self.stage_files(paths, thread_id=tid))
        elif op == 'use_ocr':
            self._use_ocr(tid, str(msg.get('attachment_id') or ''))
        elif op == 'paste_image':
            self._report_failure(tid, lambda: self.stage_clipboard_image(thread_id=tid))
        elif op == 'query_mentions':
            self._reply(conn, {'op': 'mentions', 'request': msg.get('request'),
                               'items': self.mentions.search(str(msg.get('query') or ''))})
        elif op == 'pick_mention':
            mention_id = str(msg.get('mention_id') or '')
            ok = self._report_failure(tid, lambda: self.stage_mention(mention_id, thread_id=tid))
            self._reply(conn, {'op': 'mention_staged', 'request': msg.get('request'), 'ok': ok})
        elif op == 'voice_toggle':
            self._report_failure(tid, lambda: self.voice.toggle(tid))
        elif op == 'voice_cancel':
            self.voice.cancel()
        elif op == 'expand_playbook':
            expanded = self.playbooks.expand(str(msg.get('text') or ''))
            with self._lock:
                t = self._find_thread_locked(tid)
                if t is not None and expanded:
                    t['draft_text'] = expanded
                    # Tells the composer to replace its text, which it otherwise owns.
                    t['draft_revision'] = int(t.get('draft_revision') or 0) + 1
                    self._save_threads_locked()
            self._broadcast_state()
        elif op == 'branch_thread':
            self._report_failure(tid, lambda: self.branch_thread(tid, msg.get('message_index')))
        elif op == 'export_thread':
            self._report_failure(tid, lambda: self.export_thread_markdown(tid))
        elif op == 'send':
            self._report_failure(tid, lambda: self.send_prompt(tid, str(msg.get('text') or ''), target=msg.get('target')))
        elif op == 'get_step_detail':
            self._dispatch_step_op(tid, msg, conn)
        elif op == 'stop':
            self.stop_turn(tid)
        elif op == 'pause_all_and_quit':
            self._pause_turns()
        elif op == 'approval':
            self.resolve_approval(
                tid,
                str(msg.get('approval_id') or ''),
                str(msg.get('decision') or 'deny'),
            )
        elif op == 'answer_question':
            opt_raw = msg.get('option_index')
            opt_idx = int(opt_raw) if isinstance(opt_raw, int) and not isinstance(opt_raw, bool) else None
            custom_txt = str(msg.get('custom_text') or '') if 'custom_text' in msg else None
            self.resolve_question(
                tid,
                str(msg.get('question_id') or ''),
                option_index=opt_idx,
                custom_text=custom_txt,
                cancel=bool(msg.get('cancel', False)),
            )
        elif op == 'open_outcome':
            oc = msg.get('outcome')
            if isinstance(oc, dict):
                self._open_for(tid, str(oc.get('app') or 'the app'), lambda: self.activate_outcome(tid, oc))
        elif op in self.CHECKPOINT_OPS:
            self._dispatch_checkpoint_op(op, tid, msg, conn)
        elif op in self.LINK_OPS:
            self._dispatch_link_op(op, tid, msg, conn)
        elif op == 'login_provider':
            self.launch_provider_login(str(msg.get('provider') or 'claude'))
        elif op == 'install_provider':
            self.launch_provider_install(str(msg.get('provider') or ''))
        elif op == 'refresh_providers':
            self.refresh_providers()
            self._broadcast_state()
        elif op == 'open_settings':
            page = msg.get('tab') if msg.get('tab') in ('usage', 'models') else 'actions'
            if self.desktop is not None and getattr(self.desktop, 'settings', None) is not None:
                if GLib is not None:
                    GLib.idle_add(lambda: (self.desktop.settings.show(page), False)[1])
                else:
                    self.desktop.settings.show(page)
        elif op == 'enable_mcp':
            mcp = getattr(self.desktop, 'mcp', None) if self.desktop is not None else None
            if mcp is not None:
                mcp.set_enabled(True)
            self._broadcast_state()
        elif op in ('stage_attachment', 'stage_transcript', 'show'):
            att = msg.get('attachment') if isinstance(msg.get('attachment'), dict) else None
            prompt = str(msg.get('prompt') or '').strip() or None
            new_thr = bool(msg.get('new_thread', True))
            # Never auto-send pre-staged attachments over the UI socket
            if GLib is not None:
                GLib.idle_add(
                    lambda p=prompt, a=att, nt=new_thr: (
                        self.show(prompt=p, attachment=a, auto_send=False, new_thread=nt),
                        False,
                    )[1]
                )
            else:
                self.show(prompt=prompt, attachment=att, auto_send=False, new_thread=new_thr)

    def _pause_turns(self) -> None:
        with self._lock:
            for tid in tuple(self._turn_handles):
                thread = self._find_thread_locked(tid)
                if thread and not thread.get('_explicit_stop'):
                    self.stop_turn(tid, pause=True)

    def shutdown(self) -> None:
        self._stopped = True
        self.voice.cancel()
        self._pause_turns()
        with self._lock:
            feeds = list(self._clients.values())
        if self._auth_refresh_timer and GLib is not None:
            GLib.source_remove(self._auth_refresh_timer)
            self._auth_refresh_timer = 0
        self._auth_monitors.clear()
        if getattr(self, '_schedule_timer', 0) and GLib is not None:
            GLib.source_remove(self._schedule_timer)
            self._schedule_timer = 0
        if self._poll_timer and GLib is not None:
            GLib.source_remove(self._poll_timer)
            self._poll_timer = 0
        if self._server_watch and GLib is not None:
            GLib.source_remove(self._server_watch)
            self._server_watch = 0
        if self._server_sock is not None:
            try:
                self._server_sock.close()
            except OSError:
                pass
            self._server_sock = None
        if self._ui_proc is not None and self._ui_proc.poll() is None:
            try:
                self._ui_proc.terminate()
            except OSError:
                pass
        try:
            self.socket_path.unlink(missing_ok=True)
        except OSError:
            pass
        for feed in feeds:
            feed.close()
        self.activities.close()
        self.usage.shutdown()
        self.titles.shutdown()
        self._pool.shutdown(wait=False)
