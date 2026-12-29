# SPDX-License-Identifier: GPL-2.0-or-later
"""LumenStep Assistant drivers for subscription agents and local inference.

Supported protocols:
1. Agent Client Protocol (ACP) JSON-RPC 2.0 over stdio:
   - Google Antigravity (`agy acp --stdio`)
   - GitHub Copilot (`copilot --acp`)
   - User-defined Custom ACP Agents (`opencode`, `gemini`, etc.)
2. Claude Code Streaming JSON (`claude -p --input-format stream-json --output-format stream-json`)
3. OpenAI Codex App Server JSON-RPC 2.0 over stdio (`codex app-server`)
4. Grok Build Streaming JSON (`grok -p --output-format stream-json`)
5. Managed offline inference or explicitly connected model services.
6. Offline deterministic `FixtureAgentDriver` (`LUMEN_ASSISTANT_TEST=1`)
"""
from __future__ import annotations

import base64
from collections import deque
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid

import assistant_approvals
import assistant_timeline
from assistant_timeline import Call, Change


# Each built-in `install_hint` is the vendor's own Linux installer command. It installs for the
# current user without root, and `provider_install_command` hands it to Terminal unchanged.
BUILTIN_PROVIDERS: tuple[dict, ...] = (
    {
        'id': 'claude',
        'name': 'Claude Code',
        'binary': 'claude',
        'protocol': 'claude_stream',
        'login_cmd': ['claude', 'auth', 'login'],
        'install_hint': 'curl -fsSL https://claude.ai/install.sh | bash',
        'docs_url': 'https://docs.anthropic.com/en/docs/claude-code',
    },
    {
        'id': 'codex',
        'name': 'OpenAI Codex',
        'binary': 'codex',
        'protocol': 'codex_app_server',
        'login_cmd': ['codex', 'login'],
        'install_hint': 'curl -fsSL https://chatgpt.com/codex/install.sh | sh',
        'docs_url': 'https://github.com/openai/codex',
    },
    {
        'id': 'antigravity',
        'name': 'Google Antigravity',
        'binary': 'agy',
        'protocol': 'acp',
        'login_cmd': ['agy', 'login'],
        'install_hint': 'curl -fsSL https://antigravity.google/cli/install.sh | bash',
        'docs_url': 'https://antigravity.google',
    },
    {
        'id': 'grok',
        'name': 'Grok Build',
        'binary': 'grok',
        'protocol': 'grok_stream',
        'login_cmd': ['grok', 'login'],
        'install_hint': 'curl -fsSL https://x.ai/cli/install.sh | bash',
        'docs_url': 'https://x.ai',
    },
    {
        'id': 'copilot',
        'name': 'GitHub Copilot',
        'binary': 'copilot',
        'protocol': 'acp',
        'login_cmd': ['copilot', 'login'],
        'install_hint': 'curl -fsSL https://gh.io/copilot-install | bash',
        'docs_url': 'https://docs.github.com/copilot/how-tos/copilot-cli',
    },
)


def provider_install_command(spec: dict) -> str:
    """Return the official installer command for a built-in provider, or '' for a custom agent."""
    pid = str(spec.get('id') or '')
    return next((str(b['install_hint']) for b in BUILTIN_PROVIDERS if b['id'] == pid), '')


def _augmented_search_path(env: dict | None = None) -> str:
    base_env = os.environ if env is None else env
    cur = base_env.get('PATH', '/usr/bin:/bin')
    home = Path(base_env.get('HOME') or Path.home())
    extras = [
        str(home / '.local/bin'),
        str(home / '.npm-global/bin'),
        str(home / 'bin'),
        '/usr/local/bin',
    ]
    parts = cur.split(':') if cur else []
    for ex in extras:
        if ex not in parts:
            parts.insert(0, ex)
    return ':'.join(parts)


def find_cli_binary(binary_name: str, *, which_fn=shutil.which, env: dict | None = None) -> str | None:
    if not binary_name:
        return None
    if '/' in binary_name:
        p = Path(binary_name).expanduser()
        return str(p) if (p.is_file() and os.access(p, os.X_OK)) else None
    found = which_fn(binary_name, path=_augmented_search_path(env))
    return str(found) if found else None


def resolve_lumen_mcp_command() -> str:
    override = (os.environ.get('LUMEN_MCP_BIN') or '').strip()
    if override and os.path.isfile(override) and os.access(override, os.X_OK):
        return override
    local = Path(__file__).resolve().parent / 'lumen-mcp'
    if local.is_file() and os.access(local, os.X_OK):
        return str(local)
    if os.path.isfile('/usr/bin/lumen-mcp') and os.access('/usr/bin/lumen-mcp', os.X_OK):
        return '/usr/bin/lumen-mcp'
    return str(local)


def test_mode_enabled(env: dict | None = None) -> bool:
    e = os.environ if env is None else env
    return e.get('LUMEN_ASSISTANT_TEST') == '1'


EFFORT_DISPLAY_LABELS: dict[str, str] = {
    'low': 'Low',
    'medium': 'Medium',
    'high': 'High',
    'xhigh': 'XHigh',
    'max': 'Max',
    'ultra': 'Ultra',
    'persistent': 'Persistent',
}


def format_effort_label(effort: str) -> str:
    clean = (effort or '').strip().lower()
    if not clean:
        return ''
    return EFFORT_DISPLAY_LABELS.get(clean, clean.capitalize())


def clean_tool_display_name(raw_name: str) -> str:
    s = (raw_name or '').strip()
    if s.startswith('mcp__lumenstep__'):
        return 'lumen-mcp · ' + s[len('mcp__lumenstep__'):]
    if s.startswith('mcp__') and '__' in s[5:]:
        srv, rest = s[5:].split('__', 1)
        return f'{srv} · {rest}'
    return s


_AGY_ISOLATION_ENV_KEYS: tuple[str, ...] = (
    'AGY_CLI_FORCE_FILE_TOKEN_STORAGE',
    'AGY_ACP_FORCE_FILE_STORAGE',
    'GEMINI_HOME',
    'ANTIGRAVITY_APP_DATA_DIR',
    'ANTIGRAVITY_AGENT',
    'ANTIGRAVITY_LS_ADDRESS',
    'ANTIGRAVITY_CSRF_TOKEN',
    'ANTIGRAVITY_CONVERSATION_ID',
    'ANTIGRAVITY_ROOT_CONVERSATION_ID',
    'ANTIGRAVITY_TRAJECTORY_ID',
    'ANTIGRAVITY_SOURCE_METADATA',
)


def _clean_agy_env(base_env: dict | None = None) -> dict[str, str]:
    env = {
        k: v
        for k, v in (os.environ if base_env is None else base_env).items()
        if not k.startswith(('AGY_', 'ANTIGRAVITY_')) and k != 'GEMINI_HOME'
    }
    return env


def _extract_version_tuple(model_id: str) -> tuple[int, ...]:
    """Extract semantic (major, minor, ...) version integers, ignoring 8-digit release dates."""
    s = (model_id or '').lower().replace('.', '-')
    nums: list[int] = []
    for tok in s.split('-'):
        if tok.isdigit() and len(tok) < 6:
            nums.append(int(tok))
    if not nums:
        return (0, 0)
    if len(nums) == 1:
        return (nums[0], 0)
    return tuple(nums[:3])


def _claude_family_group(model_id: str) -> tuple[int, str]:
    low = (model_id or '').lower()
    if 'opus' in low:
        return (0, 'Opus')
    if 'fable' in low:
        return (1, 'Fable')
    if 'sonnet' in low:
        return (2, 'Sonnet')
    if 'haiku' in low:
        return (3, 'Haiku')
    return (4, 'Other')


def _codex_family_group(model_id: str) -> tuple[int, str]:
    low = (model_id or '').lower()
    if 'astra' in low:
        return (0, 'Astra')
    if 'sol' in low:
        return (1, 'Sol')
    return (2, 'Specialty')


def _grok_family_group(model_id: str) -> tuple[int, str]:
    low = (model_id or '').lower()
    if low.startswith('grok-') or low.startswith('composer-'):
        return (0, 'Grok & Composer')
    if low.startswith('claude-'):
        return (1, 'Claude')
    if low.startswith('gemini-'):
        return (2, 'Gemini')
    if low.startswith('gpt-'):
        return (3, 'GPT')
    return (4, 'Other')


def _copilot_family_group(model_id: str) -> tuple[int, str]:
    low = (model_id or '').lower()
    if low == 'auto':
        return (0, 'Auto')
    if low.startswith('claude-'):
        return (1, 'Claude')
    if low.startswith('gpt-'):
        return (2, 'GPT')
    if low.startswith('gemini-'):
        return (3, 'Gemini')
    return (4, 'Other')


def _pretty_claude_model_label(model_id: str) -> str:
    s = (model_id or '').strip()
    low = s.lower()
    if low.startswith('claude-'):
        rest = s[len('claude-'):]
    else:
        rest = s
    # Strip trailing 8-digit release date (e.g. -20251101)
    parts = rest.split('-')
    if len(parts) >= 2 and len(parts[-1]) == 8 and parts[-1].isdigit():
        parts = parts[:-1]
    if not parts:
        return s
    family = parts[0].capitalize()
    nums = [p for p in parts[1:] if p.replace('.', '', 1).isdigit()]
    tail = [p for p in parts[1:] if not p.replace('.', '', 1).isdigit()]
    ver = '.'.join(nums) if nums else ''
    label = f'{family} {ver}'.strip()
    if tail:
        label = f"{label} ({' '.join(tail)})".strip()
    return label or s


def _pretty_generic_model_label(model_id: str) -> str:
    s = (model_id or '').strip()
    low = s.lower()
    if low == 'auto':
        return 'Auto'
    if low.startswith('claude-'):
        return _pretty_claude_model_label(s)
    if low.startswith('gpt-'):
        parts = s.split('-')
        return 'GPT-' + '-'.join(p.capitalize() if not p[0].isdigit() else p for p in parts[1:])
    if low.startswith('grok-'):
        return 'Grok ' + s[5:]
    if low.startswith('gemini-'):
        parts = s.split('-')
        return ' '.join(p.capitalize() for p in parts)
    if low.startswith('composer-'):
        return 'Composer ' + s[9:]
    if low.startswith('mai-'):
        parts = s.split('-')
        return 'MAI ' + ' '.join(p.capitalize() if not p[0].isdigit() else p for p in parts[1:])
    if low.startswith('kimi-'):
        parts = s.split('-')
        return 'Kimi ' + ' '.join(p.upper() if p.startswith('k') and any(c.isdigit() for c in p) else p.capitalize() for p in parts[1:])
    return s


def _parse_simple_toml_kv(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    if not path.is_file():
        return out
    try:
        for raw in path.read_text(encoding='utf-8').splitlines():
            line = raw.strip()
            if not line or line.startswith('#') or line.startswith('[') or '=' not in line:
                continue
            k, v = line.split('=', 1)
            k = k.strip()
            v = v.split('#', 1)[0].strip().strip('"').strip("'")
            if k and v:
                out[k] = v
    except OSError:
        pass
    return out


_GROK_MODELS_CACHE: dict[str, tuple[float, list[str], str]] = {}
_AGY_MODELS_CACHE: dict[str, tuple[float, list[tuple[str, str]]]] = {}
_COPILOT_MODELS_CACHE: dict[str, tuple[float, list[str]]] = {}
_JSONC_COMMENT_RE = re.compile(r'"(?:\\.|[^"\\])*"|//[^\r\n]*|/\*[\s\S]*?\*/')
_JSONC_COMMA_RE = re.compile(r'("(?:\\.|[^"\\])*")|,(\s*[}\]])')


def _load_jsonc_dict(path: Path) -> dict | None:
    """Parse a JSON or JSONC object file (`//` / `/* */` comments and trailing commas)."""
    if not path.is_file():
        return None
    try:
        raw = path.read_text(encoding='utf-8')
        cleaned = _JSONC_COMMENT_RE.sub(
            lambda m: m.group(0) if m.group(0).startswith('"') else '',
            raw,
        )
        cleaned = _JSONC_COMMA_RE.sub(
            lambda m: m.group(1) if m.group(1) is not None else m.group(2),
            cleaned,
        )
        data = json.loads(cleaned)
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        return None


def _copilot_home_dir(home_dir: Path, env: dict | None = None) -> Path:
    base_env = os.environ if env is None else env
    override = (base_env.get('COPILOT_HOME') or '').strip()
    return Path(override).expanduser() if override else (home_dir / '.copilot')


def _parse_copilot_help_models(text: str) -> list[str]:
    """Extract quoted model IDs listed under the `model` key in `copilot help config`."""
    found: list[str] = []
    in_model = False
    for raw in (text or '').splitlines():
        s = raw.strip()
        if not in_model:
            if s.startswith('`model`:'):
                in_model = True
            continue
        if not s:
            if found:
                break
            continue
        if s.startswith('- "') and s.endswith('"'):
            mid = s[3:-1].strip()
            if mid and mid not in found:
                found.append(mid)
        elif s.startswith('`'):
            break
    return found


def _parse_agy_models_into_catalog(pairs: list[tuple[str, str]]) -> tuple[list[dict], str, str]:
    """Collapse Antigravity `(modelId, displayName)` variants (e.g. `-high`, `-xhigh`) into clean Model + Effort entries."""
    known_efforts = ('low', 'medium', 'high', 'xhigh', 'max')
    effort_order = {'low': 0, 'medium': 1, 'high': 2, 'xhigh': 3, 'max': 4}
    grouped_map: dict[str, dict] = {}
    order_keys: list[str] = []

    for mid, disp in pairs:
        low_id = mid.lower()
        matched_eff = ''
        base_id = mid
        for eff in known_efforts:
            suffix = f'-{eff}'
            if low_id.endswith(suffix):
                matched_eff = eff
                base_id = mid[:-len(suffix)]
                break
        base_label = disp
        if '(' in base_label and base_label.endswith(')'):
            paren = base_label[base_label.rfind('(') + 1:-1].strip().lower()
            if paren in known_efforts or paren == 'extra':
                base_label = base_label[:base_label.rfind('(')].strip()
        # Normalize "Gemini Neon" -> "Gemini 4 Neon" when ID has gemini-4-
        if base_id.startswith('gemini-4-') and base_label.startswith('Gemini ') and not base_label.startswith('Gemini 4 '):
            base_label = 'Gemini 4 ' + base_label[len('Gemini '):]

        if 'orchestrator' in base_id.lower():
            grp_rank, grp_name = (1, 'Orchestrator')
        elif base_id.lower().startswith('claude-'):
            grp_rank, grp_name = (2, 'Claude')
        elif base_id.lower().startswith('gemini-'):
            grp_rank, grp_name = (0, 'Gemini')
        else:
            grp_rank, grp_name = (3, 'Other')

        entry = grouped_map.get(base_id)
        if entry is None:
            entry = {
                'id': base_id,
                'label': base_label or _pretty_generic_model_label(base_id),
                'group': grp_name,
                '_group_rank': grp_rank,
                'efforts': [],
                'effortModelIds': {},
                'defaultEffort': '',
            }
            grouped_map[base_id] = entry
            order_keys.append(base_id)
        if matched_eff:
            if matched_eff not in entry['efforts']:
                entry['efforts'].append(matched_eff)
            entry['effortModelIds'][matched_eff] = mid
            if not entry['defaultEffort']:
                entry['defaultEffort'] = matched_eff

    gemini_tier_rank = {'neon': 0, 'carbon': 1, 'helium': 2, 'hydrogen': 3}

    def _agy_sort_key(bid: str):
        e = grouped_map[bid]
        low = bid.lower()
        tier = next((r for k, r in gemini_tier_rank.items() if k in low), 9)
        return (e['_group_rank'], tier, tuple(-v for v in _extract_version_tuple(bid)), order_keys.index(bid))

    models: list[dict] = []
    for bid in sorted(order_keys, key=_agy_sort_key):
        e = grouped_map[bid]
        e.pop('_group_rank', None)
        if e['efforts']:
            e['efforts'].sort(key=lambda x: effort_order.get(x, 99))
            if 'high' in e['efforts'] and 'neon' in bid.lower():
                e['defaultEffort'] = 'high'
            elif 'high' in e['efforts'] and 'carbon' in bid.lower():
                e['defaultEffort'] = 'high'
            elif not e['defaultEffort'] or e['defaultEffort'] not in e['efforts']:
                e['defaultEffort'] = 'high' if 'high' in e['efforts'] else e['efforts'][0]
        models.append(e)

    def_model = 'gemini-4-neon' if any(m['id'] == 'gemini-4-neon' for m in models) else models[0]['id']
    chosen = next((m for m in models if m['id'] == def_model), models[0])
    return models, def_model, str(chosen.get('defaultEffort') or '')


def discover_provider_models(
    pid: str,
    *,
    home_dir: Path,
    bin_path: str = '',
    auth_state: str = '',
    run_fn=subprocess.run,
    env: dict | None = None,
    reported: set[str] | None = None,
) -> tuple[list[dict], str, str]:
    """Return models, default ID and effort. Separate CLI reports from picker suggestions."""
    if reported is None:
        reported = set()
    if pid == 'claude':
        efforts = ['low', 'medium', 'high', 'xhigh', 'max']
        def_model = ''
        def_effort = 'high'
        settings_path = home_dir / '.claude/settings.json'
        if settings_path.is_file():
            try:
                st = json.loads(settings_path.read_text(encoding='utf-8'))
                if isinstance(st, dict):
                    if isinstance(st.get('model'), str) and st['model'].strip():
                        def_model = st['model'].strip()
                    if isinstance(st.get('effortLevel'), str) and st['effortLevel'].strip().lower() in efforts:
                        def_effort = st['effortLevel'].strip().lower()
            except (OSError, ValueError):
                pass

        disabled_labels: set[str] = set()
        cached_ids: list[str] = []
        claude_json = home_dir / '.claude.json'
        if claude_json.is_file():
            try:
                cj = json.loads(claude_json.read_text(encoding='utf-8'))
                if isinstance(cj, dict):
                    for opt in cj.get('additionalModelOptionsCache') or ():
                        if isinstance(opt, dict) and opt.get('disabled') and isinstance(opt.get('label'), str):
                            lbl_low = opt['label'].lower()
                            if 'opus 5.6' in lbl_low:
                                disabled_labels.add('claude-opus-5-6')
                            if 'sonnet 5.6' in lbl_low:
                                disabled_labels.add('claude-sonnet-5-6')
                    costs = cj.get('additionalModelCostsCache')
                    if isinstance(costs, dict):
                        cached_ids = [str(k) for k in costs.keys() if str(k) not in disabled_labels]
            except (OSError, ValueError):
                pass

        reported.update(cached_ids)
        source_set = set(cached_ids) if cached_ids else {
            'claude-opus-5-5', 'claude-opus-5',
            'claude-fable-5-2', 'claude-fable-5-1',
            'claude-sonnet-5-5', 'claude-sonnet-5',
            'claude-haiku-5-5', 'claude-haiku-4-5-20251001',
        }
        if def_model:
            source_set.add(def_model)

        # Group by family (Opus -> Fable -> Sonnet -> Haiku) and sort strictly newest-version-first per family,
        # keeping at most the 2 newest releases per family (plus def_model) so obsolete 4.5/4.6/4.7 tails don't clutter.
        by_family: dict[int, list[str]] = {}
        family_names: dict[int, str] = {}
        for mid in source_set:
            if mid in disabled_labels and mid != def_model:
                continue
            f_rank, f_name = _claude_family_group(mid)
            family_names[f_rank] = f_name
            by_family.setdefault(f_rank, []).append(mid)

        ordered: list[tuple[str, str]] = []
        for f_rank in sorted(by_family.keys()):
            f_name = family_names[f_rank]
            members = sorted(
                by_family[f_rank],
                key=lambda m: (_extract_version_tuple(m), m),
                reverse=True,
            )
            kept = members[:2]
            if def_model in members and def_model not in kept:
                kept.append(def_model)
            for mid in kept:
                ordered.append((mid, f_name))

        if not ordered:
            ordered = [
                ('claude-opus-5-5', 'Opus'),
                ('claude-fable-5-2', 'Fable'),
                ('claude-sonnet-5-5', 'Sonnet'),
                ('claude-haiku-5-5', 'Haiku'),
            ]
        if not def_model:
            def_model = 'claude-opus-5-5' if any(m == 'claude-opus-5-5' for m, _ in ordered) else ordered[0][0]
        models = [
            {
                'id': mid,
                'label': _pretty_claude_model_label(mid),
                'group': grp,
                'efforts': list(efforts),
                'defaultEffort': def_effort,
            }
            for mid, grp in ordered
        ]
        return models, def_model, def_effort

    if pid == 'codex':
        toml_kv = _parse_simple_toml_kv(home_dir / '.codex/config.toml')
        cfg_model = toml_kv.get('model', '')
        cfg_effort = toml_kv.get('model_reasoning_effort', '').lower()
        raw_models: list[dict] = []
        cache_path = home_dir / '.codex/models_cache.json'
        if cache_path.is_file():
            try:
                mc = json.loads(cache_path.read_text(encoding='utf-8'))
                for item in (mc.get('models') or ())[:16]:
                    if not isinstance(item, dict) or not item.get('slug'):
                        continue
                    slug = str(item['slug'])
                    available = item.get('visibility', 'list') == 'list' and not item.get('disabled')
                    if available:
                        reported.add(slug)
                    disp = str(item.get('display_name') or _pretty_generic_model_label(slug))
                    sup = [
                        str(e.get('effort')).lower()
                        for e in (item.get('supported_reasoning_levels') or ())
                        if isinstance(e, dict) and e.get('effort')
                    ] or ['low', 'medium', 'high', 'xhigh']
                    m_def = str(item.get('default_reasoning_level') or 'medium').lower()
                    if m_def not in sup:
                        m_def = sup[0]
                    f_rank, f_name = _codex_family_group(slug)
                    raw_models.append({
                        'id': slug,
                        **({} if available else {'disabled': True}),
                        'label': disp,
                        'group': f_name,
                        '_rank': f_rank,
                        'efforts': sup,
                        'defaultEffort': m_def,
                    })
            except (OSError, ValueError):
                pass
        if not raw_models:
            raw_models = [
                {'id': 'gpt-6.3-astra', 'label': 'GPT-6.3-Astra', 'group': 'Astra', '_rank': 0, 'efforts': ['low', 'medium', 'high', 'xhigh', 'max'], 'defaultEffort': 'medium'},
                {'id': 'gpt-6.2-sol', 'label': 'GPT-6.2-Sol', 'group': 'Sol', '_rank': 1, 'efforts': ['low', 'medium', 'high', 'xhigh', 'max'], 'defaultEffort': 'medium'},
                {'id': 'gpt-reserve', 'label': 'GPT-Reserve', 'group': 'Specialty', '_rank': 2, 'efforts': ['low', 'medium', 'high', 'xhigh', 'max'], 'defaultEffort': 'medium'},
            ]
        first_slug = raw_models[0]['id']
        def_model = cfg_model if any(m['id'] == cfg_model for m in raw_models) else first_slug

        # Group by family (Astra -> Sol -> Specialty) and sort newest-version-first within each family (top 3 per family)
        by_fam: dict[int, list[dict]] = {}
        for m in raw_models:
            by_fam.setdefault(m['_rank'], []).append(m)
        models = []
        for r_key in sorted(by_fam.keys()):
            fam_items = sorted(
                by_fam[r_key],
                key=lambda x: _extract_version_tuple(x['id']),
                reverse=True,
            )
            kept = fam_items[:3]
            for extra in fam_items[3:]:
                if extra['id'] == def_model:
                    kept.append(extra)
            for item in kept:
                item.pop('_rank', None)
                models.append(item)
        chosen_m = next((m for m in models if m['id'] == def_model), models[0])
        def_effort = cfg_effort if cfg_effort in chosen_m['efforts'] else chosen_m['defaultEffort']
        return models, def_model, def_effort

    if pid == 'grok':
        efforts = ['low', 'medium', 'high', 'xhigh']
        def_effort = 'high'
        raw_ids: list[str] = []
        def_id = ''
        if bin_path and auth_state == 'signed_in':
            now = time.monotonic()
            cached = _GROK_MODELS_CACHE.get(bin_path)
            if cached and (now - cached[0]) < 120.0:
                _, raw_ids, def_id = cached
            else:
                try:
                    proc = run_fn([bin_path, 'models'], capture_output=True, text=True, timeout=2.5, check=False, env=env)
                    for line in (proc.stdout or '').splitlines():
                        s = line.strip()
                        if s.startswith(('* ', '- ')):
                            is_star = s.startswith('* ')
                            tok = s[2:].split('(', 1)[0].strip()
                            if tok and tok != 'default' and tok not in raw_ids:
                                raw_ids.append(tok)
                                if is_star and not def_id:
                                    def_id = tok
                    if raw_ids:
                        _GROK_MODELS_CACHE[bin_path] = (now, list(raw_ids), def_id or raw_ids[0])
                except (OSError, subprocess.SubprocessError):
                    pass
        reported.update(raw_ids)
        if not raw_ids:
            raw_ids = ['grok-4.7', 'grok-4.6', 'composer-2.5']
        if not def_id or def_id not in raw_ids:
            def_id = raw_ids[0]

        by_fam_grok: dict[int, list[str]] = {}
        fam_labels: dict[int, str] = {}
        for mid in raw_ids:
            gr, gn = _grok_family_group(mid)
            fam_labels[gr] = gn
            by_fam_grok.setdefault(gr, []).append(mid)
        models = []
        for gr in sorted(by_fam_grok.keys()):
            gn = fam_labels[gr]
            # Keep Grok/Composer ahead of Composer inside group 0, then sort descending by version
            members = sorted(
                by_fam_grok[gr],
                key=lambda m: (0 if m.lower().startswith('grok-') else 1, tuple(-v for v in _extract_version_tuple(m)), m),
            )
            kept = members[:3]
            if def_id in members and def_id not in kept:
                kept.append(def_id)
            for mid in kept:
                lbl = ('Claude ' + _pretty_claude_model_label(mid)) if mid.lower().startswith('claude-') else _pretty_generic_model_label(mid)
                models.append({
                    'id': mid,
                    'label': lbl,
                    'group': gn,
                    'efforts': list(efforts),
                    'defaultEffort': def_effort,
                })
        return models, def_id, def_effort

    if pid == 'antigravity':
        pairs: list[tuple[str, str]] = []
        if bin_path and auth_state == 'signed_in':
            now = time.monotonic()
            cached = _AGY_MODELS_CACHE.get(bin_path)
            if cached and (now - cached[0]) < 120.0:
                pairs = list(cached[1])
            else:
                try:
                    proc = run_fn(
                        [bin_path, 'models'],
                        capture_output=True,
                        text=True,
                        timeout=2.5,
                        check=False,
                        env=_clean_agy_env(env),
                    )
                    for line in (proc.stdout or '').splitlines():
                        if '\t' in line:
                            mid, disp = line.split('\t', 1)
                            mid, disp = mid.strip(), disp.strip()
                            if mid and disp:
                                pairs.append((mid, disp))
                    if pairs:
                        _AGY_MODELS_CACHE[bin_path] = (now, list(pairs))
                except (OSError, subprocess.SubprocessError):
                    pass
        if pairs:
            catalog = _parse_agy_models_into_catalog(pairs)
            reported.update(m['id'] for m in catalog[0])
            return catalog

        efforts = ['low', 'medium', 'high', 'xhigh']
        models = [
            {'id': 'gemini-4-neon', 'label': 'Gemini 4 Neon', 'group': 'Gemini', 'efforts': list(efforts), 'defaultEffort': 'high'},
            {'id': 'gemini-4-carbon', 'label': 'Gemini 4 Carbon', 'group': 'Gemini', 'efforts': ['low', 'medium', 'high'], 'defaultEffort': 'high'},
            {'id': 'gemini-helium', 'label': 'Gemini Helium', 'group': 'Gemini', 'efforts': list(efforts), 'defaultEffort': 'medium'},
            {'id': 'gemini-4-hydrogen', 'label': 'Gemini 4 Hydrogen', 'group': 'Gemini', 'efforts': list(efforts), 'defaultEffort': 'medium'},
            {'id': 'gemini-pro-orchestrator-neon', 'label': 'Orchestrator (Neon)', 'group': 'Orchestrator', 'efforts': [], 'defaultEffort': ''},
            {'id': 'gemini-pro-orchestrator', 'label': 'Orchestrator (Carbon)', 'group': 'Orchestrator', 'efforts': [], 'defaultEffort': ''},
        ]
        return models, 'gemini-4-neon', 'high'

    if pid == 'copilot':
        efforts = ['low', 'medium', 'high', 'xhigh']
        copilot_home = _copilot_home_dir(home_dir, env)
        cfg_model = ''
        cfg_effort = ''
        for fname in ('settings.json', 'config.json'):
            data = _load_jsonc_dict(copilot_home / fname)
            if data is not None:
                if not cfg_model and isinstance(data.get('model'), str) and data['model'].strip():
                    cfg_model = data['model'].strip()
                if not cfg_effort:
                    raw_eff = data.get('effortLevel') or data.get('reasoning_effort') or ''
                    if isinstance(raw_eff, str) and raw_eff.strip().lower() in ('low', 'medium', 'high', 'xhigh', 'max'):
                        cfg_effort = raw_eff.strip().lower()

        raw_ids: list[str] = []
        if bin_path:
            now = time.monotonic()
            cached = _COPILOT_MODELS_CACHE.get(bin_path)
            if cached and (now - cached[0]) < 120.0:
                raw_ids = list(cached[1])
            else:
                try:
                    proc = run_fn(
                        [bin_path, 'help', 'config'],
                        capture_output=True,
                        text=True,
                        timeout=2.5,
                        check=False,
                        env=env,
                    )
                    parsed = _parse_copilot_help_models(proc.stdout or '')
                    if parsed:
                        raw_ids = parsed
                        _COPILOT_MODELS_CACHE[bin_path] = (now, list(parsed))
                except (OSError, subprocess.SubprocessError):
                    pass
        reported.update(raw_ids)
        if not raw_ids:
            raw_ids = [
                'claude-sonnet-5.5',
                'claude-opus-5.5',
                'claude-fable-5.2',
                'gpt-6.3-astra',
                'gpt-6.2-sol',
                'gemini-4-neon',
            ]
        if 'auto' not in raw_ids:
            raw_ids = ['auto', *raw_ids]
        if cfg_model and cfg_model not in raw_ids:
            raw_ids.append(cfg_model)

        def_id = cfg_model if cfg_model in raw_ids else (
            'claude-sonnet-5.5' if 'claude-sonnet-5.5' in raw_ids else raw_ids[0]
        )
        by_fam_cp: dict[int, list[str]] = {}
        fam_names_cp: dict[int, str] = {}
        for mid in raw_ids:
            gr, gn = _copilot_family_group(mid)
            fam_names_cp[gr] = gn
            by_fam_cp.setdefault(gr, []).append(mid)

        models = []
        for gr in sorted(by_fam_cp.keys()):
            gn = fam_names_cp[gr]
            members = by_fam_cp[gr]
            if gr == 0:
                kept = members[:1]
            else:
                ordered_m = sorted(
                    members,
                    key=lambda m: (tuple(-v for v in _extract_version_tuple(m)), m),
                )
                kept = ordered_m[:3]
                if def_id in ordered_m and def_id not in kept:
                    kept.append(def_id)
            for mid in kept:
                if mid.lower() == 'auto':
                    models.append({
                        'id': mid,
                        'label': 'Auto',
                        'group': gn,
                        'efforts': [],
                        'defaultEffort': '',
                    })
                else:
                    m_efforts = list(efforts)
                    if cfg_effort == 'max' and 'max' not in m_efforts:
                        m_efforts.append('max')
                    m_def_eff = cfg_effort if cfg_effort in m_efforts else 'medium'
                    lbl = ('Claude ' + _pretty_claude_model_label(mid)) if mid.lower().startswith('claude-') else _pretty_generic_model_label(mid)
                    models.append({
                        'id': mid,
                        'label': lbl,
                        'group': gn,
                        'efforts': m_efforts,
                        'defaultEffort': m_def_eff,
                    })
        chosen_cp = next((m for m in models if m['id'] == def_id), models[0])
        return models, def_id, str(chosen_cp.get('defaultEffort') or '')

    return [{'id': 'default', 'label': 'Agent Default', 'group': '', 'efforts': [], 'defaultEffort': ''}], 'default', ''


def _fixture_models_for_provider(pid: str) -> tuple[list[dict], str, str]:
    if pid == 'claude':
        return (
            [
                {'id': 'claude-opus-5-5', 'label': 'Opus 5.5', 'group': 'Opus', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'high'},
                {'id': 'claude-opus-5', 'label': 'Opus 5', 'group': 'Opus', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'high'},
                {'id': 'claude-fable-5-2', 'label': 'Fable 5.2', 'group': 'Fable', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'high'},
                {'id': 'claude-sonnet-5-5', 'label': 'Sonnet 5.5', 'group': 'Sonnet', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'medium'},
                {'id': 'claude-sonnet-5', 'label': 'Sonnet 5', 'group': 'Sonnet', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'medium'},
                {'id': 'claude-haiku-5-5', 'label': 'Haiku 5.5', 'group': 'Haiku', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'medium'},
            ],
            'claude-opus-5-5',
            'high',
        )
    if pid == 'codex':
        return (
            [
                {'id': 'gpt-6.3-astra', 'label': 'GPT-6.3-Astra', 'group': 'Astra', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'medium'},
                {'id': 'gpt-6.2-sol', 'label': 'GPT-6.2-Sol', 'group': 'Sol', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'medium'},
            ],
            'gpt-6.3-astra',
            'medium',
        )
    if pid == 'antigravity':
        return (
            [
                {'id': 'gemini-4-neon', 'label': 'Gemini 4 Neon', 'group': 'Gemini', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'high'},
                {'id': 'gemini-4-carbon', 'label': 'Gemini 4 Carbon', 'group': 'Gemini', 'efforts': ['low', 'medium', 'high'], 'defaultEffort': 'high'},
            ],
            'gemini-4-neon',
            'high',
        )
    if pid == 'copilot':
        return (
            [
                {'id': 'auto', 'label': 'Auto', 'group': 'Auto', 'efforts': [], 'defaultEffort': ''},
                {'id': 'claude-sonnet-5.5', 'label': 'Claude Sonnet 5.5', 'group': 'Claude', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'medium'},
                {'id': 'gpt-6.3-astra', 'label': 'GPT-6.3-Astra', 'group': 'GPT', 'efforts': ['low', 'medium', 'high', 'xhigh'], 'defaultEffort': 'medium'},
            ],
            'claude-sonnet-5.5',
            'medium',
        )
    return (
        [{'id': 'grok-4.7', 'label': 'Grok 4.7', 'efforts': ['low', 'medium', 'high'], 'defaultEffort': 'high'}],
        'grok-4.7',
        'high',
    )


def _format_provider_subtitle(
    *,
    installed: bool,
    auth_state: str,
    default_model_label: str,
    default_effort: str,
) -> str:
    if not installed:
        return 'Not installed on this computer'
    if auth_state != 'signed_in':
        return 'Installed · sign in once with your browser'
    eff = format_effort_label(default_effort)
    if default_model_label and default_model_label != 'Agent Default':
        if eff:
            return f'Default: {default_model_label} · {eff}'
        return f'Default: {default_model_label}'
    return 'Connected'


def probe_provider_status(
    spec: dict,
    *,
    home: Path | None = None,
    which_fn=shutil.which,
    run_fn=subprocess.run,
    env: dict | None = None,
) -> dict:
    """Detect CLI binary installation, version string, and sign-in state without network calls."""
    pid = str(spec['id'])
    name = str(spec['name'])
    protocol = str(spec.get('protocol') or 'acp')
    binary_spec = str(spec.get('binary') or spec.get('command') or '')
    home_dir = home or Path((env or os.environ).get('HOME') or Path.home())

    if test_mode_enabled(env):
        models, def_model, def_effort = _fixture_models_for_provider(pid)
        def_label = next((m['label'] for m in models if m['id'] == def_model), def_model)
        return {
            'id': pid,
            'name': name,
            'protocol': protocol,
            'installed': True,
            'binaryPath': f'/mock/bin/{binary_spec or pid}',
            'version': 'test-fixture',
            'authState': 'signed_in',
            'statusLabel': 'Connected',
            'summarySubtitle': _format_provider_subtitle(
                installed=True,
                auth_state='signed_in',
                default_model_label=def_label,
                default_effort=def_effort,
            ),
            'models': models,
            'defaultModel': def_model,
            'defaultModelLabel': def_label,
            'defaultEffort': def_effort,
            'loginCommand': ' '.join(spec.get('login_cmd') or [binary_spec, 'login']),
            'installHint': str(spec.get('install_hint') or ''),
            'installCommand': provider_install_command(spec),
            'isCustom': pid.startswith('custom:'),
        }

    bin_path = find_cli_binary(binary_spec, which_fn=which_fn, env=env)
    if not bin_path:
        return {
            'id': pid,
            'name': name,
            'protocol': protocol,
            'installed': False,
            'binaryPath': '',
            'version': '',
            'authState': 'not_installed',
            'statusLabel': 'Not installed',
            'summarySubtitle': 'Not installed on this computer',
            'models': [],
            'defaultModel': '',
            'defaultModelLabel': '',
            'defaultEffort': '',
            'loginCommand': ' '.join(spec.get('login_cmd') or [binary_spec, 'login']),
            'installHint': str(spec.get('install_hint') or f'Install `{binary_spec}` on PATH.'),
            'installCommand': provider_install_command(spec),
            'isCustom': pid.startswith('custom:'),
        }

    version = ''
    try:
        run_env = _clean_agy_env(env) if pid == 'antigravity' else env
        vproc = run_fn([bin_path, '--version'], capture_output=True, text=True, timeout=1.5, check=False, env=run_env)
        first = ((vproc.stdout or vproc.stderr or '').strip().splitlines() or [''])[0].strip()
        version = first[:64]
    except (OSError, subprocess.SubprocessError):
        version = ''

    auth_state = 'unknown'
    if pid == 'claude':
        has_cred = (home_dir / '.claude/.credentials.json').is_file()
        if not has_cred and (home_dir / '.claude.json').is_file():
            try:
                cj = json.loads((home_dir / '.claude.json').read_text(encoding='utf-8'))
                has_cred = isinstance(cj, dict) and bool(cj.get('oauthAccount'))
            except (OSError, ValueError):
                has_cred = False
        auth_state = 'signed_in' if has_cred else 'needs_login'
    elif pid == 'codex':
        auth_state = 'signed_in' if (home_dir / '.codex/auth.json').is_file() else 'needs_login'
    elif pid == 'antigravity':
        agy_tokens = [
            home_dir / '.gemini/antigravity-cli/antigravity-oauth-token',
            home_dir / '.config/antigravity-cli/antigravity-oauth-token',
            home_dir / '.local/share/antigravity-cli/antigravity-oauth-token',
            home_dir / '.antigravity-cli/antigravity-oauth-token',
            home_dir / 'antigravity-cli/antigravity-oauth-token',
        ]
        if any(p.is_file() for p in agy_tokens):
            auth_state = 'signed_in'
        else:
            # Standalone `agy` stores Google OAuth credentials in the Linux SecretService keyring
            # (`~/.config/antigravity/credential-user-scope`). Query `agy login --status` (~45 ms).
            try:
                sproc = run_fn(
                    [bin_path, 'login', '--status'],
                    capture_output=True,
                    text=True,
                    timeout=1.5,
                    check=False,
                    env=_clean_agy_env(env),
                )
                combined_out = f'{sproc.stdout or ""}\n{sproc.stderr or ""}'.lower()
                auth_state = 'signed_in' if (sproc.returncode == 0 and 'signed in' in combined_out) else 'needs_login'
            except (OSError, subprocess.SubprocessError):
                auth_state = 'needs_login'
    elif pid == 'grok':
        auth_state = 'signed_in' if (home_dir / '.grok/auth.json').is_file() else 'needs_login'
    elif pid == 'copilot':
        base_env = os.environ if env is None else env
        copilot_home = _copilot_home_dir(home_dir, env)
        has_cp_auth = bool((base_env.get('COPILOT_GITHUB_TOKEN') or '').strip())
        if not has_cp_auth:
            cfg = _load_jsonc_dict(copilot_home / 'config.json')
            if cfg is not None:
                users = cfg.get('loggedInUsers') or cfg.get('logged_in_users')
                last_u = cfg.get('lastLoggedInUser') or cfg.get('last_logged_in_user')
                tokens = cfg.get('copilotTokens') or cfg.get('copilot_tokens')
                has_cp_auth = (
                    (isinstance(users, list) and len(users) > 0)
                    or (isinstance(last_u, dict) and bool(last_u.get('login')))
                    or (isinstance(tokens, dict) and len(tokens) > 0)
                )
        auth_state = 'signed_in' if has_cp_auth else 'needs_login'
    else:
        auth_state = 'signed_in'

    reported = set()
    models, def_model, def_effort = discover_provider_models(
        pid,
        home_dir=home_dir,
        bin_path=bin_path,
        auth_state=auth_state,
        run_fn=run_fn,
        env=env, reported=reported,
    )
    for model in models:
        if model['id'] not in reported:
            model['suggested'] = True
    def_label = next((m['label'] for m in models if m['id'] == def_model), _pretty_generic_model_label(def_model))

    label_map = {
        'signed_in': 'Connected',
        'needs_login': 'Sign-in needed',
        'unknown': 'Installed',
    }
    return {
        'id': pid,
        'name': name,
        'protocol': protocol,
        'installed': True,
        'binaryPath': bin_path,
        'version': version,
        'authState': auth_state,
        'statusLabel': label_map.get(auth_state, 'Installed'),
        'summarySubtitle': _format_provider_subtitle(
            installed=True,
            auth_state=auth_state,
            default_model_label=def_label,
            default_effort=def_effort,
        ),
        'models': models,
        'defaultModel': def_model,
        'defaultModelLabel': def_label,
        'defaultEffort': def_effort,
        'loginCommand': ' '.join(spec.get('login_cmd') or [bin_path, 'login']),
        'installHint': str(spec.get('install_hint') or ''),
        'installCommand': provider_install_command(spec),
        'isCustom': pid.startswith('custom:'),
    }


@dataclass
class TurnCallbacks:
    on_text_delta: object = None
    on_thinking_delta: object = None
    on_tool_event: object = None         # (id, label, state, detail)
    on_permission_request: object = None
    on_remote_session: object = None
    on_usage: object = None
    on_step: object = None               # (id, label, state, detail, Call), in place of on_tool_event
    on_note: object = None               # (text)
    on_limits: object = None             # (what the agent said of its plan's limits). See assistant_usage.py

    def tool(self, call_id: str, label: str, state: str, call: Call, detail: str = '') -> None:
        """Report an action. An empty label or state is one that has not changed."""
        if callable(self.on_step):
            self.on_step(call_id, label, state, detail, call)
        elif callable(self.on_tool_event) and not call.quiet:
            self.on_tool_event(call_id, label, state or 'running', detail)

    def think(self, delta: str) -> None:
        if delta and callable(self.on_thinking_delta):
            self.on_thinking_delta(delta)

    def note(self, text: str) -> None:
        if callable(self.on_note):
            self.on_note(text)

    def limits(self, said) -> None:
        if isinstance(said, dict) and callable(self.on_limits):
            self.on_limits(said)


class LimitReached(RuntimeError):
    """A turn that failed because a limit of the plan is used up. `facts` is what the agent said of it."""

    def __init__(self, words, facts: dict):
        super().__init__(str(words))
        self.facts = facts


class _Reply:
    """The prose of a turn as it arrives. What an agent says in two messages is two paragraphs."""

    def __init__(self, cb: TurnCallbacks):
        self.cb = cb
        self._parts: list[str] = []
        self._message = None
        self._apart = False    # something else came after the last prose
        self._calls: dict[str, None] = {}   # the last ones, the oldest first

    def __bool__(self) -> bool:
        return bool(self._parts)

    def __str__(self) -> str:
        return assistant_timeline.whole(''.join(self._parts))

    def knows(self, call_id: str) -> bool:
        return call_id in self._calls

    def say(self, delta: str, message=None) -> None:
        """`message` tells apart the messages of an agent that names them."""
        if not delta:
            return
        other = None not in (message, self._message) and message != self._message
        if (self._apart or other) and self._parts and not self._parts[-1].endswith('\n\n'):
            delta = '\n\n' + delta.lstrip('\r\n')
        self._message = message if message is not None else self._message
        self._apart = False
        self._parts.append(delta)
        if callable(self.cb.on_text_delta):
            self.cb.on_text_delta(delta)

    def tool(self, call_id: str, label: str, state: str, call: Call, detail: str = '') -> None:
        # News of an action that is listed already may come in the middle of a sentence.
        call_id = assistant_timeline.short_id(call_id)
        self._apart = self._apart or not call_id or not self.knows(call_id)
        self._calls.pop(call_id, None)
        self._calls[call_id] = None
        if len(self._calls) > 2 * assistant_timeline.MAX_STEPS:
            del self._calls[next(iter(self._calls))]
        self.cb.tool(call_id, label, state, call, detail)

    def think(self, delta: str) -> None:
        self._apart = self._apart or bool(delta.strip())
        self.cb.think(delta)

    def note(self, text: str) -> None:
        self._apart = True
        self.cb.note(text)


def _report_usage(cb, counts, cost=None):
    """Retain only provider-supplied numbers, never arbitrary payload fields."""
    if not callable(cb.on_usage):
        return
    usage = {}
    if isinstance(counts, dict):
        for key, camel in (('input_tokens', 'inputTokens'), ('output_tokens', 'outputTokens')):
            value = counts.get(key, counts.get(camel))
            if type(value) is int and 0 <= value < 10**15:
                usage[key] = value
    if type(cost) in (float, int) and 0 <= cost < 10**9:
        usage['cost_usd'] = cost
    if usage:
        cb.on_usage(usage)


@dataclass
class TurnRequest:
    prompt: str
    cwd: str
    attached_folders: list[str] = field(default_factory=list)
    full_access: bool = False
    mcp_command: str = ''
    mcp_session_token: str = ''
    mcp_socket_path: str = ''
    remote_session_id: str = ''
    model: str = ''
    effort: str = ''
    image: bytes = field(default=b'', repr=False)
    image_paths: list[str] = field(default_factory=list)
    external_mcp_servers: list[dict] = field(default_factory=list)
    history: list[dict] = field(default_factory=list, repr=False)
    open_app_ids: list[str] = field(default_factory=list)
    from_console: bool = False
    recovering: bool = False
    title_only: bool = False


_EXT_MCP_ID_RE = re.compile(r'^[a-zA-Z0-9_-]{1,32}$')


def _has_ctl(text: str) -> bool:
    return any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in text)


def sanitize_external_mcp_servers(servers: list[dict] | tuple[dict, ...] | None) -> list[dict]:
    """Return enabled, validated external stdio MCP servers (never shadowing `lumenstep`)."""
    if not servers:
        return []
    out: list[dict] = []
    seen: set[str] = set()
    for raw in servers:
        if len(out) >= 16:
            break
        if not isinstance(raw, dict):
            continue
        if not bool(raw.get('enabled', True)):
            continue
        sid = str(raw.get('id') or '').strip()
        if not sid or sid.lower() == 'lumenstep' or _has_ctl(sid) or not _EXT_MCP_ID_RE.fullmatch(sid):
            continue
        low = sid.lower()
        if low in seen:
            continue
        cmd = raw.get('command')
        if not isinstance(cmd, str) or _has_ctl(cmd) or not cmd.strip() or len(cmd.strip()) > 512:
            continue
        raw_args = raw.get('args', [])
        if not isinstance(raw_args, (list, tuple)) or len(raw_args) > 64:
            continue
        if any(not isinstance(a, str) or _has_ctl(a) or len(a) > 512 for a in raw_args):
            continue
        seen.add(low)
        out.append(
            {
                'id': sid,
                'name': str(raw.get('name') or sid)[:80],
                'command': cmd.strip(),
                'args': [str(a) for a in raw_args],
            }
        )
    return out


def build_claude_mcp_payload(req: TurnRequest) -> dict:
    """Build the `mcpServers` config map for Claude Code (`lumenstep` + enabled external servers)."""
    if not req.mcp_command:
        return {'mcpServers': {}}
    mcp_env = {}
    if req.mcp_session_token:
        mcp_env['LUMEN_MCP_SESSION_TOKEN'] = req.mcp_session_token
    if req.mcp_socket_path:
        mcp_env['LUMEN_MCP_SOCKET'] = req.mcp_socket_path
    servers_map: dict[str, dict] = {
        'lumenstep': {
            'command': req.mcp_command,
            'args': [],
            'env': mcp_env,
        }
    }
    for srv in sanitize_external_mcp_servers(req.external_mcp_servers):
        servers_map[srv['id']] = {
            'command': srv['command'],
            'args': list(srv['args']),
        }
    return {'mcpServers': servers_map}


def build_acp_mcp_servers(req: TurnRequest) -> list[dict]:
    """Build `session/new`'s `mcpServers` list for Google Antigravity and Custom ACP agents."""
    if not req.mcp_command:
        return []
    mcp_env = []
    if req.mcp_session_token:
        mcp_env.append({'name': 'LUMEN_MCP_SESSION_TOKEN', 'value': req.mcp_session_token})
    if req.mcp_socket_path:
        mcp_env.append({'name': 'LUMEN_MCP_SOCKET', 'value': req.mcp_socket_path})
    mcp_servers = [
        {
            'name': 'lumenstep',
            'command': req.mcp_command,
            'args': [],
            'env': mcp_env,
        }
    ]
    for srv in sanitize_external_mcp_servers(req.external_mcp_servers):
        mcp_servers.append(
            {
                'name': srv['id'],
                'command': srv['command'],
                'args': list(srv['args']),
                'env': [],
            }
        )
    return mcp_servers


def read_png_dimensions(source: bytes | Path | str) -> tuple[int, int]:
    """Read `(width, height)` from a PNG IHDR header without external dependencies."""
    hdr = b''
    if isinstance(source, (bytes, bytearray)):
        hdr = bytes(source[:24])
    elif isinstance(source, (Path, str)) and str(source):
        try:
            with open(source, 'rb') as handle:
                hdr = handle.read(24)
        except OSError:
            return (0, 0)
    if len(hdr) >= 24 and hdr[:8] == b'\x89PNG\r\n\x1a\n' and hdr[12:16] == b'IHDR':
        w, h = struct.unpack('>II', hdr[16:24])
        if w > 0 and h > 0:
            return (int(w), int(h))
    return (0, 0)


def _jpeg_dimensions(data: bytes) -> tuple[int, int]:
    pos = 2
    while pos + 9 <= len(data):
        if data[pos] != 0xFF:
            return (0, 0)
        marker = data[pos + 1]
        if marker == 0xFF:  # fill byte
            pos += 1
        elif marker == 0x01 or 0xD0 <= marker <= 0xD8:  # no payload
            pos += 2
        elif 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
            height, width = struct.unpack('>HH', data[pos + 5:pos + 9])
            return (width, height)
        else:
            pos += 2 + struct.unpack('>H', data[pos + 2:pos + 4])[0]
    return (0, 0)


def _webp_dimensions(data: bytes) -> tuple[int, int]:
    kind = data[12:16]
    if kind == b'VP8X' and len(data) >= 30:
        return (int.from_bytes(data[24:27], 'little') + 1, int.from_bytes(data[27:30], 'little') + 1)
    if kind == b'VP8L' and len(data) >= 25 and data[20] == 0x2F:
        bits = int.from_bytes(data[21:25], 'little')
        return ((bits & 0x3FFF) + 1, (bits >> 14 & 0x3FFF) + 1)
    if kind == b'VP8 ' and len(data) >= 30 and data[23:26] == b'\x9d\x01\x2a':
        width, height = struct.unpack('<HH', data[26:30])
        return (width & 0x3FFF, height & 0x3FFF)
    return (0, 0)


def read_image_info(source: bytes | Path | str) -> tuple[str, int, int]:
    """Return `(format, width, height)` for PNG, JPEG or WebP bytes, or `('', 0, 0)`."""
    if isinstance(source, (bytes, bytearray)):
        data = bytes(source)
    else:
        try:
            with open(source, 'rb') as handle:  # a JPEG size can follow a large EXIF block
                data = handle.read(1024 * 1024)
        except OSError:
            data = b''
    if data[:8] == b'\x89PNG\r\n\x1a\n':
        return ('PNG', *read_png_dimensions(data))
    if data[:3] == b'\xff\xd8\xff':
        return ('JPEG', *_jpeg_dimensions(data))
    if data[:4] == b'RIFF' and data[8:12] == b'WEBP':
        return ('WebP', *_webp_dimensions(data))
    return ('', 0, 0)


def prompt_with_attached_images(req: TurnRequest) -> str:
    """Ensure every image in `req.image_paths` is described via `<attached_image ...>` in the prompt."""
    base = req.prompt or ''
    if not req.image_paths:
        return base
    prefix_blocks: list[str] = []
    for raw_p in req.image_paths:
        p_str = str(raw_p or '').strip()
        if not p_str:
            continue
        if f'<attached_image path="{p_str}"' in base:
            continue
        kind, w, h = read_image_info(p_str)
        name = Path(p_str).name or 'inspect.png'
        meta = f'{name} ({w}×{h}) · {kind or "PNG"}' if (w > 0 and h > 0) else f'{name} · {kind or "PNG"}'
        prefix_blocks.append(f'<attached_image path="{p_str}" width="{w}" height="{h}">\n{meta}\n</attached_image>')
    parts = [*prefix_blocks]
    if base.strip():
        parts.append(base)
    elif parts:
        parts.append('Inspect the attached image and help with what is shown.')
    return '\n\n'.join(parts)


def _content(req: TurnRequest, protocol: str, *, supports_acp_image: bool = True) -> list[dict]:
    full_prompt = prompt_with_attached_images(req)
    blocks: list[dict] = [{'type': 'text', 'text': full_prompt}]
    if req.image:
        data = base64.b64encode(req.image).decode('ascii')
        if protocol == 'claude_stream':
            image = dict(type='image', source=dict(type='base64', media_type='image/jpeg', data=data))
        elif protocol == 'codex_app_server':
            image = dict(type='image', url='data:image/jpeg;base64,' + data)
        elif protocol == 'acp':
            image = dict(type='image', data=data, mimeType='image/jpeg')
        else:
            raise ValueError('This provider cannot accept images.')
        blocks.insert(0, image)
    if req.image_paths:
        if protocol == 'codex_app_server':
            for raw_p in req.image_paths:
                if raw_p:
                    blocks.append({'type': 'localImage', 'path': str(raw_p)})
        elif protocol == 'claude_stream' or (protocol == 'acp' and supports_acp_image):
            img_blocks: list[dict] = []
            for raw_p in req.image_paths:
                p_obj = Path(raw_p) if raw_p else None
                if p_obj is not None and p_obj.is_file():
                    try:
                        raw_b = p_obj.read_bytes()
                        if 0 < len(raw_b) <= 8 * 1024 * 1024:
                            mime = 'image/' + (read_image_info(raw_b)[0] or 'jpeg').lower()
                            if protocol == 'claude_stream':
                                img_blocks.append({
                                    'type': 'image',
                                    'source': {
                                        'type': 'base64',
                                        'media_type': mime,
                                        'data': base64.b64encode(raw_b).decode('ascii'),
                                    },
                                })
                            else:
                                img_blocks.append({
                                    'type': 'image',
                                    'mimeType': mime,
                                    'data': base64.b64encode(raw_b).decode('ascii'),
                                })
                    except OSError:
                        pass
            if img_blocks:
                blocks = [*img_blocks, *blocks]
    return blocks


def _child_env(req: TurnRequest, *, is_agy: bool = False, is_copilot: bool = False) -> dict[str, str]:
    env = _clean_agy_env(os.environ) if is_agy else os.environ.copy()
    env['PATH'] = _augmented_search_path(env)
    if req.title_only:
        env.pop('LUMEN_MCP_SESSION_TOKEN', None)
        env.pop('LUMEN_MCP_SOCKET', None)
    if is_copilot:
        env.setdefault('COPILOT_DISABLE_DESKTOP_NOTIFICATIONS', '1')
    if req.mcp_session_token:
        env['LUMEN_MCP_SESSION_TOKEN'] = req.mcp_session_token
    if req.mcp_socket_path:
        env['LUMEN_MCP_SOCKET'] = req.mcp_socket_path
    return env


# ============================================================================
# Command Builders (Unit-Testable Pure Functions)
# ============================================================================

def build_claude_command(
    binary: str,
    req: TurnRequest,
    mcp_config_path: str | Path,
) -> list[str]:
    cmd = [
        binary,
        '-p',
        '--verbose',
        '--input-format', 'stream-json',
        '--output-format', 'stream-json',
        '--include-partial-messages',
        '--mcp-config', str(mcp_config_path),
    ]
    if req.title_only:
        cmd.extend(['--no-session-persistence', '--max-turns', '1'])
    if req.model and req.model != 'default':
        cmd.extend(['--model', req.model])
    if req.effort:
        cmd.extend(['--effort', req.effort])
    if req.remote_session_id:
        cmd.extend(['--resume', req.remote_session_id])
    for folder in req.attached_folders:
        cmd.extend(['--add-dir', str(folder)])
    if req.full_access:
        cmd.append('--dangerously-skip-permissions')
    elif req.mcp_command:
        cmd.extend(['--permission-prompt-tool', 'mcp__lumenstep__request_permission'])
    else:
        cmd.extend(['--strict-mcp-config', '--tools', ''])
    return cmd


def build_acp_command(
    binary: str,
    req: TurnRequest,
    extra_args: list[str] | None = None,
    *,
    is_agy: bool = True,
    is_copilot: bool = False,
) -> list[str]:
    cmd = [binary]
    if is_copilot:
        cmd.append('--acp')
        if req.model and req.model != 'default':
            cmd.extend(['--model', req.model])
        if req.effort and req.model != 'auto':
            cmd.extend(['--reasoning-effort', req.effort])
        for folder in req.attached_folders:
            cmd.extend(['--add-dir', str(folder)])
        if req.full_access:
            cmd.append('--allow-all')
        elif not req.mcp_command:
            cmd.append('--disable-builtin-mcps')
        return cmd
    if is_agy:
        cmd.extend(['acp', '--stdio'])
        for folder in req.attached_folders:
            cmd.extend(['--add-dir', str(folder)])
        if req.full_access:
            cmd.append('--dangerously-skip-permissions')
    elif extra_args:
        cmd.extend(extra_args)
    return cmd


def build_codex_command(binary: str, req: TurnRequest) -> list[str]:
    if not req.mcp_command:
        return [binary, 'app-server', '-c', 'mcp_servers={}']
    cmd = [
        binary,
        'app-server',
        '-c', f'mcp_servers.lumenstep.command={json.dumps(req.mcp_command)}',
    ]
    if req.mcp_session_token:
        cmd.extend([
            '-c',
            # By name only. Everybody on this computer can read a program's arguments.
            'mcp_servers.lumenstep.env_vars=["LUMEN_MCP_SESSION_TOKEN","LUMEN_MCP_SOCKET","XDG_RUNTIME_DIR"]',
        ])
    for srv in sanitize_external_mcp_servers(req.external_mcp_servers):
        sid = srv['id']
        cmd.extend([
            '-c', f'mcp_servers.{sid}.command={json.dumps(srv["command"])}',
            '-c', f'mcp_servers.{sid}.args={json.dumps(list(srv["args"]))}',
        ])
    return cmd


def _private_file(folder: Path, prefix: str, text: str) -> Path:
    """A file only this account can read, for what must not be among a program's arguments."""
    folder.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=prefix, dir=folder)   # 0600, and a name nobody can plant
    try:
        with os.fdopen(fd, 'w', encoding='utf-8', errors='replace') as out:
            out.write(text)
    except BaseException:
        Path(name).unlink(missing_ok=True)
        raise
    return Path(name)


def build_grok_command(binary: str, req: TurnRequest, prompt_file: Path | str) -> list[str]:
    """The prompt goes in a file. Anybody signed in to the computer can read a program's arguments."""
    cmd = [
        binary,
        '--prompt-file', str(prompt_file),
        '--output-format', 'stream-json',
        '--include-partial-messages',
        '--cwd', req.cwd,
    ]
    if req.model and req.model != 'default':
        cmd.extend(['-m', req.model])
    if req.effort:
        cmd.extend(['--reasoning-effort', req.effort])
    if req.remote_session_id:
        # Grok refuses to start when it is given folders for a conversation it already has.
        cmd.extend(['-r', req.remote_session_id])
    else:
        for folder in req.attached_folders:
            cmd.extend(['--add-dir', str(folder)])
    if req.full_access:
        cmd.append('--always-approve')
    else:
        cmd.extend(['--permission-mode', 'default'])
    return cmd


# ============================================================================
# Active Turn Runners
# ============================================================================

def _close_proc_pipes(proc: subprocess.Popen | None) -> None:
    if proc is None:
        return
    for stream in (proc.stdin, proc.stdout, proc.stderr):
        if stream is not None:
            try:
                stream.close()
            except OSError:
                pass


class BaseTurnHandle:
    GRACE = 2.0  # how long an agent may take to end by itself after Stop

    def __init__(self):
        self._cancel_event = threading.Event()
        self._proc: subprocess.Popen | None = None
        self.on_adopt = None
        self._lock = threading.Lock()

    def adopt(self, proc: subprocess.Popen) -> None:
        """Take over a process that was just started. Stop may have come before it did."""
        with self._lock:
            self._proc = proc
        if callable(self.on_adopt):
            self.on_adopt(proc)
        if self._cancel_event.is_set():
            self.cancel()

    def cancel(self) -> None:
        self._cancel_event.set()
        with self._lock:
            proc = self._proc
        if proc is not None and proc.poll() is None:
            _signal_agent(proc, signal.SIGTERM)
            timer = threading.Timer(self.GRACE, _signal_agent, (proc, signal.SIGKILL))
            timer.daemon = True
            timer.start()


def _signal_agent(proc: subprocess.Popen, number: int) -> None:
    """Signal an agent and what it started. A command it left running would hold its output open."""
    try:
        if os.getpgid(proc.pid) == proc.pid:
            os.killpg(proc.pid, number)
            return
    except ProcessLookupError:
        # The agent is gone. Its group is still there while one of its commands is.
        try:
            os.killpg(proc.pid, number)
        except OSError:
            pass
        return
    except OSError:
        pass
    try:
        proc.send_signal(number)
    except OSError:
        pass


class _Agent:
    """An agent's process: its own group, so Stop reaches what it started, and its last words."""

    def __init__(self, name: str, cmd: list[str], req: TurnRequest, handle: BaseTurnHandle, *,
                 env: dict[str, str], stdin=subprocess.PIPE, quiet: bool = False):
        self.name = name
        self._tail = bytearray()
        # With a picture in the request an agent may repeat the request itself among its errors.
        self.proc = subprocess.Popen(
            cmd, cwd=req.cwd, stdin=stdin, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL if quiet or req.image else subprocess.PIPE,
            text=True, encoding='utf-8', errors='replace', env=env, start_new_session=True)
        self._listener = None
        if self.proc.stderr is not None:
            # An agent that is never listened to stops once it has written 64 KB.
            self._listener = threading.Thread(target=self._listen, daemon=True)
            self._listener.start()
        handle.adopt(self.proc)

    def _listen(self) -> None:
        try:
            while chunk := os.read(self.proc.stderr.fileno(), 8192):
                self._tail += chunk
                del self._tail[:-4096]
        except (OSError, ValueError):
            pass

    def stopped_early(self) -> RuntimeError:
        """What to show when it ended by itself: plain words, then its own last line."""
        if self._listener is not None:
            self._listener.join(timeout=0.5)
        lines = [line.strip() for line in bytes(self._tail).decode('utf-8', 'replace').splitlines() if line.strip()]
        said = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', lines[-1]) if lines else ''
        said = ''.join(ch for ch in said if ch.isprintable())[:240]
        return RuntimeError(f'{self.name} stopped before it finished.'
                            + (f' It said: “{said}”' if said else ' Check its sign-in in Actions & AI, then try again.'))

    def finish(self, reader: threading.Thread | None = None) -> None:
        proc = self.proc
        if proc.poll() is None:
            _signal_agent(proc, signal.SIGTERM)
            try:
                proc.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                _signal_agent(proc, signal.SIGKILL)
                proc.wait()
        if reader:
            reader.join(timeout=1)
        for stream, thread in ((proc.stdin, None), (proc.stdout, reader), (proc.stderr, self._listener)):
            # Closing a pipe another thread reads would wait for that read.
            if stream and not (thread and thread.is_alive()):
                try:
                    stream.close()
                except OSError:
                    pass


class _AgentRpc:
    """JSON-RPC over an agent's pipes. Every question it asks is answered, and nothing waits for a dead agent."""

    IDLE = 1800.0  # an agent at work can be quiet this long, during a build for one

    def __init__(self, agent: _Agent, handle: BaseTurnHandle, on_message):
        self.agent = agent
        self.handle = handle
        self.on_message = on_message  # returns True when it answered a question or took a notice
        self.closed = threading.Event()
        self.failure: Exception | None = None
        self._heard = time.monotonic()
        self._lock = threading.Lock()
        self._write_lock = threading.Lock()
        self._next = 1
        self._pending: dict[int, tuple[threading.Event, dict]] = {}
        self.thread = threading.Thread(target=self._read, daemon=True)

    def send(self, obj: dict) -> None:
        raw = json.dumps(obj, separators=(',', ':')) + '\n'
        try:
            with self._write_lock:
                self.agent.proc.stdin.write(raw)
                self.agent.proc.stdin.flush()
        except (OSError, ValueError):
            raise self.agent.stopped_early() from None

    def call(self, method: str, params: dict, timeout: float | None) -> dict:
        """Ask and wait. With no timeout, wait for as long as the agent keeps working."""
        done, box = threading.Event(), {}
        with self._lock:
            rid, self._next = self._next, self._next + 1
            self._pending[rid] = (done, box)
        self.send({'jsonrpc': '2.0', 'id': rid, 'method': method, 'params': params})
        self._heard = started = time.monotonic()
        while not done.wait(0.1):
            now = time.monotonic()
            if self.closed.is_set() or self.handle._cancel_event.is_set():
                done.wait(0.1)
                break
            if (now - started >= timeout) if timeout is not None else (now - self._heard >= self.IDLE):
                with self._lock:
                    self._pending.pop(rid, None)
                raise RuntimeError(f'{self.agent.name} did not answer. Try again.')
        if 'error' in box:
            error = box['error']
            words = error.get('message') if isinstance(error, dict) else error
            raise RuntimeError(f'{self.agent.name} could not do this. It said: “{str(words)[:240]}”' if words
                               else f'{self.agent.name} could not do this. Try again.')
        if not done.is_set():
            raise self.failure or self.agent.stopped_early()
        return box.get('result') if isinstance(box.get('result'), dict) else {}

    def _read(self) -> None:
        try:
            for line in self.agent.proc.stdout:
                self._heard = time.monotonic()
                try:
                    msg = json.loads(line)
                except (ValueError, RecursionError):
                    continue
                if not isinstance(msg, dict):
                    continue
                if 'method' not in msg:
                    with self._lock:
                        rid = msg.get('id')
                        entry = self._pending.pop(rid, None) if isinstance(rid, int) else None
                    if entry is not None:
                        done, box = entry
                        box['error' if 'error' in msg else 'result'] = msg.get('error', msg.get('result'))
                        done.set()
                    continue
                params = msg.get('params') if isinstance(msg.get('params'), dict) else {}
                answered = self.on_message(str(msg['method']), params, msg.get('id'))
                if 'id' in msg and not answered:
                    # Left without an answer, the agent would wait for one until the person stops it.
                    self.send({'jsonrpc': '2.0', 'id': msg['id'],
                               'error': {'code': -32601, 'message': 'Not available in LumenStep Assistant.'}})
                self._heard = time.monotonic()  # the person may have taken a while to answer
        except Exception as exc:  # shown by whichever call is waiting
            if not isinstance(exc, (OSError, ValueError)):
                self.failure = exc
        finally:
            self.closed.set()


def _claude_result(block: dict, said) -> tuple[str, Call]:
    """What a tool returned. `said` is Claude Code's own record of it, which has the exact lines of an edit."""
    output = assistant_timeline.text_of(block.get('content'))
    failed = bool(block.get('is_error'))
    said = said if isinstance(said, dict) else {}
    call = Call(result=(block.get('content'), said), output=re.sub(r'^<tool_use_error>(.*)</tool_use_error>$', r'\1', output, flags=re.S))
    if failed:
        code = re.match(r'(?:Error: )?Exit code (\d{1,3})(?:\n|$)', output)
        call.exit = int(code[1]) if code else None
    elif said.get('interrupted') is False and not (said.get('backgroundTaskId') or said.get('returnCodeInterpretation')):
        call.exit = 0
    patch = assistant_timeline.structured_patch(said.get('structuredPatch'))
    if patch and isinstance(said.get('filePath'), str):
        call.changes = [Change(said['filePath'], patch=patch)]
    read = said.get('file') if isinstance(said.get('file'), dict) else {}
    start, count, total = (read.get(key) for key in ('startLine', 'numLines', 'totalLines'))
    if all(type(n) is int for n in (start, count, total)) and 0 < count < total:
        call.lines = (start, start + count - 1)
    return 'cancelled' if said.get('interrupted') is True else 'error' if failed else 'done', call


class _ClaudeProse:
    """Claude Code writes a message in pieces, whole, or both, which can differ between its reasoning and its text.

    The id of the message says what belongs together. What came in pieces is not said again when it
    comes whole, except for an end that no piece had.
    """

    def __init__(self, reply: _Reply):
        self.reply = reply
        self._messages: dict[object, dict] = {}   # the last few
        self._now = self._open(None)

    def _open(self, message) -> dict:
        now = dict(key=message or object(), id=message, said=dict(text=[], thinking=[]), whole=dict(text='', thinking=''))
        self._messages[now['key']] = now
        while len(self._messages) > 8:
            del self._messages[next(iter(self._messages))]
        return now

    def _say(self, now: dict, kind: str, text: str) -> None:
        if not text:
            return
        now['said'][kind].append(text)
        if kind == 'text':
            self.reply.say(text, now['key'])
        else:
            self.reply.think(text)

    def stream(self, event: dict) -> None:
        if event.get('type') == 'message_start':
            message = event.get('message')
            self._now = self._open(message.get('id') if isinstance(message, dict) and isinstance(message.get('id'), str) else None)
            return
        delta = event.get('delta') if isinstance(event.get('delta'), dict) else {}
        kind = {'text_delta': 'text', 'thinking_delta': 'thinking'}.get(delta.get('type'))
        if kind and isinstance(delta.get(kind), str):
            self._say(self._now, kind, delta[kind])

    def block(self, kind: str, text: str, message) -> None:
        if not isinstance(message, str) or not message or self._now['id'] in (None, message):
            now = self._now   # pieces without an id belong to the first whole message after them
            now['id'] = now['id'] or message or None
        else:
            now = self._messages.get(message) or next(
                (m for m in self._messages.values() if m['id'] == message), None) or self._open(message)
        now['whole'][kind] += text
        said = ''.join(now['said'][kind])
        if now['whole'][kind].startswith(said):
            self._say(now, kind, now['whole'][kind][len(said):])


def run_claude_turn(
    binary: str,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    runtime_dir: Path,
) -> str:
    """Execute one streaming turn against `claude -p --input-format stream-json`."""
    cfg_dir = runtime_dir / 'lumen-assistant'
    cfg_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(cfg_dir, 0o700)
    fd, cfg_name = tempfile.mkstemp(prefix='claude-mcp-', suffix='.json', dir=str(cfg_dir))
    cfg_path = Path(cfg_name)
    mcp_payload = build_claude_mcp_payload(req)
    agent = None
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            json.dump(mcp_payload, f)
        cmd = build_claude_command(binary, req, cfg_path)
        agent = _Agent('Claude Code', cmd, req, handle, env=_child_env(req))
        proc = agent.proc

        user_msg = {
            'type': 'user',
            'message': {'role': 'user', 'content': _content(req, 'claude_stream')},
        }
        try:
            proc.stdin.write(json.dumps(user_msg) + '\n')
            proc.stdin.close()
        except OSError:
            pass  # it ended already, and why is read below

        reply = _Reply(cb)
        prose = _ClaudeProse(reply)
        refused: dict = {}   # the limit that turned the last request down
        why = None           # what kind of error the last message was, if it was one

        def ended(error: RuntimeError) -> RuntimeError:
            # An event does not say whose request it was about, and a sub-agent's may be turned down too. So the
            # message that this agent itself ended with has to say it as well.
            return LimitReached(error, refused) if refused and why in ('rate_limit', 'billing_error') else error
        assert proc.stdout is not None
        for line in proc.stdout:
            if handle._cancel_event.is_set():
                break
            raw = line.strip()
            if not raw:
                continue
            try:
                ev = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(ev, dict):
                continue
            sid = ev.get('session_id')
            if isinstance(sid, str) and sid and callable(cb.on_remote_session):
                cb.on_remote_session(sid)

            etype = ev.get('type')
            msg = ev.get('message') if isinstance(ev.get('message'), dict) else {}
            blocks = [b for b in msg.get('content') or () if isinstance(b, dict)] \
                if isinstance(msg.get('content'), list) else []
            inside = bool(ev.get('parent_tool_use_id'))   # a sub-agent's. Its actions are listed, its words are not
            if etype == 'stream_event' and not inside:
                if isinstance(ev.get('event'), dict):
                    prose.stream(ev['event'])
            elif etype == 'rate_limit_event' and isinstance(ev.get('rate_limit_info'), dict):
                if not inside:
                    refused = ev['rate_limit_info'] if ev['rate_limit_info'].get('status') == 'rejected' else {}
                cb.limits(ev['rate_limit_info'])
            elif etype == 'assistant':
                if not inside:
                    why = ev.get('error') if isinstance(ev.get('error'), str) else None
                    refused = refused if why else {}   # it goes on, with another model for one
                for block in blocks:
                    kind = block.get('type')
                    if kind == 'tool_use':
                        name = str(block.get('name') or 'tool')
                        reply.tool(str(block.get('id') or uuid.uuid4().hex[:8]), clean_tool_display_name(name), 'running',
                                   Call(name=name, args=block.get('input'), raw=block),
                                   json.dumps(block.get('input') or {}, ensure_ascii=False)[:200])
                    elif kind in ('text', 'thinking') and not inside and isinstance(block.get(kind), str):
                        prose.block(kind, block[kind], msg.get('id'))
            elif etype == 'user':
                for block in blocks:
                    # A result of an action from an earlier turn has no place in this one.
                    if block.get('type') == 'tool_result' and reply.knows(
                            assistant_timeline.short_id(block.get('tool_use_id'))):
                        state, call = _claude_result(block, ev.get('tool_use_result') if len(blocks) == 1 else None)
                        reply.tool(str(block.get('tool_use_id') or ''), '', state, call)
            elif etype == 'system' and ev.get('subtype') == 'compact_boundary':
                reply.note('Context compacted')
            elif etype == 'result':
                if ev.get('is_error'):
                    if ev.get('api_error') == 'no_credential':
                        raise RuntimeError('Sign in to Claude Code in Actions & AI.')
                    raise ended(RuntimeError('Claude Code could not complete the request.'))
                if not req.remote_session_id:
                    _report_usage(cb, ev.get('usage'), ev.get('total_cost_usd'))
                res_txt = ev.get('result')
                if isinstance(res_txt, str) and not reply:
                    reply.say(res_txt)
                # The last event. A command it left running may keep the output open much longer.
                return str(reply)

        if handle._cancel_event.is_set():
            return str(reply)
        try:
            failed = proc.wait(timeout=5.0) != 0
        except subprocess.TimeoutExpired:
            failed = True
        if failed:
            raise ended(agent.stopped_early())
        return str(reply)
    finally:
        if agent is not None:
            agent.finish()
        try:
            cfg_path.unlink(missing_ok=True)
        except OSError:
            pass


# An ACP agent says what kind of tool it wants. Anything that is not plainly a read or an edit is
# taken for one that runs its arguments, so a yes covers that one request.
_ACP_TOOLS = {'read': 'Read', 'search': 'Read', 'edit': 'Edit'}
_ACP_QUESTIONS = {
    'read': 'Read these files?', 'edit': 'Change these files?', 'delete': 'Delete these files?',
    'move': 'Move these files?', 'execute': 'Run this command?', 'fetch': 'Open this web address?',
}


def words(exc: Exception, fallback: str) -> str:
    """What went wrong, for a person. Only our own errors carry a sentence. Any other goes to the session log."""
    ours = isinstance(exc, (RuntimeError, ValueError)) and not isinstance(exc, (json.JSONDecodeError, UnicodeError))
    if ours and str(exc):
        return str(exc)
    print(f'Assistant: {type(exc).__name__}: {exc}'[:500], file=sys.stderr)
    return fallback


def _ask(cb: TurnCallbacks, title: str, tool: str, args: dict) -> bool:
    try:
        asked = assistant_approvals.request(tool, args)
    except PermissionError:
        return False   # too long to show a person, so nobody can say yes to it
    return bool(cb.on_permission_request(title[:200], asked['detail'], asked['tool_name']))


def _acp_action(title: str, tool_call: dict) -> dict:
    """Everything an ACP agent said about the tool it wants to use, without its own bookkeeping."""
    args = {'action': title}
    raw = tool_call.get('rawInput')
    if isinstance(raw, dict):
        args.update(raw)
    elif raw is not None:
        args['input'] = raw
    places = [str(place.get('path')) for place in tool_call.get('locations') or ()
              if isinstance(place, dict) and place.get('path')]
    if places and not any(str(value) in places for value in args.values()):
        args['files'] = places
    changes = [part for part in tool_call.get('content') or () if isinstance(part, dict)]
    for number, part in enumerate(changes[:20], 1):
        label = 'change' if len(changes) == 1 else f'change {number}'
        if part.get('type') == 'diff':
            args[label] = f'{part.get("path") or ""}\n{part.get("newText") or ""}'
        elif isinstance(part.get('content'), dict) and part['content'].get('text'):
            args.setdefault('note' if len(changes) == 1 else f'note {number}', part['content']['text'])
    if len(changes) > 20:
        args['more changes'] = f'{len(changes) - 20} {assistant_approvals.HIDDEN}'
    return args


def _acp_permission(options, req, cb, title, tool_call):
    # The broker owns any thread-scoped grant. Never persist a decision in
    # an agent, even if it puts an "always" option after the one-time option.
    choices = {}
    ids = set()
    for option in options:
        oid = option.get('optionId') if isinstance(option, dict) else None
        if not isinstance(oid, str) or not oid or oid in ids:
            return {'outcome': 'cancelled'}
        ids.add(oid)
        kind = option.get('kind')
        if kind in ('allow_once', 'reject_once'):
            choices.setdefault(kind, oid)
    approved = req.full_access
    if not approved and 'allow_once' in choices and callable(cb.on_permission_request):
        approved = _ask(cb, _ACP_QUESTIONS.get(tool_call.get('kind'), title), _ACP_TOOLS.get(tool_call.get('kind'), 'execute'), _acp_action(title, tool_call))
    chosen = choices.get('allow_once' if approved else 'reject_once')
    if not chosen:
        return {'outcome': 'cancelled'}
    return {'outcome': 'selected', 'optionId': chosen}


_ACP_KINDS = {'read': 'read', 'edit': 'edit', 'delete': 'edit', 'move': 'edit', 'search': 'search',
              'execute': 'command', 'fetch': 'fetch'}
_ACP_STATES = {'completed': 'done', 'done': 'done', 'failed': 'error', 'cancelled': 'cancelled',
               'pending': 'running', 'in_progress': 'running', 'running': 'running'}


def _acp_label(upd: dict) -> str:
    """The tool's name, which the broker replaces by a word for its kind unless it knows it. An agent's title may
    be a command or a file's name, so it counts only when the name says nothing and it is a known name itself."""
    name, title = str(upd.get('name') or ''), str(upd.get('title') or '')
    ours = assistant_timeline.app_tool(name) or assistant_timeline.app_tool(title)
    if ours and assistant_timeline.is_our_tool(ours):
        return assistant_timeline.LUMEN_PREFIX + ours
    return assistant_timeline.known_name(name) or assistant_timeline.known_name(title) or 'Tool'


# What a result says about the run, beside what it printed.
_ACP_ABOUT = {'metadata', 'status', 'state', 'signal', 'type', 'title', 'description', 'command', 'cwd', 'duration'}


def _printed(raw: dict) -> bool:
    return any(isinstance(value, (str, list, dict)) and value for key, value in raw.items() if key not in _ACP_ABOUT)


def _acp_output(raw) -> str:
    """What a tool gave back. An exit code or a duration on its own is not output, and must not replace any."""
    if isinstance(raw, dict):
        about = isinstance(raw.get('result'), dict) and not _printed(raw['result'])   # `_acp_call` finds the code there
        if not _printed({**raw, 'result': None} if about else raw):
            return ''
    return '' if isinstance(raw, (int, float)) else assistant_timeline.text_of(raw)


_ACP_RESULT = ('content', 'rawOutput', '_meta')


def _acp_call(upd: dict) -> Call:
    """What an ACP `tool_call` or `tool_call_update` says. Either may leave out any part."""
    call = Call(raw={key: value for key, value in upd.items() if key not in _ACP_RESULT},
                result=[upd.get(key) for key in _ACP_RESULT], name=str(upd.get('name') or ''), tool=_ACP_KINDS.get(upd.get('kind'), ''),
                args=upd.get('rawInput'), title=str(upd.get('title') or ''),
                files=[str(place['path']) for place in upd.get('locations') or ()
                       if isinstance(place, dict) and place.get('path')])
    said = []
    for part in upd.get('content') or () if isinstance(upd.get('content'), list) else ():
        if not isinstance(part, dict):
            continue
        if part.get('type') == 'diff':
            old = part.get('oldText') if isinstance(part.get('oldText'), str) else None
            # Some agents put both files here and others only what they replaced. Neither says which.
            call.changes.append(Change(str(part.get('path') or ''), old, str(part.get('newText') or ''), part=old is not None))
        elif isinstance(part.get('content'), dict):
            said.append(assistant_timeline.text_of(part['content']))
    raw = upd.get('rawOutput')
    if isinstance(raw, dict):
        found = [raw, *(raw[key] for key in ('metadata', 'result') if isinstance(raw.get(key), dict))]
        call.exit = next((place[key] for place in found for key in ('exitCode', 'exit_code', 'exit')
                          if type(place.get(key)) is int), None)
    output = '\n'.join(filter(None, said)) or _acp_output(raw)
    if output:   # some agents fence what a command printed
        call.output = re.sub(r'\A\s*```\w*\n(.*?)\n?```\s*\Z', r'\1', output, flags=re.S)
    if not call.name and not call.tool:
        call.name = assistant_timeline.known_name(call.title)
    return call


_ACP_STOPS = {
    'cancelled': '{name} stopped before it finished.',
    'max_tokens': '{name} reached the longest reply it can write. Ask it to go on.',
    'max_turn_requests': '{name} reached the number of steps it may take for one message. Ask it to go on.',
    'refusal': '{name} declined this request.',
}


def run_acp_turn(
    binary: str,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    *,
    is_agy: bool = True,
    is_copilot: bool = False,
    extra_args: list[str] | None = None,
    name: str = '',
) -> str:
    """Execute one streaming turn over Agent Client Protocol (ACP) JSON-RPC 2.0 stdio."""
    cmd = build_acp_command(binary, req, extra_args=extra_args, is_agy=is_agy, is_copilot=is_copilot)
    name = name or ('Google Antigravity' if is_agy else 'GitHub Copilot' if is_copilot else 'The agent')
    agent = _Agent(name, cmd, req, handle, env=_child_env(req, is_agy=is_agy, is_copilot=is_copilot))
    reply = _Reply(cb)
    accepting_updates = False
    saw_message_id = False
    session_id = ''

    def on_message(method: str, params: dict, rid) -> bool:
        nonlocal saw_message_id
        if method == 'session/update':
            if not accepting_updates or params.get('sessionId') not in (None, session_id):
                return True   # what it said before, or what it says in another conversation
            upd = params.get('update') if isinstance(params.get('update'), dict) else params
            kind = upd.get('sessionUpdate') or upd.get('type')
            content = upd.get('content') if isinstance(upd.get('content'), dict) else {}
            if kind == 'agent_message_chunk':
                if upd.get('messageId'):
                    saw_message_id = True
                txt = content.get('text') if isinstance(content.get('text'), str) else str(upd.get('text') or '')
                reply.say(txt, upd.get('messageId') or None)
            elif kind == 'agent_thought_chunk':
                txt = content.get('text') if isinstance(content.get('text'), str) else ''
                reply.think(txt)
            elif kind in ('tool_call', 'tool_call_update'):
                # An update names only what is new. A missing status is one that has not changed.
                state = _ACP_STATES.get(str(upd.get('status') or ''), 'running' if kind == 'tool_call' else '')
                first = kind == 'tool_call' or bool(upd.get('name') or upd.get('kind'))
                reply.tool(str(upd.get('toolCallId') or uuid.uuid4().hex[:8]), _acp_label(upd) if first else '',
                           state, _acp_call(upd))
            elif kind == 'plan':
                reply.tool('', 'Plan', 'done', assistant_timeline.plan_call(upd.get('entries')))
            elif kind == 'compaction_update' and upd.get('status') == 'completed':
                reply.note('Context compacted')
        elif method == 'session/request_permission' and rid is not None:
            options = params.get('options') if isinstance(params.get('options'), list) else []
            tc = params.get('toolCall') if isinstance(params.get('toolCall'), dict) else {}
            title = str(tc.get('title') or params.get('title') or 'Allow this action?')
            outcome = ({'outcome': 'cancelled'} if req.recovering and not accepting_updates
                       else _acp_permission(options, req, cb, title, tc))
            rpc.send({'jsonrpc': '2.0', 'id': rid, 'result': {'outcome': outcome}})
        else:
            return False
        return True

    rpc = _AgentRpc(agent, handle, on_message)
    rpc.thread.start()
    try:
        client_caps = {'_meta': {'github.com/copilot': {'interactive': True}}} if is_copilot else {}
        hello = rpc.call(
            'initialize',
            {
                'protocolVersion': 1,
                'clientCapabilities': client_caps,
                'clientInfo': {'name': 'LumenAssistant', 'version': '0.10.0'},
            },
            timeout=20.0,
        )
        agent_caps = hello.get('agentCapabilities') if isinstance(hello.get('agentCapabilities'), dict) else {}
        supports_acp_image = bool((agent_caps.get('promptCapabilities') or {}).get('image'))
        if req.image and not supports_acp_image:
            raise RuntimeError(f'{name} does not accept pictures. Choose another agent, or attach the text of the picture.')
        mcp_servers = build_acp_mcp_servers(req)
        sess_res: dict = {}
        if req.remote_session_id and agent_caps.get('loadSession'):
            try:
                sess_res = rpc.call(
                    'session/load',
                    {'sessionId': req.remote_session_id, 'cwd': req.cwd, 'mcpServers': mcp_servers},
                    timeout=20.0,
                )
                session_id = req.remote_session_id
            except RuntimeError:
                session_id = ''
                sess_res = {}
        if not session_id:
            if req.recovering:
                raise RuntimeError(f'{name} could not reopen the original conversation.')
            sess_res = rpc.call('session/new', {'cwd': req.cwd, 'mcpServers': mcp_servers}, timeout=20.0)
            session_id = str(sess_res.get('sessionId') or '')
        if not session_id:
            raise RuntimeError(f'{name} could not start a conversation. Try again.')
        if callable(cb.on_remote_session):
            cb.on_remote_session(session_id)
        if req.model and req.model != 'default':
            target_mid = req.model
            avail_list = (sess_res.get('models') or {}).get('availableModels') or ()
            avail_ids = {str(m.get('modelId')) for m in avail_list if isinstance(m, dict) and m.get('modelId')}
            if avail_ids and target_mid not in avail_ids and req.effort:
                combined = f'{target_mid}-{req.effort}'
                if combined in avail_ids:
                    target_mid = combined
            # Never route the reviewed question to an unapproved fallback model.
            if (sess_res.get('models') or {}).get('currentModelId') != target_mid:
                rpc.call('session/set_model', {'sessionId': session_id, 'modelId': target_mid}, timeout=10.0)
        if req.effort and req.model != 'auto':
            for opt in sess_res.get('configOptions') or ():
                if not isinstance(opt, dict) or opt.get('id') != 'reasoning_effort':
                    continue
                valid_vals = {
                    str(c.get('value'))
                    for c in (opt.get('options') or ())
                    if isinstance(c, dict) and c.get('value')
                }
                if req.effort in valid_vals and opt.get('currentValue') != req.effort:
                    rpc.call(
                        'session/set_config_option',
                        {'sessionId': session_id, 'configId': 'reasoning_effort', 'value': req.effort},
                        timeout=10.0,
                    )
                break
        accepting_updates = True
        result = rpc.call(
            'session/prompt',
            {'sessionId': session_id, 'prompt': _content(req, 'acp', supports_acp_image=supports_acp_image)},
            timeout=None,
        )
        if result.get('stopReason') in ('cancelled', 'max_tokens', 'max_turn_requests', 'refusal'):
            raise RuntimeError(_ACP_STOPS[result['stopReason']].format(name=name))
        full_text = str(reply)
        if is_copilot and not saw_message_id and not result.get('usage') and full_text.lstrip().startswith('Error:'):
            raise RuntimeError(full_text.strip())
        if not req.remote_session_id:
            _report_usage(cb, result.get('usage'))
        return full_text
    finally:
        agent.finish(rpc.thread)


def _codex_action(method: str, params: dict, item: dict) -> tuple[str, str, dict]:
    """The question, the kind of tool and everything Codex said about what it wants to do."""
    if method == 'item/commandExecution/requestApproval':
        args = {'command': params.get('command'), 'cwd': params.get('cwd'), 'description': params.get('reason')}
        args = {key: value for key, value in args.items() if value}
        return 'Let Codex run this command?', 'Bash', args or {'request': params}
    args = {key: params.get(key) for key in ('reason', 'grantRoot') if params.get(key)}
    for number, change in enumerate(item.get('changes') or (), 1):
        if isinstance(change, dict):
            args[f'file {number}'] = str(change.get('path') or '')
            args[f'change {number}'] = change.get('diff')
    # With no word on what it changes, or with a wish for a whole folder, a yes counts for this once.
    known = bool(item.get('changes')) and not params.get('grantRoot')
    return 'Let Codex change these files?', 'Edit' if known else 'execute', args or {'request': params}


_CODEX_STATES = {'inProgress': 'running', 'completed': 'done', 'failed': 'error', 'declined': 'cancelled',
                 'interrupted': 'cancelled'}


def _codex_change(change: dict) -> Change:
    path, text = str(change.get('path') or ''), str(change.get('diff') or '')
    kind = change.get('kind')
    kind = kind.get('type') if isinstance(kind, dict) else kind
    if kind == 'add':        # the whole file, not a patch
        return Change(path, None, text)
    if kind == 'delete':
        return Change(path, text, None)
    patch, _, moved = text.partition('\n\nMoved to: ')
    if isinstance(change.get('kind'), dict):
        moved = change['kind'].get('move_path') or change['kind'].get('movePath') or moved
    return Change(path, patch=patch, moved=str(moved).strip())


# Items that are not actions. Prose, reasoning and a compacted context are read where they come in.
_CODEX_WORDS = {'', 'userMessage', 'hookPrompt', 'agentMessage', 'reasoning', 'contextCompaction',
                'enteredReviewMode', 'exitedReviewMode'}


def _codex_call(item: dict) -> tuple[str, Call] | None:
    """The label and the content of a Codex item that is an action. Those after `mcpToolCall` are steps only."""
    kind, text = item.get('type'), assistant_timeline.text_of
    if kind == 'commandExecution':
        code = item.get('exitCode')
        # The command itself was the label once. Status and export show the label.
        return 'Command', Call(tool='command', args={'command': item.get('command')},
                               output=item.get('aggregatedOutput') if isinstance(item.get('aggregatedOutput'), str) else None,
                               exit=code if type(code) is int else None)
    if kind == 'fileChange':   # `changes` is not looked through again, since the text of a new file is no patch
        return kind, Call(tool='edit', changes=[_codex_change(c) for c in item.get('changes') or () if isinstance(c, dict)])
    if kind == 'mcpToolCall':
        tool, server = str(item.get('tool') or kind), str(item.get('server') or '')
        result = item.get('error') or item.get('result')
        return tool[:80], Call(name=f'mcp__{server}__{tool}' if server else tool, args=item.get('arguments'),
                               output=text(result) if result else None)
    if kind == 'dynamicToolCall':
        tool = str(item.get('tool') or 'Tool')
        return tool[:80], Call(name=tool, args=item.get('arguments'), output=text(item.get('contentItems')) or None, quiet=True)
    if kind == 'webSearch':
        action = item.get('action') if isinstance(item.get('action'), dict) else {}
        opened = action.get('url')
        return 'WebSearch', Call(tool='fetch' if opened else 'search', quiet=True, args={
            'url': opened, 'pattern': action.get('pattern')} if opened else {'query': item.get('query')})
    if kind in ('collabAgentToolCall', 'collabToolCall'):
        return 'Agent', Call(tool='agent', args={'prompt': item.get('prompt')}, title=str(item.get('tool') or ''), quiet=True)
    if kind == 'imageView':
        return 'Read', Call(tool='read', args={'path': item.get('path')}, quiet=True)
    if kind == 'plan':
        words = str(item.get('text') or '')
        return 'Plan', Call(tool='plan', args={'text': words}, title=next(filter(str.strip, words.splitlines()), ''), quiet=True)
    if not isinstance(kind, str) or kind in _CODEX_WORDS:
        return None
    # An item that a newer Codex has. A long text in it may be a picture.
    return 'Tool', Call(name=kind, tool='other', quiet=True, args={
        key: value for key, value in item.items()
        if key not in ('id', 'type', 'status') and not (isinstance(value, str) and len(value) > MAX_ODD_TEXT)})


# The fields of an item that hold what came back. All others say what was asked for.
_CODEX_RESULT = ('aggregatedOutput', 'result', 'results', 'error', 'contentItems', 'content', 'output', 'agentsStates')
MAX_ODD_TEXT = 4096      # characters of one field of an item nobody knows
MAX_OPEN_ITEMS = 64      # that Codex began and has not ended


class _Pieces:
    """The pieces of a message, or of what a command prints. Of a long output the beginning and the end stay."""

    LIMIT = 256 * 1024

    def __init__(self):
        self.part = None       # of a summary
        self._parts: list[str] = []
        self._size = self.left_out = 0

    def add(self, text: str, *, bounded: bool = False) -> None:
        self._parts.append(text)
        self._size += len(text)
        if bounded and self._size > 3 * self.LIMIT:
            joined = ''.join(self._parts)
            self._parts = [joined[:self.LIMIT], joined[-self.LIMIT:]]
            self.left_out += len(joined) - 2 * self.LIMIT
            self._size = 2 * self.LIMIT

    def __str__(self) -> str:
        if not self.left_out:
            return ''.join(self._parts)
        return f'{self._parts[0]}\n… {self.left_out:,} characters left out …\n{"".join(self._parts[1:])}'


def _lately(items: dict, key: str, make):
    """The entry of `key` among the last few, and the one that made room for it."""
    items[key] = items.pop(key) if key in items else make()
    old = next(iter(items)) if len(items) > MAX_OPEN_ITEMS else None
    return items[key], (old, items.pop(old)) if old is not None else None


# How Codex says that a turn failed on a limit of the plan or on a cap of spending. `rateLimitExceeded` is
# neither: it passes in a moment.
_CODEX_LIMITS = ('usageLimitExceeded', 'apiKeySpendLimitExceeded', 'projectSpendLimitExceeded',
                 'organizationSpendLimitExceeded', 'gatewaySpendLimitExceeded')


def run_codex_turn(
    binary: str,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
) -> str:
    """Execute one streaming turn over `codex app-server` JSON-RPC 2.0 stdio."""
    cmd = build_codex_command(binary, req)
    agent = _Agent('Codex', cmd, req, handle, env=_child_env(req))
    turn_done = threading.Event()
    endings: deque = deque(maxlen=MAX_OPEN_ITEMS)   # what ended in this thread
    tid = ''
    turn_id = None
    starting_turn = False
    totals = None
    reply = _Reply(cb)
    heard: dict[str, _Pieces] = {}     # the messages and summaries that came in pieces
    printed: dict[str, _Pieces] = {}   # what commands have printed, until they say it whole
    changes: dict[str, dict] = {}  # the files of each edit, which its approval names only by ID

    def tell_output(item_id: str, pieces: _Pieces) -> None:
        """What a command printed that never said it whole, because it still runs or its end got lost."""
        if reply.knows(assistant_timeline.short_id(item_id)):
            reply.tool(item_id, '', '', Call(output=str(pieces)))

    def on_message(method: str, params: dict, rid) -> bool:
        nonlocal totals

        def said_of(item_id) -> str:
            """What the pieces of a message or a summary have said."""
            return str(heard.pop(str(item_id or ''), None) or heard.pop('', None) or '')

        # A sub-agent has a thread of its own. Its actions are listed, its words are not.
        inside = bool(tid and params.get('threadId') and params['threadId'] != tid)

        def own(item_id) -> str:
            """Two threads may number their items alike."""
            return f'{params["threadId"]}:{item_id}' if inside and item_id else str(item_id or '')
        if method == 'item/agentMessage/delta':
            if not inside:
                _lately(heard, str(params.get('itemId') or ''), _Pieces)[0].add(str(params.get('delta') or ''))
                reply.say(str(params.get('delta') or ''), params.get('itemId'))
        elif method == 'item/reasoning/summaryTextDelta':
            if not inside:
                pieces, _ = _lately(heard, str(params.get('itemId') or ''), _Pieces)
                delta = ('\n\n' if pieces.part not in (None, params.get('summaryIndex')) else '') + str(params.get('delta') or '')
                pieces.part = params.get('summaryIndex')
                pieces.add(delta)
                reply.think(delta)
        elif method == 'item/commandExecution/outputDelta':
            if isinstance(params.get('delta'), str) and params.get('itemId'):
                pieces, old = _lately(printed, own(params['itemId']), _Pieces)
                pieces.add(params['delta'], bounded=True)
                if old:
                    tell_output(*old)
        elif method == 'turn/plan/updated':
            if not inside:
                reply.tool('', 'Plan', 'done', assistant_timeline.plan_call(params.get('plan')))
        elif method in ('item/started', 'item/completed'):
            item = params.get('item') if isinstance(params.get('item'), dict) else {}
            itype = str(item.get('type') or '')
            ended = method == 'item/completed'
            if ended:
                changes.pop(own(item.get('id')), None)
            elif itype == 'fileChange' and item.get('id'):
                _lately(changes, own(item['id']), dict)[0].update(item)
            action = _codex_call(item)
            if action is not None:
                label, call = action
                call.raw = {key: value for key, value in item.items() if key not in (*_CODEX_RESULT, 'changes')}
                call.result = [item.get(key) for key in _CODEX_RESULT]
                if ended and (pieces := printed.pop(own(item.get('id')), None)) and not call.output:
                    call.output = str(pieces)
                state = _CODEX_STATES.get(item.get('status'), 'done') if ended else 'running'
                reply.tool(own(item.get('id')) or uuid.uuid4().hex[:8], label,
                           'done' if ended and state == 'running' else state, call)
            elif not ended or inside:
                pass
            elif itype == 'agentMessage':
                text, said = str(item.get('text') or ''), said_of(item.get('id'))
                if text.startswith(said):
                    reply.say(text[len(said):], item.get('id'))
                elif text.strip() != said.strip():   # pieces went missing, and the whole text is what counts
                    reply.say('\n\n' + text, item.get('id'))
            elif itype == 'reasoning':
                text, said = '\n\n'.join(str(part) for part in item.get('summary') or ()), said_of(item.get('id'))
                if text.startswith(said):
                    reply.think(text[len(said):])
            elif itype == 'contextCompaction':
                reply.note('Context compacted')
        elif method in ('item/commandExecution/requestApproval', 'item/fileChange/requestApproval') and rid is not None:
            approved = req.full_access
            if req.recovering and not starting_turn:
                approved = False
            elif not approved and callable(cb.on_permission_request):
                approved = _ask(cb, *_codex_action(method, params, changes.get(own(params.get('itemId')), {})))
            rpc.send({'jsonrpc': '2.0', 'id': rid, 'result': {'decision': 'accept' if approved else 'decline'}})
        elif method == 'thread/tokenUsage/updated':
            # Totals cover all model calls in a new thread. Never assign
            # cumulative figures from earlier turns to a resumed request.
            usage = params.get('tokenUsage')
            if (not req.remote_session_id and tid and params.get('threadId') == tid
                    and params.get('turnId') and isinstance(usage, dict)):
                totals = (params['turnId'], usage.get('total'))
        elif method == 'account/rateLimits/updated':
            cb.limits(params.get('rateLimits'))
        elif method == 'turn/completed' and (not req.recovering or starting_turn):
            # The end of a sub-agent's turn is not the end of this one.
            turn = params['turn'] if isinstance(params.get('turn'), dict) else {}
            if not inside and (not turn_id or turn.get('id') in (None, turn_id)):
                endings.append(turn)
                turn_done.set()
        else:
            return False
        return True

    rpc = _AgentRpc(agent, handle, on_message)
    rpc.thread.start()
    try:
        rpc.call('initialize', {'clientInfo': {'name': 'LumenAssistant', 'version': '0.10.0'}}, timeout=15.0)
        rpc.send({'jsonrpc': '2.0', 'method': 'initialized', 'params': {}})
        approval = 'never' if req.full_access else 'on-request'
        sandbox = (
            'danger-full-access'
            if req.full_access
            else ('workspace-write' if req.mcp_command else 'read-only')
        )
        if req.remote_session_id:
            resume_params = {'threadId': req.remote_session_id}
            if req.recovering:
                resume_params.update(cwd=req.cwd, approvalPolicy=approval, sandbox=sandbox)
            t_res = rpc.call('thread/resume', resume_params, timeout=20.0)
        else:
            start_params = {'cwd': req.cwd, 'approvalPolicy': approval, 'sandbox': sandbox}
            if req.title_only:
                start_params.update(ephemeral=True, config={'features.shell_tool': False, 'web_search': 'disabled'})
            if req.model and req.model != 'default':
                start_params['model'] = req.model
            t_res = rpc.call('thread/start', start_params, timeout=20.0)
        thread_obj = t_res.get('thread') if isinstance(t_res.get('thread'), dict) else t_res
        tid = str(thread_obj.get('id') or req.remote_session_id or '')
        if tid and callable(cb.on_remote_session):
            cb.on_remote_session(tid)
        turn_params = {
            'threadId': tid,
            'input': _content(req, 'codex_app_server'),
            'cwd': req.cwd,
            'approvalPolicy': approval,
        }
        if req.model and req.model != 'default':
            turn_params['model'] = req.model
        if req.effort:
            turn_params['effort'] = req.effort
        starting_turn = True
        started = rpc.call('turn/start', turn_params, timeout=20.0)
        turn_id = started['turn'].get('id') if isinstance(started.get('turn'), dict) else None

        def ending() -> dict | None:
            """How the turn that this call started ended. It may have before the answer came."""
            return next((turn for turn in list(endings) if not turn_id or turn.get('id') in (None, turn_id)), None)

        while (turn := ending()) is None:
            if handle._cancel_event.is_set() or rpc.closed.is_set():
                turn = ending()   # it may have said so just before it left
                break
            if time.monotonic() - rpc._heard >= rpc.IDLE:
                raise RuntimeError('Codex did not answer. Try again.')
            turn_done.clear()
            if ending() is None:
                turn_done.wait(0.1)
        completed = turn is not None and turn.get('status', 'completed') == 'completed' and not turn.get('error')
        if not completed and not handle._cancel_event.is_set():
            failure = rpc.failure or RuntimeError('Codex did not finish the turn. Check the conversation before retrying.')
            why = turn['error'].get('codexErrorInfo') if turn and isinstance(turn.get('error'), dict) else None
            raise LimitReached(failure, {'codexErrorInfo': why}) if why in _CODEX_LIMITS else failure
        if completed and totals and totals[0] == turn.get('id'):
            _report_usage(cb, totals[1])
        return str(reply)
    finally:
        agent.finish(rpc.thread)
        for item_id, pieces in list(printed.items()):
            tell_output(item_id, pieces)


def _grok_call(body: dict) -> tuple[str, str, Call]:
    """The label, state and content of one `tool_call`, whose first key names the tool."""
    key = next((k for k in body if k.endswith('ToolCall') or k == 'function'), '')
    call = body[key] if isinstance(body.get(key), dict) else {}
    result = call.get('result') if isinstance(call.get('result'), dict) else {}
    said = dict(raw={**body, key: {k: v for k, v in call.items() if k != 'result'}}, result=call.get('result'))
    ended = next((k for k in ('success', 'failure', 'spawnError', 'error') if k in result), '')
    got = result.get(ended)
    state = 'done' if ended == 'success' else 'error' if ended else 'running'
    fields = got if isinstance(got, dict) else {}
    if key == 'shellToolCall':
        code = fields.get('exitCode')
        # A command that ended well has no exit code on the line. One in the background has not ended.
        known = code if type(code) is int else 0 if ended == 'success' and result.get('isBackground') is False else None
        output = fields.get('stdout') or fields.get('error') or ''
        if fields.get('aborted') and fields.get('abortReason') == 'SHELL_ABORT_REASON_USER_ABORT':
            state = 'cancelled'
        return 'Command', state, Call(**said, tool='command', args=call.get('args'), exit=known if known != -1 else None,
                                      output=str(output) if ended else None)
    if key == 'readToolCall':
        return 'Read', state, Call(**said, tool='read', args=call.get('args'), output=str(
            fields.get('content') or fields.get('errorMessage') or '') if ended else None)
    name, args = str(call.get('name') or key.removesuffix('ToolCall') or 'tool'), call.get('arguments', call.get('args'))
    if isinstance(args, str):
        try:
            args = json.loads(args)
        except ValueError:
            pass
    ours = assistant_timeline.app_tool(name)
    label = assistant_timeline.LUMEN_PREFIX + ours if ours else clean_tool_display_name(name)
    return label, state, Call(**said, name=name, args=args, output=assistant_timeline.text_of(got) if ended else None)


class _GrokReader:
    """Grok's `stream-json`. With partial messages it writes a message in pieces and then once more, whole."""

    def __init__(self, cb: TurnCallbacks):
        self.reply = _Reply(cb)
        self._pieces = ''      # what the pieces of this message have said
        self._held = ''        # a line that repeats them: the whole message, or one more piece like them
        self._message = 0
        self._said = ''        # by all the messages
        self.heard = False     # an event, so that a line which is none is not its reply

    def _say(self, text: str) -> None:
        self._said += text
        self.reply.say(text, self._message)

    def _assistant(self, text: str, whole: bool) -> None:
        if self._held:         # after a whole message comes an action or the end, never more prose
            self._pieces += self._held
            self._say(self._held)
            self._held = ''
        if whole:
            rest = text[len(self._pieces):] if text.startswith(self._pieces) else ''
            self._say(rest)
            self._next()
        elif text == self._pieces:
            self._held = text
        else:
            self._pieces += text
            self._say(text)

    def _next(self) -> None:
        self._pieces = self._held = ''
        self._message += 1

    def read(self, ev: dict) -> None:
        kind = ev.get('type')
        self.heard = True
        if kind == 'assistant':
            message = ev.get('message') if isinstance(ev.get('message'), dict) else {}
            text = assistant_timeline.text_of(message.get('content'))
            if text:
                self._assistant(text, bool(ev.get('model_call_id')) or 'timestamp_ms' not in ev)
        elif kind == 'thinking':
            if ev.get('subtype') == 'delta':
                self.reply.think(str(ev.get('text') or ''))
        elif kind == 'tool_call':
            self._next()
            body = ev.get('tool_call') if isinstance(ev.get('tool_call'), dict) else {}
            label, state, call = _grok_call(body)
            if ev.get('subtype') == 'completed' and state == 'running':
                state = 'done'
            self.reply.tool(str(ev.get('call_id') or ''), label, state, call)
        elif kind == 'result':
            whole = ev.get('result') if isinstance(ev.get('result'), str) else ''
            if not self.reply:
                self._say(whole)
            elif self._held and whole != self._said and whole in (self._said + self._held, self._pieces + self._held):
                self._say(self._held)   # it was one more piece, and not the whole message
                self._held = ''
        elif kind is None and isinstance(ev.get('text'), str):
            self._say(ev['text'])       # the reply of `--output-format json`

    def end(self) -> None:
        self._next()


def run_grok_turn(
    binary: str,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    runtime_dir: Path,
) -> str:
    """Execute one streaming turn over `grok --prompt-file --output-format stream-json`."""
    prompt_file = _private_file(runtime_dir, 'grok-prompt-', prompt_with_attached_images(req))
    agent = None
    try:
        cmd = build_grok_command(binary, req, prompt_file)
        # Its errors can repeat the prompt.
        agent = _Agent('Grok', cmd, req, handle, env=_child_env(req), stdin=subprocess.DEVNULL, quiet=True)
        proc = agent.proc
        reader = _GrokReader(cb)
        reply = reader.reply
        assert proc.stdout is not None
        for line in proc.stdout:
            if handle._cancel_event.is_set():
                break
            raw = line.strip()
            if not raw:
                continue
            try:
                ev = json.loads(raw)
            except ValueError:
                if not reader.heard:   # a version that writes plain text
                    reply.say(line)
                continue
            if not isinstance(ev, dict):
                continue
            if ev.get('is_error') or ev.get('type') == 'error':
                raise RuntimeError('Grok could not complete the request.')
            sid = ev.get('session_id') or ev.get('sessionId')
            if isinstance(sid, str) and sid and callable(cb.on_remote_session):
                cb.on_remote_session(sid)
            reader.read(ev)
        reader.end()
        if handle._cancel_event.is_set():
            return str(reply)
        try:
            failed = proc.wait(timeout=5.0) != 0
        except subprocess.TimeoutExpired:
            failed = True
        if failed:
            raise agent.stopped_early()
        return str(reply)
    finally:
        try:
            if agent is not None:
                agent.finish()
        finally:
            prompt_file.unlink(missing_ok=True)


def _play_steps(entries: list, reply: _Reply, handle: BaseTurnHandle, delay: float) -> None:
    """Play a scripted turn through the callbacks a real agent uses.

    An entry is `{"text"}`, `{"thinking"}`, `{"note"}` or an action: `{"tool": "Bash", "input": {…},
    "output": "…", "state": "done"}`, with `exit`, `changes`, `lines`, `title` and `label` where an
    agent would tell them. `ms` is how long an action runs and the pause before anything else. An
    action whose state is "running" stays open until an entry with its `id` ends it, or the turn does.
    """
    def wait(seconds: float) -> bool:
        return handle._cancel_event.wait(seconds) if seconds > 0 else handle._cancel_event.is_set()

    for number, entry in enumerate(entries, start=1):
        if not isinstance(entry, dict) or handle._cancel_event.is_set():
            continue
        pause = entry['ms'] / 1000 if type(entry.get('ms')) in (int, float) else delay
        if 'tool' not in entry:
            if wait(pause):
                return
            for say, words in ((reply.say, entry.get('text')), (reply.think, entry.get('thinking'))):
                for start in range(0, len(words or ''), 24):
                    if wait(delay):
                        return
                    say(words[start:start + 24])
            if entry.get('note'):
                reply.note(str(entry['note']))
            continue
        name, call_id = str(entry['tool']), str(entry.get('id') or f'fixture-{number}')
        state, code = str(entry.get('state') or 'done'), entry.get('exit')
        reply.tool(call_id, str(entry.get('label') or clean_tool_display_name(name)), 'running', Call(
            name=name, args=entry.get('input'), title=str(entry.get('title') or '')))
        if wait(pause):
            return
        if state != 'running':
            reply.tool(call_id, '', state, Call(
                output=str(entry.get('output') or ''), exit=code if type(code) is int else None,
                lines=tuple(entry['lines']) if entry.get('lines') else None,
                changes=[Change(**change) for change in entry.get('changes') or ()]))


def run_fixture_turn(
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    runtime_dir: Path,
) -> str:
    """Deterministic offline test runner (`LUMEN_ASSISTANT_TEST=1`) driving real `lumen-mcp`."""
    fixture_file = runtime_dir / 'lumen-assistant-test.json'
    spec: dict = {}
    if fixture_file.is_file():
        try:
            loaded = json.loads(fixture_file.read_text(encoding='utf-8'))
            if isinstance(loaded, dict):
                spec = loaded
        except (OSError, ValueError):
            pass

    if spec.get('expect_image') and not req.image:
        raise RuntimeError('Expected an image in the fixture request.')
    if callable(cb.on_remote_session):
        cb.on_remote_session(req.remote_session_id or f'fixture-{uuid.uuid4().hex[:8]}')

    delay_ms = int(spec.get('delay_ms') or 30)
    reply = _Reply(cb)

    def failure() -> RuntimeError:
        error, limit = RuntimeError(str(spec['error'])), spec.get('error_limit')
        return LimitReached(error, limit) if isinstance(limit, dict) else error

    # Optional inline CLI permission request simulation
    perm_spec = spec.get('request_permission')
    if isinstance(perm_spec, dict) and not req.full_access and callable(cb.on_permission_request):
        approved = bool(
            cb.on_permission_request(
                str(perm_spec.get('title') or 'Allow command?'),
                str(perm_spec.get('detail') or 'python3 script.py'),
                str(perm_spec.get('tool') or 'Bash'),
            )
        )
        if not approved:
            msg = 'Cancelled because permission was denied.'
            reply.say(msg)
            return msg

    # Optional real `lumen-mcp` stdio subprocess calls (disabled when `mcp_command == ''`)
    tool_outputs: list[str] = []
    mcp_calls = spec.get('mcp_calls')
    if isinstance(mcp_calls, list) and mcp_calls and req.mcp_command:
        mcp_bin = req.mcp_command
        mcp_proc = subprocess.Popen(
            [mcp_bin],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=_child_env(req),
        )
        try:
            assert mcp_proc.stdin is not None and mcp_proc.stdout is not None
            mcp_proc.stdin.write(
                json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2024-11-05'}}) + '\n'
            )
            mcp_proc.stdin.flush()
            mcp_proc.stdout.readline()

            for idx, call in enumerate(mcp_calls, start=2):
                if handle._cancel_event.is_set():
                    break
                tname = str(call.get('name') or '')
                targs = call.get('arguments') if isinstance(call.get('arguments'), dict) else {}
                tid = f'tc-{idx}'
                label = assistant_timeline.LUMEN_PREFIX + tname
                reply.tool(tid, label, 'running', Call(name=label, args=targs), json.dumps(targs)[:160])
                mcp_proc.stdin.write(
                    json.dumps({'jsonrpc': '2.0', 'id': idx, 'method': 'tools/call', 'params': {'name': tname, 'arguments': targs}}) + '\n'
                )
                mcp_proc.stdin.flush()
                resp_line = mcp_proc.stdout.readline()
                parsed_resp = json.loads(resp_line) if resp_line else {}
                result_obj = parsed_resp.get('result') if isinstance(parsed_resp, dict) else {}
                is_err = bool(result_obj.get('isError'))
                content_list = result_obj.get('content') or []
                first_txt = content_list[0].get('text', '') if content_list and isinstance(content_list[0], dict) else ''
                tool_outputs.append(f'{tname}: {first_txt}')
                reply.tool(tid, label, 'error' if is_err else 'done', Call(output=first_txt), first_txt[:160])
        finally:
            try:
                mcp_proc.terminate()
                mcp_proc.wait(timeout=2.0)
            except Exception:
                pass
            _close_proc_pipes(mcp_proc)

    hold_ms = int(spec.get('hold_ms') or 0)
    if hold_ms > 0:
        end_t = time.monotonic() + (hold_ms / 1000.0)
        while time.monotonic() < end_t:
            if handle._cancel_event.is_set():
                return 'Stopped.'
            time.sleep(0.05)

    if isinstance(spec.get('steps'), list):
        _play_steps(spec['steps'], reply, handle, float(spec.get('delay_ms', 30)) / 1000)
        if spec.get('error') and not handle._cancel_event.is_set():
            raise failure()
        return str(reply)

    ext_ids = [srv['id'] for srv in sanitize_external_mcp_servers(req.external_mcp_servers)]
    handle.external_mcp_ids = list(ext_ids)
    if ext_ids:
        try:
            (runtime_dir / 'lumen-assistant-fixture-turn.json').write_text(
                json.dumps({'external_mcp_ids': ext_ids, 'model': req.model, 'effort': req.effort}),
                encoding='utf-8',
            )
        except OSError:
            pass

    full_prompt = prompt_with_attached_images(req)
    reply_text = str(spec.get('model_replies', {}).get(req.model) or spec.get('reply') or f'Completed: {full_prompt}')
    if ext_ids:
        reply_text = f"[External MCP: {', '.join(ext_ids)}]\n{reply_text}"
    if req.image_paths:
        img_labels = []
        for raw_p in req.image_paths:
            p_obj = Path(raw_p)
            _, w, h = read_image_info(p_obj)
            if w > 0 and h > 0:
                img_labels.append(f'{p_obj.name} ({w}×{h})')
            else:
                img_labels.append(p_obj.name)
        noun = 'image' if len(req.image_paths) == 1 else 'images'
        reply_text = f"[Received {len(req.image_paths)} {noun}: {', '.join(img_labels)}]\n{reply_text}"
    if tool_outputs and spec.get('append_tool_output'):
        reply_text += '\n' + '\n'.join(tool_outputs)

    chunks = [reply_text[i:i + 24] for i in range(0, len(reply_text), 24)] or [reply_text]
    for ch in chunks:
        if handle._cancel_event.is_set():
            break
        if delay_ms > 0:
            time.sleep(min(0.1, delay_ms / 1000.0))
        reply.say(ch)
    return str(reply)


# Stable identities even when a model is removed or a service is disabled.
# Only the managed worker is guaranteed to run without network access.
INFERENCE_PROVIDERS = {
    'local': 'On This Device', 'ollama': 'Ollama',
    'snap-gemma3': 'Gemma 3 (Snap)', 'snap-qwen3': 'Qwen 3 (Snap)',
}


def connected_provider(assistant) -> dict | None:
    """The signed-in provider a desktop feature may ask, the owner's default first, or None.

    Shared by Actions and Create My Widget so both name the same agent, model and destination.
    """
    if assistant is None:
        return None
    on_device = test_mode_enabled()
    if hasattr(assistant, 'providers_snapshot'):
        provs = assistant.providers_snapshot() or []
        signed_in = [p for p in provs if isinstance(p, dict) and p.get('authState') == 'signed_in']
        if not signed_in:
            return None
        def_id = getattr(getattr(assistant, 'config', None), 'default_provider', 'claude')
        chosen = next((p for p in signed_in if p.get('id') == def_id), None)
        if chosen is None:
            # A missing local default must never forward selections to an account.
            if def_id in INFERENCE_PROVIDERS:
                return None
            chosen = next((p for p in signed_in if p.get('id') not in INFERENCE_PROVIDERS), None)
            if chosen is None:
                return None
        pid = str(chosen.get('id') or 'claude')
        pname = str(chosen.get('name') or pid)
        mid = str(chosen.get('defaultModel') or '')
        mlabel = str(chosen.get('defaultModelLabel') or mid or 'Default')
        effort = str(chosen.get('defaultEffort') or '')
        if hasattr(assistant, '_provider_spec'):
            spec = dict(assistant._provider_spec(pid))
        else:
            spec = {'id': pid, 'name': pname, 'binary': pid, 'protocol': chosen.get('protocol', 'acp')}
    else:
        pid = str(getattr(assistant, 'provider_id', 'claude'))
        pname = str(getattr(assistant, 'provider_name', 'Claude Code'))
        mid = str(getattr(assistant, 'model', 'claude-opus-5-5'))
        mlabel = str(getattr(assistant, 'model_label', 'Opus 5.5'))
        effort = str(getattr(assistant, 'effort', 'high'))
        spec = dict(
            getattr(
                assistant,
                'provider_spec',
                {'id': pid, 'name': pname, 'binary': pid, 'protocol': 'claude_stream'},
            )
        )
    if pid in INFERENCE_PROVIDERS:
        on_device = pid == 'local'
    location = 'local' if on_device else 'online'
    if pid == 'local':
        badge = destination = f'{pname} · {mlabel}'
    elif on_device:
        badge = f'{pname} · {mlabel} · On this device'
        destination = f'{pname} · {mlabel} · On this device'
    else:
        badge = f'Online · {pname} · {mlabel}'
        destination = f'{pname} · {mlabel} (Online)'
    return {
        'provider_id': pid,
        'provider_name': pname,
        'model': mid,
        'model_label': mlabel,
        'effort': effort,
        'on_device': on_device,
        'location': location,
        'badge': badge,
        'destination': destination,
        'spec': spec,
    }


def check_console_route(provider_spec, req):
    """Recheck queued console turns before preprocessing or provider dispatch."""
    if req.from_console or req.recovering or req.title_only:
        import console_policy
        if console_policy.local_only() and (
                req.recovering or not console_policy.managed(provider_spec.get('id'), provider_spec.get('protocol'))
                or req.mcp_session_token or req.external_mcp_servers):
            raise ValueError(console_policy.BLOCKED)


def execute_provider_turn(
    provider_spec: dict,
    req: TurnRequest,
    cb: TurnCallbacks,
    handle: BaseTurnHandle,
    runtime_dir: Path,
) -> str:
    protocol = provider_spec.get('protocol')
    check_console_route(provider_spec, req)
    if protocol == 'inference':
        if req.image_paths:
            raise ValueError('This model accepts text only. Attach text or use OCR.')
        if req.full_access:
            raise ValueError('This model cannot use Full Access.')
        if req.external_mcp_servers:
            raise ValueError('This model cannot use external MCP servers.')
        if req.image:
            import local_models
            from local_runtime import image_content
            if provider_spec['id'] != 'local' or not local_models.supports_vision(req.model):
                raise ValueError('This model accepts text only. Attach text or use OCR.')
            if req.mcp_session_token or req.attached_folders:
                raise ValueError('Vision requests cannot use desktop tools or folders.')
            messages = [*req.history, dict(role='user', content=image_content(req.image, req.prompt))]
            return local_models.generate('local', req.model, messages, cb.on_text_delta or (lambda _: None),
                                         handle._cancel_event.is_set)
        import local_agent
        return local_agent.run_local_agent_turn(provider_spec['id'], req, cb, handle, runtime_dir)
    if test_mode_enabled():
        return run_fixture_turn(req, cb, handle, runtime_dir)
    protocol = str(protocol or 'acp')
    bin_spec = str(provider_spec.get('binary') or provider_spec.get('command') or '')
    binary = find_cli_binary(bin_spec)
    if not binary:
        raise RuntimeError(f"{provider_spec.get('name') or 'This agent'} is not installed. Install it in Actions & AI.")
    if protocol == 'claude_stream':
        return run_claude_turn(binary, req, cb, handle, runtime_dir)
    if protocol == 'codex_app_server':
        return run_codex_turn(binary, req, cb, handle)
    if protocol == 'grok_stream':
        if req.image:
            raise ValueError('Grok accepts text only.')
        return run_grok_turn(binary, req, cb, handle, runtime_dir)
    extra_args = shlex.split(str(provider_spec.get('args') or '')) if provider_spec.get('args') else None
    is_agy = (provider_spec.get('id') == 'antigravity')
    is_copilot = (provider_spec.get('id') == 'copilot')
    return run_acp_turn(binary, req, cb, handle, is_agy=is_agy, is_copilot=is_copilot, extra_args=extra_args,
                        name=str(provider_spec.get('name') or ''))
