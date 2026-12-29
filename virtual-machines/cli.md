# Virtual Machines command API

Install `lumenstep-virtual-machines` to get `lumen-vm`. Run it as the account that owns the machines. The app, the [Lumen console](../docs/console.md#virtual-machines) and [Desktop MCP](../docs/hig/assistant.md#desktop-mcp-lumen-mcp-consequence-tiers) use this same local command interface. No daemon or network listener needs to be configured.

## Try a disc

```sh
lumen-vm --json inspect "$HOME/Downloads/installer.iso"
lumen-vm create "$HOME/Downloads/installer.iso" --name "My test computer"
lumen-vm list
```

Creation makes a private copy and leaves the machine off. Copy the first column of `list` into `id`, then start the machine and open its screen.

```sh
lumen-vm start "$id"
lumen-virtual-machines --show "$id"
```

Shut the guest down before logging out. Closing its screen leaves it running. The guest can ask you to save work or ignore a shutdown request. Check `show` for its current state. After reviewing the stopped machine, copy its Revision into `revision`.

```sh
lumen-vm shutdown "$id"
lumen-vm show "$id"
# Once installation has finished and show reports stopped
lumen-vm finish-install "$id" --yes --if-revision "$revision"
```

## Clone the installed system

Review [which files carry over and how the guest account works](README.md#clone-this-computer) before confirming. Run as the signed-in user. The fixed system helper requests administrator authorization through polkit, or uses sudo when the account needs no password for it. No source path is accepted.

```sh
lumen-vm --json clone --name "Upgrade trial" --yes
lumen-vm --json clone --name "My projects" --personal --yes
lumen-vm --json clone --name "One session" --personal --temporary --yes
```

Use `--personal` only after reviewing what the [personal copy](README.md#what-comes-with-you) may expose. It includes the requester’s files and app settings, potentially including saved sign-ins. The helper identifies the caller through pkexec or sudo. Neither a user name nor a home path is accepted. Omit the flag for a fresh guest account.

Each returns a shut-down offline sandbox with `clone: true` and a new ID. Use `start ID` to boot it. `--progress` reports virtual disk offsets on stderr during transfer. The `personal` field records the choice at creation. Clones persist across shutdowns by default. A temporary clone reports `temporary: true`, disables guest commands and storage changes, and permanently discards the disk when the worker exits. A failed start also discards it. If the caller never starts it, library access after one hour reclaims it. Refreshing the library recovers interrupted cleanup.

## Download an installer

`lumen-vm --json catalog` lists verified `amd64` and `arm64` installers without accessing the network, with this computer’s architecture first. Pass `--arch amd64` or `--arch arm64` to filter to one architecture. Each entry includes an `id`, versioned name, `arch`, HTTPS URL, expected byte `size`, `sha256` or `sha512`, and suggested hardware. Use the reviewed ID and checksum to create an offline machine. For example, you can download LumenStep on `amd64` or Debian on `arm64`.

```sh
lumen-vm --json catalog
# Set digest to the reviewed sha256 value for lumenstep-amd64
lumen-vm --json download lumenstep-amd64 --if-digest "$digest" --progress
```

This computer downloads from the built-in catalog only. The engine verifies the byte count and checksum before adding the machine. As with `create`, it leaves the guest shut down. You can use the same hardware, name and network overrides as for a local ISO.

## Script a change

Use `--json` **before** the command. Standard output is a single JSON value. Exit status zero means the command succeeded. A rejected command returns a nonzero status with an `error` string. Pass arguments separately and use the full ID, even if a name looks unique.

```python
import json
import subprocess

def vm(*args):
    result = subprocess.run(["lumen-vm", "--json", *args], capture_output=True, text=True)
    data = json.loads(result.stdout)
    if result.returncode:
        raise RuntimeError(data["error"])
    return data

for machine in vm("list"):
    print(machine["name"], machine["state"], machine["id"])

def start_reviewed(machine):
    return vm("start", machine["id"], "--if-revision", machine["revision"])
```

Read-only commands include `defaults`, `catalog`, `inspect PATH`, `list`, `list --trash`, `show ID` and `library`. Each list is an array. `library` returns an object with `machines`, `trash`, `catalog` and `defaults`. Use one snapshot for selection and review.

* Each machine has a stable 32-digit hexadecimal `id`, a `name`, a `state` of `stopped`, `running`, `paused`, `busy` or `unavailable`, and an opaque `revision`. A guest that has gone to sleep is `running`. `busy` means that a restore point or a copy is being made from the machine. An `unavailable` row with a revision is a machine that runs and doesn’t answer: `force-off` works on it. Without a revision its files can’t be read, so treat it as read-only. Settings for an unreadable row may be placeholders.
* `arch` is `amd64` or `arm64`. `memory` is MiB, `cpus` is the number of virtual CPUs, and `disk` is virtual capacity rounded up to GiB. `disk_bytes` reports exact capacity. `firmware` and `network` use the option values below.
* `disk_allocated_bytes` measures the working disk on this computer. `storage_bytes` totals allocated file blocks for the whole machine, including `points_bytes` for saved disks and firmware. Filesystem compression, sharing and metadata can change the space reclaimed. `free_bytes` is available space on the library drive. `low_space` warns below 2 GiB. Free-space samples do not invalidate a revision.
* `points` is a newest-first array. Each point has a stable `id`, a `name`, a `created` time in Unix seconds, an `automatic` flag and `storage_bytes`. Use IDs even when names repeat.
* `os` is the identified system family when known. `installer_attached` indicates whether the private installer is in the drive. `boot_tips` lists startup advice based on the current machine state.
* `iso` is the original disc name. `media` is the currently attached disc name. An empty string means none. `trashed` is the deletion time in Unix seconds or zero in the library.
* Read `sandbox`, `guest_commands`, `clipboard`, `files`, `sound` and `auto_resize` as booleans. Missing fields on older installations do not grant access.
* A live row also reports an opaque `boot_id` for the current launch, `acceleration` (`kvm` or `tcg`) and a private `vnc` Unix socket. Treat this path as sensitive. Access lets a local client see and control the guest. The app's MCP tools omit it.
* Machine changes return the updated row. Exchange and guest execution have separate results below. Permanent deletion returns `{"id": "...", "deleted": true}`. A successful `shutdown` confirms delivery of a power request. Poll `show` to learn whether the guest stopped.

Every action on an existing machine accepts `--if-revision REV`. Supply it from the reviewed row. The engine holds a per-machine lock through validation and dispatch. A new launch changes the revision even when the same machine returns to the same power state. If an action fails or times out, read the machine again and review the new state before retrying.

## Create and configure

`inspect PATH [--arch amd64|arm64]` returns the suggested settings, `name`, `os`, image `kind`, `arch`, `supported_arches`, `image_arch`, `evidence`, `warning`, `compatible` and `source_id`. Pass the last value to `create PATH --if-source STAMP` after review. Recognition is a bounded, read-only check. An unknown image defaults to this computer’s architecture and may still work. Confirmed `amd64` and `arm64` images select their matching architecture (using software emulation for the other architecture); unsupported bootloaders or conflicting `--arch` requests block creation.

`create PATH` accepts a local regular file ending in `.iso`, `.img`, `.raw` or `.qcow2`. It defaults to the detected architecture or this computer’s architecture, and accepts `--arch amd64|arm64`. Use an unencrypted, standalone QCOW2 image without a backing file or external data. Symlinks and physical devices are rejected. Only the selected file is copied.

| Option | Effect |
| --- | --- |
| `--name NAME` | 1–80 printable characters. Defaults to a recognized system name or the filename without its extension |
| `--arch amd64\|arm64` | Create/download only. Defaults to the detected architecture or this computer’s architecture |
| `--memory MiB` | 256–65536. Start checks available memory |
| `--cpus N` | 1–32 |
| `--disk GiB` | 1–2048. Creates a sparse blank disk for an ISO. Imported disks keep their original capacity |
| `--network off\|nat` | Offline by default. NAT allows the guest to reach this computer and its network |
| `--firmware uefi\|bios` | UEFI by default. BIOS for older systems on `amd64` (`arm64` uses UEFI) |

Use `--sound on|off` and `--auto-resize on|off` to set screen defaults. Both default to on. `--clipboard on|off` and `--files on|off` enable individual transfers and default to off. Copies start with both permissions off.

Use `configure ID` on a stopped machine with the same settings except `--disk` and `--arch`. A sparse disk grows as the guest writes to it. Leave enough free space on the host for those writes.

For file reviews, pass `--if-source DEV:INO:SIZE:MTIME_NS:CTIME_NS` with decimal values from `lstat`. The engine checks the opened file descriptor and checks again for changes during the copy. Add `--progress` to receive newline-delimited JSON objects with `done` and `total` byte counts on stderr. SIGTERM cancels an import until its private directory is published. Check the result for completion.

## Restore points and independent copies

Use the full machine ID and the reviewed revision. The machine must be shut down for changes. Each change returns a machine row. A duplicate returns the new machine. Read the source again before making another change.

| Command | Effect |
| --- | --- |
| `points ID` | List restore point IDs, names, creation dates and allocated space, newest first |
| `save-point ID --name NAME --if-revision REV` | Save disk, UEFI state, disc attachment, CPU count, memory and firmware selection |
| `duplicate ID --name NAME [--point POINT_ID] --if-revision REV` | Copy the current state or a restore point to a new, independent, shut-down, offline machine without history |
| `restore-point ID --point POINT_ID --yes --if-revision REV` | Retain the current state as an automatic point, then restore without changing the machine’s name or network setting |
| `delete-point ID --point POINT_ID --yes --if-revision REV` | Permanently remove the reviewed point only. Needs no free space, so it works on a full disk |

`--yes` and `--if-revision` are required for restore and permanent deletion. `save-point`, `duplicate` and `restore-point` accept `--progress` and SIGTERM cancellation like `create`. A success reported after a late cancellation means publication already started. Keep up to 64 points per machine, including automatic points. No point is evicted automatically.

Each copy preserves sparse regions. The working disk and each saved disk are independent. The installer copy stays with its machine and is copied into a duplicate. A restore switches the disk and firmware together by publishing a new configuration. The previous disk becomes **Before restore**. QEMU receives only the working disk, its firmware and any attached installer.

The desktop MCP tools `vm_catalog`, `vm_download_os`, `vm_finish_install`, `vm_save_point`, `vm_duplicate`, `vm_restore_point` and `vm_create_from_image` use the same commands. Use `vm_show` for IDs and revisions. The agent interface cannot permanently delete points or enable guest access.

## Disposable environments

Use a shut-down source. A sandbox includes the source disk’s contents and accounts, without history or inherited access. It stays offline, cannot enable clipboard or file sharing and remains in the library until kept or discarded. Use a clean base with a running `qemu-guest-agent` service for commands. Execution is optional.

```sh
lumen-vm --json sandbox "$id" --name "Build trial" --if-revision "$revision"
# Use the new ID and each returned revision for the next step.
lumen-vm --json configure "$copy" --guest-commands on --if-revision "$copy_revision"
lumen-vm --json start "$copy" --if-revision "$configured_revision"
# Wait for the guest to finish starting. Inspect the target before confirming.
lumen-vm --json exec "$copy" --if-revision "$running_revision" --yes -- /usr/bin/uname -a
```

Add `--point POINT` to `sandbox` to branch from a specific restore point. Add `--progress` for JSON progress on stderr. Only a stopped sandbox accepts `configure --guest-commands on|off`. Enabling commands lets processes on this account run programs with guest agent privileges, often root. Arguments after `--` go directly to the absolute guest program path. Never put secrets on a command line.

`exec` always returns JSON with `id`, `exit_code`, `stdout`, `stderr` and `truncated`. A negative code denotes a signal. The CLI limits each stream to 64 KiB and decodes as UTF-8 with replacement. Check the guest exit code separately from the CLI status. If the connection is lost or the 15-second result wait expires, the command may still be running. Inspect before retrying.

After shutdown, `keep ID --if-revision REV --yes` converts the copy into a regular offline machine and revokes guest commands. `trash ID --if-revision REV` discards it to system Trash. [Lumen and Desktop MCP](../docs/console.md#virtual-machines) support creating, keeping and discarding sandboxes. The `vm_exec` tool requires an inline review in a Safe Mode Assistant thread, limits the displayed argument vector to 160 JSON characters and returns up to 8,192 cleaned characters per stream. Treat all guest output as untrusted.

## Explicit transfers

A running, unpaused regular machine needs the relevant permission and a desktop session with `spice-vdagent`. Every transfer requires `--if-revision REV --yes`. A transfer connects to the reviewed launch and releases the library lock before waiting. These commands are separate from the MCP tools.

* `send-text ID` accepts up to 64 KiB of UTF-8 plain text on stdin. Paste inside the guest within 30 seconds.
* `receive-text ID` waits up to 30 seconds for a fresh Copy in the guest. Use `--json` to get `id` and `text`, or redirect stdout to a file. The CLI leaves both host clipboard and terminal untouched.
* `send-file ID --path PATH --if-source STAMP [--progress]` copies one regular file up to 512 MiB into the guest. Obtain the stamp with `s = os.lstat(path)` and `f"{s.st_dev}:{s.st_ino}:{s.st_size}:{s.st_mtime_ns}:{s.st_ctime_ns}"`. Progress reports go to stderr. The guest chooses where to save. If acknowledgement is lost, check the guest before resending.

Successful sends return the machine `id` in JSON mode. No connection is kept open for future transfers.

## Power and recovery

| Command | Effect |
| --- | --- |
| `start ID` | Start a stopped machine. Uses KVM when available, otherwise software emulation |
| `pause ID` / `resume ID` | Pause execution while retaining memory, or continue |
| `shutdown ID` | Press the guest's virtual power button. Never escalates automatically |
| `force-off ID --yes` | Immediately turn off the guest. Unsaved work may be lost |
| `finish-install ID --yes --if-revision REV` | Eject the installer and start a stopped guest from its virtual disk. Use `--if-revision REV` from the reviewed row |
| `eject ID` / `insert ID` | Remove the installer disc or, while stopped, reattach the same private copy |
| `trash ID` / `restore ID` | Move a stopped machine to Trash or return it to the library. When the computer is too full to move it, the error has `"full": true` and the machine stays |
| `purge ID --yes --if-revision REV` | Permanently delete the reviewed machine in Trash, including its private disk and restore points. A stopped machine that Trash has no room for can be deleted from the library |

The library lives under `$XDG_DATA_HOME/lumenstep/virtual-machines` (normally `~/.local/share/lumenstep/virtual-machines`). Each stopped machine moves as a single folder to the freedesktop home Trash under `$XDG_DATA_HOME/Trash`. Its `.trashinfo` points back to the original library ID. Restoring in Files needs no running VM service. `list --trash` reads this same Trash. Names can repeat, so use the ID and a fresh revision for actions. If the library and Trash are on different drives or Trash is unavailable, the move fails and the machine stays in the library.

Trash retains its disk space until permanent deletion in either app, including **Empty Trash** in Files. Keep backups of important work. Guest disks and firmware settings survive a restart. Live memory does not.

QEMU runs inside Bubblewrap with a private control directory, system software mounted read-only, the managed disk and firmware, and an optional read-only disc. It receives no home folder, clipboard, session bus or physical storage. Starting requires user namespaces. Losing contact with a running worker blocks changes to its disk. The app never kills a host PID on the basis of a stale record.

Run `python3 -B virtual-machines/test_engine.py -v` from the checkout on a machine with the package dependencies. The tests use disposable guests and private temporary profiles. They inspect both offline and NAT configurations without contacting an external service. On amd64 the BIOS fixture boots a one-sector keyboard test without downloading an operating system.
