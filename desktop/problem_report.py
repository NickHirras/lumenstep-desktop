# SPDX-License-Identifier: GPL-2.0-or-later
"""Interactive problem report builder and Sentry User Feedback sender.

Nothing leaves the computer unseen: `prepare_report()` scrubs file paths,
account names, computer names, runtime folders, tokens and incidental email
addresses on this computer, producing the exact plain-text document shown in
System Settings -> About -> Report a Problem. Only when the person reviews that
whole document and chooses Send Report does `send_report()` post that exact
text once as a Sentry feedback envelope item over HTTPS with zero redirects.
"""
from __future__ import annotations

from datetime import datetime, timezone
import json
import os
from pathlib import Path
import platform
import re
import urllib.error
import urllib.parse
import urllib.request
import uuid

import crash_reports
import hardware_report

CATEGORIES: tuple[str, ...] = (
    'Apps',
    'Desktop & Windows',
    'Hardware, Display or Wi-Fi',
    'Updates & Store',
    'Other',
)

REPORT_HEADER = 'LumenStep problem report 1'
REPORT_PREFIX = 'LumenStep problem report '
MAX_SUMMARY_LEN = 200
MAX_CONTACT_LEN = 200
MAX_DETAILS_LEN = 12000
MAX_REPORT_LEN = 32768
MAX_LOG_TAIL_BYTES = 65536
USER_AGENT = 'lumenstep-problem-reporter/1.0'

_TRACE_START_RE = re.compile(
    r'^(?:Traceback \(most recent call last\):|===\s*LUMEN_NATIVE_(?:CRASH|EXCEPTION)\b)'
)
_TRACE_END_RE = re.compile(r'^===\s*END_LUMEN_NATIVE_(?:CRASH|EXCEPTION)\s*===$')
_ERROR_SIGNAL_RE = re.compile(
    r'(?i)\b(?:error|errors|errno|crash|crashed|traceback|warning|warnings|warn|'
    r'exception|uncaught|fatal|critical|segfault|sigsegv|sigabrt|sigbus|sigill|sigfpe|'
    r'failed|failure|panic)\b|unrecognized selector'
)


def _personal_session_allowed() -> bool:
    if os.environ.get('LUMEN_PROBLEM_REPORT_DISABLED') == '1':
        return False
    if 'LUMEN_SESSION_TEST' in os.environ:
        return False
    if 'LUMEN_PERSONAL' not in os.environ:
        return False
    if crash_reports._is_live_boot():
        return False
    return True


def may_send() -> bool:
    """True when this session may offer and send reviewed problem reports."""
    if os.environ.get('LUMEN_PROBLEM_REPORT_ALLOW') == '1':
        return True
    return _personal_session_allowed()


def _sanitize_contact(value: str) -> str:
    """Keep a voluntarily entered contact email intact while stripping secrets and paths."""
    if not isinstance(value, str) or not value:
        return ''
    cleaned = ' '.join(value.split())[:MAX_CONTACT_LEN]
    if not cleaned:
        return ''
    for needle, replacement in crash_reports._sensitive_tokens():
        if needle in cleaned:
            cleaned = cleaned.replace(needle, replacement)
    cleaned = crash_reports._RUN_USER_RE.sub('/run/user/<id>', cleaned)
    cleaned = crash_reports._HOME_PATH_RE.sub('~', cleaned)
    cleaned = crash_reports._SECRET_RE.sub('<secret>', cleaned)
    cleaned = crash_reports._BEARER_RE.sub(r'\1=<secret>', cleaned)
    return cleaned.strip()


def _log_source() -> Path | None:
    explicit = os.environ.get('LUMEN_LOGS', '').strip()
    if explicit:
        return Path(explicit)
    xdg_state = os.environ.get('XDG_STATE_HOME', '').strip()
    if xdg_state and os.path.isabs(xdg_state):
        latest = Path(xdg_state) / 'lumenstep' / 'logs' / 'latest'
        if latest.exists():
            return latest
    elif os.environ.get('LUMEN_PROBLEM_REPORT_DISABLED') != '1':
        latest = Path.home() / '.local/state' / 'lumenstep' / 'logs' / 'latest'
        if latest.exists():
            return latest
    out = os.environ.get('LUMEN_OUT', '').strip()
    if out:
        return Path(out)
    return None


def _candidate_log_files(source: Path | None) -> list[Path]:
    if source is None:
        return []
    try:
        if source.is_file():
            return [source]
        if not source.is_dir():
            return []
    except OSError:
        return []

    found: list[tuple[float, str, Path]] = []
    seen_inodes: set[tuple[int, int]] = set()
    try:
        entries = list(source.iterdir())
    except OSError:
        return []
    for entry in entries:
        if not entry.name.endswith('.log'):
            continue
        try:
            st = entry.stat()
        except OSError:
            continue
        if not os.path.isfile(entry):
            continue
        ident = (st.st_dev, st.st_ino)
        if ident in seen_inodes:
            continue
        seen_inodes.add(ident)
        found.append((st.st_mtime, entry.name, entry))
    found.sort(key=lambda item: (item[0], item[1]))
    return [item[2] for item in found]


def _read_tail_lines(path: Path) -> list[str]:
    try:
        with path.open('rb') as handle:
            handle.seek(0, os.SEEK_END)
            size = handle.tell()
            if size <= 0:
                return []
            offset = max(0, size - MAX_LOG_TAIL_BYTES)
            handle.seek(offset, os.SEEK_SET)
            raw = handle.read(MAX_LOG_TAIL_BYTES)
    except OSError:
        return []
    text = raw.decode('utf-8', errors='replace')
    lines = text.splitlines()
    if offset > 0 and lines:
        # Drop a partial leading line when seeking into the middle of a large log.
        lines = lines[1:]
    return lines


def _extract_signal_lines(lines: list[str], prefix: str) -> list[str]:
    matched: list[str] = []
    in_trace = False
    saw_trace_body = False
    for raw_line in lines:
        cleaned_raw = ''.join(ch for ch in raw_line if ch == '\t' or ord(ch) >= 32).rstrip()
        if not cleaned_raw.strip():
            if in_trace and saw_trace_body:
                in_trace = False
                saw_trace_body = False
            continue
        if _TRACE_START_RE.search(cleaned_raw.strip()):
            in_trace = True
            saw_trace_body = False
            line_out = f'{prefix}{cleaned_raw}' if prefix else cleaned_raw
            matched.append(crash_reports.scrub_text(line_out))
            continue
        if in_trace:
            if _TRACE_END_RE.search(cleaned_raw.strip()):
                line_out = f'{prefix}{cleaned_raw}' if prefix else cleaned_raw
                matched.append(crash_reports.scrub_text(line_out))
                in_trace = False
                saw_trace_body = False
                continue
            if cleaned_raw.startswith((' ', '\t')) or crash_reports._BT_LINE_RE.match(cleaned_raw):
                saw_trace_body = True
                line_out = f'{prefix}{cleaned_raw}' if prefix else cleaned_raw
                matched.append(crash_reports.scrub_text(line_out))
                continue
            # First non-indented line after traceback frames is the exception summary line.
            in_trace = False
            if saw_trace_body or _ERROR_SIGNAL_RE.search(cleaned_raw):
                saw_trace_body = False
                line_out = f'{prefix}{cleaned_raw}' if prefix else cleaned_raw
                matched.append(crash_reports.scrub_text(line_out))
                continue
            saw_trace_body = False
        if _ERROR_SIGNAL_RE.search(cleaned_raw):
            line_out = f'{prefix}{cleaned_raw}' if prefix else cleaned_raw
            matched.append(crash_reports.scrub_text(line_out))
    return matched


def collect_recent_errors(*, max_lines: int = 40, max_bytes: int = 8192) -> str:
    """Collect recent scrubbed error, warning, exception and crash lines from session logs."""
    if max_lines <= 0 or max_bytes <= 0:
        return ''
    source = _log_source()
    files = _candidate_log_files(source)
    if not files:
        return ''
    use_prefix = source is not None and source.is_dir()
    collected: list[str] = []
    for log_file in files:
        prefix = f'{log_file.name}: ' if use_prefix else ''
        collected.extend(_extract_signal_lines(_read_tail_lines(log_file), prefix))
    if not collected:
        return ''
    kept = collected[-max_lines:]
    while kept and len('\n'.join(kept).encode('utf-8')) > max_bytes:
        if len(kept) == 1:
            encoded = kept[0].encode('utf-8')[:max_bytes]
            kept = [encoded.decode('utf-8', errors='ignore').rstrip()]
            break
        kept.pop(0)
    return crash_reports.scrub_text('\n'.join(line for line in kept if line))


def prepare_report(
    category: str,
    summary: str,
    details: str = '',
    contact: str = '',
    include_hardware: bool = False,
    include_logs: bool = False,
    hardware_text: str = '',
) -> str:
    """Build the scrubbed plain-text problem report shown for full inspection before sending."""
    if not isinstance(category, str) or category not in CATEGORIES:
        raise ValueError('Choose an area for this problem report.')
    if not isinstance(summary, str):
        raise ValueError('Describe what went wrong in a few words.')
    clean_summary = ' '.join(summary.split())
    if not clean_summary:
        raise ValueError('Describe what went wrong in a few words.')
    if len(clean_summary) > MAX_SUMMARY_LEN:
        raise ValueError('Keep the summary to 200 characters or fewer.')

    scrubbed_summary = crash_reports.scrub_text(clean_summary)
    clean_contact = _sanitize_contact(contact)
    raw_details = (details if isinstance(details, str) else '').replace('\r\n', '\n').replace('\r', '\n').strip()
    scrubbed_details = crash_reports.scrub_text(raw_details[:MAX_DETAILS_LEN])

    rel = crash_reports.release_version()
    arch = platform.machine()
    env = crash_reports.environment_name()
    lines = [
        REPORT_HEADER,
        f'LumenStep: {rel} ({arch}, {env})',
        f'Area: {category}',
        f'Summary: {scrubbed_summary}',
    ]
    if clean_contact:
        lines.append(f'Contact: {clean_contact}')
    lines.extend([
        '',
        'Details:',
        scrubbed_details if scrubbed_details else '(none provided)',
    ])

    if include_hardware:
        hw = (hardware_text if isinstance(hardware_text, str) else '').strip()
        if not hw:
            hw = str((hardware_report.read() or {}).get('text') or '').strip()
        hw = crash_reports.scrub_text(hw)
        lines.extend([
            '',
            'Hardware summary:',
            hw if hw else '(unavailable)',
        ])

    if include_logs:
        err_lines = collect_recent_errors()
        lines.extend([
            '',
            'Recent error lines:',
            err_lines if err_lines else '(no recent error lines found)',
        ])

    report = '\n'.join(lines) + '\n'
    if len(report) > MAX_REPORT_LEN:
        report = report[:MAX_REPORT_LEN - 1].rstrip() + '\n'
    return report


def parse_report_metadata(report_text: str) -> tuple[str, str]:
    """Extract (category, contact) from the header block of a reviewed problem report."""
    if not isinstance(report_text, str) or not report_text.startswith(REPORT_PREFIX):
        return 'Other', ''
    header_part = report_text.split('\nDetails:\n', 1)[0]
    category = 'Other'
    contact = ''
    for line in header_part.splitlines():
        if line.startswith('Area: '):
            candidate = line[len('Area: '):].strip()
            if candidate in CATEGORIES:
                category = candidate
        elif line.startswith('Contact: '):
            contact = _sanitize_contact(line[len('Contact: '):])
    return category, contact


def send_report(
    report_text: str,
    *,
    contact: str = '',
    category: str = 'Other',
    associated_event_id: str = '',
) -> bool:
    """Post an explicitly reviewed problem report as a Sentry feedback envelope item."""
    if not isinstance(report_text, str):
        return False
    if not report_text.startswith(REPORT_PREFIX) or len(report_text) > MAX_REPORT_LEN:
        return False
    if not may_send():
        return False

    dsn = crash_reports.shell_dsn()
    try:
        envelope_url, public_key, _ = crash_reports._parse_dsn(dsn)
    except ValueError:
        return False

    host = urllib.parse.urlsplit(dsn).hostname or ''
    if not _personal_session_allowed() and host not in crash_reports.LOCAL_HOSTS:
        return False

    valid_category = category if category in CATEGORIES else 'Other'
    clean_contact = _sanitize_contact(contact)
    clean_assoc = ' '.join((associated_event_id if isinstance(associated_event_id, str) else '').split())

    event_id = uuid.uuid4().hex
    sent_at = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%fZ')
    feedback_ctx: dict[str, str] = {'message': report_text}
    if clean_contact:
        feedback_ctx['contact_email'] = clean_contact
    if clean_assoc:
        feedback_ctx['associated_event_id'] = clean_assoc

    payload = {
        'event_id': event_id,
        'timestamp': sent_at,
        'platform': 'python',
        'level': 'info',
        'release': crash_reports.release_version(),
        'environment': crash_reports.environment_name(),
        'tags': {
            'arch': platform.machine(),
            'desktop': 'LumenStep',
            'area': valid_category,
        },
        'contexts': {
            'feedback': feedback_ctx,
        },
    }

    envelope_header = json.dumps({'event_id': event_id, 'sent_at': sent_at, 'dsn': dsn}, separators=(',', ':'))
    item_header = json.dumps({'type': 'feedback', 'content_type': 'application/json'}, separators=(',', ':'))
    item_body = json.dumps(payload, separators=(',', ':'))
    wire = f'{envelope_header}\n{item_header}\n{item_body}\n'.encode('utf-8')

    req = urllib.request.Request(
        envelope_url,
        data=wire,
        headers={
            'Content-Type': 'application/x-sentry-envelope',
            'User-Agent': USER_AGENT,
            'X-Sentry-Auth': (
                f'Sentry sentry_version=7, sentry_key={public_key}, '
                f'sentry_client={USER_AGENT}'
            ),
        },
        method='POST',
    )
    try:
        with urllib.request.build_opener(crash_reports._NoRedirect).open(
            req, timeout=crash_reports.ENVELOPE_TIMEOUT
        ) as resp:
            return 200 <= resp.status < 300
    except urllib.error.HTTPError as err:
        err.close()
        return False
    except Exception:
        return False
