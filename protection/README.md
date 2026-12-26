# Protection

What looks after a computer that LumenStep is the system of. This is the `lumenstep-protection` package. The [ISO](../docs/installer.md) installs it. The desktop does not depend on it, because both things below change the whole computer: on an Ubuntu system that somebody else set up, install it by name if you want them.

Neither part is LumenStep's own machinery. Ubuntu's tools do the work, and this package turns them on with settings.

## A wait after too many wrong passwords

After five wrong passwords in a row for one account, the next try is turned away for 30 seconds with **Too many tries. Try again in 30 seconds.** Then there are five tries again.

- **Nobody is locked out.** The wait ends by itself. The right password forgets the count, and so does a restart.
- **Where it counts.** The sign-in screen, the lock screen, `sudo` and the password windows for administrator actions share one count for each account, because they share Debian's sign-in rules (`common-auth`).
- **Where it does not.** Signing in over the network with SSH is neither counted nor made to wait. Otherwise anyone who could reach the computer could keep its owner waiting by guessing. OpenSSH slows down the address the guesses come from, which is the right answer there.
- **The administrator account** (`root`) is never made to wait. On a system from the ISO nobody can sign in as it anyway.

`pam_faillock` keeps the count and `pam-auth-update` puts it into the sign-in rules, as three entries named *LumenStep sign-in wait*. Where an administrator has written those rules by hand, `pam-auth-update` leaves them alone and so does this package.

| File | What it is |
| --- | --- |
| `/etc/security/lumenstep-sign-in.conf` | How many tries and how long a wait. Read in place of `/etc/security/faillock.conf`, with the same settings. Never set `unlock_time` to 0, which means for ever. |
| `/usr/lib/lumenstep/protection/notice` | The sentence people see. PAM sends it word for word, so `sudo` prints it and the sign-in and lock screens show it. It names the wait: change the two together. |
| `/usr/lib/lumenstep/protection/count` | Run as a session opens. The count for an account is a file that account owns under `/run/faillock`, and only root can make one. The lock screen checks a password as the person it locks, so the file has to be there already. |

To see or clear a count: `faillock --user NAME`, `sudo faillock --user NAME --reset`. To turn the wait off: `sudo pam-auth-update` and clear the three entries.

The sign-in screen and the lock screen need no settings. A try that the system turns away before asking for the password is shown with that sentence in place of "check your keyboard layout". On the sign-in screen the keyboard moves to **Continue**, so a password typed again out of habit lands in no field.

Known limits:

- The lock screen says so only on the try after the fifth wrong one, when it is turned away. The sign-in screen says so at once.
- The sentence does not count down. It names the whole wait, which is never too short.
- It slows guessing at the keyboard. It does not stop someone with the drive in their hands: nothing is encrypted yet.

## Updates on their own

Debian's `unattended-upgrades` installs updates each day without asking. This package depends on it and adds one line to its settings: LumenStep's own archive, beside Debian's.

- **What it installs.** Debian's security updates and point releases, as on any Debian where `unattended-upgrades` is installed, and LumenStep's own packages from LumenStep's signed archive. Nothing from other sources.
- **How LumenStep's archive is named.** `/etc/apt/apt.conf.d/52lumenstep-updates` adds one pattern to the list in Debian's `50unattended-upgrades`, which stays exactly as Debian ships it: `origin=LumenStep,label=LumenStep,site=lumenstep.org`. Origin and Label are what the archive's signed `Release` file says (`login/archive`), and the site is where `lumenstep-archive` points APT. All three must match. The archive is one folder with no suite or codename, so there is nothing else to match on. APT checks the signature against `/usr/share/keyrings/lumenstep-archive.gpg` before any of this is asked: an archive signed with another key is never on offer, and one that only borrows the name is passed over.
- **When.** Once a day, and not on battery power or a metered connection. A computer that was off catches up after it starts.
- **Restarts.** It never restarts the computer and never logs anyone out. The desktop says once when a restart or a new login is needed to finish: see [While someone is using the desktop](#while-someone-is-using-the-desktop).
- **What waits for a person.** An update that would remove a package, or replace a settings file that somebody changed, is not installed on its own. LumenStep's packages need each other at one version, so the whole release then waits in **Store → Updates**, where it is shown before it is installed.
- **Going back.** On a system from the ISO, [Restore LumenStep](../restore/README.md) saves a copy before and after each run, like any other update.
- **The USB session** does not update itself: `lumenstep-installer` holds the two timers back while the computer runs from the USB drive.
- **A Debian that somebody else set up.** `docs/install.sh` installs `lumenstep-desktop`, which does not pull this package in. Such a computer gets LumenStep's updates when its owner asks, in **Store → Updates** or with `apt`, unless this package is installed by name. That is a separate decision and is left as it was.

To turn it off: `sudo dpkg-reconfigure unattended-upgrades`. To keep Debian's updates and leave LumenStep's to Store, empty `/etc/apt/apt.conf.d/52lumenstep-updates`: it is a settings file, and an update will not put the line back. What a run did is in `/var/log/unattended-upgrades/`.

## While someone is using the desktop

An update to LumenStep replaces the panel, the dock, the compositor and the apps on the drive while somebody may be signed in and using them. Nothing is restarted for it, and nobody is logged out.

- **What the packages do as they are installed.** `lumenstep-shell` compiles its Python again. `lumenstep-boot` makes the startup image and the GRUB menu again. `lumenstep-restore` and this package apply their settings again. No package restarts a service, the compositor, the sign-in screen or a session, and none asks a question.
- **What keeps running.** `dpkg` puts each new file in place of the old one, and a program that is running keeps the file it started from. The panel, the dock, the compositor and every open app stay the ones from before, with their windows and unsaved work, until they are closed.
- **What is new at once.** An app opened after the update is the new one, beside an older panel and dock. LumenStep's packages need each other at one version, so a release arrives whole or not at all, and never half.
- **What can go wrong in between.** The older panel or an app that was already open may read something from the drive later that the new release changed: a part of the shell it had not needed yet, a window's layout, a picture. And a new app talks to an older panel. Releases are not tested against each other this way, so a mismatch is possible until the next login, where everything is one version again.
- **What the desktop says.** Once, as ordinary news in notification history: **Log out to finish updating**, with **Log Out…**, the same confirmation as the star menu's. It is said to a session that started as another version than the one now installed, whoever installed it: this package, **Store → Updates** or `apt`. Dismissed, it stays away for that session.
- **When a restart is needed** it says **Restart to finish updating** instead, with **Restart…**, because a restart also ends the session. Debian marks that with `/run/reboot-required`: a new kernel does, through the hook that `unattended-upgrades` ships, and a few packages such as `dbus` do. LumenStep's own packages do not ask for one, though the startup image is made again. The notice is said once for one pending restart, is put back in the history without a word at each sign-in until the computer restarts, and is gone after it.
- **The one update that cannot say it.** A session knows which version it started as from `lumenstep-session` (`/usr/lib/lumenstep/version`). A session that was running when that first arrived does not know, and is told nothing.

Checked on 25 December 2026 in a virtual machine: a system installed from the ISO, with a made-up account signed in and Files and Calculator open, and an archive signed with a key made for the test under the name `lumenstep.org`, which led to the machine itself. The real daily services installed a newer build of all 32 other LumenStep packages in about 40 seconds. The panel, the compositor and both apps were the same processes afterwards, nothing crashed and no service failed. Dictionary and System Settings opened, the screen locked and unlocked, and Restore had saved its copies. A second update, to a session that knew its version, brought **Log out to finish updating**, and after **Log Out** and a new sign-in it was gone. When Debian's hook for a new kernel marked a restart, **Restart to finish updating** appeared, a sign-in before restarting put it back without a cue, its **Restart…** restarted the computer, and afterwards it was gone. That shows the mechanism holds. It does not show that any two releases get on with each other: the second build differed from the first in its version alone.

## Checking

`bash protection/test build/packages/lumenstep-protection_*.deb` installs the package on a bare Ubuntu 26.04 LTS container, with a made-up account, and gives wrong passwords to the real PAM: the wait and its sentence, the count forgotten by the right password, five tries again afterwards, the lock screen's side of it, SSH left out, and removal. It needs the network for Ubuntu's packages. `./lumen iso-test protection` does the same by hand at the real sign-in screen and lock screen of an installed system in a virtual machine.

The same script checks the updates. The patterns in force are Ubuntu's and LumenStep's and no others, with LumenStep's read from `login/archive` so that the two cannot drift apart, and Ubuntu's settings file is unchanged. Then the real `unattended-upgrade` runs against archives made in the container and signed with keys made there, where the name `lumenstep.org` leads to the container itself. It must install the newer made-up package from the archive that is laid out, named and signed as LumenStep's is, and leave five others alone: one from an archive whose Origin only resembles LumenStep's, one whose Label does, one with LumenStep's name on another site, one signed with a key the system does not trust, and one from LumenStep's archive that would remove a package. LumenStep's real archive and key are never involved.
