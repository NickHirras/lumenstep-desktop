# The live ISO, installer and saved copies

One ISO starts LumenStep from a USB drive. The desktop is usable at once, and **Install LumenStep** in its dock puts the same system on the computer's own drive. The installed system keeps saved copies of itself and can go back to one, also when the desktop won't start.

This page is for people working on it. It covers the build, the design, the drive layout and the tests. [Setup flows](hig/workflows.md#setup-flows) in the HIG is the standard the screens follow.

## Build and test

```bash
./lumen iso                 # build/iso/lumenstep-<version>-<arch>.iso, with .sha256 and .buildinfo
./lumen iso-due             # does the next release need a new ISO?
./lumen iso-test            # every scenario below, in QEMU with Secure Boot on
./lumen iso-test restore    # one scenario
./lumen iso-test beside     # the scenarios that share a drive with Windows or Ubuntu
./lumen iso-test updates    # the installer updating itself, from an archive made for the test
./lumen installer-test      # the installer app alone, against stand-in helpers, no VM
```

`./lumen iso` needs Podman and network access. `./lumen iso-test` also needs `qemu-system-x86` and `ovmf` (on amd64) or `qemu-system-arm` and `qemu-efi-aarch64` (on arm64), plus `qemu-utils` and `tesseract-ocr` on the host. The `beside` scenarios need `xorriso` and `curl` as well: `iso/media.py` downloads Microsoft's Windows 11 evaluation disc (7 GB) and an Ubuntu cloud image, checks each against a pinned digest, and sets both up on virtual drives the first time they are needed. That takes about half an hour for Windows, once. The system on the ISO is compressed with xz, which keeps each ISO compact. Set `LUMEN_ISO_LEVEL=6` for zstd at that level: a faster, larger image while working on it.

The build is one command and its inputs are pinned:

- Ubuntu packages come from the Ubuntu 26.04 LTS (`resolute`) archives (`iso/Containerfile.live`), and `iso/snapshot` records the build's timestamp.
- LumenStep packages are built from the checkout by the usual package build, with `LUMEN_INSTALLER=1` adding `lumenstep-installer`.
- File times and the ISO's identifiers come from the snapshot date. `squashfs` and `xorriso` run with fixed orders and times. The startup image is made with that date too, and the day each system account was created is set to it.
- Nothing made at random during the build is kept. Debian's self-signed certificate (`ssl-cert`) is removed from the image, and the installer makes each installed computer its own.
- `build/iso/<name>.iso.buildinfo` records the commit, the snapshot date and the hash of every LumenStep package that went in.

The same checkout, packages and snapshot give the same ISO, byte for byte, also when the live system is rebuilt from nothing. To check that after changing the build, make the ISO twice without Podman's layer cache and compare the two `.sha256` files:

```bash
./lumen iso && cp build/iso/*.sha256 build/first.sha256
LUMEN_ISO_PACKAGES=keep BUILDAH_LAYERS=false ./lumen iso && cmp build/iso/*.sha256 build/first.sha256
```

The ISO supports amd64 and arm64 UEFI systems (including Apple Silicon Mac VMs). Not every release has one. The [Live ISO workflow](../.github/workflows/iso.yml) builds both architectures from a published release when it is [started by hand](recovery.md#publish-an-iso), and https://lumenstep.org/iso/ leads to the newest. Every release has the installer package on both architectures: each package build makes `lumenstep-installer`, and each release's archive carries it, so that a USB drive can [update its installer](#updating-the-installer).

## What is on the ISO

| Part | Source | Notes |
| --- | --- | --- |
| Startup | Ubuntu's signed shim, GRUB and kernel, unmodified | Secure Boot works with the keys every PC ships with (`EFI/ubuntu`). Nothing is enrolled. |
| Live system | `live-boot`, one squashfs | Runs from memory and the USB drive. Uses no swap and mounts no internal drive. |
| Desktop | The same `lumenstep-*` packages as the APT archive | Signed in as a temporary `live` account with no password. |
| Browser | Epiphany (or Firefox / Chromium) | Pinned beside Files in the dock. |
| Installer | `lumenstep-installer`, for the USB drive only | The app, its helpers and the engine configuration. Removed from the installed system. The archive carries it for one purpose: a USB drive [updating its installer](#updating-the-installer). |
| Saved copies | `lumenstep-restore` | See [restore/README.md](../restore/README.md). |
| Protection | `lumenstep-protection` | A 30-second wait after five wrong passwords, and updates installed on their own: Ubuntu's security updates and LumenStep's own packages. Neither runs from the USB drive: its account has no password, and `lumenstep-installer` holds the update timers back. See [protection/README.md](../protection/README.md). |
| First start | `lumenstep-first-start` | For a computer set up for someone else: at the first start the owner joins a network, checks the time zone, gives a name and a password, and is signed in. Does nothing without the installer's marker, which the installer leaves when someone chooses [**Set Up for Someone Else**](#setting-up-for-someone-else). See [first-start/README.md](../first-start/README.md). |
| Updates | Ubuntu's archive and `lumenstep-archive` | An installed system updates from Ubuntu's archive and from LumenStep's signed archive (`https://lumenstep.org/apt/resolute/`), each day and without asking. Nothing restarts or logs anyone out: the desktop says once when a restart or a new login finishes an update. The build checks the archive key against the pinned SHA-256 in `iso/build`. |

## Design

The installer is a native LumenKit app over a proven engine. It never arranges a drive or installs a boot loader itself.

```
Install LumenStep (installer/app, GNUstep)       asks one question per page, runs as the live user
   │  JSON lines over a pipe, password on stdin only
engine (installer/engine/engine, Python, root)   checks the request, holds one lock, keeps the log
   │  starts, out of sight
Calamares 3.3.14 from Ubuntu                     does all the work with its stock modules
   └ lumenpilot (installer/engine/Pilot.cpp)     stands in for Calamares' pages: hands it the answers,
                                                 reports progress and the outcome
```

Calamares was evaluated first, as asked, and chosen: it is in Ubuntu 26.04 LTS, its partition module is the KDE Partition Manager core that Ubuntu and many other systems ship, and its job list covers everything from the layout to the signed boot chain. Its own pages do not meet the brief (they speak of partitions and mount points), so it runs with `QT_QPA_PLATFORM=offscreen` and LumenStep draws every screen. `lumenpilot` is the one piece of C++: a Calamares view module, built against Ubuntu's Calamares in `installer/Containerfile.engine`, that takes the place of the stock `partition` pages. It calls the same core functions the stock pages call. The ISO build fails if the Calamares on the image is not the version the module was built against.

To install beside another system the same division holds. `lumenpilot` asks Calamares whether the other system's volume can give up room and how much, and when told to, has Calamares shrink it and lay LumenStep out in the space: the steps Calamares' own "install alongside" page takes. Whether it is safe to touch that volume at all is the engine's to answer before anything is asked of Calamares, and it answers with the tools each system ships for the purpose, none of which writes: `ntfsresize --info`, the first block of `hiberfil.sys` and `ntfs-3g.probe --readwrite` for Windows, `dumpe2fs -h` for ext4, `blkid` for a sleeping Linux, and a read-only look at the startup volume for whose startup programs it holds. `installer/engine/test_engine.py` runs those looks on scratch images and checks that not one byte of an image changes. `./lumen installer-test` runs it with this machine's tools, and `./lumen iso` runs it inside the live system it has just built, where a missing tool or a failed check stops the build.

Calamares names the systems on a drive with `os-prober`, which cannot name a Linux kept inside a Btrfs volume (Fedora, openSUSE, LumenStep itself) or behind a LUKS password. The app still counts it as a system, called Linux, when two things are true: the drive's startup volume holds a startup program that is neither Windows' nor the fallback any drive may carry, and the drive has a volume in a form only Linux uses. The drive then gets the same question as any other. Keeping the system stops on the page for a drive that cannot be shared, and the confirmation to erase says that Linux goes with everything else.

The engine's reports are `probe`, `started`, `progress`, `failed` and `done`. A `failed` report says what is known about the drive: `untouched`, `changed` or `unknown`. The app only ever says "nothing on your drive was changed" for `untouched`.

### The flow

| Page | Decision | Default |
| --- | --- | --- |
| Welcome | Install, or keep exploring | Install |
| Language | Shown when the app has more than one translation. English only today. | |
| Keyboard | Layout, with a field to try it | The live session's layout |
| Internet | A Wi-Fi network, or a network cable: the page notices one being plugged in and offers **Continue**. Skipped when already online. With no network it says so and goes on. | |
| A newer installer | Shown only when the computer is online and LumenStep's archive holds a newer installer that fits this USB drive: update it now, or not now. | Update Installer |
| Name | Full name. The sign-in name is proposed and can be changed. **Set Up for Someone Else**, beside **Continue**, is the other answer: the computer is not for the person installing it. See [Setting up for someone else](#setting-up-for-someone-else). | |
| Password | Twice. Not asked for a computer that is set up for someone else. | |
| Time zone | Online, one page asks whether the estimated time zone is right, and shows the time there when the clock has been set from the network. Offline, or after **Change Time Zone**, a search page lists the country's time zones and finds any town. See [Time zone](#time-zone). The country the zone belongs to also decides the [formats](#formats), without a question. | The estimate. Offline, the keyboard's country when it keeps one time |
| Drive | Which drive, described by brand, size and what is on it | The only usable drive |
| Keep what's there? | Shown when the drive holds another system: keep it and install beside it, or replace it | Keep it |
| Share the drive | How the space the other system isn't using is divided: evenly, more for LumenStep, or more for the other system. Skipped when there is room for only one of them. | Evenly |
| Confirm | Names the drive and exactly what will be erased. **Erase and Install** is the page's one red button and answers a second after the page appears. When the drive is shared, the page says how much the other system shrinks and that nothing is erased, and **Make Room and Install** is accent, not red. For someone else, a last line says that no account is made now. | **Go Back**, which holds focus, Return and Escape |
| Installing | Nothing to decide. The desktop stays usable. | |
| Done | Shut down now, or later. The computer turns off instead of restarting, so the USB drive comes out while nothing runs from it, and the next start is the installed system. For someone else, the page says the computer is ready to hand over and what its first start asks. | Shut Down |

Every way the flow can stop has its own page with what happened, what to do next and **Save Details…**. The saved report holds the engine's log and what the engine found, with serial numbers and password hashes removed.

### Setting up for someone else

A computer is often installed by one person for another: a parent, a friend, a shop. Then the installing person's name and password are the wrong ones to ask for. **Set Up for Someone Else** on the Name page says so in one press. No name and no password are asked, the rest of the flow is the same, and the last page says the computer is ready to hand over. At its first start the installed system asks its owner for a network, the time zone, a name and a password, and signs them in: see [first-start/README.md](../first-start/README.md).

- **Where.** It is a button on the Name page and not a page of its own, because it is an answer to that page's question. **Continue** keeps Return. Typing a name and pressing **Continue** afterwards takes the choice back, and a name or password typed before the choice stays in its field and out of the request.
- **Only when the installed system can ask.** The button is there when the system on the USB drive holds `lumenstep-first-start`. The engine looks into the image that will be copied (`/run/live/rootfs/filesystem.squashfs`), not into the running session, because an installer that [updated itself](#updating-the-installer) may be newer than that image. A USB drive made before first start existed never shows the button.
- **What is kept from the installer.** The keyboard, the time zone and with it the formats, and the drive. First start does not ask for a keyboard again: it reads the one written to `/etc/default/keyboard`, and so does the owner's desktop, where **System default** under **System Settings → Input Devices** means that layout.
- **What is not.** A Wi-Fi network joined while installing is not saved on the new system. The network and its password are the installing person's. When one was joined, the last page says so.
- **The computer's name.** With nobody to name it after, it is named for what it is: `lumenstep-laptop`, `lumenstep-desktop`, or `lumenstep-computer` when the hardware does not say (`LMAccountComputerName` with no sign-in name). First start keeps the name, and [System Settings → About](../login/README.md#computer-name) changes it later.
- **What the engine does.** The request carries `"account": "first-start"` and, under `user`, only the computer's name. The engine starts Calamares with settings of its own for that run, made from the usual ones without the `users` step, which makes the account, and without `networkcfg`, which copies the session's networks. It refuses when the settings do not have exactly those steps to leave out. `installer/engine/finish` then does what `users` did besides: the computer's name in `/etc/hostname` and `/etc/hosts`, and a root account nobody can sign in to. Administrators are the members of `sudo` by Debian's own rule in `/etc/sudoers`, and the groups an account joins are all Debian's, so first start finds both.
- **The marker.** `finish` writes `/var/lib/lumenstep-first-start/pending` as [first start reads it](../first-start/README.md), before the first saved copy is made, and then asks the package's own `helper armed` inside the new system. If first start would not run, the installation fails there and says so.
- **Never a computer nobody can sign in to.** The app does not offer the choice, the engine refuses the request before it touches the drive (`no-first-start`), and `finish` fails the installation, each on its own, when the installed system could not ask its owner for an account.

### Updating the installer

The installer changes more often than the system it installs, and a USB drive may be months old. So once the computer is online, the app asks LumenStep's archive whether it holds a newer `lumenstep-installer` than the one on the USB drive. If it does, one page offers it before the name is asked: **Update Installer** (the default) or **Not Now**. Updating replaces that one package in the running live system, which lives in memory. The USB drive is not written to, and the system copied to the computer's drive is still the one on the USB drive.

Nobody sees any of this unless there is something to offer. Offline, nothing is asked. A check that fails for any reason is a line in the saved details and nothing else.

```
Install LumenStep                       starts the check when it finds a connection, at most once per run
   │  JSON lines over a pipe
installer/app/update check              as the live account: asks the archive, changes nothing
installer/app/update apply              as root, after Update Installer: installs that one version
   └ apt-get, with a source and settings of the helper's own
```

- **When.** The check starts as soon as the network helper reports a connection, which is usually while the welcome page is still up, and it is given `LIUpdateCheckLimit`, 6 seconds. The helper gives the archive 5. The flow only waits for the remainder of that time, on the page before the name, and only if the answer has not come. One check, one offer and one update per run.
- **Trust.** APT does the fetching and the verifying. The helper hands it one source: the address in `/etc/apt/sources.list.d/lumenstep.sources`, which must be HTTPS, and always `/usr/share/keyrings/lumenstep-archive.gpg` as the only key, whatever that file says. Unsigned and weakly signed archives, other trusted keys, redirects and unauthenticated packages are all turned off by name. An index the archive key did not sign, or a package that differs from the signed index, is refused by APT before anything is unpacked.
- **Only the installer.** The helper asks APT to plan `install --only-upgrade --no-remove lumenstep-installer` and accepts exactly one outcome: that one package goes to a newer version and nothing else is installed, upgraded or removed. Anything else means the newer installer does not fit this USB drive, and it is not offered. The app's request to update names the version that was offered. A different one in the archive by then is refused.
- **What fits.** `lumenstep-installer` depends on `lumenstep-session` and `lumenstep-greeter` at the version in `installer/base` or later, and on exactly the Calamares its module was built against. `installer/base` is the oldest release whose live system the current installer still works with. Raise it to the current version in the same change that makes the installer need something newer from the desktop packages. USB drives older than that are then no longer offered the update, and keep working as they are.
- **Opening again.** After the update the app replaces itself with the newly installed one: the same process runs its start script again, so its place in the dock and the session is kept. The language and keyboard already chosen are handed over, the drives are looked at again, and the flow continues with the page after the offer. Nothing typed is lost, because nothing has been typed yet: that is why the offer comes before the name.
- **Failure.** If the download or the checks fail, the installer that was there is still whole, and the flow carries on with it without a word. If the package was being replaced when it failed and `dpkg` cannot show that the old one is intact, the flow stops on its own page and says to restart from the USB drive, which still holds the installer it was made with. The app refuses to quit while it updates, and the helper ignores hang-up and termination signals while the package is being replaced.
- **Where it runs.** `apply` refuses to run without `boot=live`, takes the engine's lock so it never runs beside a look at the drives or an installation, and keeps its output in `/run/lumenstep-installer/update.log`. An installed system has no `lumenstep-installer` and gets its updates the usual way.

A USB drive made before this existed (the 0.11.0-1 ISO) has no updater and cannot gain one. The first ISO built from a release that carries this is the first that can update.

What a release must do for this to reach people is in [recovery.md](recovery.md#release-procedure).

### Wording for a disc

The pages say "USB drive" because that is what most people start from. Started from a disc, which is how a virtual machine app attaches the ISO, they say "disc". The app looks once, at launch, at what `live-boot` mounted at `/run/live/medium`: a device named `/dev/sr…` is a disc. A string that names the USB drive has a twin whose key ends in `.disc`, and `LIText` picks it. `copy-lint.py` fails when a string names the USB drive without a twin, or when a twin still says "USB".

### Time zone

The clock needs a time zone, and nothing more exact than that is kept. People do not know theirs by a name such as `America/Chicago`, so no page shows one.

- **Online**, the app asks a lookup service once for the time zone the connection appears to be in (`setup-network zone`, see [Shared with other setup flows](#shared-with-other-setup-flows)). The service is `geoip.kde.org/v1/calamares`, the one Calamares itself uses, and it answers with a zone name alone. The request carries no address, name or identifier of ours, no proxy is used and no redirect is followed. The answer is used only when it names a zone this system has. The page then asks **Is this the right time?** with the time in that zone in large type, or **Is this your time zone?** with the zone's name when the clock has not been set from the network (`/run/systemd/timesync/synchronized`), because a wrong clock would make a right zone look wrong. One slow or failed lookup is tried once more and then given up: the flow never waits on it.
- **Offline, or after Change Time Zone**, a search page lists the time zones of one country, at most seven, from east to west and under their everyday names ("Central Time", with "Same time as Chicago" beside it). The country is the estimate's, or the keyboard layout's. When that country keeps one time, it is chosen already. Typing finds a time zone by name or any town, nearby ones first: "pensa" finds Pensacola, with "Florida · Central Time" beside it. The line under the list says the zone and the time there now.

The towns are Debian's own list, the one GNOME uses: `desktop/places.py` writes `desktop/places.tsv` (4,570 towns, every zone reachable) from `libgweather-4-common` and tzdata, and `python3 desktop/places.py --check` says when it is out of date. `lumenstep-shell` installs it for the desktop, and `lumenstep-installer` carries its own copy, because an installer that [updated itself](#updating-the-installer) may be newer than the desktop on the USB drive. [LumenPlaces](../kit/LumenPlaces.h) reads it and names zones through ICU, in the language chosen.

After installation, **System Settings → Clock & Region → Time zone** asks the same question from the same table, for someone who moves or travels. See [Time zone](../login/README.md#time-zone).

**Windows and the clock.** Windows keeps the computer's own clock in local time and Linux keeps it in UTC, so two systems on one computer show times hours apart after each restart unless one gives way. Like Debian's installer, LumenStep gives way: when a Windows that will still be there after the install is found on any built-in drive, the installed system is told the clock holds local time (`LOCAL` in `/etc/adjtime`). The clock itself is rewritten as local time only when the live session's time came from the network. Otherwise it is left exactly as Windows set it.

The lookup service is the one Calamares is configured with as it ships in Debian (`geoip:` in its `locale.conf`), and LumenStep's installer is a front end to that Calamares, so it is used as it is. KDE's page for it states no terms. `LUMEN_INSTALLER_ZONE_SERVICE` names another service if that ever has to change.

### Shared with other setup flows

`lumenstep-installer` is removed from the system it installs, so nothing that runs later can use its code. What the installer has in common with [Welcome](welcome.md) and with the first start of a computer set up for someone else therefore lives where an installed system keeps it:

| Piece | Where | Used here for |
| --- | --- | --- |
| The Wi-Fi pages: the list, the password, no connection | `LMConnectStep` in [kit/LumenConnect.h](../kit/LumenConnect.h) | The Internet page |
| The time zone pages: the estimate and the search | `LMTimeZoneStep` in [kit/LumenTimeZone.h](../kit/LumenTimeZone.h) | The Time zone page |
| The clock, the field to try a keyboard in, a form with a line under it | [kit/LumenSetupStep.h](../kit/LumenSetupStep.h) | The estimate, the Keyboard page, the Wi-Fi password |
| The rules for a name, a sign-in name, a computer name and a password | [kit/LumenAccount.h](../kit/LumenAccount.h) | The Name and Password pages, and the request to the engine. The installer also keeps `live`, the USB session's own account, from being chosen. |
| The network helper: status, scan, join, zone | `desktop/setup-network`, installed by `lumenstep-shell` as `/usr/lib/lumenstep/setup-network` | Everything the pages ask about the network |

The pages' words stay in each app's own catalog. A shared page is given them by role, as [Share a step between flows](../kit/README.md#share-a-step-between-flows) describes, and the installer's keys are the ones it always had. The keyboard list stays in the installer: it reads the X keyboard tables in the installer's own way and no later flow asks for a keyboard.

**The helper's home.** It is a short program around the shell's Wi-Fi code (`desktop/wifi.py`), which is why it belongs to `lumenstep-shell` and not to a package of its own: the shell already owns that code and what it depends on, Welcome already depends on the shell at the same version, and a package for one script would add one more pair of versions to keep in step. The caller says how to join. The installer joins with `--as usb`: as root or through `sudo -n`, saved for every account so the network can be carried to the new system.

**The installer's own copy.** `lumenstep-installer` installs the same file again as `/usr/lib/lumenstep/installer/network` and runs that one, for the same reason it carries its own table of towns: an installer that [updated itself](#updating-the-installer) may sit on a USB desktop from before the shell had the helper. The copy still uses the Wi-Fi code of that older desktop, so the helper keeps to what `desktop/wifi.py` offered in the release named in `installer/base`. Both copies come from one source file, and `desktop/setup-network-test` checks it.

### Formats

The installer asks nothing about formats. The installed system starts with the formats of the country its time zone belongs to, and the language stays English: in Britain that is 25/12/26, a 24-hour clock, a week that starts on Monday, A4 paper and pounds, in the same English words as everywhere else. Before this every installation had the United States' formats, wherever it was.

- **Which country.** The installer's last step (`installer/engine/finish`) hands the confirmed time zone to `/usr/lib/lumenstep/region-formats apply --zone …` inside the new system. The country is the one whose towns keep that zone in [places.tsv](../desktop/places.tsv), then the one tzdata's own table gives it. A zone under an older or a newer name is the zone it links to.
- **Which formats.** [formats.tsv](../desktop/formats.tsv) has one line for each of the 249 countries with a town, written by [formats.py](../desktop/formats.py) from CLDR (through ICU) and the locales of Debian's glibc. `python3 desktop/formats.py --why` prints how each line was decided and where the two sources disagree. The tables are generated: change `formats.py` and run it, never the files.

  | Kind of country | Dates and times (`LC_TIME`) | Numbers (`LC_NUMERIC`) | Paper, units and money | Telephone and address |
  | --- | --- | --- | --- | --- |
  | The United States | `en_US` | `en_US` | `en_US` | `en_US` |
  | Has an English locale of its own: Britain, Ireland, India, Australia, New Zealand, Canada, South Africa, Singapore and 10 more | Its own, such as `en_GB` | Its own. `en_US` for Denmark and South Africa, whose own locales write a decimal comma: `en_DK` for everyone, `en_ZA` for CLDR's readers | Its own | Its own |
  | Day first on a 24-hour clock: Germany, France, Italy, Spain, Poland, Russia and most of Europe and Africa | `en_GB`, or `en_IL` where the week starts on Sunday, as in Brazil and Portugal | `en_US` | The country's own, such as `de_DE` | The country's own |
  | Day first on a 12-hour clock: Mexico, Colombia, Egypt, Saudi Arabia, Pakistan and others | `en_IN` | `en_US` | The country's own | The country's own |
  | Year first: Japan, China, Sweden, Hungary and others on a 24-hour clock, South Korea and Taiwan on a 12-hour one | `en_DK`, or `en_CA` for 12 hours | `en_US` | The country's own | The country's own |
  | Month first: Panama, Puerto Rico | `en_US` | `en_US` | The country's own | The country's own |
  | A territory with no locale that shares a currency: Monaco, Guam, Jersey and 33 more (`ALIKE` in `formats.py`) | By the same rule | `en_US` | The sharing country's, such as `fr_FR` | `en_US` |
  | Any other country glibc has no locale for, from Jamaica to Antarctica | By the same rule | `en_US` | Paper and units from `en_GB` (A4, metric) or `en_US`, as CLDR has them. Money `en_US` | `en_US` |

- **Day and month names stay English** because dates and times always come from an English locale. A country without one of its own gets the English locale that writes dates its way: the order of day, month and year first, then the clock, then the first day of the week. What its way is comes from CLDR, and what each English locale writes is the table below it. glibc has no English locale that starts the week on Saturday, or on Monday with a 12-hour clock, so those weeks start on Sunday.
- **Numbers are always 1,234.56.** A decimal comma among English words reads as a thousands separator, and it breaks numbers pasted from a page or a spreadsheet. So numbers follow the language, except where the country's own English locale keeps the point for the C library and for CLDR alike: India groups as 12,34,567.89. Money is the country's own, with its own separators: 1.234,56 € in Germany.
- **Offline.** `region-formats` turns the locales it needs on in `/etc/locale.gen`, has `localedef` make them from the data the `locales` package installed, the way Debian's `locale-gen --keep-existing` does, and has `update-locale` write `/etc/locale.conf`. That is two or three locales and about two seconds. Nothing is written before every locale it needs can be used. `LANG` is never touched.
- **Whole at every moment.** The list, the archive of locales and the locale file are each written beside themselves and put in place in one step, so an installation that is stopped, or a drive that fills, leaves the old file and never half of a new one.
- **One table for the desktop's own parts.** The panel, Date & Clock, notifications, widgets and LumenStep's apps do not ask the C library or ICU how a locale writes. They read [formats-locales.tsv](../desktop/formats-locales.tsv), which `formats.py` writes with the countries' table and which the kit carries as [LumenFormatsTable.h](../kit/LumenFormatsTable.h): for each locale name, the order and separator of a date in figures, 12 or 24 hours, the first day of the week, the decimal and thousands marks, the paper and the units. So a person sees one clock and one date in the panel and in every app, and no locale has to be installed for it. **Clock format** in System Settings still decides 12 or 24 hours for the person, in the panel and in apps alike. A date in figures always has its year in full: 25/12/2026.
- **Where CLDR and glibc disagree, the table says which.** Dates, the clock, the week and numbers are CLDR's for the locale's name, because that is what browsers and Qt apps show and what people there write. Paper and units are glibc's. A locale ICU does not know is glibc's throughout. `python3 desktop/formats.py --why` lists every difference, and these are the ones a person can meet:
  - *The clock.* glibc writes Australia, New Zealand, Singapore, Antigua and Zambia on a 24-hour clock and CLDR on a 12-hour one. The desktop and its apps show 2:05 PM there. Terminal and GTK apps that ask the C library show 14:05.
  - *Year first.* CLDR writes `en_DK` day first, but it is the locale the table gives Japan, China, Sweden and the other year-first countries, so here the desktop follows glibc: 2026-12-25. This is the one name the table does not take from CLDR.
  - *South Africa.* CLDR writes 2026/12/25 and a decimal comma, glibc 25/12/2026 and a point. The desktop writes the date as CLDR does, and South Africa's numbers come from `en_US` like any other country's, so 1,234.56 holds everywhere and for every reader.
  - *Hong Kong and the Philippines.* glibc spells their dates out in words. The desktop writes 25/12/2026 and 12/25/2026.
- **No locale at all** (a session started without one, the C locale, a name the table does not have) is written the way the language is, the United States', in the panel and in apps. A session that was given no locale variables is read from `/etc/locale.conf` first.
- **When nothing is known.** A zone no table places, a country not in the table, a USB drive whose desktop predates the step and a step that fails all leave the formats as the language has them, which is what every installation had before. None of them fails the installation.
- **Changing them later.** Each person chooses for their own account in **System Settings → Clock & Region → Formats**, by naming a country, with no password: see [Formats](../login/README.md#formats). What the installer chose is the computer's, and is what an account has until then. `sudo /usr/lib/lumenstep/region-formats apply --country GB` changes the computer's, from the next sign-in. The step is part of `lumenstep-shell`, so it stays on the installed system and can be run again. Changing the time zone never changes the formats.

What follows them today, and what does not, is listed in [Formats](../login/README.md#formats).

### Safety rules and where they are enforced

| Rule | Enforced by |
| --- | --- |
| Nothing is written before the confirmation | The app starts the engine's `install` only from the confirmation page's **Erase and Install**. `probe` opens drives read-only. The VM tests count write requests on the virtual drive and require zero up to that moment, and on every stop page. |
| The USB drive is never a target | The engine finds the drive the live system runs from (and any drive holding part of it) and leaves it out of the list. A request that names it is refused. |
| The drive is still the one that was shown | The request carries the drive's path, size and model. The engine compares them with what is there now and refuses a mismatch. |
| Stop when it isn't safe | Too small, no UEFI, not started from the USB drive, a drive in use: each is a stop page. The engine never picks a fallback. |
| Sharing a drive is never a guess | Keeping the other system goes ahead only when all of this is known: one other system, on NTFS or ext4, fully shut down and cleanly closed, not locked, with enough unused room, on a GPT drive with one startup volume that has room for a second system and holds nothing that already starts under Debian's name. Anything else is a stop page that says which, and what to do. The engine repeats the look when it is told to install and refuses if the answer changed. |
| Only LumenStep's installer replaces the installer | `installer/app/update` gives APT one HTTPS source and one key, the archive key the USB drive carries, and turns every way around a signature off. `installer/app/test/update-test.py` offers it unsigned, wrongly signed, tampered and plain-HTTP archives and checks that each is refused with the installer unchanged. |
| An update never holds up or endangers an installation | The check runs beside the first pages and is abandoned after six seconds. Every failure carries on with the installer that is there. The update touches one package in the live system's memory and nothing on any drive: the VM tests count zero writes through the check, the update and the reopened app, up to the confirmation. |
| One install at a time | A lock in `/run/lumenstep-installer`, which the update takes too. The app keeps its window and refuses to quit while installing, and holds a sleep inhibitor. |
| Secrets | The password goes to the engine on standard input, never in arguments or the environment, and is left out of both logs. For a computer set up for someone else there is none: the engine drops everything under `user` but the computer's name. |
| No computer without a way in | An installation makes an account, or leaves first start due. See [Setting up for someone else](#setting-up-for-someone-else). |

## Drive layout

The layout matches the maintainer's own Debian 13 machine, so the installed system and the system it is developed on behave alike.

### What that machine has

Installed with the Debian installer on an NVMe drive, GPT:

| Partition | Use |
| --- | --- |
| `nvme0n1p1`, 976 MB FAT32 | EFI system partition at `/boot/efi` |
| `nvme0n1p2`, Btrfs | Everything else |
| `nvme0n1p3`, 31.3 GB | Swap, the size of memory |

The Btrfs file system holds six subvolumes at its top level (IDs 256 to 261), each mounted with `defaults,noatime,compress=zstd:1,subvol=<name>`:

| Subvolume | Mounted at | Why it is separate |
| --- | --- | --- |
| `@rootfs` | `/` | The system. This is what a saved copy holds. |
| `@home` | `/home` | People's files. Never part of a copy, never restored. |
| `@snapshots` | `/.snapshots` | The copies themselves, so they survive a restore. |
| `@log` | `/var/log` | Logs from before a restore stay readable after it. |
| `@cache` | `/var/cache` | Downloaded packages and caches are not worth copying. |
| `@containers` | `/var/lib/containers` | Container images are large and rebuilt on demand. |

The kernel starts with `rootflags=subvol=@rootfs`. Nothing is encrypted. Secure Boot is off on that laptop.

Snapshot tooling: snapper 0.10.6 with one configuration, `root`, for `/`. Debian's package provides `/etc/apt/apt.conf.d/80snapper`, which takes a `pre` and a `post` snapshot described `apt` around every APT run, and the `snapper-timeline`, `snapper-cleanup` and `snapper-boot` timers. The configuration keeps 5 hourly and 7 daily timeline snapshots, 15 numbered ones (10 marked important), stops at half the drive (`SPACE_LIMIT="0.5"`) and keeps a fifth free (`FREE_LIMIT="0.2"`). Btrfs Assistant 2.1.1 is installed for browsing and restoring (`btrfs-assistant -l`, `-r <index>`), and `btrfsmaintenance` for scrub and balance. `grub-btrfs` is not in Debian 13, so that machine has no boot-menu entries for snapshots.

### What the installer makes

The same, on whichever drive is chosen:

| Partition | Size | Use |
| --- | --- | --- |
| 1, FAT32, labeled `EFI` | 1 GiB | `/boot/efi`, mounted with `umask=0077` |
| 2, Btrfs, labeled `LumenStep` | The rest | The six subvolumes above, same options |
| 3, swap | See below | |

Swap is the size of memory where the computer can hibernate, so that hibernation has room. Where it cannot, which includes every computer with Secure Boot on because the kernel then refuses to hibernate, or where that much would leave LumenStep too little room, it is Calamares' modest size: a tenth of the drive, at most 8 GiB.

The smallest drive accepted is 20 GB (`requiredStorage` in `partition.conf`), so the 20 GiB drive that virtual machine apps create by default is enough. A fresh installation uses about 3 GB of it. The same figure is the least LumenStep takes beside another system.

Beside another system, that system's volume shrinks to the size chosen and the space it gives up holds swap (a tenth of it, at most 8 GiB) and then the Btrfs volume. The startup volume is the one already on the drive, shared: the other system's files on it are not touched, and neither is the fallback path `EFI/BOOT`. There is no hibernation on a shared drive.

The files are Ubuntu's signed `shimx64.efi` and `grubx64.efi` in `EFI/ubuntu`, so Ubuntu's own updates keep maintaining them, and the installer names the firmware entry that starts them LumenStep. A whole-drive install also writes the same files to `EFI/BOOT`, the path every UEFI computer falls back to.

The startup menu calls the system **LumenStep GNU/Linux**. The installer copies `startup-name.cfg` from `lumenstep-boot` into `/etc/default/grub.d`, where it changes the name only while the menu is written. `grub-install` and Ubuntu's package scripts read the same setting to find the `ubuntu` folder, and for them it stays Ubuntu's, so updates to the signed programs still land. The menu script adds "GNU/Linux" to the name, and dropping it would mean replacing that script.

The menu shows for five seconds. The installer writes that into `/etc/default/grub.d/63_lumenstep-menu.cfg`, because Ubuntu's own settings hide the menu and, on a system on Btrfs, wait 30 seconds on every start: GRUB cannot write to Btrfs to note that the last start went well.

Other systems appear in the startup menu through `/etc/grub.d/25_lumenstep-other-systems` in `lumenstep-boot`, which the installer turns on. For each startup volume on a built-in drive it lists the systems whose startup programs are there and starts the chosen one the way the firmware would: by handing over to that system's own signed program (`shimx64.efi`, `bootmgfw.efi`). Debian's `os-prober` stays off. It starts another Linux by loading its kernel directly, which Secure Boot refuses unless Debian signed that kernel. Windows is left out of the menu when any drive is locked with BitLocker, because a Windows started through another system's menu asks for its recovery key. It stays in the computer's own startup menu.

Saved copies are turned on as the last step of the installation, with the snapper settings listed above, and the first copy is the system exactly as installed. `lumenstep-restore` adds what that machine lacks: a pinned `grub-btrfs` for the startup menu, a restore screen, human package summaries (`81lumenstep-restore-label`), and hourly personal **File History** (`restore/history` + `lumenstep-history.timer`). When creating a user account on Btrfs, `installer/engine/finish` and `first-start/helper` place the account inside its own `@home/<login>` subvolume with nested excluded subvolumes for `.history`, `.cache`, `.local/share/Trash`, `.local/share/containers`, `.local/share/lumenstep`, and `.local/share/lumenstep-vms` so snapshots remain atomic and exclude temporary caches, model weights, and VM disks. During setup `probe`, the engine also detects attached `.lumenstep-backup/drive.json` Backup Drives read-only so setup identifies attached Backup Drives safely without mounting them writable. See [File History, Backup Drives and System Restore](hig/backups.md).

## Tests

`./lumen iso-test` runs these in QEMU with OVMF on amd64 and AAVMF on arm64. Secure Boot is enforcing in every one but `virtual`, with Microsoft's standard keys and nothing enrolled. Keys go in through an emulated USB keyboard, and every screen is saved under `build/iso/test/<scenario>/shots`. A test agent is handed to the guest's systemd through firmware credentials, so nothing in the ISO exists for the tests.

| Scenario | What it proves |
| --- | --- |
| `live` | The ISO starts a working desktop under Secure Boot, with the installer open and no swap in use. No write reaches the internal drive. |
| `install` | With no network: every page by keyboard, zero writes before the confirmation, installation, Shut Down, a start without the USB drive, sign-in, [Welcome](welcome.md) meeting it and setting a picture, the Login keyring open and keeping a secret in that first session, and the installed system's layout, accounts, time zone, Secure Boot state and first saved copy. `/etc/hosts` can be read by every account, and no marker for a first start is left. |
| `virtual` | The same installation in the machine a virtual machine app sets up by default: a 20 GiB virtio drive, the ISO as a disc and Secure Boot off. There is swap although the drive has no room to hibernate, and replacing every file of the system while keeping a copy still leaves 6 GB free. |
| `restore` | APT removes an app, saving a copy before and after on its own, and the change is undone from the desktop with an administrator's password. Then the desktop is broken so it cannot start. A copy of the broken desktop, chosen from the startup menu, asks in plain text and is left alone. The copy from before is restored from the startup menu. After each restore the system starts and is checked again. |
| `small` | A drive too small to install on stops the flow with a next step, a saved report and zero writes. |
| `someone-else` | **Set Up for Someone Else** with a German keyboard, after a Wi-Fi network was saved in the live session. Before its owner answers anything the installed system has no account and no home folder, a locked root account, the marker exactly as first start reads it, the name `lumenstep-computer`, `/etc/hosts` readable by everyone, no saved network, and the keyboard and time zone chosen in the installer. The owner then answers first start's pages on that keyboard, is signed in without the sign-in screen and is met by Welcome. After signing out and a restart, the ordinary sign-in screen takes their password, and the system passes the checks of any installed one. The notes list the saved copies before and after first start. |
| `failure` | The drive disappears while the system is being copied. The app stops with what happened, says the drive may have changed, saves a report without the password, and the live desktop keeps working. |

The Live ISO workflow runs `./lumen iso-test arm64-install` on its arm64 runner after checking the Secure Boot menu and live payload. The scenario runs the installer engine offline against an empty 64 GiB virtio drive. It powers off the live guest and starts a new VM with the installed drive and its saved EFI variables. The guest checks Secure Boot, the mounted Btrfs root and EFI partition, the installed account and the greeter. The workflow requires this test to pass before publication approval.

`./lumen iso-test beside` runs the scenarios that share a drive. They are named separately because they need the Windows and Ubuntu drives described under Build and test.

| Scenario | What it proves |
| --- | --- |
| `beside-linux` | Ubuntu 24.04 is on the drive. LumenStep is installed beside it with zero writes before the confirmation. LumenStep starts and passes the same checks as a whole-drive install, Ubuntu's volume passes its own check, and Ubuntu starts from the startup menu under Secure Boot with its files in place. |
| `beside-windows` | The same beside Windows 11: LumenStep starts, and Windows starts from the startup menu under Secure Boot. |
| `beside-stops` | Each reason not to share stops the flow on its own page with zero writes: Windows shut down with Fast Startup, Windows switched off while running, BitLocker turned on, a nearly full drive, and a system on a volume LumenStep does not resize. |

`./lumen iso-test updates` runs the installer updating itself. Inside the virtual machine, `installer/app/test/disposable_archive.py` makes two signing keys on the spot, serves a small archive over HTTPS on the loopback address, and puts that address and its own key in the place of LumenStep's, in the running live system only. The real archive and its key are never involved. The newer installer on offer is the one in `build/packages` when that is newer than the ISO's, which makes `update` the check that an installer about to be released still installs from an older USB drive. Otherwise it is the ISO's own installer under a later version number.

| Scenario | What it proves |
| --- | --- |
| `update` | Online, with a newer signed installer in the archive: the offer appears before the name, **Update Installer** replaces that one package and no other, the same app opens again on the name page running the new files, and the installation completes and starts. Zero writes before the confirmation. |
| `update-refused` | No offer, no wait and an unchanged installer for each of: an archive with nothing newer, an unsigned one, one signed with a key the USB drive does not carry, and one that does not answer. Told to install from the unsigned and wrongly signed ones anyway, the helper installs nothing. The flow then reaches the confirmation with zero writes. |
| `update-offline` | With no network the archive is never asked, no page is added and nothing waits. |

Only image files below `build/` are ever attached to a machine. `iso/vm.py` refuses any other path, and anything that is not a regular file, before QEMU starts.

`./lumen installer-test` covers what a VM cannot do cheaply: every page in light, dark, compact and Reduce Motion, Wi-Fi with a wrong and a right password, a cable plugged in part way, the time zone pages with and without an estimate and a set clock, the wording for a disc, a second language, the offer of a newer installer with every way it can end, **Set Up for Someone Else** by keyboard and pointer with Back from every page it changes and a USB drive that cannot offer it, and each stop page, against stand-in helpers, after the model, copy and engine checks and the network helper's own (`desktop/setup-network-test`: every way to join against a stand-in `nmcli`, as an ordinary user and as root in a container). Its first part, `installer/app/unit-test`, also runs the real update helper with the real APT and dpkg in a container of its own with no network, against an archive made there: what is offered, what is refused, how long a silent archive is waited for, and the update itself. CI runs that part on every amd64 build. `restore/app/ui-test` does the same for Restore LumenStep.

## Not done yet

- **Sharing with more.** A drive is shared with one other system, Windows on NTFS or Linux on ext4. Two systems already on a drive, Linux on Btrfs or XFS, a drive with a BIOS-era layout and another Debian-family system that starts under Debian's name all stop the flow. After a shared installation fails part way, trying again makes room again instead of reusing the room already made.
- **The rest of the welcome at first sign-in.** [Welcome](welcome.md) now asks for a picture, online accounts and the assistant after the first sign-in, and every step can be skipped and done later from System Settings. It also offers to send a report of the hardware and what LumenStep recognized, shown in full first and never sent unasked. Still to come: a fingerprint.
- **Encryption**, including TPM-backed unlocking.
- **Translations.** The app picks up any `.lproj` it is given and shows the language page when there is more than one. The [formats](#formats) table is for English: with another language, dates and numbers follow that language and only paper, units, money, telephone and address follow the country.
- **Formats in System Settings.** Nothing there shows or changes the place whose formats are in use. A row beside **Time zone** would name the country with one example line and open the same kind of choice sheet, through systemd's `org.freedesktop.locale1`, which asks for an administrator and makes missing locales on Debian.
- **Installer releases between desktop releases.** Left out for now by choice: a newer installer reaches USB drives with each published release, and there is no separate, faster channel.
- **Legacy BIOS.**
