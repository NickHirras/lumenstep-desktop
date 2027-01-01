# SPDX-License-Identifier: GPL-2.0-or-later
"""JSON-over-stdin backend helper for `LumenAppBuilder.app` and `lumen-mcp`.

Keeps Objective-C UI lean and delegates all validation, starter scaffolding,
revision undo/redo, AI turns, `.lumenapp` export/import, and live reload IPC to
`personal_apps.py` and `app_author.py`.
"""
from __future__ import annotations

from copy import deepcopy
import difflib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
from typing import Any

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))

import app_author  # noqa: E402
import personal_apps  # noqa: E402


def _runtime_dir() -> Path:
    raw = os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
    return Path(raw) if raw else Path(f'/tmp/lumen-runtime-{os.getuid()}')


def resolve_host_binary() -> str:
    for cand in (
        '/opt/LumenAppHost.app/LumenAppHost',
        '/usr/lib/lumenstep/opt/LumenAppHost.app/LumenAppHost',
    ):
        if os.access(cand, os.X_OK):
            return cand
    found = shutil.which('LumenAppHost')
    return found or '/usr/lib/lumenstep/opt/LumenAppHost.app/LumenAppHost'


def resolve_builder_binary() -> str:
    for cand in (
        '/opt/LumenAppBuilder.app/LumenAppBuilder',
        '/usr/bin/lumen-app-builder',
        '/usr/lib/lumenstep/opt/LumenAppBuilder.app/LumenAppBuilder',
    ):
        if os.access(cand, os.X_OK):
            return cand
    return '/usr/lib/lumenstep/opt/LumenAppBuilder.app/LumenAppBuilder'


def ping_or_reload_running_app(slug: str, op: str = 'reload', extra: dict[str, Any] | None = None) -> dict[str, Any]:
    sock_path = _runtime_dir() / f'lumen-userapp-{personal_apps.slugify_app_name(slug)}.sock'
    if not sock_path.exists():
        return {'running': False}
    try:
        payload = {'op': op}
        if extra:
            payload.update(extra)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(1.5)
            s.connect(str(sock_path))
            s.sendall((json.dumps(payload) + '\n').encode('utf-8'))
            data = s.recv(4096)
            reply = json.loads(data.decode('utf-8')) if data else {}
            reply['running'] = True
            return reply
    except (OSError, ValueError):
        return {'running': False}


def _resolve_theme_dir() -> str | None:
    for cand in (
        '/usr/lib/lumenstep/work/build/Lumen.theme',
        '/work/build/Lumen.theme',
        '/theme/Lumen.theme',
        '/usr/lib/GNUstep/Themes/Lumen.theme',
        '/usr/local/lib/GNUstep/Themes/Lumen.theme',
    ):
        if Path(cand).is_dir():
            return cand
    return None


def _progress_callback(req: dict[str, Any]):
    raw = str(req.get('progress_file') or '').strip()
    if not raw:
        return None
    target = Path(raw).resolve()
    allowed_roots = [Path('/tmp').resolve(), _runtime_dir().resolve()]
    xdg_run = os.environ.get('XDG_RUNTIME_DIR')
    if xdg_run:
        xdg_root = Path(xdg_run).resolve()
        if xdg_root not in allowed_roots:
            allowed_roots.append(xdg_root)
    if not any(target.is_relative_to(root) for root in allowed_roots):
        return None

    def _write(payload: Any) -> None:
        try:
            tmp = target.with_suffix(target.suffix + '.tmp')
            if target.suffix == '.json':
                if isinstance(payload, dict):
                    text = json.dumps(payload)
                else:
                    text = json.dumps({'headline': str(payload)})
            else:
                text = str(payload.get('headline') if isinstance(payload, dict) else payload)
            tmp.write_text(text, encoding='utf-8')
            os.replace(tmp, target)
        except OSError:
            pass

    return _write


def _history_path(app_dir: Path) -> Path:
    return app_dir / 'data' / '.builder_history.json'


def _load_turn_history(app_dir: Path) -> list[dict[str, str]]:
    p = _history_path(app_dir)
    if not p.is_file():
        return []
    try:
        raw = json.loads(p.read_text(encoding='utf-8'))
        if isinstance(raw, list):
            return [x for x in raw if isinstance(x, dict)][-12:]
    except (OSError, ValueError):
        pass
    return []


def _append_turn_history(app_dir: Path, prompt: str, summary: str) -> None:
    p = _history_path(app_dir)
    items = _load_turn_history(app_dir)
    items.append({
        'prompt': str(prompt or '').strip()[:400],
        'summary': str(summary or '').strip()[:240],
    })
    items = items[-12:]
    try:
        p.parent.mkdir(parents=True, exist_ok=True)
        personal_apps._atomic_write_text(p, json.dumps(items, indent=2) + '\n', mode=0o600)
    except OSError:
        pass


def _build_artifact_summary(
    manifest: dict[str, Any],
    app_py: str,
    *,
    base_manifest: dict[str, Any] | None = None,
    base_py: str | None = None,
    ai_suggestions: list[str] | None = None,
) -> dict[str, Any]:
    new_json = json.dumps(manifest, indent=2) + '\n'
    old_json = (json.dumps(base_manifest, indent=2) + '\n') if base_manifest is not None else ''
    old_py = base_py or ''

    diff_lines: list[str] = []
    added = 0
    removed = 0
    if base_manifest is not None or base_py is not None:
        for fname, a_txt, b_txt in (
            ('app.json', old_json, new_json),
            ('app.py', old_py, app_py),
        ):
            if a_txt == b_txt:
                continue
            chunk = list(difflib.unified_diff(
                a_txt.splitlines(),
                b_txt.splitlines(),
                fromfile=f'a/{fname}',
                tofile=f'b/{fname}',
                n=2,
                lineterm='',
            ))
            for ln in chunk:
                if ln.startswith('+') and not ln.startswith('+++'):
                    added += 1
                elif ln.startswith('-') and not ln.startswith('---'):
                    removed += 1
            diff_lines.extend(chunk)
    else:
        added = len(new_json.splitlines()) + len(app_py.splitlines())
        diff_lines.append('--- /dev/null')
        diff_lines.append('+++ b/app.json')
        for ln in new_json.splitlines()[:48]:
            diff_lines.append('+' + ln)
        if len(new_json.splitlines()) > 48:
            diff_lines.append(f'@@ +{len(new_json.splitlines()) - 48} more lines in app.json @@')
        diff_lines.append('--- /dev/null')
        diff_lines.append('+++ b/app.py')
        for ln in app_py.splitlines()[:48]:
            diff_lines.append('+' + ln)
        if len(app_py.splitlines()) > 48:
            diff_lines.append(f'@@ +{len(app_py.splitlines()) - 48} more lines in app.py @@')

    diff_text = '\n'.join(diff_lines)
    if len(diff_text) > 12000:
        diff_text = diff_text[:12000] + '\n@@ diff truncated for preview @@'

    outline = flatten_outline(manifest.get('root') or {})
    widget_kinds: list[str] = []
    tab_titles: list[str] = []

    def _walk_meta(node: Any) -> None:
        if not isinstance(node, dict):
            return
        nt = str(node.get('type') or '')
        if nt and nt not in widget_kinds:
            widget_kinds.append(nt)
        if nt in ('tabs', 'tab_sidebar'):
            for pg in (node.get('pages') or []):
                if isinstance(pg, dict):
                    t = str(pg.get('title') or '').strip()
                    if t and t not in tab_titles:
                        tab_titles.append(t)
                    _walk_meta(pg.get('view'))
        elif nt == 'split':
            _walk_meta(node.get('sidebar'))
            _walk_meta(node.get('detail'))
        elif nt == 'scroll':
            _walk_meta(node.get('child'))
        else:
            for ch in (node.get('children') or []):
                _walk_meta(ch)

    _walk_meta(manifest.get('root') or {})
    tables = list(dict.fromkeys(
        re.findall(r'CREATE\s+TABLE(?:\s+IF\s+NOT\s+EXISTS)?\s+["`]?([A-Za-z_][A-Za-z0-9_]*)["`]?', app_py, flags=re.IGNORECASE)
    ))
    actions = list(dict.fromkeys(re.findall(r'@app\.action\(\s*["\']([^"\']{1,48})["\']\s*\)', app_py)))

    suggestions: list[str] = [str(s).strip()[:52] for s in (ai_suggestions or []) if str(s).strip()][:3]
    if len(suggestions) < 3 and 'search' not in widget_kinds and ('table' in widget_kinds or 'list' in widget_kinds):
        suggestions.append('Add instant search & filtering')
    if len(suggestions) < 3 and 'chart' not in widget_kinds and ('table' in widget_kinds or 'stat' in widget_kinds):
        suggestions.append('Add visual charts & summary stats')
    if len(suggestions) < 3 and 'save_file' not in app_py and 'export' not in app_py.lower():
        suggestions.append('Add file export (CSV or Markdown)')
    if len(suggestions) < 3 and 'canvas' in widget_kinds and 'serve_static_preview' not in app_py:
        suggestions.append('Add live browser preview')
    if len(suggestions) < 3 and 'editor' in widget_kinds and 'markdown' not in widget_kinds:
        suggestions.append('Add live Markdown preview')
    for fallback in ('Add keyboard shortcuts & quick actions', 'Refine layout for compact windows'):
        if len(suggestions) >= 3:
            break
        if fallback not in suggestions:
            suggestions.append(fallback)

    return {
        'name': str(manifest.get('name') or 'Personal App'),
        'icon': str(manifest.get('icon') or 'box'),
        'accent': str(manifest.get('accent') or 'default'),
        'tabs': tab_titles,
        'tabs_count': len(tab_titles),
        'controls_count': len(outline),
        'tables': tables,
        'tables_count': len(tables),
        'actions': actions,
        'actions_count': len(actions),
        'widget_kinds': widget_kinds,
        'added_lines': added,
        'removed_lines': removed,
        'unified_diff': diff_text,
        'next_suggestions': suggestions[:3],
    }


def launch_or_reload_app(
    app_dir_or_name: str | Path,
    *,
    preview_sandbox: bool = False,
) -> dict[str, Any]:
    import tempfile
    app_dir = personal_apps.resolve_app_dir(app_dir_or_name)
    mpath = app_dir / 'app.json'
    if not mpath.is_file():
        return {'ok': False, 'error': f'No app.json found at {app_dir}'}
    manifest = json.loads(mpath.read_text(encoding='utf-8'))
    slug = personal_apps.slugify_app_name(str(manifest.get('name') or app_dir.name))
    if not preview_sandbox:
        live = ping_or_reload_running_app(slug, op='reload')
        if live.get('running'):
            ping_or_reload_running_app(slug, op='activate')
            return {'ok': True, 'mode': 'reloaded', 'slug': slug, 'path': str(app_dir), 'reload_ms': live.get('reload_ms', 0)}
    host_bin = resolve_host_binary()
    if not os.access(host_bin, os.X_OK):
        return {'ok': False, 'error': f'LumenAppHost binary not found at {host_bin}'}
    cmd = [host_bin, str(app_dir)]
    if os.environ.get('WAYLAND_DISPLAY') or os.environ.get('LUMEN_NATIVE'):
        cmd.extend(['-GSBackend', 'libgnustep-wayland'])
    theme_dir = _resolve_theme_dir()
    if theme_dir:
        cmd.extend(['-GSTheme', theme_dir])
    cmd.extend([
        '-GSSuppressAppIcon', 'YES',
        '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
        '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle',
    ])
    env = dict(os.environ)
    if preview_sandbox:
        tmp_data = tempfile.mkdtemp(prefix=f'lumen-preview-{slug}-')
        env['LUMEN_APP_PREVIEW_DATA'] = tmp_data
    installed_conf = Path('/usr/lib/lumenstep/runtime.conf').is_file()
    if installed_conf:
        env.setdefault('GNUSTEP_CONFIG_FILE', '/usr/lib/lumenstep/runtime.conf')
        env.setdefault('LUMEN_INSTALLED', '1')
        env.setdefault('LUMEN_PERSONAL', '1')
    else:
        env.setdefault('GNUSTEP_CONFIG_FILE', '/etc/GNUstep/GNUstep.conf')
    if os.environ.get('WAYLAND_DISPLAY') or os.environ.get('LUMEN_NATIVE'):
        env.setdefault('LUMEN_DESKTOP', '1')
        env.setdefault('LUMEN_NATIVE', '1')
    if not installed_conf and Path('/opt/lumen').is_dir():
        env.setdefault('LD_LIBRARY_PATH', '/opt/lumen')
    subprocess.Popen(
        cmd,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    return {'ok': True, 'mode': 'preview' if preview_sandbox else 'launched', 'slug': slug, 'path': str(app_dir)}


def flatten_outline(node: dict[str, Any], path: str = 'root', depth: int = 0) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    if not isinstance(node, dict):
        return rows
    nid = str(node.get('id') or '')
    ntype = str(node.get('type') or '')
    label = str(node.get('label') or node.get('title') or nid)
    rows.append({
        'path': path,
        'id': nid,
        'type': ntype,
        'label': label,
        'depth': depth,
        'role': str(node.get('role') or ''),
        'icon': str(node.get('icon') or ''),
        'action': str(node.get('action') or node.get('select_action') or node.get('change_action') or ''),
        'placeholder': str(node.get('placeholder') or ''),
        'destructive': bool(node.get('destructive')),
    })
    if ntype == 'split':
        rows.extend(flatten_outline(node.get('sidebar') or {}, f'{path}.sidebar', depth + 1))
        rows.extend(flatten_outline(node.get('detail') or {}, f'{path}.detail', depth + 1))
    elif ntype in ('tabs', 'tab_sidebar'):
        for i, pg in enumerate(node.get('pages') or []):
            if isinstance(pg, dict) and isinstance(pg.get('view'), dict):
                rows.extend(flatten_outline(pg['view'], f'{path}.pages[{i}].view', depth + 1))
    elif ntype in ('stack', 'toolbar', 'group'):
        for i, ch in enumerate(node.get('children') or []):
            rows.extend(flatten_outline(ch, f'{path}.children[{i}]', depth + 1))
    elif ntype == 'scroll' and isinstance(node.get('child'), dict):
        rows.extend(flatten_outline(node['child'], f'{path}.child', depth + 1))
    return rows


def update_node_by_id(node: dict[str, Any], target_id: str, patch: dict[str, Any]) -> bool:
    if not isinstance(node, dict):
        return False
    if node.get('id') == target_id:
        for k in ('label', 'title', 'icon', 'role', 'placeholder', 'action', 'destructive'):
            if k in patch:
                val = patch[k]
                if k == 'destructive':
                    node[k] = bool(val)
                elif val == '' and k in ('icon', 'placeholder'):
                    node.pop(k, None)
                elif val != '' or k in ('label', 'title'):
                    node[k] = val
        return True
    ntype = str(node.get('type') or '')
    if ntype == 'split':
        return update_node_by_id(node.get('sidebar') or {}, target_id, patch) or update_node_by_id(node.get('detail') or {}, target_id, patch)
    if ntype in ('tabs', 'tab_sidebar'):
        for pg in node.get('pages') or []:
            if isinstance(pg, dict) and update_node_by_id(pg.get('view') or {}, target_id, patch):
                return True
    if ntype in ('stack', 'toolbar', 'group'):
        for ch in node.get('children') or []:
            if update_node_by_id(ch, target_id, patch):
                return True
    if ntype == 'scroll' and isinstance(node.get('child'), dict):
        return update_node_by_id(node['child'], target_id, patch)
    return False


def _save_app_files(app_dir: Path, manifest: dict[str, Any], app_py: str) -> dict[str, Any]:
    app_dir.mkdir(parents=True, exist_ok=True)
    personal_apps._atomic_write_text(app_dir / 'app.json', json.dumps(manifest, indent=2) + '\n', mode=0o644)
    personal_apps._atomic_write_text(app_dir / 'app.py', app_py, mode=0o644)
    slug = personal_apps.slugify_app_name(str(manifest.get('name') or app_dir.name))
    live = ping_or_reload_running_app(slug, op='reload')
    return {'reloaded': bool(live.get('running')), 'reload_ms': live.get('reload_ms', 0)}


def _serialize_author(author: dict[str, Any] | None) -> dict[str, str] | None:
    if not author:
        return None
    return {
        'key': str(author.get('key') or f"{author['provider_id']}:{author.get('model') or ''}"),
        'provider_id': str(author['provider_id']),
        'provider_name': str(author['provider_name']),
        'model': str(author.get('model') or ''),
        'model_label': str(author['model_label']),
        'label': f"{author['provider_name']} · {author['model_label']}",
    }


def _model_context(tree: dict[str, Any], provider_id: str, model: str) -> int:
    for prov in tree.get('providers') or []:
        if prov.get('id') == provider_id:
            wanted = model or tree.get('selected_model') or prov.get('defaultModel')
            for row in prov.get('models') or []:
                if row.get('id') == wanted and row.get('context'):
                    return int(row['context'])
    return app_author.LOCAL_CONTEXT_LIMIT


def handle_rpc(req: dict[str, Any]) -> dict[str, Any]:
    op = str(req.get('op') or '')
    if op == 'list':
        authors = app_author.list_available_authors()
        author = authors[0] if authors else None
        return {
            'ok': True,
            'apps_dir': str(personal_apps.apps_root()),
            'apps': personal_apps.list_personal_apps(),
            'templates': [
                {'id': t['id'], 'title': t['title'], 'description': t['description']}
                for t in personal_apps.starter_templates()
            ],
            'author': _serialize_author(author),
            'authors': [_serialize_author(a) for a in authors],
            'provider_tree': app_author.list_author_providers(),
            'icons': sorted(personal_apps.ALLOWED_ICONS),
            'accents': list(personal_apps.ICON_ACCENTS.keys()),
        }
    if op == 'select_author':
        akey = str(req.get('author_key') or '').strip()
        effort = str(req.get('effort')).strip().lower() if 'effort' in req and req.get('effort') is not None else None
        if akey and not akey.startswith('fixture:'):
            app_author.save_preferred_author(akey, effort=effort)
        return {
            'ok': True,
            'author_key': akey,
            'effort': effort or '',
        }
    if op == 'budget':
        tree = app_author.list_author_providers()
        pid = str(req.get('provider_id') or tree.get('selected_provider') or '')
        proto = str(req.get('protocol') or '')
        if not proto:
            for pr in tree.get('providers') or []:
                if pr.get('id') == pid:
                    proto = str(pr.get('protocol') or '')
                    break
        m_txt = str(req.get('manifest_text') or '')
        py_txt = str(req.get('app_py') or '')
        app_path = str(req.get('path') or '').strip()
        if app_path and not m_txt and not py_txt:
            try:
                adir = personal_apps.resolve_app_dir(app_path)
                m_txt = (adir / 'app.json').read_text(encoding='utf-8')
                py_txt = (adir / 'app.py').read_text(encoding='utf-8')
            except OSError:
                pass
        return {
            'ok': True,
            'budget': app_author.assess_model_budget(
                pid, proto, str(req.get('prompt') or ''),
                manifest_text=m_txt, app_py=py_txt,
                providers=tree.get('providers') or [],
                context=_model_context(tree, pid, str(req.get('model') or '')),
            ),
        }
    if op == 'load':
        app_dir = personal_apps.resolve_app_dir(str(req.get('path') or ''))
        manifest = json.loads((app_dir / 'app.json').read_text(encoding='utf-8'))
        app_py = (app_dir / 'app.py').read_text(encoding='utf-8')
        report = personal_apps.validate_personal_app(manifest, app_py, origin=personal_apps.get_app_grants(app_dir)['origin'])
        return {
            'ok': True,
            'path': str(app_dir),
            'manifest': manifest,
            'manifest_text': json.dumps(manifest, indent=2),
            'app_py': app_py,
            'outline': flatten_outline(manifest.get('root') or {}),
            'validation': report,
            'capabilities': personal_apps.capabilities_for_app(manifest, app_py),
            'pinned': personal_apps.is_app_pinned_to_dock(app_dir),
            'accent': str(manifest.get('accent') or 'default'),
            'artifact': _build_artifact_summary(manifest, app_py),
        }
    if op == 'create':
        return personal_apps.create_personal_app(
            str(req.get('name') or 'MyApp'),
            template_id=str(req.get('template_id') or 'tracker'),
        )
    if op == 'save':
        app_dir = personal_apps.resolve_app_dir(str(req.get('path') or ''))
        manifest = json.loads(str(req.get('manifest_text') or '{}')) if 'manifest_text' in req else req.get('manifest')
        app_py = str(req.get('app_py') or '')
        origin = personal_apps.get_app_grants(app_dir)['origin']
        report = personal_apps.validate_personal_app(manifest, app_py, origin=origin)
        if not report['ok']:
            return {'ok': False, 'validation': report, 'error': report['errors'][0]['error']}
        reload_info = _save_app_files(app_dir, manifest, app_py)
        return {
            'ok': True,
            'validation': report,
            'outline': flatten_outline(manifest.get('root') or {}),
            **reload_info,
        }
    if op == 'patch_node':
        app_dir = personal_apps.resolve_app_dir(str(req.get('path') or ''))
        manifest = json.loads((app_dir / 'app.json').read_text(encoding='utf-8'))
        app_py = (app_dir / 'app.py').read_text(encoding='utf-8')
        updated = deepcopy(manifest)
        if not update_node_by_id(updated.get('root') or {}, str(req.get('id') or ''), dict(req.get('patch') or {})):
            return {'ok': False, 'error': 'Selected control was not found.'}
        origin = personal_apps.get_app_grants(app_dir)['origin']
        report = personal_apps.validate_personal_app(updated, app_py, origin=origin)
        if not report['ok']:
            return {'ok': False, 'validation': report, 'error': report['errors'][0]['error']}
        reload_info = _save_app_files(app_dir, updated, app_py)
        return {
            'ok': True,
            'manifest_text': json.dumps(updated, indent=2),
            'outline': flatten_outline(updated.get('root') or {}),
            'validation': report,
            **reload_info,
        }
    if op == 'run':
        return launch_or_reload_app(str(req.get('path') or ''))
    if op == 'preview_fresh':
        return launch_or_reload_app(str(req.get('path') or ''), preview_sandbox=True)
    if op == 'pick_element':
        import time
        app_dir = personal_apps.resolve_app_dir(str(req.get('path') or ''))
        mpath = app_dir / 'app.json'
        if not mpath.is_file():
            return {'ok': False, 'error': f'No app.json found at {app_dir}'}
        manifest = json.loads(mpath.read_text(encoding='utf-8'))
        slug = personal_apps.slugify_app_name(str(manifest.get('name') or app_dir.name))
        reply_file = str(req.get('reply_file') or (_runtime_dir() / 'lumen-builder-pick.json'))
        try:
            Path(reply_file).unlink(missing_ok=True)
        except OSError:
            pass
        live = ping_or_reload_running_app(slug, op='pick_element', extra={'reply_file': reply_file})
        if not live.get('running'):
            launched = launch_or_reload_app(app_dir)
            if not launched.get('ok'):
                return launched
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline:
                time.sleep(0.15)
                live = ping_or_reload_running_app(slug, op='pick_element', extra={'reply_file': reply_file})
                if live.get('running'):
                    break
        if live.get('running'):
            ping_or_reload_running_app(slug, op='activate')
            return {'ok': True, 'reply_file': reply_file, 'slug': slug}
        return {'ok': False, 'error': 'Could not connect to the running app window to pick an element.'}
    if op == 'toggle_pin':
        app_dir = personal_apps.resolve_app_dir(str(req.get('path') or ''))
        want = bool(req.get('pinned')) if 'pinned' in req else (not personal_apps.is_app_pinned_to_dock(app_dir))
        return personal_apps.pin_app_to_dock(app_dir, pinned=want)
    if op == 'update_identity':
        app_dir = personal_apps.resolve_app_dir(str(req.get('path') or ''))
        manifest = json.loads((app_dir / 'app.json').read_text(encoding='utf-8'))
        app_py = (app_dir / 'app.py').read_text(encoding='utf-8')
        updated = deepcopy(manifest)
        icon = str(req.get('icon') or '').strip()
        accent = str(req.get('accent') or '').strip().lower()
        if icon in personal_apps.ALLOWED_ICONS:
            updated['icon'] = icon
        if accent in personal_apps.ICON_ACCENTS:
            if accent == 'default':
                updated.pop('accent', None)
            else:
                updated['accent'] = accent
        origin = personal_apps.get_app_grants(app_dir)['origin']
        report = personal_apps.validate_personal_app(updated, app_py, origin=origin)
        if not report['ok']:
            return {'ok': False, 'validation': report, 'error': report['errors'][0]['error']}
        reload_info = _save_app_files(app_dir, updated, app_py)
        return {
            'ok': True,
            'icon': str(updated.get('icon') or 'box'),
            'accent': str(updated.get('accent') or 'default'),
            'manifest_text': json.dumps(updated, indent=2),
            'validation': report,
            **reload_info,
        }
    if op == 'export':
        return personal_apps.export_lumenapp(str(req.get('path') or ''), str(req.get('dest') or ''))
    if op == 'inspect_bundle':
        return personal_apps.inspect_lumenapp(str(req.get('bundle') or ''))
    if op == 'install_bundle':
        return personal_apps.install_lumenapp(
            str(req.get('bundle') or ''),
            allow_network=bool(req.get('allow_network')),
            allow_reminders=bool(req.get('allow_reminders')),
        )
    if op == 'ai_create':
        akey = str(req.get('author_key') or '').strip()
        effort = str(req.get('effort') or '').strip().lower() or None
        chosen = app_author.discover_active_author(akey, effort=effort) if (akey or effort) else None
        if akey and not akey.startswith('fixture:'):
            app_author.save_preferred_author(akey, effort=effort)
        cb = _progress_callback(req)
        is_json = str(req.get('progress_file') or '').endswith('.json')
        outcome = app_author.generate_app_turn(
            str(req.get('prompt') or ''),
            author=chosen,
            on_phase=None if is_json else cb,
            on_event=cb if is_json else None,
        )
        if not outcome.get('ok'):
            return outcome
        raw_name = str(outcome['manifest'].get('name') or 'MyApp')
        folder = personal_apps.safe_folder_name(raw_name)
        base = personal_apps.apps_root()
        base.mkdir(parents=True, exist_ok=True)
        candidate = folder
        suffix = 2
        while (base / candidate).exists():
            candidate = f'{folder[:max(1, personal_apps.MAX_APP_NAME_LEN - len(str(suffix)) - 1)]} {suffix}'
            suffix += 1
        created = personal_apps.create_personal_app(
            candidate,
            manifest=outcome['manifest'],
            source_py=outcome['app_py'],
        )
        created_dir = Path(created['path'])
        _append_turn_history(created_dir, str(req.get('prompt') or ''), outcome['summary'])
        manifest = json.loads((created_dir / 'app.json').read_text(encoding='utf-8'))
        return {
            'ok': True,
            'created': True,
            'path': created['path'],
            'summary': outcome['summary'],
            'note': outcome.get('note', ''),
            'agent': outcome['agent'],
            'effort': outcome.get('effort', ''),
            'effort_label': outcome.get('effort_label', ''),
            'repaired': outcome.get('repaired', False),
            'pinned': personal_apps.is_app_pinned_to_dock(created_dir),
            'accent': str(manifest.get('accent') or 'default'),
            'manifest_text': json.dumps(manifest, indent=2),
            'app_py': outcome['app_py'],
            'outline': flatten_outline(manifest.get('root') or {}),
            'validation': outcome['validation'],
            'artifact': _build_artifact_summary(manifest, outcome['app_py'], ai_suggestions=outcome.get('suggestions')),
        }
    if op == 'ai_turn':
        app_dir = personal_apps.resolve_app_dir(str(req.get('path') or ''))
        base_m = json.loads((app_dir / 'app.json').read_text(encoding='utf-8'))
        base_py = (app_dir / 'app.py').read_text(encoding='utf-8')
        akey = str(req.get('author_key') or '').strip()
        effort = str(req.get('effort') or '').strip().lower() or None
        chosen = app_author.discover_active_author(akey, effort=effort) if (akey or effort) else None
        if akey and not akey.startswith('fixture:'):
            app_author.save_preferred_author(akey, effort=effort)
        cb = _progress_callback(req)
        is_json = str(req.get('progress_file') or '').endswith('.json')
        outcome = app_author.generate_app_turn(
            str(req.get('prompt') or ''),
            author=chosen,
            base_manifest=base_m,
            base_source_py=base_py,
            history=_load_turn_history(app_dir),
            error_context=req.get('error_context') if isinstance(req.get('error_context'), dict) else None,
            existing_db_path=app_dir / 'data' / 'app.sqlite3',
            on_phase=None if is_json else cb,
            on_event=cb if is_json else None,
        )
        if not outcome.get('ok'):
            return outcome
        reload_info = _save_app_files(app_dir, outcome['manifest'], outcome['app_py'])
        _append_turn_history(app_dir, str(req.get('prompt') or ''), outcome['summary'])
        return {
            'ok': True,
            'summary': outcome['summary'],
            'note': outcome.get('note', ''),
            'agent': outcome['agent'],
            'effort': outcome.get('effort', ''),
            'effort_label': outcome.get('effort_label', ''),
            'repaired': outcome.get('repaired', False),
            'pinned': personal_apps.is_app_pinned_to_dock(app_dir),
            'accent': str(outcome['manifest'].get('accent') or 'default'),
            'manifest_text': json.dumps(outcome['manifest'], indent=2),
            'app_py': outcome['app_py'],
            'outline': flatten_outline(outcome['manifest'].get('root') or {}),
            'validation': outcome['validation'],
            'artifact': _build_artifact_summary(
                outcome['manifest'], outcome['app_py'],
                base_manifest=base_m, base_py=base_py,
                ai_suggestions=outcome.get('suggestions'),
            ),
            **reload_info,
        }
    return {'ok': False, 'error': f'Unknown operation: {op}'}


def main() -> int:
    try:
        req = json.loads(sys.stdin.read() or '{}')
        res = handle_rpc(req)
    except Exception as exc:
        res = {'ok': False, 'error': str(exc)}
    sys.stdout.write(json.dumps(res) + '\n')
    return 0 if res.get('ok') else 1


if __name__ == '__main__':
    raise SystemExit(main())
