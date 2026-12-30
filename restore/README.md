# Restore LumenStep

LumenStep keeps saved copies of the system and can go back to one, from the desktop or from the startup menu when the desktop won't start. This is the `lumenstep-restore` package. The ISO installs it. [The installer's notes](../docs/installer.md) describe the drive layout it relies on.

A saved copy holds the system: apps, updates and settings shared by every account. Home folders are a separate part of the drive. They are never copied and never put back, so restoring does not touch anyone's files.

## What does the work

Nothing here arranges a drive itself. Three existing tools do the work, and this package asks them, checks their answers and words the result.

| Job | Tool | Notes |
| --- | --- | --- |
| Take and thin out copies | [snapper](http://snapper.io) from Debian | Before and after every APT run, hourly, and at each start. Debian's own timers and APT hook. |
| Put a copy back | [Btrfs Assistant](https://gitlab.com/btrfs-assistant/btrfs-assistant) from Debian | Sets the current system aside and makes a new one from the copy. |
| Offer copies at startup | [grub-btrfs](https://github.com/Antynea/grub-btrfs) 4.14 | Not in Debian 13. One script, pinned to a commit and checked in `desktop/Containerfile.base`. GPL-3.0-or-later. |

`setup` turns copies on, with the same snapper settings as the maintainer's own machine. It runs when the package is configured and when the installer finishes, and only where `/` is the `@rootfs` subvolume and `/.snapshots` is `@snapshots` on the same Btrfs drive. Anywhere else it changes nothing, and the app says copies are not available. An existing snapper `root` configuration is left exactly as it is.

`setup --first` saves the copy "When LumenStep was installed". On a computer set up for someone else that copy has no account in it, and neither has any other saved before its owner made one. Going back to one would bring back a computer nobody can sign in to, or one that asks whoever is at the keyboard to become its owner. So [first start](../first-start/README.md#copies-saved-before-the-account) removes them when the owner has an account and asks for a new first copy with `setup --set-up`: "When this computer was set up".

`restore forget-unowned [PATH…]` is what removes them. As root, it removes every copy in which nobody has an account (no line of its `/etc/passwd` has a number from 1000 to 65533), and every copy that holds one of the paths it is given, which first start uses for its marker. It looks at each copy on the drive, follows no link out of one, and leaves a copy whose accounts it cannot read. snapper deletes them, through its service when that answers so that it stops listing them, and the startup menu is written again. It reports `{"event": "forgotten", "numbers": […], "left": […]}` and fails while any is left, so that the caller asks again. It does nothing while the computer is started from a copy.

## From the desktop

**Restore LumenStep** in the app menu lists the copies by when and why each was saved, including plain-language package summaries recorded before updates (for example, `Before updating Firefox and 4 packages` or `Before removing Chess`). Choosing one shows **Apps and packages changed since this copy** when changes are recorded or detected, asks once, takes an administrator's password [when one is needed](../login/README.md#when-a-password-is-asked), and restores. `restore apply` first saves the system as it is now, so going back is itself reversible. The restored copy starts at the next restart.

## When the desktop won't start

The startup menu has a **Restore LumenStep** entry with up to twelve copies, newest first, each on one line such as `Wed Dec 23, 1:38 PM - Before an update`. Copies saved for a reason, such as an update or a restore, are all eligible. Of the routine ones only the two newest from a start and the three newest hourly ones are listed, so a week of restarts cannot push the useful copies off the screen. Choosing one starts that copy read-only into `lumenstep-restore.target`: no desktop, no accounts, only the restore screen as root on its own display. It asks about that one copy. **Restore** puts it back and restarts. **Restart Without Restoring** leaves everything as it is. The system that was replaced is set aside as `@rootfs_backup_<time>` rather than erased. The newest one is kept and older ones are removed at the next normal start.

A copy can hold a desktop that cannot draw anything, which may be the very reason it was left behind. When the restore screen cannot be shown, `restore console` asks the same question in plain text on the same display: type R to restore, S to restart without restoring. While the computer is started from a copy, snapper's timers are held back, so no copies are saved of a copy.

The person at the keyboard gets no shell and no password prompt here. They can already choose what starts, and the screen can only restore a copy the system saved itself or restart.

## Files

| Path | Purpose |
| --- | --- |
| `restore` | The helper: `list`, `diff NUMBER`, `apply NUMBER`, `menu`, `tidy`, `ready`, `console`, `forget-unowned`. Reports JSON lines. Log in `/var/log/lumenstep-restore.log`. |
| `history` | Per-account File History and Backup Drive helper: `status`, `list`, `create`, `set-enabled`, `add-excluded`, `remove-excluded`, `thin`, `backup-setup`, `backup-run [--if-connected]`, `backup-forget`. Tracks outer encrypted and inner filesystem UUIDs, resolves `PKEXEC_UID`/`SUDO_UID`/`LUMEN_CALLER_UID` when run as root, and preserves caller file ownership. |
| `81lumenstep-restore-label` | Package hook that writes a plain-language summary and changed app list to `/run/lumenstep-restore/next-apt.json` before an update runs. |
| `setup` | Turns saved copies on. Safe to run again. |
| `app/` | The app, built on the LumenKit setup flow. Words in `app/English.lproj`. |
| `screen`, `rc.xml`, `pam`, `systemd/` | The restore screen, its plain-text fallback, and the units that show it, keep the startup entries current, save hourly File History (`lumenstep-history.{service,timer}`, including opportunistic `backup-run --if-connected`), and hold snapshots back while started from a copy. |
| `grub-btrfs.config`, `42_lumenstep-restore` | Settings for grub-btrfs, and the step that words its entries. |
| `org.lumenstep.restore.policy` | Lets an administrator approve `restore apply` and `history backup-setup`, and lets the active user run `history backup-run` for their paired drive. |

## Checks

```bash
python3 -B -m unittest restore/test_restore.py   # the helper, against stand-in tools
bash restore/app/ui-test                         # every page by keyboard, with screenshots in build/restore-ui
./lumen iso-test restore                         # break a system in a VM and restore it both ways
```

The first two touch no drive. The third uses a throwaway virtual drive under `build/`.
