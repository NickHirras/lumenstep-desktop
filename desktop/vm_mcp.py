# SPDX-License-Identifier: GPL-2.0-or-later
"""A narrow client for the optional Virtual Machines package, shared by MCP and Lumen."""
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess


CLI = '/usr/bin/lumen-vm'
GUI = '/usr/bin/lumen-virtual-machines'
MISSING = 'Install lumenstep-virtual-machines to use Virtual Machines.'
CHANGED = 'This virtual machine changed. Check its status before trying again.'
SOURCE_CHANGED = 'This image changed. Choose it again.'
_POWER = {'stopped': ('start',), 'running': ('pause', 'shutdown'), 'paused': ('resume',), 'unavailable': ()}
LABELS = {'start': 'Start', 'pause': 'Pause', 'resume': 'Resume', 'shutdown': 'Shut Down',
          'save-point': 'Save Restore Point', 'duplicate': 'Duplicate', 'restore-point': 'Restore', 'create': 'Create'}
_POINT_ACTIONS = ('save-point', 'duplicate', 'restore-point')
_ACTIONS_BY_TOOL = {'vm_save_point': 'save-point', 'vm_duplicate': 'duplicate',
                    'vm_restore_point': 'restore-point', 'vm_create_from_image': 'create'}
MUTATIONS = frozenset(('vm_control', *_ACTIONS_BY_TOOL))
COPY_TOOLS = frozenset(_ACTIONS_BY_TOOL)
_ID = {'type': 'string', 'pattern': '^[0-9a-f]{32}$', 'description': 'Exact ID from vm_list.'}
_REV = {**_ID, 'description': 'Current revision from vm_list or vm_show. Refresh after each change.'}
_POINT = {**_ID, 'description': 'Exact restore point ID from the machine’s points in vm_show.'}
_NAME = {'type': 'string', 'minLength': 1, 'maxLength': 80, 'description': 'A nonblank name on one line.'}
_DETAILS = 'Could not read the virtual machine details. Check the Virtual Machines app.'


def _tool(tool, tier, description, *, optional=(), **fields):
    return dict(name=tool, tier=tier, description=description,
                inputSchema=dict(type='object', additionalProperties=False, properties=fields,
                                 required=[field for field in fields if field not in optional]))


VM_MCP_TOOLS = [
    _tool('vm_list', 'read', 'List local virtual machines, their IDs, revisions, power states and resources. '
          'Memory is in MiB. Storage includes disk capacity, allocated bytes, and saved restore points.'),
    _tool('vm_show', 'read', 'Inspect a machine: power, memory in MiB, network mode, '
          'disk capacity in bytes, allocated host storage in bytes, and restore points.', id=_ID),
    _tool('vm_control', 'write', 'Start a stopped virtual machine, pause a running one, resume a paused one '
          'or request orderly shutdown of a running guest. Shutdown may require action inside the guest. '
          'Check vm_show for the resulting state.', id=_ID, revision=_REV,
          action={'type': 'string', 'enum': ['start', 'pause', 'resume', 'shutdown']}),
    _tool('vm_save_point', 'write', 'Save a named copy of the disk and settings of a shut-down machine. '
          'Uses host storage.', id=_ID, revision=_REV, name=_NAME),
    _tool('vm_duplicate', 'write', 'Create an independent offline machine from the current disk and settings '
          'or one restore point of a shut-down machine. The copy starts with no restore points.',
          id=_ID, revision=_REV, name=_NAME, point=_POINT, optional=('point',)),
    _tool('vm_restore_point', 'write', 'Replace a shut-down machine’s disk and settings with those from a '
          'restore point after saving its current state as a new point. Keeps the machine’s name and network setting.',
          id=_ID, revision=_REV, point=_POINT),
    _tool('vm_create_from_image', 'write', 'Create an offline, shut-down virtual machine from a private copy of '
          'an ISO, IMG, RAW or standalone QCOW2 in an attached folder.',
          path={'type': 'string', 'description': 'Path to a local image file.'}, name=_NAME),
]


def installed():
    return os.path.isfile(CLI) and os.access(CLI, os.X_OK)


def _identifier(value):
    return isinstance(value, str) and re.fullmatch(_ID['pattern'], value)


def valid_name(value):
    return isinstance(value, str) and bool(value.strip()) and value.isprintable() and len(value) <= 80


def _amount(value):
    return type(value) is int and value >= 0


def _point(row):
    if (not isinstance(row, dict) or not _identifier(row.get('id')) or not valid_name(row.get('name'))
            or not _amount(row.get('created')) or row['created'] >= 253402300800
            or not _amount(row.get('storage_bytes'))
            or type(row.get('automatic')) is not bool):
        raise ValueError(_DETAILS)
    return {key: row[key] for key in ('id', 'name', 'created', 'storage_bytes', 'automatic')}


def _public(row):
    # The CLI also returns control sockets, installation media and diagnostics.
    if (not isinstance(row, dict) or row.get('trashed') or not _identifier(row.get('id'))
            or not valid_name(row.get('name')) or not isinstance(row.get('state'), str) or row['state'] not in _POWER):
        raise ValueError(_DETAILS)
    public = {key: row[key] for key in ('id', 'name', 'state')}
    if row['state'] == 'unavailable':
        return public
    if (not _identifier(row.get('revision')) or row.get('network') not in ('off', 'nat')
            or row.get('firmware') not in ('uefi', 'bios')
            or any(not _amount(row.get(key)) for key in ('memory', 'disk', 'cpus'))):
        raise ValueError(_DETAILS)
    public.update({key: row[key] for key in ('revision', 'memory', 'disk', 'cpus', 'firmware', 'network')})
    for key in ('disk_bytes', 'storage_bytes', 'disk_allocated_bytes', 'points_bytes', 'free_bytes'):
        if _amount(row.get(key)):
            public[key] = row[key]
    if type(row.get('low_space')) is bool:
        public['low_space'] = row['low_space']
    if row.get('acceleration') in ('kvm', 'tcg'):
        public['acceleration'] = row['acceleration']
    if isinstance(row.get('points'), list):
        public['points'] = [_point(point) for point in row['points']]
    return public


def _run(*argv):
    if not installed():
        raise ValueError(MISSING)
    # A large image can take longer than a status or power request. Copy jobs
    # have their own worker, and the VM service owns cleanup and publication.
    timeout = None if argv[0] in (*_POINT_ACTIONS, 'create') else 15
    try:
        p = subprocess.run([CLI, '--json', *argv], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, timeout=timeout)
        if not p.returncode:
            return json.loads(p.stdout)
    except (subprocess.TimeoutExpired, OSError, ValueError, RecursionError):
        pass
    if argv[0] in LABELS:
        raise ValueError('Could not confirm the change. Check the library in Virtual Machines before trying again.')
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


def actions(row):
    power = _POWER[row['state']]
    if row['state'] == 'stopped' and 'points' in row:
        return (*power, 'save-point', 'duplicate')
    return power


@dataclass(frozen=True)
class Operation:
    argv: tuple[str, ...]
    title: str
    effect: str
    ident: str = ''
    revision: str = ''
    point: str = ''
    image: Path | None = None
    stamp: str = ''

    @property
    def action(self):
        return self.argv[0]

    def review_lines(self):
        return tuple(text for text in (self.title, self.effect, f'ID {self.ident}' if self.ident else '',
                                       f'Restore point ID {self.point}' if self.point else '') if text)

    def permission(self, tool):
        # An Allow in Thread entry matches this complete argument vector only.
        key = hashlib.sha256(json.dumps(self.argv, ensure_ascii=False).encode()).hexdigest()
        return dict(title=self.title, detail='\n'.join(self.review_lines()[1:]), tool_name=f'{tool} {key}')

    def apply(self, check_source=None):
        if self.image is not None:
            try:
                image, stamp = _source(self.image, check_source)
            except ValueError:
                raise ValueError(SOURCE_CHANGED) from None
            if (image, stamp) != (self.image, self.stamp):
                raise ValueError(SOURCE_CHANGED)
        # The CLI checks the revision or source stamp at the point of mutation.
        result = _public(_run(*self.argv))
        if self.action in ('create', 'duplicate'):
            if result['id'] == self.ident or result['state'] != 'stopped' or result['network'] != 'off':
                raise ValueError(_DETAILS)
        elif result['id'] != self.ident:
            raise ValueError(CHANGED)
        return result


def change(action, row, *, name=None, point=None):
    if action not in actions(row) and not (action == 'restore-point' and row['state'] == 'stopped' and row.get('points')):
        raise ValueError(CHANGED)
    ident = row['id']
    argv = [action, ident, '--if-revision', row['revision']]
    label = row['name']
    selected = None
    if point is not None:
        selected = next((saved for saved in row.get('points', ()) if saved['id'] == point), None)
        if not selected:
            raise ValueError('That restore point is no longer available. Check the machine before trying again.')
        argv.extend(('--point', point))
    if action in ('save-point', 'duplicate'):
        if not valid_name(name):
            raise ValueError('Enter a name with 1 to 80 printable characters on one line.')
        argv.append(f'--name={name}')
    match action:
        case 'save-point':
            title = f'Save restore point “{name}” for “{label}”?'
            effect = 'Save a copy of the current virtual disk and settings. This uses space on this computer.'
        case 'duplicate':
            title = f'Duplicate “{label}” as “{name}”?'
            source = f'restore point “{selected["name"]}”' if selected else 'the current disk and settings'
            effect = f'Copy {source} into an independent machine. The copy will be shut down, offline and have no restore points.'
        case 'restore-point':
            if selected is None:
                raise ValueError('Choose an exact restore point ID.')
            title = f'Restore “{label}” to “{selected["name"]}”?'
            effect = ('Save the current disk and settings in a new restore point first, then replace them with the selected copy. '
                      'The name and network setting stay the same. The machine stays shut down.')
            argv.append('--yes')
        case _:
            title = f'{LABELS[action]} “{label}”?'
            network = ('The guest can reach this computer and the network.' if row['network'] == 'nat'
                       else 'The guest is offline.')
            effect = {
                'start': f'The guest will use {memory(row)} of memory. {network}',
                'pause': 'The guest stops working until resumed. Its memory stays in use.',
                'resume': f'The guest will continue working. {network}',
                'shutdown': 'Ask the guest to shut down. Save your work there first.',
            }[action]
    return Operation(tuple(argv), title, effect, ident, row['revision'], point or '')


def _source(raw, check_source, base=None):
    error = 'Choose a regular local ISO, IMG, RAW or QCOW2 image file.'
    try:
        path = Path(raw).expanduser()
        path = (base / path if base is not None else path).absolute()
    except (OSError, RuntimeError, ValueError):
        raise ValueError(error) from None
    if not str(path).isprintable() or path.suffix.lower() not in ('.iso', '.img', '.raw', '.qcow2'):
        raise ValueError(error)
    if check_source:
        check_source(path)
    try:
        if path != path.resolve(strict=True):
            raise ValueError(error)
        info = path.lstat()
    except (OSError, RuntimeError, ValueError):
        raise ValueError(error) from None
    if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= 2048 * 1024**3:
        raise ValueError(error)
    return path, f'{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}'


def image_operation(path, name, check_source=None, *, base=None):
    if not valid_name(name):
        raise ValueError('Enter a name with 1 to 80 printable characters on one line.')
    source, stamp = _source(path, check_source, base)
    argv = ('create', str(source), f'--name={name}', '--if-source', stamp)
    return Operation(argv, f'Create “{name}”?',
                     f'Copy the image at {source} to the Virtual Machines library. The new machine will be shut down and offline.',
                     image=source, stamp=stamp)


def prepare(tool, args, check_source=None, *, home=None):
    spec = next((entry['inputSchema'] for entry in VM_MCP_TOOLS if entry['name'] == tool and tool in MUTATIONS), None)
    if spec is None or not set(spec['required']) <= args.keys() <= spec['properties'].keys():
        raise ValueError('Unexpected arguments for Virtual Machines.')
    if not installed():
        raise ValueError(MISSING)
    action = args.get('action') if tool == 'vm_control' else _ACTIONS_BY_TOOL[tool]
    if tool == 'vm_create_from_image':
        if not isinstance(args['path'], str):
            raise ValueError('Supply a local image path.')
        return image_operation(args['path'], args['name'], check_source, base=home)
    if ((tool == 'vm_control' and action not in spec['properties']['action']['enum'])
            or not _identifier(args['revision']) or ('point' in args and not _identifier(args['point']))):
        raise ValueError('Supply an available action, current revision and exact restore point ID when needed.')
    row = show(args['id'])
    if row.get('revision') != args['revision']:
        raise ValueError(CHANGED)
    return change(action, row, name=args.get('name'), point=args.get('point'))


def dispatch(name, args):
    if name == 'vm_list' and not args:
        return {'machines': machines()}
    if name == 'vm_show' and set(args) == {'id'}:
        return show(args['id'])
    raise ValueError('Unexpected arguments for Virtual Machines.')
