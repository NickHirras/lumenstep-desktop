# SPDX-License-Identifier: GPL-2.0-or-later
"""A narrow client for the optional Virtual Machines package, shared by MCP and Lumen."""
import json
import os
import re
import subprocess


CLI = '/usr/bin/lumen-vm'
GUI = '/usr/bin/lumen-virtual-machines'
MISSING = 'Install lumenstep-virtual-machines to use Virtual Machines.'
CHANGED = 'This virtual machine changed. Check its status before trying again.'
ACTIONS = {'stopped': ('start',), 'running': ('pause', 'shutdown'), 'paused': ('resume',), 'unavailable': ()}
LABELS = {'start': 'Start', 'pause': 'Pause', 'resume': 'Resume', 'shutdown': 'Shut Down'}
_ID = {'type': 'string', 'pattern': '^[0-9a-f]{32}$', 'description': 'Exact ID from vm_list.'}
_REV = {**_ID, 'description': 'Current revision from vm_list or vm_show. Refresh after each change.'}


def _tool(name, tier, description, **fields):
    return dict(name=name, tier=tier, description=description,
                inputSchema=dict(type='object', additionalProperties=False, properties=fields, required=list(fields)))


VM_MCP_TOOLS = [
    _tool('vm_list', 'read', 'List local virtual machines, their IDs, revisions, power states and resources. '
          'Memory is in MiB and disk capacity in GiB. Does not read guest contents.'),
    _tool('vm_show', 'read', 'Inspect one virtual machine by ID, including network mode (off or nat), '
          'memory in MiB and disk capacity in GiB.', id=_ID),
    _tool('vm_control', 'write', 'Start a stopped virtual machine, pause a running one, resume a paused one '
          'or request orderly shutdown of a running guest. Shutdown may require action inside the guest. '
          'Check vm_show for the resulting state. Never forces power off.', id=_ID, revision=_REV,
          action={'type': 'string', 'enum': list(LABELS)}),
]


def installed():
    return os.path.isfile(CLI) and os.access(CLI, os.X_OK)


def _identifier(value):
    return isinstance(value, str) and re.fullmatch(_ID['pattern'], value)


def _public(row):
    # A CLI response can also include private control sockets, installation media
    # names and diagnostic paths. Never forward the object or raw stderr.
    if (not isinstance(row, dict) or row.get('trashed') or not _identifier(row.get('id'))
            or not isinstance(row.get('name'), str) or not row['name'] or not row['name'].isprintable()
            or not isinstance(row.get('state'), str) or row['state'] not in ACTIONS):
        raise ValueError('Could not read the virtual machine details. Check the Virtual Machines app.')
    if row['state'] == 'unavailable':
        return {k: row[k] for k in ('id', 'name', 'state')}
    if (not _identifier(row.get('revision')) or row.get('network') not in ('off', 'nat')
            or row.get('firmware') not in ('uefi', 'bios')
            or any(type(row.get(key)) is not int for key in ('memory', 'disk', 'cpus'))):
        raise ValueError('Could not read the virtual machine details. Check the Virtual Machines app.')
    return {k: row[k] for k in ('id', 'name', 'state', 'revision', 'memory', 'disk', 'cpus', 'firmware', 'network')}


def _run(*argv):
    if not installed():
        raise ValueError(MISSING)
    try:
        p = subprocess.run([CLI, '--json', *argv], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, timeout=15)
        if not p.returncode:
            return json.loads(p.stdout)
    except (subprocess.TimeoutExpired, OSError, ValueError, RecursionError):
        pass
    if argv[0] in LABELS:
        raise ValueError('Could not confirm the change. Check the guest in Virtual Machines before trying again.')
    raise ValueError('Could not find the virtual machine or read the library. Reopen Virtual Machines to check.')


def machines():
    rows = _run('list')
    if not isinstance(rows, list):
        raise ValueError('Could not read the virtual machine library.')
    return [_public(row) for row in rows]


def show(ident):
    if not _identifier(ident):
        raise ValueError('Choose a virtual machine by its exact ID.')
    row = _public(_run('show', ident))
    if row['id'] != ident:
        raise ValueError(CHANGED)
    return row


def memory(row):
    mib = row['memory']
    return f'{mib} MiB' if mib % 1024 else f'{mib // 1024} GiB'


def review(action, row):
    if action not in ACTIONS[row['state']]:
        raise ValueError(CHANGED)
    network = ('The guest can reach this computer and the network.' if row['network'] == 'nat'
               else 'The guest is offline.')
    effect = {
        'start': f'The guest will use {memory(row)} of memory. {network}',
        'pause': 'The guest stops working until resumed. Its memory stays in use.',
        'resume': f'The guest will continue working. {network}',
        'shutdown': 'Ask the guest to shut down. Save your work there first.',
    }[action]
    return f"{LABELS[action]} “{row['name']}”?", effect


def control(action, ident, revision):
    if (not isinstance(action, str) or action not in LABELS
            or not _identifier(ident) or not _identifier(revision)):
        raise ValueError('Choose an available action, virtual machine ID and current revision.')
    # The worker verifies this under the same lock as the state change.
    row = _public(_run(action, ident, '--if-revision', revision))
    if row['id'] != ident:
        raise ValueError(CHANGED)
    return row


def permission(args):
    if set(args) != {'action', 'id', 'revision'} or not _identifier(args['revision']):
        raise ValueError('Supply an action, virtual machine ID and current revision.')
    row = show(args['id'])
    if row.get('revision') != args['revision']:
        raise ValueError(CHANGED)
    title, effect = review(args['action'], row)
    # Keep a thread grant specific to this operation and machine. A replacement,
    # a later guest instance or a different verb needs a fresh decision.
    return dict(title=title, detail=f"Virtual machine {row['id']} · {effect}",
                tool_name=f"vm_control {args['action']} {row['id']} {row['revision']}")


def dispatch(name, args):
    if name == 'vm_list' and not args:
        return {'machines': machines()}
    if name == 'vm_show' and set(args) == {'id'}:
        return show(args['id'])
    if name == 'vm_control' and set(args) == {'action', 'id', 'revision'}:
        return control(args['action'], args['id'], args['revision'])
    raise ValueError('Unexpected arguments for Virtual Machines.')
