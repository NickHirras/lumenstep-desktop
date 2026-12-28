# Ubuntu login sessions

LumenStep runs on Ubuntu 26.04 LTS (`resolute`, amd64 or arm64) as your normal Linux account. The desktop defaults to native Wayland. XWayland is optional. Keep another working desktop available while testing. Set an account password before testing screen locking.

![Lumen Greeter on Wayland with frosted status bar and tactile sign-in card](../docs/screenshots/login.png)

**Lumen Greeter** (`login/greeter/LumenGreeter.m`) and the **Screen Locker** (`login/locker/indicator.c`) align with the Expressive HIG: a 36px frosted top status bar (`✦ LumenStep`, Session and Keyboard menus, Caps Lock warning pill, date & time), `LMBarButton` / `LMBarField` sign-in card with a tonal squircle avatar well, frosted **Restart / Shut Down** pills, contained shape-morphing `LMLoadingIndicator` verification feedback, `LMSpringImpulse` error nudges, and matching locker status pills with a pulsed dot halo.

## Startup and shutdown

Installing or upgrading `lumenstep-desktop` automatically installs `lumenstep-boot`, even with `--no-install-recommends`. The theme uses the greeter’s Dusk landscape and four-point star in the GRUB menu and Plymouth. It applies to the whole machine, including other desktops. **Log Out** still returns to the login screen. **Restart** and **Shut Down** show the matching screen once the system starts leaving the session.

The minimal session and developer metapackage leave boot settings unchanged. For a full desktop install from local files, include the matching boot package as shown below. Allow space in `/boot` for the initramfs rebuild. Wait for APT to finish before restarting.

* The package adds a GRUB defaults file and rebuilds the existing menu. It keeps the boot order, timeout, hidden-menu setting, terminal and any configured theme. The graphics need a GRUB graphics mode. Serial and text terminals retain their normal menus.
* The LumenStep menu and GRUB loading messages use 36-pixel type at 2400×1350 and above, and 18-pixel type otherwise. Both dimensions must meet the threshold. When building the menu, `update-grub` checks the first configured `GRUB_GFXMODE` or, for automatic mode, the Linux framebuffer size. If the size is unknown it uses the smaller layout. GRUB uses Dusk for the loading messages unless you set `GRUB_BACKGROUND`.
* With Secure Boot on, GRUB reads no font from the drive and shows its built-in 16-pixel type whatever the theme asks for. On a dense display the menu is then drawn in a lower mode, half the display's size or the nearest the computer offers, and the display stretches it: 1920×1200 on a display of 3840×2400. Linux starts in that mode and its graphics driver returns to the display's own. GRUB decides at each start, from the display sizes listed in `/etc/grub.d/03_lumenstep-menu-size` and the one `update-grub` found, so the menu follows the display that is connected. A mode set in `GRUB_GFXMODE`, a text or serial terminal and another theme are left alone. The USB drive's menu does the same, with Secure Boot on or off. A virtual machine can offer sizes its window does not have, and then gets a menu of half the largest.
* Firmware can choose a different mode, especially with a dock. To override the estimate, set `LUMENSTEP_GRUB_SCALE=2` (large) or `LUMENSTEP_GRUB_SCALE=1` (standard, in the display's own mode) in `/etc/default/grub` and run `sudo update-grub`. Remove the line and run the same command to return to automatic sizing. With Secure Boot on, large draws the menu in 1280×800 or the nearest mode on a display that is not in the list. This setting affects only the LumenStep GRUB theme.
* It can list the other systems on the computer in the menu, each started through its own startup program so Secure Boot keeps working. This is off unless a file in `/etc/default/grub.d` contains `export LUMENSTEP_OTHER_SYSTEMS=true`, which the LumenStep installer writes as `61_lumenstep-other-systems.cfg`. Remove that file and run `sudo update-grub` to stop listing them. Windows is left out while any drive is locked with BitLocker, because it would ask for its recovery key when started this way.
* It can call the system LumenStep in the menu. A system the LumenStep installer set up has `62_lumenstep-name.cfg` in `/etc/default/grub.d`, a copy of `/usr/lib/lumenstep/boot/startup-name.cfg`. An Ubuntu system that added the desktop keeps Ubuntu's name. Only the menu's wording changes: Ubuntu's signed startup programs stay in their `EFI/ubuntu` folder for Secure Boot.
* It adds `splash` to normal Linux boots unless already present or disabled by `nosplash` or `plymouth.enable=0`. It leaves recovery arguments alone. Press **Esc** during Plymouth to see startup details and again to return. If graphics fail, edit the GRUB entry for one boot with **e**, remove `quiet splash`, add `nosplash` to the Linux line and press **Ctrl+X**.
* Installation selects LumenStep in Plymouth and refreshes installed initramfs images. Later Plymouth choices survive upgrades. To change the splash while keeping the desktop, list themes with `plymouth-set-default-theme --list` and run `sudo plymouth-set-default-theme -R THEME` with your choice. Removing `lumenstep-boot` also removes the desktop metapackage. If LumenStep is still selected, removal restores the previous Plymouth theme when available or returns to the distribution default.

On a `quiet splash` boot with the LumenStep theme, the initramfs can start Plymouth on the EFI framebuffer while Debian discovers devices. The boot image starts device discovery first and gives udev up to one second to confirm that the firmware framebuffer is ready. This avoids an early scan that could leave Plymouth showing three dots for the rest of startup. If the graphics driver takes more than a second after Plymouth starts, Plymouth can paint Dusk on the firmware display and switch to the native driver when it arrives. On a large canvas where Plymouth has not already scaled the text, the theme doubles labels and prompts at 2400×1350 and above. If the framebuffer is unavailable, the readiness check times out or the administrator has replaced either startup script, Debian starts Plymouth at its usual point. To compare the two paths for one boot, add `lumenstep.early-splash=0` to the Linux line in GRUB. Explicit `console=` and `plymouth.splash=` arguments also bypass the early start.

On a `quiet splash` boot, Lumen Greeter switches to its console (tty7) while Plymouth still controls the boot console. Debian can then close Plymouth without bringing startup messages back on screen. If the switch fails, greetd still takes over normally. The greeter’s compositor tries to reuse the active display mode and draws Dusk on its first frame, before checking the display scale. A short blank interval can remain while greetd opens its session and Wayland takes over the display. On hybrid systems the greeter skips secondary PCI graphics cards whose only connectors are for capturing frames (DRM writeback). It keeps cards with display ports even when unplugged. An explicit `WLR_DRM_DEVICES` list still takes precedence. The desktop session retains normal GPU discovery. To bypass the early switch for one boot, add `systemd.mask=lumenstep-handoff.service` to the Linux line in GRUB.

Ubuntu’s kernel shows the firmware’s picture through a graphics card of its own (`simpledrm`), and its initramfs carries the graphics drivers of virtual machines only, so the driver of a real card such as `amdgpu` is loaded later, from the installed system. A compositor that starts in between loses its display when the driver takes over. `lumenstep-display.service` therefore holds the splash and greetd while a firmware card is present and udev is still loading drivers, for at most 15 seconds, and not at all with `nomodeset`. A card that no driver claims keeps the firmware’s display, and the sign-in screen is drawn there. `journalctl -b -u lumenstep-display` says which happened. If a display is replaced under a running compositor anyway, the compositor leaves instead of staying with a black screen and no keyboard: greetd starts the sign-in screen again on the new display, and a session ends at the sign-in screen. To skip the wait for one boot, add `systemd.mask=lumenstep-display.service` to the Linux line in GRUB. `bash login/greeter/display-test` checks the wait under Ubuntu’s systemd in a disposable container, with a made-up card and driver.

Kernel diagnostics can appear before Plymouth starts. Ubuntu’s initramfs includes the kernel’s small graphics drivers and those of virtual machines, and leaves the rest to the installed system. If the splash starts late, check the running kernel’s image with `sudo lsinitramfs /boot/initrd.img-$(uname -r)` and compare GPU initialization with the first root mount in `sudo dmesg --time-format=raw`. Listing a driver in `/etc/initramfs-tools/modules` and running `sudo update-initramfs -u` loads it before that mount, in a larger image. It is unlikely to help if the driver already provides the framebuffer by then. LumenStep leaves kernel selection, driver loading and logging to Debian and the administrator.

To investigate a blink, add `drm.debug=0x14 log_buf_len=4M` for one boot. Compare `sudo dmesg --time-format=raw | grep -E 'mode changed|active changed|frame buffer device'` with `journalctl -b -o short-monotonic -u lumenstep-display -u lumenstep-handoff -u plymouth-quit -u greetd`. A display mode change during graphics driver initialization and a blank console while greetd starts are separate events. Driver logging varies by hardware.

If sign-in seems to wait for Wi-Fi, check `systemd-analyze critical-chain greetd.service` and compare `journalctl -b -o short-monotonic -u NetworkManager-wait-online -u open-iscsi -u systemd-user-sessions`. Automatic iSCSI login can put the network wait before user sessions via `remote-fs-pre.target` even when the machine has no configured targets. Check storage requirements before changing services. LumenStep leaves the system’s network and storage policy alone.

After building packages, run `bash login/boot/test` for isolated installation, upgrade and removal checks, and `bash login/boot/menu-test`, which starts the menus of the USB drive and of an installed system with Ubuntu's signed GRUB and Secure Boot on, in emulated computers with made-up displays, and checks the mode each is drawn in. `LUMEN_MENU_SHOTS=FOLDER` keeps a picture of each. For visual verification use a disposable graphical GRUB guest with the [power-cycle acceptance case](../docs/hig/README.md#sign-in-lock-and-leave).

## Choose a session

| How to start | Files and permissions |
| --- | --- |
| **LumenStep** at login | Your actual home, mounted filesystems, devices and Debian services, with your usual permissions |
| **LumenStep (Preview)** at login | Temporary, offline Bubblewrap session with sample data |
| `./lumen personal` | Nested development session using a separate, persistent `~/LumenStep/` directory |
| `./lumen desktop` | Disposable, offline nested demo |

The normal login runs trusted applications directly on Ubuntu. Open **All Apps → Terminal** for your account shell. Files starts in your home, with **File System** for browsing from `/`. Use **Space** for Quick Look. The desktop uses your existing user bus and system bus. Changes to documents, file associations, audio and networking can affect other desktops. Store’s APT transactions require administrator authorization via polkit, kept for five minutes for software from the configured sources. An account that sudo already lets act as root without a password is not asked. See [When a password is asked](../store/README.md#when-a-password-is-asked). Review every change, including any packages APT proposes to remove.

In Files, **Go → Connect to Server…** (Ctrl+K) opens [network folders](../files/README.md#network-folders) through the session's GVfs service. The Files package brings in GVfs backends, FUSE support and the OpenSSH client. Connected folders appear under **Locations** until disconnected or signed out.

In Files, choose [**Go → Recents**](../files/README.md#recents) to find documents you opened or saved. **System Settings → Privacy** controls recording, retention and excluded folders. History is enabled by default for 30 days, up to 200 files. LumenStep stores its history under `$XDG_STATE_HOME/lumenstep/recents` (normally `~/.local/state/lumenstep/recents`). Clearing it leaves documents, session recovery and other desktops’ bookmark files intact.

### Reopen apps at login

New personal profiles save open apps automatically and ask whether to reopen them when you sign back in. The first login starts empty. When a previous session has open apps, a centered **Welcome back** card previews those apps on the desktop with **Restore** focused (`Enter`) and **Start Fresh** (`Esc`). In a personal login, the card also includes a local, zero-token recap when non-empty—up to three upcoming Calendar events today, counts of unsent Mail drafts, Editor/Preview recovery drafts and parked Terminal sessions (never message or document bodies), and up to three saved scene names—plus an optional **Brief Me…** button when Assistant is available that restores the workspace and opens `LumenAssistant` with a pre-filled, unsent morning-briefing prompt. Fresh profiles omit empty recap rows, and Preview never runs the personal recap. Launching another app or opening **All Apps** or **System Settings** dismisses the card and starts fresh.

Choose **System Settings → Desktop & Dock → When I log in** to switch between **Ask to restore previous session** (the default), **Always restore previous session** (reopens immediately without prompting), **Start with an empty desktop**, **Automatic** or an individual startup app. Log Out never changes the preference, and choosing **Start Fresh** never deletes per-app drafts.

With either restore option enabled, LumenStep checks the workspace every 30 seconds and writes a private checkpoint when it changes. A normal logout saves the final layout. After a crash or power loss, the next login uses the last complete checkpoint. Switching away from session restore deletes the checkpoint.

Save your work regularly. A checkpoint records which apps to reopen and where to put them. Each recognized app launches once. Files restores its tabs and recent folder navigation, Editor uses its own draft recovery, Mail remembers the selected mailbox, and [Terminal](../terminal/README.md#keep-a-session-running) restores its local layout. Browsers and other registered applications decide which documents, tabs and windows to reopen. The shell skips transient dialogs, unresponsive windows, Lumen Camera, the capture tool and password terminals.

The desktop matches returning windows by app. It scales positions and sizes to the usable area on a matching monitor, preserves maximized and minimized states and uses normal placement on an available display if a monitor is gone. Apps with multiple windows can reopen them in a different order. A window with a large minimum size can exceed the screen.

If you unplug or disable a monitor, its windows move to an available display. If the remaining displays are asleep, as when you undock a locked laptop, the windows are there when it wakes. If the only display left is one you turned off, it turns back on with its saved settings. When the same monitor returns (including through a dock or another port when its EDID identifies it uniquely), its saved display settings and displaced windows restore automatically, even if the connector name, resolution or monitor layout changed. Moving or resizing a displaced window cancels its return. This works during a session with any startup choice. A saved session also remembers the missing monitor so you can reconnect it after login.

The private, unencrypted snapshot in `$XDG_STATE_HOME/lumenstep/session.json` (normally `~/.local/state/lumenstep/session.json`) can include app identifiers, display and window geometry, folder paths and local Terminal session IDs. The shell unlinks it before launching restored apps. It stores no window titles, shell commands or terminal output. Preview ignores it. Run `bash desktop/restore-test` after building the desktop to exercise logout, the login prompt, immediate restore, crash recovery, changed displays and monitor reconnection in isolated containers.

### Shell crash recovery

In an installed **LumenStep** session, `login/installed-session` starts one-time session daemons (`gpbs`, `polkit-mate-authentication-agent-1`, `udiskie`) once and hands control to `login/shell_supervisor.py` to supervise `desktop/shell.py` while `login/seat.py` continues handling `seat-control` requests (`lock`, `suspend`, `brightness`, `idle`). If the shell service exits abnormally (non-zero status or signal) while the Wayland display is still alive, the supervisor logs the crash reason, waits a short backoff, and restarts `desktop/shell.py` with `LUMEN_SHELL_RESTART=1` so the panel, wallpaper, dock, global menus and tray recover without closing running applications, wiping the GNUstep pasteboard or in-memory Clipboard History, duplicating background daemons or re-opening the login startup app.

Intentional logout (**✦ → Log Out**, exit status `0`), a missing Wayland compositor socket, preview sessions, `LUMEN_SESSION_TEST` runs, or repeated failures (more than 3 restarts within 60 seconds) end the session cleanly instead of looping. Run `PYTHONPATH=login python3 -B -m unittest login/test_shell_supervisor.py` and `PYTHONPATH=desktop /usr/bin/python3 -B -m unittest desktop/test_shell_restart.py` to verify supervision and restart-safe shell behavior.

### Upgrading from 0.3

Back up your home directory before upgrading and close the nested session. On first login, [the importer](migrate.py) recognizes a user-owned, private 0.3 profile with a valid marker. It copies missing documents, media, downloads, mailboxes, LumenStep preferences and GNUstep data to your account. Existing destinations win. The importer skips symbolic links and leaves the original profile intact. Look in `~/LumenStep/` for conflicting files, custom folders, or anything you want to recover manually. Check your imported data before deleting anything.

The marker `~/.lumenstep-imported-v1` prevents future logins from restoring deleted items. The nested profile and installed desktop then evolve independently. Save your work before logout. Back up your normal home including hidden application data.

## Shell recovery

Login and Preview both use GNUstep AppKit. Old `gtk-shell` and `appkit-shell` files and the `LUMEN_SHELL_UI` variable are ignored. Leave them in place or remove them at your convenience. Your settings and dock pins stay where they are.

If LumenShell exits or stops responding, the service restarts it while keeping your applications open. The panel and dock disappear during recovery. Repeated failures delay retries to avoid a crash loop. If the shell stays unavailable, check [the session logs](#logs-and-crashes) for LumenShell errors. See [the shell architecture](../DESKTOP.md#appkit-shell-migration) for details.

## Capture and Clipboard History

Press **Print Screen** to take a screenshot, make a recording, or inspect on-screen text, QR codes and colors offline (`lumen-capture inspect`). Open it again to edit, copy or reveal the last capture. With automatic copying enabled, screenshots copy as images and recordings as file references you can paste into Files. The full desktop includes Preview for image markup and Files for Reveal. Minimal installs can add `lumenstep-preview` and `lumenstep-files` separately.

For scripts, [lumen-capture](../docs/capture-cli.md) uses the same session and save folders. Run `lumen-capture outputs` to list displays. Add `--copy` to a capture command to place the result on the clipboard. Commands leave your interactive choices alone.

Press **Super+V** (or click the top-panel clipboard icon once enabled) to enable and search [Clipboard History](../docs/clipboard.md). It remembers up to 20 text, PNG and JPEG copies—including pinned snippets (`Ctrl+P`) and offline OCR text recognized inside copied screenshots—across screen locks, shell restarts, logouts, crashes and reboots by default (turn off **Keep history across logins** in **System Settings → Clipboard** for RAM-only retention, or turn on **Clear when screen locks** to empty history on lock). Turn off **Remember Images** or **Show in top panel** in **System Settings → Clipboard** as needed. File lists and copies marked sensitive stay out; unmarked API keys, tokens and labeled passwords are masked (`Secret · 5m · RAM only`), never saved to disk or sent to Assistant, and purged after five minutes or on lock (bare unlabeled passwords can still appear). Press **Super+.** (or **Alt+I**) for caret-anchored **Quick Insert** (inline math and conversions, symbols, emoji and recent captures) even while Clipboard History is off, and press **Super+/** for [LumenStep Actions](../docs/hig/actions.md).

## Online Accounts

The full desktop starts the account service at login. Open **System Settings → Online Accounts** to connect Google, a compatible WebDAV calendar or address book, or an IMAP or POP mailbox with SMTP. Google sign-in needs a browser and an unlocked keyring, which signing in with your password provides. Open apps update automatically. Where the build has a [registration with Google for Drive](../google/README.md#drive-and-large-folders), enable **Drive** on each Google account and answer Google's separate question in the browser to see that address in Files. Preview stays offline. See [Online Accounts](../google/README.md) or `/usr/share/doc/lumenstep-accounts/README.md` for limitations and recovery.

## Lumen Greeter

On a fresh minimal install with the 0.7 desktop recommendations, reboot and sign in. A computer with one account opens on its password. Select **Back** to sign in as someone else. With several accounts, type a username or press **Down** in the field to pick one, select **Continue**, then respond to the system authentication prompts. If the only account has no password or the system asks for a fingerprint first, its username is filled in and sign-in starts when you select **Continue**. Two menus beside the clock cover the rest at any step. **Session** switches between **LumenStep** for normal use and **LumenStep (Preview)** for the offline demo. The keyboard menu shows the current layout and applies to sign-in only. The clock follows the system locale for 12-hour or 24-hour time. Press **Enter** to submit or **Esc** to clear the response and go back. After a failed attempt, a computer with one account asks for the password again. Otherwise check the username and keyboard layout, then press **Enter** to retry. When the system makes an account [wait after too many wrong passwords](../protection/README.md), its sentence replaces that advice, the username is shown filled in, and **Continue** holds the keyboard so a password typed again reaches no field. Select **Continue** when the wait is over. The greeter clears an idle prompt after 90 seconds, but the password a single account opens with stays up until you type in it. The greeter runs as Debian’s _greetd user and passes responses over the local greetd socket. System PAM policy decides whether to allow login. The greeter offers only the two LumenStep sessions.

The session starts with what `/etc/profile` and `~/.profile` set. The sign-in screen has them read in a shell of their own (`login/greeter/session`), with `/bin/sh` as greetd would, and takes over the environment variables that shell ends with. A line that `sh` cannot read, such as bash-only syntax an installer added, a profile that leaves or one that has not ended after 20 seconds therefore costs that file's variables and not the sign-in: the desktop opens with what the other file sets, and the first lines of `session.log` name the file and what `sh` said about it. Only environment variables carry over. A `ulimit` or shell option set in a profile does not reach the session. Other login managers read the profile their own way. `bash login/greeter/profile-test` checks the reader with made-up profiles.

The sign-in form appears on one display. Other displays show the Dusk wallpaper. High-density panels with a reported physical size and at least 1200 pixels on the shorter edge use 2× scaling at 180 DPI or above. The session you sign in to starts such a panel at 2× as well, until you choose a scale in **System Settings → Displays**. Restart and shutdown require confirmation. If another user is signed in, the confirmation warns about unsaved work. Debian may then ask for administrator authentication. Cancel to leave the machine running. The greeter respects logind policy and reports failures.

On a computer the installer set up for someone else, `lumenstep-first-start` puts [first start](../first-start/README.md) in the sign-in screen's place until its owner has an account: `greetd.service` starts through a chooser that picks first start only while the installer's marker stands and nobody has an account, and the sign-in screen as before in every other case. The package comes with the ISO and nothing depends on it.

After building packages, run `bash login/greeter/test` to exercise the packaged application on a headless Wayland seat with a mock daemon. It also checks which of the two the chooser starts. Also test a bare VM using default recommendations and a disposable account. Check invalid credentials, retry, Caps Lock, logout and preview. The regular session VM tests use a preconfigured display manager and skip interactive sign-in.

## Users

Open **System Settings → Users** in a personal session. The page leads with a sign-in squircle portrait hero card showing the signed-in user's display name, role badge (**Administrator** or **Standard User**) and `@login` handle, followed by **Choose Picture…**, **Take a Photo…** (when a camera is present) and **Remove Picture**, an inline gallery of LumenStep's 15 bundled profile illustrations, and an **Account Details** group for **Full name**, **Email** and **Password**. Email here is local profile metadata via AccountsService and does not connect an online account. **Choose Picture…** opens the shared file picker with a live right-hand image preview and then lets you adjust framing and zoom before saving. Lumen Greeter shows the cached 256-pixel PNG when you choose the account, with your initials as a fallback. Removing a picture clears the account icon without deleting your original.

On a computer with a camera, **Take a Photo…** sits beside **Choose Picture…**. It opens a sheet with the camera's picture at its native sensor aspect ratio as a mirror shows it: **Take Photo**, then smart head-and-shoulders portrait framing with interactive drag-to-reposition and scroll/keyboard zoom before **Use Photo** or **Retake**. The camera is on only while the live picture is on show, and the privacy indicator in the panel names System Settings for as long as it is. It turns off when the window is minimized or out of sight, when the screen locks, and after three minutes in which nothing is pressed and the pointer does not move in the window. It then stays off until you choose **Turn On Camera**. `bash desktop/users-photo-ui-test` drives the button and the sheet with a drawn picture in place of a camera.

**Change in Terminal** opens `/usr/bin/passwd` in Lumen Terminal. Type the current password and follow Debian’s prompts. No characters appear while typing. Close the tab after reading the result. Install `lumenstep-terminal` if you installed only the minimal session. Preview cannot modify the host account.

If logout pauses for Terminal, choose **Review** to return to the window. Check for a foreground job or an open decision in each pane. Finish the work or close the pane to keep a resumable session running in the background before trying logout again.

Terminal can keep shells alive after a window closes. **Sessions → Keep Sessions After Logout** is optional and enables systemd lingering for the entire account. A new Terminal session server must start for the preference to take effect. The Settings password prompt always uses a temporary shell-independent PTY. See [Terminal session recovery](../terminal/README.md#keep-a-session-running).

## Launching applications

Use **All Apps** or run `lumen-settings [page]`, `lumen-files ~/Videos`, `lumen-files --select ~/Videos/clip.mp4`, `lumen-mail mailto:alex@example.org`, `lumen-editor notes.txt draft.md` or `lumen-terminal -e btop` in an installed session. Opening a folder, file or URI while an app is already running forwards the request over `org.freedesktop.Application` and raises its window on Wayland instead of starting a duplicate instance, and the shell publishes `org.freedesktop.FileManager1` (`ShowFolders`, `ShowItems`, `ShowItemProperties`) alongside `/usr/share/applications/lumenstep-mimeapps.list` and `/usr/share/xdg-terminal-exec/lumenstep-xdg-terminals.list` for `XDG_CURRENT_DESKTOP=LumenStep` without altering other installed desktops. The session adds a private shortcut for `SystemPreferences`, an `xdg-open` wrapper, [`lumen-open`](../open/README.md) and a session-aware `xdg-terminal-exec` dispatcher to PATH. `SystemPreferences` opens System Settings, `xdg-open` hands local files to `lumen-open`, which opens them in their app or says that no app on the computer opens that kind of file and leads to the Store. Firefox and other programs that ask the system for an app instead reach the same answer through a hidden entry that `lumen-open` keeps in a folder of the session, listed last in `XDG_DATA_DIRS` (see [Programs that ask the system](../open/README.md#programs-that-ask-the-system)). `xdg-open` delegates web addresses and other links to `gio` so custom URI handlers with quoted `Exec=` paths work under `XDG_CURRENT_DESKTOP=LumenStep`, and `xdg-terminal-exec` routes `Terminal=true` console entries (such as `btop++`) to Lumen Terminal by default or to whichever terminal emulator you pick in **System Settings → Default Apps → Terminal**. Debian’s binaries in /usr/bin remain available. The launcher suppresses duplicate stock entries when the corresponding LumenStep application is available.

Snap and Flatpak apps with desktop entries appear in **All Apps** and can be pinned to the Dock. The installed session adds the account’s Flatpak export folder, the system Flatpak export folder and Snap’s desktop folder to `XDG_DATA_DIRS` before the GTK portal starts. It keeps existing search paths and file associations. The same paths let an app installed while you work become available to **Open With**. Preview uses its own sample apps.

Open a `.deb`, `.flatpak`, `.flatpakref` or `.flatpakrepo` from Files to review it in [Store](../store/README.md), including when Store is already open. Opening a file alone never installs software or adds a source. Snap apps are installed for the computer. Flatpak supports both personal and system installations. Each service applies its own authorization policy.

On a lean installation made with `--no-install-recommends`, open **App Sources** in Store and choose **Set Up Snap Store…** or **Set Up Flatpak…**. Store includes the Flatpak library bindings so adding the one package is enough. Choose **Add Flathub…** to use that catalog for your account. Without `fwupd`, Store’s **Devices** page says so and offers **Set Up Device Updates…**.

For other installed GNUstep applications try `lumen-gnustep ApplicationName` to request the Wayland backend. AddressManager, GNUMail, Gorm, GWorkspace, Preview, ProjectCenter, SimpleAgenda and SystemPreferences opened in a headless launch check. ViewPDF and Zipper needed a document, for example `lumen-gnustep ViewPDF manual.pdf`. These checks cover initial windows only. Cynthiune failed to load its interface. The launcher omits these last three standalone entries.

For X11-only programs, install `lumenstep-xwayland` from the LumenStep archive and sign out and back in. The personal session will use the compatibility compositor and start XWayland on demand. Remove `lumenstep-xwayland` and sign in again to return to Wayland only. Preview and the greeter always use the native compositor.

## Input devices

In the normal installed session, open **System Settings → Input Devices**. A top icon-and-label segmented selector switches directly among **Keyboard**, **Mouse**, **Touchpad**, **Pointing Stick** and **Dictation**, adding **Touchscreen** whenever a touchscreen is connected, remembered or searched (or jump straight to a sub-tab with `lumen-settings keyboard`, `mouse`, `touchpad`, `pointing-stick`, `dictation` or `touchscreen`). Keyboard groups two session-wide layouts and Compose key, key repeat rate and delay (defaulting to 25 repeats per second after 600 ms) with an inline test field, the drop-down Lumen console shortcut, and **On-Screen Keyboard** preferences (automatic activation in tablet mode or on touch, top-panel button, glide typing, word suggestions, Linux modifier row, and clearing learned words). **Touchscreen** controls enabling touch, display mapping (defaulting to the built-in display so rotated touch coordinates track portrait mode), whether holding an item and lifting opens its menu (holding and moving always drags it, and a two-finger tap always opens the menu), automatic screen rotation (when an orientation sensor is available; recommended package `iio-sensor-proxy`), and quick on-screen keyboard controls. The shell helper (`lumen-vkbd`) adds `libwayland-client0` and `libxkbcommon0` to `lumenstep-shell`. **System default** is the layout the computer was set up with, in `/etc/default/keyboard`: the one chosen in the [installer](../docs/installer.md), which the sign-in screen also starts with. Pick a primary layout before adding a second. Sign out and back in for layout or Compose changes, then use Super+Space to switch layouts. The greeter keeps its own configuration.

**A touchscreen that is missing after startup.** Some firmware, that of Chromebooks above all, lists every touchscreen a model was ever built with, and the entries can share the pins that power them. The kernel tries them at the same time, so giving up on the one that is not fitted takes the power from the one that is, and it is not tried again. `lumenstep-input-retry.service` gives such devices one more try once every driver has loaded. It leaves a bus alone when anything on it works, because a try can take the power from a working neighbor, and nothing waits for it. `journalctl -b -u lumenstep-input-retry` names each device that came back. `sudo systemctl mask lumenstep-input-retry` turns it off. To look at a touchscreen it did not bring back, compare `journalctl -b -k | grep -iE 'i2c_hid|elants|raydium|atmel'` with `/proc/bus/input/devices`. `python3 -B -m unittest login/test_input_retry.py` covers which devices are tried, on a made-up bus.

Mouse, Touchpad and Pointing Stick have separate speeds. The compositor identifies pointing sticks using the Linux udev pointing-stick flag, including on hotplug. The **Touchpad** and **Pointing Stick** tabs appear once such a device has been connected in the account, or one of its settings has been changed; the account remembers this in `~/.local/state/lumenstep/input-devices.json`. Search and `lumen-settings` always open them. Settings reads the same udev flag, and shows both tabs when udev cannot say. The page shows a TrackPoint & top-button middle-scroll guide on the **Pointing Stick** tab. Mouse and Touchpad use illustrated choice cards for **Primary button** (**Left** / **Right**), Touchpad **Secondary click** (**Two-finger push** / **Corner push**), Touchpad **Scrolling** (**Two fingers** / **Along the edge**), and **Scroll direction** (**Traditional** / **Natural**, with a short interactive scroll-direction motion preview that honors Reduce Motion). A touchpad and a mouse wheel scroll naturally by default: the page follows your fingers. The sign-in and restore screens do the same. `bash desktop/input-devices-ui-test` exercises the segmented tabs, visual cards, keyboard navigation, compact 320-unit layout and reduced-motion stillness. The controls describe preferences; a device may ignore unsupported options. Remove or rename `~/.config/lumenstep-input.json` while signed out of LumenStep to restore defaults. Preview never loads these preferences.

## Power

In an installed personal session, use the **star menu → Restart…** or **Shut Down…** directly. The confirmation starts on Cancel. Restart and Shut Down affect all users. The seat service checks system policy, other sessions and active inhibitors before proceeding. Authorization can still be canceled. LumenStep does not fall back to logging out if the request fails. Preview has Log Out and nested desktops have End Nested Session.

Updates never restart the computer or log anyone out. When one needs a restart to take effect, such as a new kernel, Notifications keeps one **Restart to finish updating** entry until the computer restarts, and its **Restart…** is the star menu's. When LumenStep's own packages are updated under a running session, the entry reads **Log out to finish updating** and offers **Log Out…**: apps opened from then on are the new ones, and the panel, the dock and apps already open change over at the next login. It is said once and put back silently when you sign in again before restarting. Dismissing it is remembered. The shell watches `/run/reboot-required`, which Debian writes, and `/usr/lib/lumenstep/version`, which a session reads when it starts (`desktop/update_notice.py`). `bash desktop/update-notice-test` plants a pending restart for a headless session, and [protection](../protection/README.md#while-someone-is-using-the-desktop) covers updates that install on their own.

Save your work before leaving. The shell checks participating native windows for pending edits and jobs. **Review** returns to the affected app. After resolving the problem, choose the action again. Apps without a session participant, including foreign apps, handle recovery themselves. A saved window layout does not guarantee their changes were saved.

System Settings → Power adapts automatically for laptops and AC-only desktops. On laptops it shows battery charge, live Watt draw, estimated time remaining or until full, battery health and cycle count, an optional polkit-authenticated **Limit charge to 80%** switch (`/usr/libexec/lumen-power-helper`) when kernel charge thresholds (`charge_control_end_threshold` / `charge_stop_threshold`) are supported, **Power mode** (`Power Saver`, `Balanced` and `Performance` via `power-profiles-daemon` or `tuned-ppd`; with TLP installed the row says that TLP sets it and where to change it), **Battery Saver** by hand or at `15%`, `20%` (default) or `30%`, what happens **At 5% battery** (`Suspend`, or `Suspend and keep a copy on disk`, which is logind's hybrid sleep), display and keyboard backlight sliders, **Stay awake** (`Off`, `Keep awake` to inhibit suspend, and `Keep awake and unlocked` to pause unattended idle locking and suspend, for 30 minutes, 1 or 2 hours, while AI agents work or until you turn it off), automatic `Keep Awake` toggles for active AI agents / Live Activities and AC-powered SSH sessions, and separate **On Battery** vs **Plugged In** rules for Wayland display blanking (`wlopm`), screen locking, idle suspend and lid-close behavior (including automatic clamshell docked mode when plugged in with an external display, implemented via dynamic `systemd-logind` inhibitor file descriptors without editing `/etc/systemd/logind.conf`). Click the top-panel Power indicator on either a laptop or desktop for quick **Stay awake** and duration controls, optional power-mode segments, display brightness (when hardware exposes a backlight) and **Power Settings…**, or right-click the indicator to open the full page directly. Explicit **Lock Screen** (`Super+L`) and sleep locks always take effect immediately and clear `Keep Unlocked`, and discharging to 10% clears unattended `Keep Unlocked` automatically. Preview and nested sessions remain read-only.

## Time zone

The installer sets the time zone once. Afterwards **System Settings → Desktop & Dock → Time zone** shows it by its everyday name with the time there, and **Change…** lists the country's time zones and finds any town, as the installer does. Search Settings for "time zone", "clock" or "travel" to reach it.

The change is made by systemd's own `org.freedesktop.timedate1` service (`SetTimezone`, with interactive authorization), so there is no LumenStep helper and no polkit rule. Debian's policy for `org.freedesktop.timedate1.set-timezone` asks for an administrator's password and remembers it for a few minutes. A member of the `sudo` group types their own password in the session's authentication dialog, under "Authentication is required to set the system timezone." The name is checked against the system's own zones before it is sent. If the dialog is dismissed or the password refused, nothing changes and the page says the time zone was not changed and which zone is still in effect.

Nothing needs signing out. The shell watches `/etc/localtime`, so a change made in Settings or with `timedatectl` reaches the panel clock, Date & Clock and widgets at once, and apps opened afterwards start in the new zone. Running LumenStep apps follow within a quarter of a second through the theme, which resets Foundation's and the C library's zone, redraws their windows and posts `NSSystemTimeZoneDidChangeNotification`. A time an app has already written into a list, such as a row's modification time, is corrected when that view next reloads. GTK, Qt and browser apps follow their own toolkits, and a program already running in Terminal keeps the zone it started with.

A preview or nested desktop cannot change the host's time zone: the row is shown without **Change…** and says to use the host computer. `bash desktop/time-zone-ui-test` drives the page and a whole headless session against a stand-in for the time service.

## Computer name

The installer names the computer from who it is for and what kind it is, such as `maya-laptop`. Afterwards **System Settings → About → Computer name** shows the name, and **Change…** asks for another: letters, digits and hyphens, at most 63, with a letter or digit first and last. Search Settings for "computer name", "hostname" or "rename" to reach it.

The change is made by systemd's own `org.freedesktop.hostname1` service (`SetStaticHostname`, with interactive authorization), so there is no LumenStep helper and no polkit rule. Ubuntu's policy for `org.freedesktop.hostname1.set-static-hostname` asks for an administrator's password and remembers it for a few minutes. A member of the `sudo` group types their own password in the session's authentication dialog, under "Authentication is required to set the statically configured local hostname, as well as the pretty hostname." The name is checked against the rule before it is sent. If the dialog is dismissed or the password refused, nothing changes and the page says the computer name was not changed and which name is still in use.

Nothing needs signing out or restarting. The service writes `/etc/hostname` and gives the running system the name at once. It leaves `/etc/hosts` alone, where the installer wrote the first name beside `127.0.1.1`: `lumenstep-shell` depends on `libnss-myhostname`, which answers for whatever name the computer has, so `sudo` and other programs that look the computer's own name up keep working. The old line is harmless and can be edited by hand. A shell prompt in an open terminal shows the new name in its next window, and other devices that remembered the computer by its old name, such as a saved SSH host, need the new one.

A preview or nested desktop cannot rename the host: the row is shown without **Change…** and says to use the host computer. `bash desktop/computer-name-ui-test` drives the page and a whole headless session against a stand-in for the hostname service, and `bash desktop/computer-name-test` renames a disposable container through the real service, polkit and PAM.

## Formats

Dates, the clock, the first day of the week, numbers, paper, units and money follow the place the computer is in, and the language stays English. The installer sets them from the country of the time zone, without asking: see [Formats](../docs/installer.md#formats) for the table and how it is decided. A system installed before this, or with `docs/install.sh`, keeps what it has.

### For one account

**System Settings → Desktop & Dock → Formats** shows whose formats the account has, with a date and a time written in them, and **Change…** asks one question: the country or region, with the one in use and the one the clock is in on top. The sheet shows what the highlighted country looks like before anything changes: a date, the time, a number, the day the week starts on and the paper. It never shows the name of a locale, and it never changes the language.

The choice belongs to the account, not to the computer, so nobody is asked for a password and nobody else's dates change. It is one small file, `~/.config/lumenstep-formats.conf`: the country and a locale name for each of the seven variables, from the same table the installer reads ([account_formats.py](../desktop/account_formats.py)). An account without the file has the computer's formats. What follows it, and when:

- **At once:** the panel, Date & Clock, notifications, widgets and every open LumenStep app. They read the file before the session's own variables ([clock_format.py](../desktop/clock_format.py), [LumenFormats.h](../kit/LumenFormats.h)), and the theme draws every window of an open app again when the file changes.
- **The next time they are opened:** apps written for other desktops, such as Firefox, LibreOffice, GTK and Qt apps and Terminal. They read `LC_TIME` and the rest when they start. The shell puts the account's names into the session's environment and the session bus's, and does so again at every sign-in. The sheet says this.
- **What the computer does for it:** those apps need the C library's data for each locale, and a country nobody chose before may not have it yet. The shell has the computer make it with `pkexec /usr/lib/lumenstep/desktop/region_formats.py make --country XX`. [org.lumenstep.formats.policy](../desktop/org.lumenstep.formats.policy) lets a person at the computer run exactly that without a password: it adds locales from the data the `locales` package installed, writes nothing else and takes nothing but a country. Away from the computer, as over SSH, it asks for an administrator. A locale that still cannot be used is not handed to any app, so nothing starts with a locale that fails. The desktop's own parts follow all the same, and the row says, under itself, that other apps keep the formats they had.
- **What the caller cannot do to it:** the helper runs as root for whoever asks, so it first puts back what a caller can set to stop a program half-way: the limits on file size, processor time, memory and open files, timers, and the signals a terminal sends. It writes the list of locales and their archive beside themselves and puts each in place in one step, so a run that is stopped at any moment, or a full drive, leaves the files it found. Its lock is `/run/lumenstep-formats.lock`, which only root can open, and it waits a minute for another run and no longer. The shell waits three minutes for the helper and then answers as if the computer could not, so the row never stays busy.

A Preview session keeps the choice in a file that goes with the session and writes nothing to a home folder. `python3 -B -m unittest desktop/test_account_formats.py` covers the file, what follows it and the policy. `bash desktop/formats-ui-test` drives the row and the sheet by keyboard and pointer with sample data, then runs the shell, the panel, the bridge and Settings together with stand-ins for the computer's locales and the helper. `bash desktop/formats-test` runs the helper with Debian's real locale tools and the real polkit in a disposable container: under limits on file size, with a terminal's signals, stopped for good at twenty moments, and with its lock held.

### For the computer

One step does it, and it stays on the installed system in `lumenstep-shell`:

```bash
sudo /usr/lib/lumenstep/region-formats apply --country GB        # or --zone Europe/London
/usr/lib/lumenstep/region-formats show                           # what is in effect, and whose
/usr/lib/lumenstep/region-formats show --country JP              # what a place would get
```

`apply` takes a time zone or a two-letter country, needs root and no network, and changes nothing but `/etc/locale.gen`, the locales made from it and seven variables in `/etc/locale.conf`: `LC_TIME`, `LC_NUMERIC`, `LC_PAPER`, `LC_MEASUREMENT`, `LC_MONETARY`, `LC_TELEPHONE` and `LC_ADDRESS`. `LANG` is left alone. Running it again with the same place changes nothing, and nothing is written unless every locale it needs can be used. It exits 0 when the formats are the place's, 3 when the place is not known and nothing was changed, 1 when it failed and 2 when it was asked wrongly, and prints the variables as `NAME=value` lines. The formats reach a session when it signs in, so sign out after changing them. Changing the time zone never changes them.

What follows them:

| | Follows the place | Does not yet |
| --- | --- | --- |
| Panel, Date & Clock, notifications, widgets | Day or month first, 12 or 24 hours, and the day the month grid starts on, through [clock_format.py](../desktop/clock_format.py) and the [table of locales](../desktop/formats-locales.tsv) beside it. The Weather widget's degrees follow `LC_MEASUREMENT`. | Dates in Assistant's answers, the dock's stacks, the console and **About This Computer** are still month first. |
| Print sheet | The paper it starts with is the table's for `LC_PAPER`: Letter in the United States, Canada, Mexico, Chile and the others that use it, A4 elsewhere. | |
| LumenStep apps | Every date, time and grouped number an app shows goes through the kit's [LumenFormats.h](../kit/LumenFormats.h), which reads the same table as the panel: Calendar (dates, the timetable's hours, event times, the week and the month from the place's first day, on screen and on paper), Files, Mail, Listen, Watch's guide, Reader, Preview, Camera, Recorder, Virtual Machines, Activity Monitor, Dictionary, Restore, Quick Insert, the time zone row of System Settings and the kit's date picker and version browser. **Clock format** decides 12 or 24 hours here as in the panel, and an open app follows a change within two seconds. What is typed is read as it is shown: Calendar's date fields show 25/12/2026 and read that, 2026-12-25 or 25 Dec 2026, and its hours are 1 to 12 with AM and PM or 00 to 23. Activity Monitor starts in Fahrenheit where `LC_MEASUREMENT` measures that way, until someone chooses a unit. | A number an app writes itself with a decimal point, such as a size or a duration, keeps the point, which every country in the table has. The entries Restore adds to the boot menu are written by the system on the United States' pattern. Foundation's own `NSLocale` is left alone and still follows `LANG`, so new code must use the kit and not `NSDateFormatter`. An app that is open keeps the formats it started with until it is opened again. |
| GTK apps | Dates through the C library, and the clock through the desktop's setting. | |
| Qt and ICU apps, browsers | They go by the locale's name and CLDR, which agrees with the table everywhere but `en_DK`: where the desktop and Terminal show 2026-12-25 (Japan, China, Sweden), these show 25/12/2026. | |
| Terminal | `date`, `ls` and every other program follow all seven variables. | |

`python3 -B -m unittest desktop/test_region_formats.py` checks the table and what is written. `bash desktop/formats-test` applies countries with Debian's real tools in a disposable container with no network and reads back a date, a time, a number, the paper and the money, then applies every country in the table.

## Network, audio and locking

Use the top-panel **Media Controls** popover or **System Settings → Sound** to choose the default output, microphone and webcam devices, adjust output volume (`0–100%`) and microphone input gain (`0–150%`, with a `100%` unity mark) and mute/unmute separately. Switching to a different unmuted output or changing output volume plays a brief confirmation chime pinned to that output. Playback monitors are excluded from microphone choices. Webcam enumeration reads V4L2 sysfs passively without opening `/dev/video*` hardware, filters out infrared biometric interfaces (including composite UVC cameras), persists personal selections to `~/.config/lumenstep-media.json` and requests WirePlumber's default video source when available. Some applications keep their own device selection.

Open the panel speaker (or **System Settings → Sound**) and choose **Test speakers** to walk through the selected output's discrete channels (**Left → Right → All speakers** on stereo, or **Front left → Front center → Front right → … → Subwoofer → All speakers** on surround) with musical chimes and spoken channel labels, choose **Test microphone** to check the selected unmuted input for up to nine seconds without saving, playing audio or changing gain, or choose **Auto-level** and speak normally to calibrate microphone input gain (`0–150%`) automatically above ambient room noise (**Esc** or silent timeout restores the starting level). Choose **Stop test** or close the panel to end a test early. Changing or muting the device, unplugging it or locking the session also ends the check. Both tests require a local PulseAudio-compatible service with a verifiable device identity.

In Files, **Space** previews a movie or song in place. Double-click a movie to open [Watch](../tv/README.md) or a song to open [Listen](../music/README.md). Select several audio files and press **Return** for a temporary queue. You can also run `lumen-watch "movie.mp4"` or `lumen-listen first.mp3 second.flac`. Choose **Open With** for a single use, or change **Audio** and **Video & streams** in **System Settings → Default Apps**.

[Listen](../music/README.md) plays local music, DRM-free audiobooks, podcasts and internet radio, and Services connects directly to personal Navidrome, Jellyfin and Audiobookshelf servers. Open Now Playing from the desktop sound menu for compatible media controls. Listen keeps the `lumenstep-music` package, launcher pins and saved data from Music. It uses the PulseAudio service and keeps the selected output during playback. To switch outputs, pause, select the new default and resume. Reconnecting a lost output leaves Listen paused.

[Watch](../tv/README.md) (`lumenstep-tv`, launched as `lumen-watch` or `lumen-tv`) plays local movies, M3U / M3U8 IPTV playlists, HLS and MPEG-TS streams, displays XMLTV program guides and records live streams to `~/Videos/Watch` while integrating with Now Playing and hardware media keys. Preview and offline demos use synthetic local channels only.

The network indicator keeps NetworkManager’s menu, including VPN and provider-specific choices. Choose **Network Settings…** at the end of the menu or right-click the indicator. If the applet is unavailable, clicking opens the page directly.

In an installed personal session, open **System Settings → Network**. The networks in reach appear by themselves, the one in use and the saved ones first, each with **Connect**, **Join…** or **Forget…** in its own row. **Search for networks** looks again and **Saved networks** lists every profile, also those out of reach, to forget one. New connections request a user-private profile. **Manage connections…**, for hidden networks and work or school sign-ins, is there when `nm-connection-editor` is installed.

Setup flows ask about the network through one helper, `/usr/lib/lumenstep/setup-network` from `lumenstep-shell`: is the computer online, which Wi-Fi networks are in reach, and join this one. The password arrives on its standard input. Its caller says who joins: the person signed in, whose network is saved for them alone as from the panel, or root, for the installer and for a first start before any account exists, where the network is saved for every account. See [Share a step between flows](../kit/README.md#share-a-step-between-flows).

The installed personal session shares the Linux network namespace, including local services and VPN routes. NetworkManager is optional. Its tray applet, Wi-Fi controls and profile editor require NetworkManager to manage the relevant interfaces. Network changes affect the whole machine and follow its existing authorization policy. The connectivity label reports NetworkManager’s assessment. A local route alone does not prove internet access.

APT normally installs the recommended NetworkManager packages, PipeWire’s PulseAudio service and WirePlumber. Review proposed changes before installing, especially if the machine already uses another network or audio stack.

Both installed sessions use swaylock on the login seat with Debian’s swaylock PAM policy. The Dusk lock screen shows a fixed number of dots for any nonempty password. Press Esc to clear or Enter to unlock. Check the Caps Lock warning and, when multiple layouts are configured, the active keyboard layout if your password fails.

The compositor package includes a private build of swaylock 1.8.6 with a custom Cairo indicator. Upstream handles the Wayland lock, password input and authentication. One small patch, `login/locker/refused.patch`, makes the password check report a try that the system turned away without asking for the password, so the lock screen can give the reason, such as the [wait after too many wrong passwords](../protection/README.md), in place of "Couldn’t unlock". Debian binary updates do not patch the private copy. Monitor upstream security fixes and update the source pin and checksum in `login/locker/build`, then rebuild both suites. After packaging, run `bash login/locker/test` to check the indicator with two isolated authentication policies, one that finds the password wrong and one that turns the try away. The disposable login VM also tests successful unlock.

The compositor keeps a locked screen locked when the locker crashes, so `login/lock` starts another one and keeps the desktop private until the right password. A request that finds the screen locked already succeeds, because sleep after an idle lock asks for it again. `bash login/locker/recovery-test` checks both with the real locker and compositor in a disposable container.

In the personal session, **Lock Screen → Lock after → Never** disables idle locking. Anyone at an unattended unlocked machine has access to your account. Manual locking and locking before sleep remain active. The session remembers the idle interval in `~/.config/lumenstep-idle`. The preview uses ten minutes. swayidle also requests a lock before sleep and on a logind lock signal. Confirm that locking works with your hardware, account and PAM policy before relying on it. Physical suspend and multiple displays are untested.

Nested windows cannot secure the host. Use your host’s screen lock. `./lumen personal` uses slirp4netns for outbound networking with host loopback disabled. It does not expose the host NetworkManager or audio socket. `./lumen desktop` and the installed preview keep applications offline.

## What APT installs

The desktop depends on the session, the [boot theme](#startup-and-shutdown), PAM and systemd login integration, D-Bus user sessions, polkit with a standalone MATE authentication agent, XDG tools, standard user directories, shared MIME data and the GTK desktop portal. The shell and Online Accounts depend on the desktop keyring and on the module that opens it with your sign-in password, so widget keys and account passwords have somewhere to go from the first sign-in and nothing asks you to set a keyring up. Debian 13's keyring alone falls short of that in an account's very first session: it makes the Login keyring from the password and names it to programs, but serves it only from the next sign-in ([Debian #1035061](https://bugs.debian.org/1035061), fixed in gnome-keyring 48.0-5, which Debian 13 does not have). Both packages therefore install [a setting](gnome-keyring-daemon.conf) for the keyring's own systemd user unit, `gnome-keyring-daemon.service`, that starts its Secret Service when a program first asks for it, by which time signing in has made the keyring. The setting applies to every account on the computer and can go once Debian 13 has the fix. An account that signs in without typing a password has no Login keyring; the first key it saves asks for a keyring password instead. Standard directories are initialized inside the personal profile. The minimal session retains its own smaller set of requirements.

[Virtual Machines](../virtual-machines/README.md) is a separate, optional package. It depends on the matching runtime, Bubblewrap, Python, CA certificates for verified installer downloads, the PulseAudio client library for guest playback, QEMU utilities, and QEMU plus UEFI firmware for both amd64 (OVMF) and arm64 (AAVMF). On amd64 it also installs polkit, Btrfs, EFI and disk creation tools for [Clone This Computer](../virtual-machines/README.md#clone-this-computer). Installing it enables the VM commands in Lumen and Desktop MCP. The desktop metapackage leaves QEMU out.

With APT’s default settings the [recommendations](recommends) also cover the following groups.

| Group | Packages and services |
| --- | --- |
| Network, web and authentication | NetworkManager, Wi-Fi support, BlueZ Bluetooth support and GNOME Web (unless Firefox, Chromium or another web browser is already installed) |
| Store | Snap (`snapd`) and Flatpak (`flatpak`). Adding Flathub is a separate choice. `fwupd` for the **Devices** page, which is also how Ubuntu delivers Secure Boot certificates and revocations |
| Audio | PipeWire audio or PulseAudio, WirePlumber, RTKit, ALSA utilities and volume controls |
| Printing and discovery | CUPS, IPP over USB, the CUPS bindings and polkit helper behind **System Settings → Printers**, a **PDF** printer that saves to `~/PDF`, Debian’s printer drivers for older models, Avahi and mDNS |
| Storage | UDisks, udiskie, GVfs backends, FUSE, xorriso for writing discs, and dosfstools and wimtools for USB drives that install Windows |
| Laptop power | UPower and power profiles (`power-profiles-daemon` or `tuned-ppd`), with an alternative for existing TLP setups |
| Appearance and media | Debian desktop artwork, Noto fonts, GStreamer base, good, bad and ugly plug-ins, PulseAudio output and libav |
| Casting | Fraunhofer's AAC-ELD encoder (`libfdk-aac2t64`), the form a television takes a mirrored screen's sound in over AirPlay. Debian keeps it in non-free, so APT passes over it unless that section is enabled, as it is on a system installed from the ISO. Without it the screen is mirrored and its sound stays on the computer |

Use `apt -s install` with the file list below to inspect the plan. Add `--no-install-recommends` to skip optional packages. Installing daemons can enable machine-wide services. With the recommended packages, udiskie handles removable storage and GVfs provides access to mounted shares. The full desktop recommends Lumen Greeter when no display manager is installed. Installing the greeter package explicitly changes the greetd service command via a systemd drop-in. Leave this package out to retain your current greetd configuration. The SDDM theme remains optional. The minimal session leaves login setup to you.

## Build and test

Run `./lumen packages` to build the Debian 13 packages into `build/packages/` and `./lumen session-test` to install them and sign in inside a disposable VM. Packages are compiled on Debian 13 for the build machine’s architecture. Hosted builds compile and test amd64 and arm64 natively on separate runners. ProjectCenter and Interface Builder ship as private builds under `/usr/lib/lumenstep/local/lib`, with no dependency on Debian's `projectcenter.app` or `gorm.app` packages.

Debian 13 is the only supported release. Debian Sid packages ended with 0.9.0-2, and later releases publish no `apt/sid` repository. Sid moved to a newer GNUstep than these binaries are built against, so they no longer install there.

Each build also writes a portable package bundle named `build/lumenstep-resolute-<version>-<arch>.tar.gz`, where `<arch>` is `amd64` or `arm64`. Extract only the matching bundle, enter its directory and run `sha256sum -c SHA256SUMS` before following the local install steps. Those checksums detect corruption. They do not authenticate the publisher. APT still needs access to the Ubuntu 26.04 LTS repositories.

To test the full recommended package set in a clean disposable container after building, run `bash login/test-defaults`. This downloads and installs Debian dependencies inside the container and checks for unwanted desktop and login manager packages. `bash login/test-keyring` needs no packages built: on a bare Debian that runs systemd, with greetd's sign-in rules, only the keyring packages the shell depends on and the keyring setting, it signs a disposable account in with its password and saves a widget key in the Login keyring that sign-in opened, in the account's first systemd user session and again in its second. The account then changes its own password with `passwd` on a terminal, which is what System Settings → Users starts: the keyring takes the new password with it, the next sign-in opens it and what was saved is still there. A password that an administrator sets from outside does not do that. The keyring keeps the old password and stays shut at the next sign-in until the person types the old one, and the test checks that too, so that it can tell the two apart. An account with no password gets no Login keyring and is asked nothing. `first-start/vm-test.py` and `./lumen iso-test install` check the same first session at the real sign-in of an installed system.

Run these from the checkout on an amd64 or arm64 Linux machine with rootless Podman, dpkg and Python 3. The VM tests require amd64.

```sh
./lumen packages
./lumen session-test
```

The first command writes local packages under `build/packages/` without installing anything. The second rebuilds them and requires QEMU for x86-64, e2fsprogs, GnuPG, dpkg-dev and gzip. KVM is recommended. The Debian image build needs internet access. The guests use a restricted QEMU network for DHCP and a virtual audio sink. They cannot reach the public internet and use cached Debian packages. Allow several GB for images and the sparse disk in `build/login/`.

The VM checks the default AppKit shell, including drag reordering and recovery. For a clean account without an old profile, run `LUMEN_TEST_FRESH=1 ./lumen session-test`. This checks navigation from home to the filesystem root and Documents, then signs in to Preview and checks filesystem and network isolation.

The minimal guest also creates two simulated Wi-Fi radios with the kernel’s `mac80211_hwsim` module. One runs a private WPA2 access point. The other joins using the active test account on the system bus, checks its DHCP address and verifies that the saved profile belongs to that user. The test uses only guest devices and a disposable password.

The full desktop test checks APT’s default installation plan, installs with recommendations disabled, and saves a Markdown edit, adds a contact and changes the wallpaper. It signs in again to verify those changes. The test makes a temporary signing key and an additional package, `lumenstep-archive`, for a read-only local repository. Two fresh snapshots install it, reject a modified index, refresh the signed repository and ask APT for one profile with recommendations disabled. The test invokes the session entry through greetd on tty7, checks for XWayland, captures the desktop, launches each available dock app in the full profile, selects **✦ → Log Out**, checks the original GTK settings and purges the LumenStep packages. Logs and screenshots are under `build/login/`. The full-session capture in `build/login/login-desktop.png` supplies the README image at `docs/screenshots/login.png`. The temporary key is discarded. Never publish the test repository.

## Install local builds on Debian

Copy the contents of the matching package directory into an empty directory on the target machine with a Wayland-capable display manager, systemd-logind and working graphics. From that directory, run `sudo apt update` and choose one command in Bash.

```bash
# Minimal session
sudo apt install ./lumenstep-{session,compositor,shell,runtime,theme}_*.deb

# Desktop with standard applications
# On a minimal Debian system, include ./lumenstep-greeter_*.deb
# in the same command below if you need a graphical login.
sudo apt install ./lumenstep-{desktop,boot,session,accounts,compositor,shell,runtime,theme,calendar,contacts,controls,files,mail,store,editor,preview,reader,recorder,music,tv,camera,fonts,activity,calculator,dictionary,chess,terminal,welcome,inference}_*.deb

# Optional tools after installing the desktop
sudo apt install ./lumenstep-{developer,projectcenter,interface-builder,kit-dev}_*.deb
# Optional Virtual Machines app and command API
sudo apt install ./lumenstep-virtual-machines_*.deb
```

Select **LumenStep** for a personal login or **LumenStep (Preview)** to explore fictional data. The packages leave the default session unchanged. Log out before removing the desktop. Run `sudo apt purge '?name(^lumenstep-)'` to remove all LumenStep packages, including the optional repository configuration. Review the proposed changes first.

| Package | Contents |
| --- | --- |
| `lumenstep-session` | Login entries, seat launcher and optional isolated preview |
| `lumenstep-accounts` | Online Accounts service, GOA and Evolution, mail protocols and rclone mounts |
| `lumenstep-google` | Optional standalone Google SDK client for developers |
| `lumenstep-compositor` | Private labwc and patched wlroots |
| `lumenstep-shell` | Panel, application menus, dock, [Lumen console](../docs/console.md) (`lumen`), Assistant (`Super+A`), Desktop Widgets & Create My Widget (`Super+W`), Desktop MCP (`lumen-mcp`), Actions (`Super+/`), Voice Dictation, wallpaper, decorations, screenshot/screencast applet and sample data |
| `lumenstep-runtime`, `lumenstep-theme` | GNUstep Wayland backend, color emoji, pasteboard, unified headers, menus, [AT-SPI accessibility](../DESKTOP.md#native-gnustep) and Lumen |
| `lumenstep-files`, `-calendar`, `-contacts`, `-mail` | Standalone first-party `LumenFiles`, `LumenCalendar`, `LumenContacts` and `LumenMail` (connected accounts and local stores/mboxes) |
| `lumenstep-editor` | Editor for plain text, source code and Markdown |
| `lumenstep-music` | Listen audio player, music library, podcasts, audiobooks and radio |
| `lumenstep-tv` | Watch movie and IPTV player, XMLTV program guide and live MPEG-TS recorder |
| `lumenstep-recorder` | Voice memos and dual-channel local meeting transcripts |
| `lumenstep-controls`, `-store` | Controls gallery and Store |
| `lumenstep-boot` | GRUB menu and Plymouth startup, restart and shutdown screens required by the full desktop |
| `lumenstep-greeter` | GNUstep login on Wayland using greetd and the system PAM policy |
| `lumenstep-restore` | Optional [saved copies of the system](../restore/README.md) with snapper, and Restore LumenStep in the desktop and the GRUB menu. Installed by the [ISO](../docs/installer.md). Does nothing unless `/` is the `@rootfs` subvolume of a Btrfs drive with `@snapshots` at `/.snapshots` |
| `lumenstep-inference` | [On-Device Assistance](../docs/local-models.md#on-device-assistance) uses this package for writing and meeting Actions. The shell provides topic search and notification summaries on both architectures without a model. Recommended CPU and Vulkan runtime with image support for [on-device models](../docs/local-models.md). Download SmolVLM and its projector together in Settings. No weights are bundled. |
| `lumenstep-inference-openvino` | Experimental Intel NPU plug-in for [on-device models](../docs/local-models.md#intel-npu-experimental) on amd64 only. Install separately on machines with a working Intel NPU driver, then run **Optimize**. |
| `lumenstep-inference-snapdragon` | Experimental [Hexagon and Adreno](../docs/local-models.md#snapdragon-on-linux-arm64-experimental) worker for qualifying Linux arm64 systems. Build locally from a verified upstream archive. Excluded from release bundles and APT. |
| `lumenstep-inference-ryzen` | Experimental [Ryzen AI](../docs/local-models.md#amd-ryzen-ai-experimental) runtime for amd64 PCs with XDNA 2. Install separately, download the extra Qwen 3 files in Settings, then run **Optimize**. |
| `lumenstep-protection` | Optional [protection for the whole computer](../protection/README.md): a 30-second wait after five wrong passwords at the sign-in screen, the lock screen and `sudo`, and updates installed on their own: Debian's security updates and LumenStep's own packages. Installed by the [ISO](../docs/installer.md). It changes Debian's sign-in rules through `pam-auth-update`, depends on `unattended-upgrades` and adds LumenStep's archive to what that installs |
| `lumenstep-first-start` | Optional [first start](../first-start/README.md) for a computer set up for someone else: its owner makes the account before anyone has signed in, and is signed in. Installed by the [ISO](../docs/installer.md). Does nothing unless the installer left its marker and the computer has no account |
| `lumenstep-welcome` | [Welcome](../docs/welcome.md), offered once at an account's first sign-in: a Wi-Fi network where the computer is offline, a picture, online accounts, the assistant and an offer to send a hardware report, shown whole first, then a page on finding your way around. Every step can be skipped and lives in System Settings or in Welcome |
| `lumenstep-sddm-theme` | Optional SDDM greeter with Dusk artwork, keyboard and session selectors |
| `lumenstep-desktop` | Metapackage for the session, GNUstep applications, and Qt/GTK Wayland integration |
| `lumenstep-terminal` | Terminal using the session’s home and shell, included in both metapackages |
| `lumenstep-developer` | Developer metapackage for the session, Terminal, ProjectCenter, Interface Builder, build tools and headers |
| `lumenstep-projectcenter` | Private ProjectCenter 0.7.0 build with LumenStep interface, sample, form and visual app templates |
| `lumenstep-interface-builder` | Interface Builder visual `.gorm` designer (based on Gorm 1.5.0, replacing `lumenstep-gorm`) and Fieldnotes sample |
| `lumenstep-kit-dev` | Optional [LumenKit development headers](../kit/README.md) for appearance, forms, layout and tokens |
| `lumenstep-archive` | Optional APT source and dedicated public key |

The minimal session can start with no dock applications. Add application packages to extend it. The patched libraries live under `/usr/lib/lumenstep`. Only Preview requires unprivileged user namespaces.

### Local developer upgrades

From the checkout root, `./lumen console` opens the [interactive console](../docs/console.md#developer-tools). Use `/dev local-packages` to build, `/dev local-install` to preview and `/dev upgrade-local` to explicitly start the upgrade. The commands below also work directly.

To test work-in-progress changes directly on a Debian workstation already running LumenStep without bumping `login/version`, tagging or publishing a release, build locally suffixed packages and upgrade your installed `lumenstep-*` packages and their required dependencies.

```bash
# 1. Build packages with an automatic UTC timestamp suffix
#    (e.g. 0.6.5-2+local.20261216.160500) and print the APT command.
./lumen local-packages

# 2. Preview the exact sudo apt install command again at any time:
./lumen local-install

# 3. Apply the local upgrade (APT still shows the plan and asks to confirm):
./lumen local-install --apply
```

How it works and useful options:

- **Version ordering and release safety:** `login/suite` appends `+${LUMEN_LOCAL_SUFFIX}` to the version, leaving `login/version` untouched. Because `0.6.5-2 < 0.6.5-2+local.YYYYMMDD.HHMMSS < 0.6.5-3`, each local build upgrades cleanly over the previous one while the next published release (`0.6.5-3` or `0.6.6-1`) still replaces it via normal `sudo apt update && sudo apt upgrade`. `LUMEN_LOCAL_SUFFIX` accepts letters, digits, `.` and `+` (no hyphens `-`), and `login/sign-release` refuses to sign builds when it is set. Local builds also skip creating a `.tar.gz` bundle unless `LUMEN_BUNDLE=1` is set.
- **Installed-set filtering:** `./lumen local-install` starts with packages in state `install ok installed`, includes new required LumenStep dependencies, skips `lumenstep-archive` (managed by the signed repository) and leaves out uninstalled optional packages such as `lumenstep-xwayland`, `lumenstep-sddm-theme` or `lumenstep-developer`. Pass `--extra developer` (repeatable) to add an optional locally built package.
- **Custom suffix:** Override the automatic timestamp with e.g. `LUMEN_LOCAL_SUFFIX=local.dockfix.1 ./lumen local-packages`.
- **Roll back to the published archive:** Run `sudo apt update`, then preview or execute the downgrade back to the base version in `login/version` (or another published version with `--version`):
  ```bash
  ./lumen local-install --rollback
  ./lumen local-install --rollback --apply
  ```
- **Applying changes and safety notes:** Quit and reopen individual applications after app-only edits. Log out and sign back in for changes to `lumenstep-shell`, `lumenstep-theme`, `lumenstep-runtime`, `lumenstep-compositor` or `lumenstep-session`. Test risky compositor, session or greeter edits in `./lumen desktop`, `bash login/greeter/test` or `./lumen session-test` first, and keep a fallback TTY (`Ctrl+Alt+F3`) in mind on your primary machine. If your checkout is under a private (`0700`) home directory, APT may print a harmless `Download is performed unsandboxed as root ... couldn't be accessed by user '_apt'` notice before installing normally.
- **Unit tests:** Run `PYTHONPATH=login python3 -B -m unittest login/test_local_install.py` to check suffix validation, Debian version ordering and package selection without touching host packages.

### Logs and crashes

The installed session keeps its output in `~/.local/state/lumenstep/logs`, with a `latest` link and the five newest sessions. `session.log` holds compositor, shell and Python output, and starts with any profile the sign-in screen could not read. Apps opened by the shell get one file per launch, such as `Files-143210.log`, so reopening a crashed app keeps the earlier output. The directories are readable only by your account, but can contain names and paths from your documents. Remove personal details before sharing them. Preview logs are deleted at logout. Run `PYTHONPATH=desktop python3 -B -m unittest login/test_session_logs.py` to check retention and fallback.

Release and local packages already include debug information, with optimization unchanged. A separate debug build is not needed for stack traces. To record crashes on a development machine, install the tools, then log out and back in:

```bash
sudo apt install systemd-coredump gdb
coredumpctl list
DEBUGINFOD_URLS=https://debuginfod.debian.net \
    coredumpctl debug PID --debugger-arguments="-batch -iex 'set debuginfod enabled on' -ex 'thread apply all bt'"
```

The debuginfod server supplies symbols for Debian libraries such as GNUstep and GTK. The first lookup can take a minute or two. The server receives build IDs, not the core. Local apps resolve without it. Core files contain the app’s memory, including any open mail or contacts. Keep them local and never attach them to an issue. The greeter and screen locker disable core files because they handle passwords.

## Application appearance

The installed desktop publishes its light/dark preference, GTK theme, `LumenStep` icon theme (inheriting Adwaita and hicolor) and unified trailing window button layout (`:minimize,maximize,close`) to the account’s shared dconf database, preserving explicit third-party icon theme overrides. Other desktops using the same keys can see these changes. The session restores the prior GTK theme, icon theme and button layout and removes its runtime toolkit overlay on normal logout. GTK 3 and 4 themes and symbolic `window-*-symbolic` icons live under the session runtime directory so standard GTK and Libadwaita header bar buttons use the same symbols as the compositor without rewriting `~/.config`. Qt 6 uses qt6-gtk-platformtheme to read GTK colors.

The default interface family is Google Sans Flex, with a display cut for larger headings. Fonts & Text Size preserves saved families, including Inter. Choose Google Sans Flex there to adopt the new family without changing Terminal. **Restore font defaults** resets both. The session advertises the selected family in GTK CSS and runtime GTK settings for clients such as Qt 6 with qt6-gtk-platformtheme. This leaves the account’s shared font setting alone. Applications with their own styles or custom window frames may ignore them.

The GTK portal backend provides the color preference over the standard Settings interface. Browser tests use independent temporary profiles. With default recommendations, the full desktop installs GNOME Web unless Firefox, Chromium or another web browser is already present. A stock Ubuntu desktop has Firefox as a snap, which Ubuntu’s `firefox` package installs, so nothing is added there.

## Signed APT updates

On Debian 13 (amd64 or arm64) with curl, [review the installer](https://lumenstep.org/install.sh) and run

```bash
curl -fsSL https://lumenstep.org/install.sh | bash
```

The script verifies and installs the LumenStep archive key and APT source, refreshes APT and asks you to confirm the desktop installation. Updates arrive through APT. If curl is missing, run `sudo apt install curl ca-certificates` first.

For a minimal Debian installation, leave desktop environments unchecked in the Debian installer. With default recommendations and no existing display manager, the 0.7 packages install Lumen Greeter on Wayland using greetd. The published 0.5 packages use themed SDDM with Xorg for login. Reboot after a fresh install, then select **LumenStep**. If you already have a Wayland-capable login manager, log out and select the session there.

The installer checks a pinned public key hash, verifies the signed checksum manifest with Debian's sqv, then checks the bootstrap package before invoking APT. Inspect the script before running it. Its initial trust depends on HTTPS and the website. The primary fingerprint is `A4D0 7B46 EB6B 3BF7 59ED 07DC A014 6580 8DB3 9D93`. Compare it over an independent trusted channel.

The archive package installs a Deb822 source in `/etc/apt/sources.list.d/lumenstep.sources` with `Signed-By: /usr/share/keyrings/lumenstep-archive.gpg`. Purge `lumenstep-archive` to remove the source and key. Local bundle installs leave APT configuration alone.

The release workflow uses [sign-release](sign-release) and [archive](archive) to build the signed flat repository for Debian 13, covering both architectures. Architecture-independent packages come from the amd64 build. The Pages workflow deploys the latest signed release alongside the website. See [release recovery](../docs/recovery.md) for signing and key rotation.
