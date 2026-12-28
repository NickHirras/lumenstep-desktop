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
from urllib.parse import urlsplit

from terminal_mcp import redact_terminal_scrollback


CLI = '/usr/bin/lumen-vm'
GUI = '/usr/bin/lumen-virtual-machines'
MISSING = 'Install lumenstep-virtual-machines to use Virtual Machines.'
CHANGED = 'This virtual machine changed. Check its status before trying again.'
SOURCE_CHANGED = 'This image changed. Choose it again.'
CATALOG_CHANGED = 'This installer listing changed. Open the catalog and choose it again.'
UPDATE = 'Update lumenstep-virtual-machines to use the installer catalog.'
_POWER = {'stopped': ('start',), 'running': ('pause', 'shutdown'), 'paused': ('resume',), 'busy': (),
          'unavailable': ()}
LABELS = {'start': 'Start', 'pause': 'Pause', 'resume': 'Resume', 'shutdown': 'Shut Down',
          'save-point': 'Save Restore Point', 'duplicate': 'Duplicate', 'restore-point': 'Restore',
          'sandbox': 'Create Sandbox', 'keep': 'Keep Sandbox', 'trash': 'Discard Sandbox',
          'exec': 'Run Guest Command', 'create': 'Create', 'download': 'Download', 'finish-install': 'Installation Finished'}
_POINT_ACTIONS = ('save-point', 'duplicate', 'restore-point', 'sandbox')
FEATURES = {'sandbox': 'Sandbox', 'guest_commands': 'Guest commands', 'clipboard': 'Clipboard sharing',
            'files': 'File sharing', 'sound': 'Sound', 'auto_resize': 'Automatic screen resizing'}
SANDBOX_ACTIONS = ('sandbox', 'keep', 'trash')
_ACTIONS_BY_TOOL = {'vm_save_point': 'save-point', 'vm_duplicate': 'duplicate',
                    'vm_restore_point': 'restore-point', 'vm_create_from_image': 'create',
                    'vm_download_os': 'download', 'vm_finish_install': 'finish-install',
                    'vm_sandbox': 'sandbox', 'vm_keep': 'keep', 'vm_discard_sandbox': 'trash',
                    'vm_exec': 'exec'}
MUTATIONS = frozenset(('vm_control', *_ACTIONS_BY_TOOL))
COPY_TOOLS = frozenset(name for name, action in _ACTIONS_BY_TOOL.items() if action in (*_POINT_ACTIONS, 'create', 'download'))
_ID = {'type': 'string', 'pattern': '^[0-9a-f]{32}$', 'description': 'Exact ID from vm_list.'}
_REV = {**_ID, 'description': 'Current revision from vm_list or vm_show. Refresh after each change.'}
_POINT = {**_ID, 'description': 'Exact restore point ID from the machine’s points in vm_show.'}
_NAME = {'type': 'string', 'minLength': 1, 'maxLength': 80, 'description': 'A nonblank name on one line.'}
_SLUG = '^[a-z0-9]+(?:-[a-z0-9]+)*$'
_CATALOG_ID = {'type': 'string', 'pattern': _SLUG, 'description': 'Exact installer ID from vm_catalog.'}
_DIGEST = {'type': 'string', 'pattern': '^(?:[0-9a-f]{64}|[0-9a-f]{128})$',
           'description': 'Exact sha256 or sha512 from the selected entry in vm_catalog.'}
_DETAILS = 'Could not read the virtual machine details. Check the Virtual Machines app.'
_CATALOG_ERROR = 'Could not read the installer catalog. Check the Virtual Machines app.'
_INSPECT_ERROR = 'Could not inspect this image. Check it in Virtual Machines and choose it again.'
_UNSUPPORTED = object()


def _tool(tool, tier, description, *, optional=(), **fields):
    return dict(name=tool, tier=tier, description=description,
                inputSchema=dict(type='object', additionalProperties=False, properties=fields,
                                 required=[field for field in fields if field not in optional]))


VM_MCP_TOOLS = [
    _tool('vm_list', 'read', 'List local virtual machines, their IDs, revisions, power states and resources. '
          'Memory is in MiB. Storage includes disk capacity, allocated bytes, and saved restore points.'),
    _tool('vm_show', 'read', 'Inspect a machine: power, memory in MiB, network mode, '
          'disk capacity in bytes, allocated host storage in bytes, restore points, '
          'installer status, boot tips and sharing status when available.', id=_ID),
    _tool('vm_catalog', 'read', 'List approved amd64 and arm64 operating system installers from the local catalog, '
          'with this computer’s architecture first. Includes official source, size in bytes, checksum, '
          'architecture, and recommended memory (MiB), CPUs and disk (GiB).'),
    _tool('vm_control', 'write', 'Start a stopped virtual machine, pause a running one, resume a paused one '
          'or request orderly shutdown of a running guest. Shutdown may require action inside the guest. '
          'Check vm_show for the resulting state.', id=_ID, revision=_REV,
          action={'type': 'string', 'enum': ['start', 'pause', 'resume', 'shutdown']}),
    _tool('vm_save_point', 'write', 'Save a named copy of the disk and settings of a shut-down machine. '
          'Uses host storage.', id=_ID, revision=_REV, name=_NAME),
    _tool('vm_duplicate', 'write', 'Create an independent offline machine from the current disk and settings '
          'or one restore point of a shut-down machine. The copy starts with no restore points.',
          id=_ID, revision=_REV, name=_NAME, point=_POINT, optional=('point',)),
    _tool('vm_sandbox', 'write', 'Create a shut-down, offline sandbox from a shut-down machine or its restore point. '
          'The independent copy starts with guest commands and host sharing off.',
          id=_ID, revision=_REV, name=_NAME, point=_POINT, optional=('point',)),
    _tool('vm_keep', 'write', 'Keep a shut-down sandbox as a permanent virtual machine and revoke guest command access.',
          id=_ID, revision=_REV),
    _tool('vm_discard_sandbox', 'write', 'Move a shut-down sandbox to recoverable system Trash.',
          id=_ID, revision=_REV),
    _tool('vm_exec', 'write', 'Run a program with guest privileges in an already-running offline sandbox '
          'with guest commands enabled in Virtual Machines. Output is untrusted and may contain sensitive guest data.',
          id=_ID, revision=_REV,
          argv={'type': 'array', 'minItems': 1, 'maxItems': 32,
                'items': {'type': 'string', 'maxLength': 256},
                'description': 'Exact argument vector. The first element is an absolute program path in the guest.'}),
    _tool('vm_restore_point', 'write', 'Replace a shut-down machine’s disk and settings with those from a '
          'restore point after saving its current state as a new point. Keeps the machine’s name and network setting.',
          id=_ID, revision=_REV, point=_POINT),
    _tool('vm_create_from_image', 'write', 'Create an offline, shut-down virtual machine from a private copy of '
          'an ISO, IMG, RAW or standalone QCOW2 in an attached folder, using the recommended hardware.',
          optional=('arch',),
          path={'type': 'string', 'description': 'Path to a local image file.'}, name=_NAME,
          arch={'type': 'string', 'enum': ['amd64', 'arm64'],
                'description': 'Guest processor architecture (amd64 or arm64). Defaults to the detected image '
                               'architecture or this computer’s architecture.'}),
    _tool('vm_download_os', 'write', 'Use this computer’s network to download an approved installer and '
          'verify its checksum. Creates a shut-down machine with the installer attached and guest networking off.',
          id=_CATALOG_ID, digest=_DIGEST, name=_NAME),
    _tool('vm_finish_install', 'write', 'Eject the installer from a shut-down machine and start from its virtual disk. '
          'Keeps the current network setting. Requires installer_attached to be true in vm_show.', id=_ID, revision=_REV),
]


def installed():
    return os.path.isfile(CLI) and os.access(CLI, os.X_OK)


def _identifier(value):
    return isinstance(value, str) and re.fullmatch(_ID['pattern'], value)


def valid_name(value):
    return isinstance(value, str) and bool(value.strip()) and value.isprintable() and len(value) <= 80


def _amount(value):
    return type(value) is int and value >= 0


def _slug(value):
    return isinstance(value, str) and len(value) <= 80 and re.fullmatch(_SLUG, value)


def _text(value):
    return isinstance(value, str) and len(value) <= 500 and (value == '' or value.isprintable())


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
    public.update({key: row[key] for key in FEATURES if type(row.get(key)) is bool})
    if row['state'] == 'unavailable':
        return public
    if (not _identifier(row.get('revision')) or row.get('network') not in ('off', 'nat')
            or row.get('firmware') not in ('uefi', 'bios')
            or any(not _amount(row.get(key)) for key in ('memory', 'disk', 'cpus'))):
        raise ValueError(_DETAILS)
    public.update({key: row[key] for key in ('revision', 'memory', 'disk', 'cpus', 'firmware', 'network')})
    if row.get('arch') in ('amd64', 'arm64'):
        public['arch'] = row['arch']
    for key in ('disk_bytes', 'storage_bytes', 'disk_allocated_bytes', 'points_bytes', 'free_bytes'):
        if _amount(row.get(key)):
            public[key] = row[key]
    if type(row.get('low_space')) is bool:
        public['low_space'] = row['low_space']
    if row.get('acceleration') in ('kvm', 'tcg'):
        public['acceleration'] = row['acceleration']
    if isinstance(row.get('points'), list):
        public['points'] = [_point(point) for point in row['points']]
    if _slug(row.get('os')):
        public['os'] = row['os']
    if type(row.get('installer_attached')) is bool:
        public['installer_attached'] = row['installer_attached']
    if isinstance(row.get('boot_tips'), list) and all(_text(tip) for tip in row['boot_tips']):
        public['boot_tips'] = row['boot_tips']
    return public


def _run(*argv):
    if not installed():
        raise ValueError(MISSING)
    # Large transfers run in their own worker. The VM service owns cleanup and publication.
    command = argv[0]
    timeout = 30 if command == 'exec' else 15
    if command in (*_POINT_ACTIONS, 'create', 'download'):
        timeout = None
    try:
        p = subprocess.run([CLI, '--json', *argv], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, timeout=timeout)
        if not p.returncode:
            return json.loads(p.stdout)
        if command in ('inspect', 'catalog', *SANDBOX_ACTIONS, 'exec'):
            result = json.loads(p.stdout)
            error = result.get('error') if isinstance(result, dict) else None
            if isinstance(error, str) and error.startswith(f"argument command: invalid choice: '{command}' "):
                # Older releases use argparse and report an unknown subcommand as JSON.
                return _UNSUPPORTED
    except (subprocess.TimeoutExpired, OSError, ValueError, RecursionError):
        pass
    if command == 'exec':
        raise ValueError('Could not confirm the guest command result. Check Virtual Machines before retrying.')
    if command in LABELS:
        raise ValueError('Could not confirm the change. Check the library in Virtual Machines before trying again.')
    if command == 'inspect':
        raise ValueError(_INSPECT_ERROR)
    if command == 'catalog':
        raise ValueError(_CATALOG_ERROR)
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


def catalog():
    rows = _run('catalog')
    if rows is _UNSUPPORTED:
        raise ValueError(UPDATE)
    if not isinstance(rows, list):
        raise ValueError(_CATALOG_ERROR)
    result = []
    seen = set()
    for row in rows:
        if (not isinstance(row, dict) or not _slug(row.get('id')) or row['id'] in seen
                or not _slug(row.get('os')) or not valid_name(row.get('name')) or not _text(row.get('description'))
                or row.get('arch') not in ('amd64', 'arm64')
                or any(not _amount(row.get(key)) or not row[key] for key in ('size', 'memory', 'disk', 'cpus'))
                or not _text(row.get('url')) or any(char.isspace() for char in row['url'])):
            raise ValueError(_CATALOG_ERROR)
        try:
            uri = urlsplit(row['url'])
        except ValueError:
            raise ValueError(_CATALOG_ERROR) from None
        if uri.scheme != 'https' or not uri.hostname or uri.username is not None or uri.fragment:
            raise ValueError(_CATALOG_ERROR)
        checksums = row.keys() & {'sha256', 'sha512'}
        if len(checksums) != 1:
            raise ValueError(_CATALOG_ERROR)
        checksum, = checksums
        digest = row[checksum]
        length = 128 if checksum == 'sha512' else 64
        if not isinstance(digest, str) or not re.fullmatch(f'[0-9a-f]{{{length}}}', digest):
            raise ValueError(_CATALOG_ERROR)
        entry = {key: row[key] for key in ('id', 'os', 'name', 'description', 'arch', 'size',
                                           'url', 'memory', 'cpus', 'disk', checksum)}
        if row.get('firmware') in ('uefi', 'bios'):
            entry['firmware'] = row['firmware']
        result.append(entry)
        seen.add(row['id'])
    return result


def memory(row):
    mib = row['memory']
    return f'{mib} MiB' if mib % 1024 else f'{mib // 1024} GiB'


def size(amount):
    for unit, factor in (('TiB', 1024**4), ('GiB', 1024**3), ('MiB', 1024**2), ('KiB', 1024)):
        if amount >= factor:
            return f'{amount/factor:.1f}'.removesuffix('.0') + f' {unit}'
    return f'{amount} B'


def hardware(row):
    processors = '1 CPU' if row['cpus'] == 1 else f"{row['cpus']} CPUs"
    capacity = size(row['disk_bytes']) if 'disk_bytes' in row else f"{row['disk']} GiB"
    label = f"{memory(row)} memory · {processors} · {capacity} disk"
    return label + f" · {row['firmware'].upper()}" if 'firmware' in row else label


def actions(row):
    power = _POWER[row['state']]
    if row['state'] == 'stopped' and row.get('installer_attached'):
        power += ('finish-install',)
    if row['state'] == 'stopped':
        if 'points' in row:
            power += ('save-point', 'duplicate')
        if 'sandbox' in row:
            power += ('sandbox',)
        if row.get('sandbox') is True:
            power += ('keep', 'trash')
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
    inspection: dict | None = None
    installer: dict | None = None

    @property
    def action(self):
        return self.argv[0]

    def review_lines(self):
        return tuple(text for text in (self.title, *self.effect.splitlines(), f'ID {self.ident}' if self.ident else '',
                                       f'Restore point ID {self.point}' if self.point else '') if text)

    def permission(self, tool):
        # Allow in Thread follows the exact arguments and the installer details shown in review.
        scope = (self.argv, self.inspection, self.installer) if self.inspection or self.installer else self.argv
        key = hashlib.sha256(json.dumps(scope, ensure_ascii=False, sort_keys=True).encode()).hexdigest()
        return dict(title=self.title, detail='\n'.join(self.review_lines()[1:]), tool_name=f'{tool} {key}')

    def _check_image(self, check_source):
        try:
            source = _source(self.image, check_source)
        except ValueError:
            raise ValueError(SOURCE_CHANGED) from None
        if source != (self.image, self.stamp):
            raise ValueError(SOURCE_CHANGED)

    def apply(self, check_source=None, *, check_access=None):
        if self.image is not None:
            self._check_image(check_source)
            requested_arch = next((arg.removeprefix('--arch=') for arg in self.argv if arg.startswith('--arch=')), None)
            if inspect_image(self.image, self.stamp, arch=requested_arch) != self.inspection:
                raise ValueError(SOURCE_CHANGED)
            self._check_image(check_source)
        if self.installer is not None and self.installer != _catalog_entry(self.installer['id']):
            raise ValueError(CATALOG_CHANGED)
        if check_access:
            check_access()
        # The CLI enforces the revision, source stamp or catalog digest at the point of mutation.
        raw = _run(*self.argv)
        if raw is _UNSUPPORTED:
            raise ValueError('Update lumenstep-virtual-machines to use sandbox actions.')
        if self.action == 'exec':
            if check_access:
                check_access()
            return _exec_result(raw, self.ident)
        if self.action == 'trash':
            if (not isinstance(raw, dict) or raw.get('id') != self.ident or not _amount(raw.get('trashed'))
                    or not raw['trashed']):
                raise ValueError(_DETAILS)
            return {'id': self.ident, 'trashed': True}
        result = _public(raw)
        if self.action in ('create', 'duplicate', 'download', 'sandbox'):
            if result['id'] == self.ident or result['state'] != 'stopped' or result['network'] != 'off':
                raise ValueError(_DETAILS)
            if self.action == 'download' and (not result.get('installer_attached') or result.get('os') != self.installer['os']):
                raise ValueError(_DETAILS)
            if self.action == 'sandbox' and (result.get('sandbox') is not True or any(
                    result.get(key) is not False for key in ('guest_commands', 'clipboard', 'files'))):
                raise ValueError(_DETAILS)
        elif result['id'] != self.ident:
            raise ValueError(CHANGED)
        elif self.action == 'keep' and (result['state'] != 'stopped' or result.get('sandbox') is not False
                                        or result.get('guest_commands') is not False):
            raise ValueError(_DETAILS)
        elif self.action == 'finish-install' and (result['state'] != 'running' or result.get('installer_attached') is not False):
            raise ValueError(_DETAILS)
        return result


def change(action, row, *, name=None, point=None):
    if action not in actions(row) and not (action == 'restore-point' and row['state'] == 'stopped' and row.get('points')):
        if action == 'finish-install':
            if row['state'] == 'stopped' and 'installer_attached' not in row:
                raise ValueError('Update lumenstep-virtual-machines to finish an installation from Lumen.')
            raise ValueError('Installation Finished requires a shut-down machine with the installer attached.')
        if action in SANDBOX_ACTIONS and 'sandbox' not in row:
            raise ValueError('Update lumenstep-virtual-machines to use sandbox actions.')
        if action in ('keep', 'trash'):
            raise ValueError('Choose a shut-down sandbox.')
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
    if action in ('save-point', 'duplicate', 'sandbox'):
        if not valid_name(name):
            raise ValueError('Enter a name with 1 to 80 printable characters on one line.')
        argv.append(f'--name={name}')
    match action:
        case 'finish-install':
            title = f'Finish installing “{label}”?'
            network = ('The guest can reach this computer and the network.' if row['network'] == 'nat'
                       else 'The guest will be offline.')
            effect = f'Eject the installer and start the machine from its virtual disk. {network}'
            argv.append('--yes')
        case 'save-point':
            title = f'Save restore point “{name}” for “{label}”?'
            effect = 'Save a copy of the current virtual disk and settings. This uses space on this computer.'
        case 'sandbox':
            title = f'Create sandbox “{name}” from “{label}”?'
            source = f'restore point “{selected["name"]}”' if selected else 'the current disk and settings'
            effect = (f'Copy {source} into an independent, shut-down sandbox. '
                      'Networking, clipboard sharing, file sharing and guest commands start off.')
        case 'keep':
            title = f'Keep sandbox “{label}”?'
            effect = 'Keep it as a permanent virtual machine and revoke guest command access.'
            argv.append('--yes')
        case 'trash':
            title = f'Discard sandbox “{label}”?'
            effect = 'Move the shut-down sandbox to system Trash. You can recover it from Files.'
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


def guest_command(row, argv):
    if (row['state'] != 'running' or row.get('network') != 'off' or row.get('sandbox') is not True
            or row.get('guest_commands') is not True or any(row.get(key) is not False for key in ('clipboard', 'files'))):
        raise ValueError('Choose a running offline sandbox with guest commands enabled and host sharing off.')
    if (not isinstance(argv, list) or not 1 <= len(argv) <= 32
            or any(not isinstance(arg, str) or len(arg) > 256 or (arg and not arg.isprintable()) for arg in argv)
            or not argv[0].startswith('/') or not argv[0].rsplit('/', 1)[-1]):
        raise ValueError('Supply an absolute guest program path and up to 31 printable arguments.')
    exact = json.dumps(argv, ensure_ascii=True)
    if len(exact) > 160:
        raise ValueError('Shorten the argument list so it fits in the approval.')
    ident, revision = row['id'], row['revision']
    command = ('exec', ident, '--if-revision', revision, '--yes', '--', *argv)
    effect = f'{exact}\nRuns with guest administrator privileges. Output may reveal sensitive data to the assistant.'
    return Operation(command, f'Run a guest command in “{row["name"]}”?', effect, ident, revision)


def _exec_result(raw, ident):
    if (not isinstance(raw, dict) or raw.get('id') != ident or type(raw.get('exit_code')) is not int
            or type(raw.get('truncated')) is not bool
            or any(not isinstance(raw.get(key), str) for key in ('stdout', 'stderr'))):
        raise ValueError('Could not read the guest command result. Check Virtual Machines before retrying.')
    result = {key: raw[key] for key in ('id', 'exit_code', 'truncated')}
    for key in ('stdout', 'stderr'):
        cleaned = redact_terminal_scrollback(raw[key])
        result[key] = ''.join(char for char in cleaned if char.isprintable() or char in '\t\n')[:8192]
        result['truncated'] |= len(cleaned) > 8192
    return result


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


def inspect_image(source, stamp, arch=None):
    extra = ('--arch', arch) if arch else ()
    row = _run('inspect', str(source), *extra, '--if-source', stamp)
    if row is _UNSUPPORTED:
        return None
    if (not isinstance(row, dict) or not _slug(row.get('os')) or not valid_name(row.get('name'))
            or not _slug(row.get('image_arch'))
            or type(row.get('compatible')) is not bool or not _text(row.get('evidence'))
            or not _text(row.get('warning')) or row.get('firmware') not in ('uefi', 'bios')
            or any(not _amount(row.get(key)) or not row[key] for key in ('memory', 'disk', 'cpus'))):
        raise ValueError(_INSPECT_ERROR)
    if row.get('source_id', stamp) != stamp:
        raise ValueError(SOURCE_CHANGED)
    if not row['compatible']:
        raise ValueError(row['warning'] or 'This image is for a different processor architecture.')
    result = {key: row[key] for key in ('os', 'name', 'image_arch', 'evidence', 'warning', 'memory',
                                       'cpus', 'disk', 'firmware')}
    if row.get('arch') in ('amd64', 'arm64'):
        result['arch'] = row['arch']
    if _amount(row.get('disk_bytes')):
        result['disk_bytes'] = row['disk_bytes']
    return result


def image_operation(path, name, check_source=None, *, base=None, arch=None):
    if not valid_name(name):
        raise ValueError('Enter a name with 1 to 80 printable characters on one line.')
    if arch is not None and arch not in ('amd64', 'arm64'):
        raise ValueError('Choose amd64 or arm64 for the machine’s architecture.')
    source, stamp = _source(path, check_source, base)
    inspection = inspect_image(source, stamp, arch=arch)
    target_arch = (inspection or {}).get('arch') or arch
    effect = [f'Copy the image at {source} to the Virtual Machines library.',
              'The new machine will be shut down and offline.']
    if inspection is not None:
        identification = [inspection['name']]
        if inspection['image_arch'] != 'unknown':
            identification.append(inspection['image_arch'])
        if inspection['evidence']:
            identification.append(inspection['evidence'])
        effect.extend((' · '.join(identification), hardware(inspection)))
        if target_arch:
            effect.append(f'Architecture · {target_arch}')
        if inspection['warning']:
            effect.append(inspection['warning'])
    elif target_arch:
        effect.append(f'Architecture · {target_arch}')
    argv = ('create', str(source), f'--name={name}', *( (f'--arch={arch}',) if arch else () ), '--if-source', stamp)
    return Operation(argv, f'Create “{name}”?', '\n'.join(effect), image=source, stamp=stamp, inspection=inspection)


def _catalog_entry(ident):
    if not _slug(ident):
        raise ValueError('Choose an operating system by its exact catalog ID.')
    return next((row for row in catalog() if row['id'] == ident), None)


def download_review(ident, name):
    entry = _catalog_entry(ident)
    if entry is None:
        raise ValueError(CATALOG_CHANGED)
    return download_operation(entry, name)


def download_operation(entry, name, *, digest=None):
    if not valid_name(name):
        raise ValueError('Enter a name with 1 to 80 printable characters on one line.')
    checksum = 'sha256' if 'sha256' in entry else 'sha512'
    if digest is not None and digest != entry[checksum]:
        raise ValueError(CATALOG_CHANGED)
    effect = (f"Download {size(entry['size'])} over HTTPS from\n{entry['url']}\n"
              'Use this computer’s network and verify the checksum.\n'
              f"{entry['id']} · {entry['arch']} · {hardware(entry)}\n"
              f"{checksum.upper()} {entry[checksum]}\n"
              'The new machine will be shut down and offline.')
    argv = ('download', entry['id'], '--if-digest', entry[checksum], f'--name={name}')
    return Operation(argv, f'Download {entry["name"]} and create “{name}”?', effect, installer=entry)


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
        arch = args.get('arch')
        if arch is not None and arch not in ('amd64', 'arm64'):
            raise ValueError('Choose amd64 or arm64 for the machine’s architecture.')
        return image_operation(args['path'], args['name'], check_source, base=home, arch=arch)
    if tool == 'vm_download_os':
        if not isinstance(args['digest'], str) or not re.fullmatch(_DIGEST['pattern'], args['digest']):
            raise ValueError('Supply the exact checksum from the installer catalog.')
        entry = _catalog_entry(args['id'])
        if entry is None:
            raise ValueError(CATALOG_CHANGED)
        return download_operation(entry, args['name'], digest=args['digest'])
    if ((tool == 'vm_control' and action not in spec['properties']['action']['enum'])
            or not _identifier(args['revision']) or ('point' in args and not _identifier(args['point']))):
        raise ValueError('Supply an available action, current revision and exact restore point ID when needed.')
    row = show(args['id'])
    if row.get('revision') != args['revision']:
        raise ValueError(CHANGED)
    if action == 'exec':
        return guest_command(row, args['argv'])
    return change(action, row, name=args.get('name'), point=args.get('point'))


def dispatch(name, args):
    if name == 'vm_list' and not args:
        return {'machines': machines()}
    if name == 'vm_show' and set(args) == {'id'}:
        return show(args['id'])
    if name == 'vm_catalog' and not args:
        return {'installers': catalog()}
    raise ValueError('Unexpected arguments for Virtual Machines.')
