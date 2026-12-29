# SPDX-License-Identifier: GPL-2.0-or-later
"""JSON-over-stdin backend helper for `LumenAppBuilder.app` and `lumen-mcp`.

Keeps Objective-C UI lean and delegates all validation, starter scaffolding,
revision undo/redo, AI turns, `.lumenapp` export/import, and live reload IPC to
`personal_apps.py` and `app_author.py`.
"""
from __future__ import annotations

from copy import deepcopy
import json
import os
from pathlib import Path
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
        '/usr/lib/lumenstep/opt/LumenAppBuilder.app/LumenAppBuilder',
        '/usr/bin/lumen-app-builder',
    ):
        if os.access(cand, os.X_OK):
            return cand
    return '/usr/lib/lumenstep/opt/LumenAppBuilder.app/LumenAppBuilder'


def ping_or_reload_running_app(slug: str, op: str = 'reload') -> dict[str, Any]:
    sock_path = _runtime_dir() / f'lumen-userapp-{personal_apps.slugify_app_name(slug)}.sock'
    if not sock_path.exists():
        return {'running': False}
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(1.5)
            s.connect(str(sock_path))
            s.sendall((json.dumps({'op': op}) + '\n').encode('utf-8'))
            data = s.recv(4096)
            reply = json.loads(data.decode('utf-8')) if data else {}
            reply['running'] = True
            return reply
    except (OSError, ValueError):
        return {'running': False}


def launch_or_reload_app(app_dir_or_name: str | Path) -> dict[str, Any]:
    app_dir = personal_apps.resolve_app_dir(app_dir_or_name)
    mpath = app_dir / 'app.json'
    if not mpath.is_file():
        return {'ok': False, 'error': f'No app.json found at {app_dir}'}
    manifest = json.loads(mpath.read_text(encoding='utf-8'))
    slug = personal_apps.slugify_app_name(str(manifest.get('name') or app_dir.name))
    live = ping_or_reload_running_app(slug, op='reload')
    if live.get('running'):
        ping_or_reload_running_app(slug, op='activate')
        return {'ok': True, 'mode': 'reloaded', 'slug': slug, 'path': str(app_dir), 'reload_ms': live.get('reload_ms', 0)}
    host_bin = resolve_host_binary()
    if not os.access(host_bin, os.X_OK):
        return {'ok': False, 'error': f'LumenAppHost binary not found at {host_bin}'}
    subprocess.Popen(
        [host_bin, str(app_dir)],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    return {'ok': True, 'mode': 'launched', 'slug': slug, 'path': str(app_dir)}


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


def handle_rpc(req: dict[str, Any]) -> dict[str, Any]:
    op = str(req.get('op') or '')
    if op == 'list':
        author = app_author.discover_active_author()
        return {
            'ok': True,
            'apps_dir': str(personal_apps.apps_root()),
            'apps': personal_apps.list_personal_apps(),
            'templates': [
                {'id': t['id'], 'title': t['title'], 'description': t['description']}
                for t in personal_apps.starter_templates()
            ],
            'author': (
                {'provider_name': author['provider_name'], 'model_label': author['model_label']}
                if author else None
            ),
            'icons': sorted(personal_apps.ALLOWED_ICONS),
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
    if op == 'export':
        return personal_apps.export_lumenapp(str(req.get('path') or ''), str(req.get('dest') or ''))
    if op == 'inspect_bundle':
        return personal_apps.inspect_lumenapp(str(req.get('bundle') or ''))
    if op == 'install_bundle':
        return personal_apps.install_lumenapp(
            str(req.get('bundle') or ''),
            allow_network=bool(req.get('allow_network')),
        )
    if op == 'ai_turn':
        app_dir = personal_apps.resolve_app_dir(str(req.get('path') or ''))
        base_m = json.loads((app_dir / 'app.json').read_text(encoding='utf-8'))
        base_py = (app_dir / 'app.py').read_text(encoding='utf-8')
        outcome = app_author.generate_app_turn(
            str(req.get('prompt') or ''),
            base_manifest=base_m,
            base_source_py=base_py,
            error_context=req.get('error_context') if isinstance(req.get('error_context'), dict) else None,
        )
        if not outcome.get('ok'):
            return outcome
        reload_info = _save_app_files(app_dir, outcome['manifest'], outcome['app_py'])
        return {
            'ok': True,
            'summary': outcome['summary'],
            'agent': outcome['agent'],
            'repaired': outcome.get('repaired', False),
            'manifest_text': json.dumps(outcome['manifest'], indent=2),
            'app_py': outcome['app_py'],
            'outline': flatten_outline(outcome['manifest'].get('root') or {}),
            'validation': outcome['validation'],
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
