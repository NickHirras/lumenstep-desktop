# Protection

What looks after a computer that LumenStep is the system of. This is the `lumenstep-protection` package. The [ISO](../docs/installer.md) installs it. The desktop does not depend on it, because both things below change the whole computer: on a Debian that somebody else set up, install it by name if you want them.

Neither part is LumenStep's own machinery. Debian's tools do the work, and this package turns them on with settings.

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

## Security updates on their own

Debian's `unattended-upgrades` installs Debian's security updates and point releases each day without asking, as it does on any Debian where it is installed. This package depends on it and changes none of its settings.

- **What it installs.** Packages from Debian 13 and its security archive. Not LumenStep's own packages, and nothing from other sources.
- **When.** Once a day, and not on battery power or a metered connection. A computer that was off catches up after it starts.
- **Restarts.** It never restarts the computer. An update to the kernel takes effect at the next restart, and nothing says so yet.
- **Going back.** On a system from the ISO, [Restore LumenStep](../restore/README.md) saves a copy before and after each run, like any other update.
- **The USB session** does not update itself: `lumenstep-installer` holds the two timers back while the computer runs from the USB drive.

To turn it off: `sudo dpkg-reconfigure unattended-upgrades`. What it did is in `/var/log/unattended-upgrades/`.

## Checking

`bash protection/test build/packages/lumenstep-protection_*.deb` installs the package on a bare Debian in a container, with a made-up account, and gives wrong passwords to the real PAM: the wait and its sentence, the count forgotten by the right password, five tries again afterwards, the lock screen's side of it, SSH left out, automatic updates on, and removal. It needs the network for Debian's packages. `./lumen iso-test protection` does the same by hand at the real sign-in screen and lock screen of an installed system in a virtual machine.
