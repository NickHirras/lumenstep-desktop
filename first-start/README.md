# First start

The person who installs LumenStep is not always the person who will use it: a gift, a parent's computer, a refurbished one. The installer can then set the computer up for someone else. It makes no account and leaves a marker. The next time the computer starts, its owner is asked for a name and a password before any account exists, and is signed in.

This is the `lumenstep-first-start` package: the session that takes the sign-in screen's place, and the root helper that makes the account. The pages people see are a separate app that runs on top of it. The [ISO](../docs/installer.md) carries the package. The desktop does not depend on it, so a Debian that added the desktop has no such helper. Without the marker it does nothing anywhere.

This page is for people working on it and for reviewers. It is the contract for the app and the installer, and the list of what runs as root and why each guard is there.

## When first start is due

First start is **due** when both of these are true. Everything below asks this question again for itself.

1. **The marker stands.** `/var/lib/lumenstep-first-start/pending` is a plain file that root owns and only root can write, in a folder that root owns and only root can write, and it holds exactly one line: `lumenstep-first-start 1`. A link, another owner, loose permissions or other contents mean something else wrote it, and it is not followed.
2. **Nobody has an account.** No line of `/etc/passwd` has a number from 1000 to 65533. That is every account the sign-in screen could list, whatever its shell, so first start never runs beside a sign-in screen that has someone to offer. A table that cannot be read counts as accounts.

`/usr/lib/lumenstep/first-start/helper armed` answers with its exit status, for anyone.

The marker is the installer's to write and nobody else's: `installer/engine/finish` writes it into the new system when the person chose **Set Up for Someone Else**, as that one line with mode 644 in the folder the package made (755, root). It holds nothing about the person or the computer. `/var/lib/lumenstep-welcome` is a different thing, the SSH greeting's, and goes with the shell package.

## The session

```
greetd.service
   │  ExecStart, through greetd.service.d/z-lumenstep-first-start.conf
first-start/greetd            root. Runs "helper recover", asks "helper armed", then
   │                          starts greetd with one of two settings files
   ├─ not due → /usr/lib/lumenstep/greeter/greetd.toml       the sign-in screen, as ever
   └─ due     → /usr/lib/lumenstep/first-start/greetd.toml   default session:
first-start/start             as _lumenstep-first-start, in its own compositor
   └ the first-start app      first-start/app: the pages
        └ first-start/ask     the app's one way to the rest of the system
```

- **A system account of its own.** `_lumenstep-first-start` has no password, no shell and no home, and belongs to no group but its own. The package makes it when it is installed, so that nothing but the account being asked for is ever made at first start.
- **A default session, not an initial one.** If the flow stops while first start is still due, greetd stops too, systemd starts it again and the chooser picks first start again. It never falls through to a sign-in screen nobody could pass. systemd gives up on a service that restarts five times in thirty seconds, so `start` keeps a flow that fails at once from coming back faster than every eight seconds.
- **Back to the sign-in screen by the same road.** Once the owner is signed in, `start` ends and greetd starts their desktop. When they sign out, greetd starts its default session again, which is still `start`: it finds first start no longer due and leaves at once, greetd stops, and systemd starts it again through the chooser, now with the sign-in screen. The same happens if signing in fails after the account was made. From the next restart on, the chooser picks the sign-in screen directly.
- **The chooser fails towards the sign-in screen.** Any error in finding out whether first start is due means the ordinary settings.
- **The USB drive is not affected.** Its own `zz-lumenstep-live.conf` comes after this package's file and replaces it while LumenStep runs from the USB drive.
- **The keyboard** is the one the installer set, read from `/etc/default/keyboard` as the sign-in screen reads it.

### Where the app plugs in

`first-start/start --app` runs inside the compositor and starts `/usr/lib/lumenstep/opt/LumenFirstStart.app/LumenFirstStart`, [the pages](#the-pages).

The app runs as `_lumenstep-first-start` with nothing but its window. It reaches everything else through one program, `first-start/ask`, which prints JSON lines and takes anything secret on its standard input:

| Command | Standard input | Answers |
| --- | --- | --- |
| `ask status` | | `{"event": "status", "armed": true}` |
| `ask network status` | | What `setup-network status` says |
| `ask network scan` | | What `setup-network scan` says |
| `ask network join` | `{"ssid": …, "password": …}` | `{"event": "joined"}`. The network is saved for every account. `password` is left out for an open network |
| `ask zone` | | `{"event": "zone", "zone": "Europe/Berlin"}`: what `setup-network zone` estimates from the connection, for the person to confirm. Asked as the first-start account, since it needs no rights |
| `ask finish` | `{"name": …, "login": …, "password": …, "timezone": …}` | `{"event": "finished", "login": …, "home": "new" or "kept", "copy": "saved", "none" or "failed"}`, then `{"event": "signed-in"}` |

Every command can instead answer `{"event": "failed", "code": …}` and exit 1:

| Code | Meaning |
| --- | --- |
| `name`, `login`, `password` | The kit's rules turned that answer down. From `network join`, `password` is a wrong Wi-Fi password |
| `taken` | An account or group already has that sign-in name |
| `timezone` | Not one of this system's time zones |
| `home` | Something that is not a person's home folder stands at `/home/NAME`. Another sign-in name works |
| `account` | The system's tools could not make the account. Nothing was left half made |
| `rules` | The rules could not be asked |
| `refused` | First start is not due |
| `unavailable` | No helper answered: the marker is gone, or the asker is not the first-start account. For a network command or `zone`, also: no network program, no Wi-Fi to scan with, or no estimate |
| `unknown` | From `zone`: the estimate is not one of this system's time zones |
| `bad-request` | The request was not understood |
| `sign-in` | The account exists, but signing in to it failed |
| `failed` | Anything else. The log has the kind of error, never an answer |

What the app must do with them:

- After `signed-in`, **exit**. greetd starts the desktop when its greeter has gone, and `start` ends with the app.
- After `sign-in`, exit all the same. The account exists, and the sign-in screen comes up with it.
- After any other failure of `finish`, ask `status`. If it is refused or unavailable, the account was made after all (an error struck after the password was set): exit. Otherwise first start is still due and nothing was made, so the page can say why and ask again.
- `copy` is for the record. A copy that could not be saved holds nothing up.

**Signing in is this package's job, not the app's.** `ask finish` signs the owner in as a client of greetd, on the socket greetd gave the session, with the password it was handed a moment before. greetd asks the system's own sign-in rules, so nothing here decides whether to let anyone in, and the keyring opens as at any sign-in. The desktop starts as the sign-in screen starts it. The password is never written anywhere to make this possible. That is also why no later program could do it.

## The pages

The app is `first-start/app/`, built as `LumenFirstStart.app`: Objective-C on LumenKit's [setup flow](../kit/README.md#build-a-setup-flow), with the network and time zone questions the installer and Welcome also ask ([shared steps](../kit/README.md#share-a-step-between-flows)). It follows "A flow the computer needs cannot be left" and "The last question makes the account" in the [HIG](../docs/hig/workflows.md#setup-flows). Its words are in `first-start/app/English.lproj/Localizable.strings`.

| Page | Asks | Arrives with | Ways on |
| --- | --- | --- | --- |
| **Hello** | Nothing. Two sentences: this computer is ready for someone new | | **Get Started** |
| **Connect to Wi-Fi** | A network, and its password on a page of its own | Nothing chosen. Left out when the computer is online already, by cable or otherwise | **Connect**, **Skip**, or a cable |
| **Is this the right time?** | The time zone | An estimate from the connection, or else the zone the computer was set up with | **Continue**, or **Change Time Zone** for the search by town |
| **What's your name?** | A name. The sign-in name follows from it and can be changed | Empty | **Continue** |
| **Create a password** | A password, twice, of at least 8 characters | Empty | **Create Account** |

After **Create Account** the page stays, says "Making your account…" and then "Signing you in…", and the app leaves. The desktop opens and [Welcome](../docs/welcome.md) greets the owner by name, which is why no page here says "Welcome" or "Done".

- **Nothing is made before the last page.** A network joined on the way is saved, as from the USB drive, and that is all. The password is read from its field when **Create Account** is chosen, written to `ask finish` on its standard input, and kept nowhere else.
- **The time zone is never waited for.** `ask zone` is asked as soon as the computer is online. If its answer is there when the page is reached, that is the estimate, and the page says it came from the connection. If not, the page offers the zone `/etc/localtime` names and says that the computer was set up with it. A zone that belongs to no country, such as UTC, was nobody's choice: the search opens instead, on the time zones of the keyboard's country. The time itself is shown only once the network has set the clock.
- **The keyboard and the computer's name** are the installer's and are not asked again. The installing person's Wi-Fi is not carried over.
- **No way out.** The window has no frame and takes the whole screen (the session's compositor does that for a window titled `LumenStep`, as for the sign-in screen). Nothing closes it, nothing quits the app, and Escape on the first page does nothing. Only the system's own signal at shutdown ends it. On a screen with room the page is a card on the sign-in screen's picture, at the size a setup flow's window opens. A smaller screen gives the page all of itself.
- **Shut Down** is one quiet button, under the card or along the top of a small screen, last in the Tab order. The first press says to press again, the second within 12 seconds runs `systemctl poweroff --no-wall --no-ask-password`, and it is off while the account is made. The computer's own power button works as ever.
- **Reduced motion and size** follow the sign-in screen: `LUMEN_REDUCED_MOTION` or the `LumenReducedMotion` default, which nothing sets before an account exists, and the scale `greeter/display_default.py` gives a dense screen. The smallest such screen, 1920 × 1200 at 2×, is 960 × 600 units and too short for the card, so there the page fills the screen.
- **Without the table of places** (`desktop/places.tsv`, from `lumenstep-shell`) there would be nothing to choose a time zone from and no way past the page. The question is then left out and the computer keeps its time zone.

### What the pages take from the installed system

The installer writes the marker and nothing else for first start. The pages read what any installation leaves:

- **The time zone.** The zone `/etc/localtime` names is offered when nothing estimates one, with a sentence saying the computer was set up with it. `Etc/UTC`, or a link that names no zone of a country, opens the search instead.
- **The keyboard.** `/etc/default/keyboard` is typed with, and its layout chooses the country whose time zones the search lists first.
- **The computer's name** stays as it is. No page asks for one.
- **No saved network.** One that is there and connects by itself counts as online, and the Wi-Fi page is then left out.
- **The table of places and `setup-network`** come with `lumenstep-shell`, which this package depends on.

### When something goes wrong

| What `ask finish` says | What the person sees |
| --- | --- |
| `signed-in` | The desktop |
| `sign-in` | The sign-in screen, with their name on it. The app leaves without a word |
| `name` | The name page again, with "LumenStep couldn't use that name, so type it another way." |
| `login`, `taken`, `home` | The name page again with the sign-in name showing, the keyboard in it, and one sentence saying why. That sign-in name is not proposed or accepted again |
| `password` | The password page stays, both fields kept and the keyboard in the first, with one sentence |
| `timezone` | A stop page whose way forward, **Choose Again**, is the time zone question |
| Anything else, or nothing at all | A stop page: "Your account couldn't be made", one next step, **Save Details…** and **Try Again**, which asks for the account again with the same answers |
| No answer within three minutes | After ten seconds the line reads "Still making your account. This can take a minute." At three minutes the asker is ended and the page stops with **Try Again** |

Before it says any of this the app asks `status`, as the contract above requires. If first start is no longer due, or nobody answers, it leaves: an account exists and the sign-in screen has someone to offer. If it was wrong about that, the session starts the app again.

The app also asks `status` when it starts. Refused means it should not be running, and it leaves. No answer is a stop page, "This computer can't be set up right now", with **Try Again**: the session would otherwise start a flow that cannot finish, again and again.

A flow that was killed, or whose session restarted, begins again at **Hello**. Answers are not kept between runs, because there is nowhere to keep a name that would not outlast the account it was for. A network that was joined is still joined, so its page is left out.

**Save Details…** has no folder to offer, since nobody has a home folder and no drive can be reached. It writes `/var/tmp/LumenStep first start details.txt`, readable from any account, and says so. The file lists the pages shown and what the helpers reported, with no password, name or sign-in name.

### Trying it without a computer to set up

```bash
./lumen first-start-test                 # the decisions, the words, then every page by keyboard
bash first-start/app/ui-test failures    # one scenario
```

`first-start/app/unit-test` checks the order of the pages, what each answer from `ask` leads to and what the saved details leave out, and runs `kit/copy-lint.py` over the catalog. `first-start/app/ui-test` drives the real app under Xvfb against `first-start/app/test/fake-ask`, by keyboard alone, and saves a picture of every page to `build/first-start-ui/`: straight through, a wrong and a right Wi-Fi password, a cable plugged in part way, Skip and no Wi-Fi at all, the time zone with an estimate, without one and with a clock that is not set, names that give no sign-in name, passwords that are too short or differ, every failure code, a helper that dies or never answers, a start with an account already made, a start after a crash, every key that closes a window elsewhere, and Tab and Shift+Tab around a page, in light, dark, 960 × 540, 360 × 640, 320 × 520 and with reduced motion.

The app reads these only so that tests can stand in for the system: `LUMEN_FIRST_START_ASK` (the asker), `LUMEN_FIRST_START_SHUTDOWN` (in place of `systemctl`), `LUMEN_FIRST_START_LOCALTIME` and `LUMEN_FIRST_START_SYNCED` (the time zone link and the mark that the clock is set), `LUMEN_FIRST_START_DETAILS` (where details are saved), `LUMEN_PLACES` (the table of places) and `LUMEN_FIRST_START_LIMIT`, `LUMEN_FIRST_START_STATUS_LIMIT` and `LUMEN_FIRST_START_CHECK_LIMIT` (how long it waits, in seconds). It writes the page it shows to `$XDG_RUNTIME_DIR/lumenstep-first-start.page`: a page's name, then `working` while the account is made, `failed CODE` after a failure, and `signed-in` or `left` as it goes.

## The helper

```
first-start/ask                       as _lumenstep-first-start
   │  one line of JSON each way
/run/lumenstep-first-start/helper.sock      root:_lumenstep-first-start, 660
   │  lumenstep-first-start.socket, Accept=yes
lumenstep-first-start@.service        root, one for each connection
   └ first-start/helper serve
```

A request is one line of JSON, at most 16 KB, read within 15 seconds: `{"action": "status"}`, `{"action": "network", "do": "status" | "scan" | "join", …}` or `{"action": "finish", …}`. The answer is one line. Requests are answered one at a time.

### What runs as root

| What | When | Why root |
| --- | --- | --- |
| `first-start/greetd` | Each start of `greetd.service` | It starts greetd, which is root's |
| `helper recover` | From the chooser, before greetd, and before each request | Finishing or undoing an interrupted Finish changes accounts |
| `helper serve`: status | A request | Nothing. It answers whether first start is due |
| `helper serve`: network | A request | The first-start account has no rights of its own with NetworkManager, and a network joined now must be saved for every account. Runs `/usr/lib/lumenstep/setup-network` (`join --as system`) |
| `helper serve`: finish | A request | `useradd`, `chpasswd`, `/etc/localtime`, the formats of the place, removing the marker and the copies saved before the account, a saved copy |
| `first-start/rules` | Inside finish, **as `nobody`** | It reads what was typed. See below |
| `useradd`, `chpasswd`, `userdel` | Inside finish and recover | Debian's own account tools |
| `region-formats apply --zone ZONE` | Inside finish and recover, when the shell has it | It writes the system's locale file. It is given the time zone, which was checked, and nothing else that was typed |
| `restore/restore ready`, `restore/restore forget-unowned`, `restore/setup --set-up` | At the end of Finish and of a recovery, when Restore is installed | Removing the copies saved before the account, and saving one of the system as set up |

The first-start account has no polkit rule and no sudo rule. A standing permission over the account service would also have let it change and delete accounts. The helper can make exactly one, once.

### Guards, and why each exists

| Guard | Where | Why |
| --- | --- | --- |
| The marker stands and nobody has an account | The chooser, `start`, every request, and again after any recovery | A stale or forged marker is inert, and the helper can never add a second account |
| `ConditionPathExists=` the marker | The socket and each helper | Without the marker nothing listens, and no helper starts even if something does |
| The socket belongs to `root:_lumenstep-first-start`, mode 660 | systemd | No other account can ask |
| The asker is the first-start account, by the kernel's word (`SO_PEERCRED`) | The helper | Says the same again for a socket somebody opened up. Root is turned down too: root needs no helper |
| A password only in the request, then only on a tool's standard input | `ask`, the helper | Never in a command line, the environment, a file, a log, an error or an answer. Tools' own output is dropped, because it may quote what they were given. The log has step names and refusal codes and no answers, so no name either |
| No core files | The helper's unit and `start` | A request holds a password |
| The kit's rules, asked again as root | `first-start/rules` | The pages check as someone types. The helper never trusts that they did |
| What a tool's input can carry | The helper, after the rules | `chpasswd` reads `name:password` lines. A line break in a password would be a second line, for a second account. The sign-in name also becomes a folder name and an argument |
| Only this system's time zones | The helper | The name becomes a path under `/usr/share/zoneinfo`: a name of the right shape, naming a zone file, not under `posix/` or `right/` |
| The home folder is never erased, overwritten or handed to another name | The helper | See [A home folder that is already there](#a-home-folder-that-is-already-there) |
| One Finish at a time | A lock on the state folder | Two requests cannot both find the computer without an account |
| The journal | The helper | An interruption can be completed or undone. See below |
| The marker goes only when the account is whole and on the drive | The helper | Until then the next start can still tell that this is first start. No interruption leaves a computer with neither an owner nor a first start |
| No copy from before the account outlives Finish | The helper, through Restore | Going back to one would bring first start back for whoever is at the keyboard. See [Copies saved before the account](#copies-saved-before-the-account) |
| Stop listening after Finish | The helper stops the socket | Nothing is left to ask for. At the next start the condition keeps it off |

**One set of rules for a name.** [LumenAccount](../kit/LumenAccount.h) in the kit says what a name, a sign-in name and a password may be, for the installer and for these pages. `first-start/rules` is that same source built as a small program, so the helper asks the kit's rules and has none of its own that could come to differ. It gets the three answers on its standard input and runs as `nobody`.

### Finish

One request makes one account, and it is an administrator:

1. Refuse unless first start is due, and check every answer.
2. Write the journal: the sign-in name, the name, the time zone, and whether a home folder is being adopted. Never the password.
3. `useradd`, with the groups the installer gives its account (`installer/engine/calamares/modules/users.conf`; the package test fails when the two lists differ), `/bin/bash`, and a group of its own. The account is made **locked**: until the next step nobody can sign in to it.
4. `chpasswd`, with the password on its standard input. The helper then reads back that the account has a password that can be typed.
5. The time zone, as the installer writes it: `/etc/localtime` and `/etc/timezone`.
6. The formats of the place (dates, the clock, numbers, money), from the time zone: `/usr/lib/lumenstep/region-formats apply --zone ZONE`, the shell's script that the installer's last step also runs. A place it does not know, a failure, or a desktop without the script leaves the formats as the language has them and holds nothing up.
7. Everything is flushed to the drive, the journal says that the marker is going, and the marker is removed.
8. When Restore is installed and the drive is arranged for it, every copy saved before the account is removed (`restore/restore forget-unowned`). See [below](#copies-saved-before-the-account).
9. The journal is removed.
10. A copy of the system **as set up** is saved (`restore/setup --set-up`), listed as "When this computer was set up". It is now the earliest copy there is.
11. The answer is sent, and the socket is stopped.

No root account is made or unlocked. Root stays locked, and the owner administers the computer with their own password, as after an ordinary installation.

An account never exists without a password that can be typed, except locked and for the moment between steps 3 and 4. A power cut in that moment is what the journal is for.

### Interruption

A power cut before Finish leaves nothing written, and first start begins again.

During Finish the journal (`/var/lib/lumenstep-first-start/journal`, root, 600) names the last completed step. `helper recover` reads it under the lock: from the chooser at each start of greetd, and before each request, so a helper that was killed without a restart is tidied up by the next thing the flow asks.

- **The account has no password yet.** The password was only ever in memory, so the account cannot be completed. It is removed with `userdel`, without `--remove`, and first start begins again. It is only removed when the marker stands, the journal names it, it is locked, and it is the one account on the computer. The home folder made for it stays, with nothing in it but the system's starting files: the same sign-in name gets it back, and another name is kept away from it, as below.
- **The account has its password.** It is whole. The remaining steps are carried out from the journal: the time zone, the formats, the marker, the copies from before the account, the copy as set up. The socket is stopped then as after Finish.
- **The marker is gone and the journal says it was going.** The account was whole. What is owed is the removal of the copies saved before it and the copy as set up, which touch no account, so this is carried out whoever has an account by now.
- **A journal that cannot be read**, that names an account which is not there, or that is found without the marker, is thrown away and nothing else happens (the case above is the one exception). The marker gates recovery as it gates everything: beside a marker that is not as the installer writes it, a half-made account is left as it is, locked, and the log says so.

The removal of a half-made account is flushed to the drive before its journal goes, so a second power cut cannot leave the account without the journal that would remove it.

Each remaining step can be done twice without harm. If a tool fails during Finish, the same recovery runs before the answer is sent, so nothing stays half made.

`LUMEN_FIRST_START_STOP_AFTER=STEP` in the helper's environment makes it kill itself after writing that step to the journal. It exists for the tests, which set it through a systemd drop-in. All it can do is interrupt.

## Copies saved before the account

[Restore](../restore/README.md) saves copies of the system and never of home folders. On a computer set up for someone else, nobody has an account in any copy saved before Finish: the installer's "When LumenStep was installed", one from each start, the hourly ones, the ones before and after an update.

Going back to a copy from the startup menu needs no password, by design, so that a desktop that will not start can be repaired. Going back to one of these would bring first start back, for whoever is at the keyboard, on a computer whose `/home` still holds the owner's folder. Naming themselves as the owner did, they would be handed it with a password of their own choosing. A copy of a computer with no owner is also of little use as a place to go back to. So **Finish removes them** (the maintainer's decision of 2026-12-25), and the copy "When this computer was set up" becomes the earliest.

- **Which copies.** Every copy nobody has an account in, and every copy that holds the marker. It is decided by what a copy holds and not by its label or its date: the clock and the time zone may change at Finish, and a copy saved while Finish was under way can hold the account and the marker both.
- **Who removes them.** Restore, with `restore forget-unowned`, as root. snapper deletes them, and the startup menu is written again before the command returns. The helper deletes nothing itself.
- **The order.** The account is whole and on the drive, the journal says the marker is going, the marker goes, the earlier copies go, the journal goes, the new copy is saved.
  - The marker goes first because a copy is a picture of the system. Only when the system no longer holds the marker can no new copy hold it. Removing the copies first would leave a moment in which a start or the hour saves one more.
  - The journal stays until the copies are gone. If they could not be removed, or the power went in between, `helper recover` asks again at each start of greetd until none is left. Finish does not wait for that: the owner has their account and is signed in, and `copy` says `failed`.
  - The new copy comes last, so that it is not saved beside copies that are still owed a removal, and holds no journal.
- **If the new copy cannot be saved**, the earlier ones are gone all the same. A computer with no copy for an hour is the smaller harm, and the next start saves one.
- **What is not removed.** A system that Restore set aside when someone went back to a copy from the startup menu before Finish (`@rootfs_backup_…`) is not a copy. Nothing offers it, and only an administrator's own tools reach it. Restore keeps the newest and removes older ones as before.

One more guard was considered and not built: a record that first start was finished, kept outside the system so that no copy could undo it. Every part of the drive that Restore leaves alone (`/home`, `/var/log`, `/var/cache`, the copies' own folder) belongs to something else, and a record that outlived a new installation on the same drive would keep that installation's first start from ever beginning. Removing the copies needs no such record.

### A home folder that is already there

First start can still meet a home folder for the name it is given: Finish was interrupted after the account's folder was made, a copy from before the account could not be removed yet and someone went back to it, or the drive held one before LumenStep was installed.

- **The same sign-in name** gets that folder back as it is. The account is made with the number that owns the folder, nothing is copied into it and nothing in it is changed. The answer says `"home": "kept"`.
- **A different sign-in name** gets a new, empty home, and a number that owns no folder in `/home`. The earlier folder stays where it is, belonging to nobody.
- **Something else in that place** (a link, a file, a folder of root's or of a system account) is refused with `home` and left alone.

## Tests

```bash
bash first-start/package-test build/packages/lumenstep-first-start_*.deb   # after packaging, needs the network
bash login/greeter/test                                                     # after packaging: which session greetd starts
/usr/bin/python3 first-start/vm-test.py                                     # after packaging: a virtual machine
```

Everything here that makes or removes an account runs in a throwaway container or a virtual machine on a virtual drive, with made-up people. Never run `first-start/test/checks.py` anywhere else. It refuses.

- `first-start/package-test` installs the package on a bare Debian with systemd running, in a container, and uses the real `useradd`, `chpasswd`, `userdel` and PAM:
  - installing and upgrading on a computer with accounts and no marker changes no account, sign-in rule or service, and nothing listens;
  - the order in which `greetd.service` takes its settings: the sign-in screen's, then the chooser, then the USB drive's;
  - every refusal: no marker, a marker beside an account, a forged marker (other contents, a link, another owner, loose permissions), another account asking, root asking, and 31 requests with a bad name, sign-in name, password, time zone or shape;
  - Finish: the groups, a working password and a wrong one, root still locked, the time zone, the copies from before the account removed once the marker is gone, the copy saved after the marker and the journal are gone, the socket stopped, a second Finish refused;
  - the helper killed after each of the six steps, and a tool that fails: undone or completed, the marker standing until the end, and the socket stopped once it is completed;
  - cut off after the marker went, or with copies that cannot be removed yet: they go at a later start, and no account is touched for it;
  - a journal that is broken, names somebody else's account, or stands beside an empty marker: nobody is removed;
  - a home folder adopted byte for byte, a different name kept away from it, and what is not a home folder refused;
  - the network requests through a stand-in for `setup-network`, with the Wi-Fi password only on its standard input, and the time zone estimate asked without root;
  - the owner signed in through a stand-in for greetd that asks the real sign-in rules;
  - neither password, nor a name, in the journal, any file, any command line or any environment;
  - removing the package.
- `./lumen first-start-test` checks the pages alone, against a stand-in for `ask`: see [Trying it without a computer to set up](#trying-it-without-a-computer-to-set-up).
- `login/greeter/test` checks the packaged chooser and session: a marker and no account starts the flow, and a marker beside an account, no marker or a forged one starts the sign-in screen as before. It then drives the pages by keyboard in that session to Finish, against stand-ins for the helper and greetd.
- `first-start/vm-test.py` takes an installed system on a virtual drive (`build/iso/test/installed.qcow2`), installs the built packages into it, removes its account and writes the marker, as the installer does. It then drives the pages by keyboard: Escape on the first page, a simulated Wi-Fi network with a wrong and a right password, the time zone by a town, a name, and passwords that are too short and that differ before the right ones. It checks the owner is signed in on the seat, that their password opened the Login keyring, that Welcome meets them, that the helper refuses from then on, and that after a restart the sign-in screen is back. It checks that no copy from before the account is left on the drive, in Restore or in the startup menu, then goes back to the copy "When this computer was set up" and finds the owner's account and no first start. `kill` turns the computer off from the flow's own **Shut Down**, then switches the machine off during Finish, once before the password is set and once after. At each of those sign-ins, the owner's very first included, a program of the session must find the Login keyring open and keep a secret in it without being asked anything (see [What APT installs](../login/README.md#what-apt-installs)).

Not covered: real Wi-Fi hardware before an account exists (the virtual machine has simulated radios), and real firmware with Secure Boot.
