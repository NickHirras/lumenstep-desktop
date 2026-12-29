# SPDX-License-Identifier: GPL-2.0-or-later
"""Personal Apps subcommands for `lumen apps` (list/templates/create/validate/run/export/import)."""
from __future__ import annotations

import json
from pathlib import Path
import sys
from typing import Any

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))

SUBCOMMANDS = ('list', 'templates', 'create', 'validate', 'run', 'export', 'import')


def is_subcommand(args: list[str]) -> bool:
    return bool(args) and args[0] in SUBCOMMANDS


def run(args: list[str]) -> dict[str, Any]:
    import app_builder_backend
    import personal_apps

    sub = args[0]
    rest = args[1:]
    if sub == 'list':
        apps = personal_apps.list_personal_apps()
        lines = [
            f"{a['name']} ({a['origin']}) · {a['path']}"
            for a in apps
        ] or ['No personal apps in ~/Apps/ yet. Run `lumen apps create MyApp --template crm`.']
        return {'ok': True, 'apps': apps, 'lines': lines}
    if sub == 'templates':
        tpls = personal_apps.starter_templates()
        lines = [f"{t['id']:16} {t['title']} — {t['description']}" for t in tpls]
        return {
            'ok': True,
            'templates': [{'id': t['id'], 'title': t['title'], 'description': t['description']} for t in tpls],
            'lines': lines,
        }
    if sub == 'create':
        if not rest:
            raise ValueError('Use lumen apps create NAME [--template ID].')
        name = rest[0]
        template_id = 'tracker'
        if len(rest) >= 3 and rest[1] in ('--template', '-t'):
            template_id = rest[2]
        elif len(rest) == 2 and rest[1].startswith('--template='):
            template_id = rest[1].split('=', 1)[1]
        res = personal_apps.create_personal_app(name, template_id=template_id)
        return {**res, 'lines': [f"Created {res['name']} at {res['path']}"]}
    if sub == 'validate':
        if len(rest) != 1:
            raise ValueError('Use lumen apps validate PATH.')
        target = personal_apps.resolve_app_dir(rest[0])
        if target.suffix.lower() == '.lumenapp' and target.is_file():
            info = personal_apps.inspect_lumenapp(target)
            report = info['validation']
        else:
            manifest = json.loads((target / 'app.json').read_text(encoding='utf-8'))
            source_py = (target / 'app.py').read_text(encoding='utf-8')
            origin = personal_apps.get_app_grants(target)['origin']
            report = personal_apps.validate_personal_app(manifest, source_py, origin=origin)
        lines = (
            [f"Valid ({report['elapsed_ms']} ms · {len(report['cells'])} cells · {len(report['handlers'])} handlers)"]
            if report['ok']
            else [f"{e['path']}: {e['error']}" for e in report['errors']]
        )
        return {**report, 'path': str(target), 'lines': lines}
    if sub == 'run':
        if len(rest) != 1:
            raise ValueError('Use lumen apps run NAME_OR_PATH.')
        res = app_builder_backend.launch_or_reload_app(rest[0])
        return {**res, 'lines': [f"{res.get('mode', 'done').title()} {res.get('slug', rest[0])}" if res.get('ok') else str(res.get('error', 'Failed'))]}
    if sub == 'export':
        if len(rest) != 2:
            raise ValueError('Use lumen apps export NAME DEST.lumenapp.')
        res = personal_apps.export_lumenapp(rest[0], rest[1])
        return {**res, 'lines': [f"Exported {res['name']} to {res['path']} (personal data stripped)"]}
    if sub == 'import':
        if not rest:
            raise ValueError('Use lumen apps import PATH.lumenapp [--allow-network].')
        allow_net = '--allow-network' in rest[1:]
        res = personal_apps.install_lumenapp(rest[0], allow_network=allow_net)
        return {**res, 'lines': [f"Added {res['name']} to {res['path']}"]}
    raise ValueError(f'Unknown apps subcommand: {sub}')
