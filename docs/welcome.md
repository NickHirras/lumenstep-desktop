# Welcome at the first sign-in

The installer asks only what it needs to install. What makes the computer someone's own comes after the first sign-in, in **Welcome**: a Wi-Fi network for a computer that has none yet, a picture, online accounts, the assistant and an offer to send a hardware report, then one page on finding your way around. It asks for nothing the computer needs. Every step can be skipped and done later, and the last page says where.

This page is for people working on it. [Setup flows](hig/workflows.md#setup-flows) in the HIG is the standard the screens follow, including the rules for an optional step, for a flow that opens unasked and for asking before anything is sent.

## When it opens

The shell opens Welcome once, at an account's first sign-in to an installed LumenStep. `desktop/first_sign_in.py` decides, and keeps the answer in `~/.config/lumenstep-welcome.json`.

- Every new account sees it, not only the one the installer made. On a computer that was [set up for someone else](installer.md#setting-up-for-someone-else), the owner makes the account at [first start](../first-start/README.md), is signed in, and is met by Welcome next.
- An account that has used LumenStep before never does. Saved desktop settings, an imported profile or the log of an earlier session count as use, so an upgrade stays quiet. The record is written for it without opening anything.
- It stays closed in a session started from the USB drive, in Preview, in the nested desktop, in a test session, when the shell restarts and when the session was started to open one app.
- The record says `pending` once the shell has decided to open Welcome and `seen` once its window has appeared. Once seen it never opens again: closing the window, a crash or a power cut cannot bring it back. A Welcome that never managed to appear is offered at the next sign-in.
- When Welcome opens, the windows of an earlier session are not offered back. There are none at a first sign-in.

Welcome stays in All Apps and in search for anyone who wants it again. It is not in the dock.

## The pages

| Page | The decision | Left for later in |
| --- | --- | --- |
| Welcome, *name* | **Get Started**, or **Not Now** to close | |
| Connect to the internet | Only on a computer that is offline and has Wi-Fi. The networks in reach, the strongest first, none chosen: **Connect** joins the chosen one, asking for its password on a page of its own, and **Skip** is beside it. Once connected, by a network or by a cable plugged in meanwhile, the primary is **Continue** | The top of the screen, and Network |
| Choose a picture | Fifteen pictures and the account's initial, **Choose a File…**, or with a camera **Take a Photo…**. It arrives on the picture in use, so Return changes nothing | Users |
| Take a photo | A square, mirrored picture from the camera. **Take Photo** is Return. **Back** and Escape return to the pictures. After the window was out of sight, the screen locked or the camera was left on for three minutes, the camera is off and the button is **Turn On Camera** | |
| The photo | The photo, with the camera closed. **Use Photo** is Return, **Retake** opens the camera again. **Back** and Escape return to the pictures without it | |
| Add your accounts | **Add an Account…** opens the usual sign-in window. The primary is **Skip** until an account is connected, then **Continue** | Online Accounts |
| Do you use an AI assistant? | **Not now**, or **Yes, set it up**, which opens System Settings on Actions & AI | Actions & AI |
| Help LumenStep work on more computers | The whole report, then **Don't send** or **Send this report**. See below | About |
| Finding your way | Nothing to decide: four things that are always in the same place, each beside the symbol it has on the screen. **Continue** | |
| You're all set | What was set up, and where each skipped step lives | |

A page whose service is missing is left out: no network page on a computer that is online already or has no Wi-Fi, no picture page without AccountsService, no accounts page without the accounts hub, no assistant page without Assistant, no report page without its sender. The report page is also left out for an account that has already sent the report this computer would send now. With nothing to offer, the first page says the computer is ready and has only **Done**.

Google Drive is not a step. Signing in to Google connects mail, calendar and contacts, and Drive in Files is a switch of its own, **Drive** in Online Accounts, with a sign-in of its own in the browser. So when a Google account is connected and that switch is off, the last page says where it is, among the things left for later. That holds for an account from before Welcome too, and the line goes once Drive is on. The account service offers that switch only where LumenStep has [a registration with Google for Drive](../google/README.md#drive-and-large-folders). On a build without one there is no switch and no line: Welcome never points at something this computer does not have.

**Connect to the internet** comes first, because the steps after it are better online: accounts need a connection, and so does sending the report. It is the installer's Internet page, `LMConnectStep` in LumenKit ([Share a step between flows](../kit/README.md#share-a-step-between-flows)), with Welcome's own words for it, so the two read and behave alike. What differs is who joins and who the network is saved for:

- Welcome joins as the person signed in, with no password of the account and no administrator: `welcome/helper network join` runs the shell's `setup-network join --as person`, which asks NetworkManager the way the panel's Wi-Fi control does and saves the network for that person alone.
- A standard account, in no group but its own, may do that while it is signed in at the computer: Debian's NetworkManager lets the person at the seat use networks and keep connections of their own. A network saved for every account is an administrator's change, which is why Welcome never asks for one: asked that way, NetworkManager waits for an administrator's password.
- NetworkManager's rules can still say no, to the same account when it is not the one at the seat, or on a computer whose administrator changed them. It answers "Not authorized to control networking", the helper answers `refused`, the page says so in one sentence under the list, and **Skip** is still beside **Connect**.
- A wrong password takes NetworkManager about 25 seconds to give up on, and it says nothing about why. The helper looks at where the attempt stood, still at the network's key and not yet asking for an address, and answers `password`, so the page explains beside the field and keeps what was typed.
- The page exists only when `helper state` finds the computer offline with Wi-Fi to join. Online already, by a cable or a network the installer carried over, or with no Wi-Fi, there is no page: the accounts page then says the computer is offline, as it always has. If a connection appears between that look and **Get Started**, the page is left out.
- Skipped, the last page says where to connect: from the top of the screen, or in System Settings → Network. Joined, or settled by a cable, it says the computer is online.

The picture page arrives on the picture the sign-in screen shows now. For a new account that is the initial: the `~/.face` Debian gives every new account is not a picture anyone chose, and the sign-in screen does not show it.

**Take a Photo…** is offered only on a computer with a camera, and the two pages behind it follow [Take a photo](hig/workflows.md#take-a-photo) in the HIG. The helper names the camera without opening it, the way System Settings finds one, so the infrared camera beside it is never used. Welcome opens the camera itself, which is why the privacy indicator in the panel says **Welcome** while the live picture is on show, and why the camera is closed on every way off that page: the photo taken, Back, Escape, the window closed, Welcome quitting or failing. There is no countdown. The photo is the square in the middle of what the camera saw, mirrored as it was shown. **Use Photo** writes it as a PNG into a folder of the session that only the account can read and makes it the chosen picture, exactly as a chosen file would be. Nothing is saved to the account until **Continue**, and the file is removed when Welcome closes. A camera that gives no picture says so after four seconds and keeps trying, and the way back still works.

The camera is never left on where nobody can see its picture. LumenKit closes it when Welcome's window is minimized or shown on no screen, when the screen is turned off, and when the screen locks, which is also how sleep and a lock after going idle arrive. Left on with nothing pressed and the pointer still for three minutes, it turns off as well. Coming back does not open it: the page says the camera is off and its button reads **Turn On Camera**. The lock is learned from the file the session keeps while its screen is locked (`$LUMEN_RUN/locked`, made by `login/lock`), which Welcome's process watches without polling. The window is learned from the compositor through LumenStep's Wayland backend. A session with no lock screen, such as a preview, has no such file, and there the rules about the window still hold.

**Finding your way** comes after the steps, whichever of them there are, and again whenever Welcome is opened from All Apps. With nothing to set up there is no such page: the first page is then also the last. Its four rows say what the desktop does:

| Row | What it says | Where that is decided |
| --- | --- | --- |
| All Apps | The first button in the dock at the bottom of the screen. Open it and type to search | The dock's order in `desktop/native_launcher.py`. The search has the keyboard when All Apps opens. The dock stays at the bottom when it is set to dodge windows. A new account has it at the bottom |
| System Settings | The last button in the dock | The same order |
| Menus | Most apps keep their menus at the top of the screen, not in their window | The panel, `desktop/native_panel.py`. An app that hands over no menus keeps them in its window, hence "most" |
| The star | At the top left. Open it for Lock Screen, Log Out and Shut Down | `build_system_menu` in `desktop/shell.py`, for an installed session, which is the only place Welcome is offered |

The page names only what is on the screen, by the words it carries there, and no keys. Its symbols are drawn in `welcome/app/main.m` to match what the desktop draws: the dock's nine dots and crossed tools, the bar across the top, and the panel's star. When the dock, the panel or the star's menu changes, change this page with it: the words are the `way.` entries of the catalog.

The pictures in `welcome/pictures` were made for LumenStep. `welcome/pictures/README.md` records how, and the name a screen reader gives each.

## Parts

- `welcome/app` is the app, built on LumenKit's [setup flow](../kit/README.md#build-a-setup-flow). `LWModel` holds the order of the steps and what was done. `main.m` builds each page from it. Every word is in `English.lproj/Localizable.strings`. The camera is LumenKit's [LumenCamera](../kit/LumenCamera.h), in the app's own process, which is why `lumenstep-welcome` needs `libv4l-0t64`.
- `welcome/helper` does everything outside the window and reports JSON lines: what this computer can offer and which camera it has, whether there is a network to join and the joining of one (through the shell's `setup-network`, as the person), the picture (through AccountsService, as the account itself), the list of online accounts with whether Google Drive is on for each, and the sign-in window (through the accounts hub), whether the computer is online, the report and the day one like it was sent, and opening a System Settings page. It runs as the person and needs no password.
- `welcome/report.py` writes the hardware report.
- `welcome/send-report` sends it, and `welcome/report-form.json` says where (with `welcome/report-cloudflare.json` staged alongside it for the first-party `https://telemetry.lumenstep.org/v1/hardware` JSON cutover).
- `desktop/hardware_report.py` is how System Settings asks the helper for the report and to send it. The row is in `aboutPage` of `desktop/LumenSettings.m`.
- `desktop/first_sign_in.py` is the rule above, and `desktop/shell.py` asks it once at startup.

Welcome is registered only in an installed session. It changes the real account, so Preview and the nested desktop do not offer it.

## The hardware report

The report helps LumenStep find out which computers it runs on and which parts it does not recognize yet. It says what was seen and never that a part works: nothing is played, opened, scanned or put to sleep to find out, and the person is asked nothing. Reports go to a Google form that the project reads. The person decides, on a page or a sheet that shows the report whole.

`welcome/send-report` reads the report on its standard input, sends one HTTPS post and exits 0 when the endpoint took it. The post has three answers: **Report** is the text, whole, and **Computer** and **LumenStep version** are that text's own two lines, repeated so the answers can be sorted. Nothing else is in it: no cookie, no identifier, and a plain name for the program in place of a browser's. It follows no redirect, gives up after ten seconds, never tries again and prints nothing. The helper offers the report step only where the sender is installed.

**Where reports go is in `welcome/report-form.json` and nowhere else**: either `"fields": {"computer": ..., "version": ..., "report": ...}` for an `application/x-www-form-urlencoded` form post, or `"format": "json"` to post `{"computer", "version", "report"}` as `application/json`. While live installations post to the Google form, `welcome/report-form.json` keeps the form's `entry.` numbers unchanged, and `welcome/report-cloudflare.json` holds `{"url": "https://telemetry.lumenstep.org/v1/hardware", "format": "json"}` ready to replace `welcome/report-form.json` once the Cloudflare Worker (`telemetry/worker.js`) is cut over on DNS. The sender refuses any address that is not `https`. `LUMEN_WELCOME_FORM` names another such file, which is how the tests point it at a stand-in on the same computer.

The page says who reads the report, the LumenStep project, and how it gets there, through a Google form. It does not present Google as a second reader, because the report says nothing about the person. What Google learns in passing is what any website learns: the internet address the post came from, and the time. That is written here and not on the page. The project sees the three answers and the time, not the address. Anyone can post to a public form, so answers are read with that in mind.

Fixed wherever reports go:

- It is opt-in. The page arrives on **Don't send**, and the sheet in System Settings on **Don't Send**.
- The exact text is shown first, whole and selectable. What is sent is that text and nothing else.
- A send that fails says nothing and holds nothing up, in Welcome and in System Settings alike. Welcome's last page then reads as it does for someone who chose not to send: the report can be sent any time in System Settings → About.
- The report carries no serial numbers, hardware addresses, computer name, account name or network names.

The last rule holds by construction, not by filtering. `report.py` reads only what the kernel shows an ordinary account, and only fields that cannot hold a serial number, an address or a name someone typed:

- the maker's name and model, the processor and the amount of memory;
- the numeric identifiers of each part and the name of the driver bound to it;
- for graphics, whether the driver gave the chip a render device, and the sizes of the connected screens;
- whether a brightness control is present;
- for Wi-Fi and Bluetooth, whether an interface or an adapter appeared, and whether the radio is switched off, by the system or by a switch on the computer. A wireless interface's name can be its hardware address, so the name is used as a path and never written;
- for sound, how many playback devices the cards have, and for the camera, whether a capture device is present. Cameras wired to an Intel image unit are listed beside the USB ones;
- whether the built-in pointer was recognized as a touchpad;
- a fingerprint reader, found by its USB numbers in the table udev ships (`60-autosuspend-fingerprint-reader.hwdb`), with the libfprint driver Debian has for it or the note that it has none;
- whether the computer's own battery is present and reports its charge, never the charge itself;
- the sleep modes the kernel offers;
- whether Secure Boot is on, and the LumenStep and kernel versions.

A file that could name someone often sits beside one the report needs: a battery's serial number beside its charge, an adapter's address beside its driver, a camera's name beside its entry. Only the second is ever opened. Before the text is shown, anything shaped like a hardware address and the account's own names are removed all the same.

The heading carries the report's format, now 2. Format 1 said `works` for a touchpad and `accelerated` for graphics, which claimed more than was seen. The sender goes by the heading's first words and the Computer and LumenStep lines, which have not changed.

`python3 welcome/report.py` prints the report for the computer it runs on and sends nothing.

### A report that was sent

When a send succeeds, the helper writes `~/.config/lumenstep-hardware-report.json` for the account: the day, and the report's **Computer** and **LumenStep** lines, which are the two the form already lists reports by. Nothing else of the report is kept, and no hash of it. The record is per account, and it is a file of its own because `lumenstep-welcome.json` is rewritten whole at every sign-in.

While those two lines match the report this computer would send now, Welcome leaves the report page out and System Settings shows the day. When either changes, a different computer or another LumenStep version, the report is offered again in both. A record that cannot be read counts as no record. A record that cannot be written does not turn a send that worked into one that failed: the report is offered again, and that is all.

### In System Settings

**System Settings → About** ends with **Help LumenStep**: a **Hardware report** row with **Review…**. It opens a sheet with the whole report, selectable, **Don't Send** and **Send**. Focus, Return and Escape are on **Don't Send**. After a send that worked the row reads **Sent on** and the day, with no button until the computer or the LumenStep version changes. A send that failed leaves the row as it was and says nothing, as in Welcome.

Settings ships in `lumenstep-shell` and the helper in `lumenstep-welcome`, which depends on it, so the shell looks for the helper when About opens. The row is there only when the helper answers with a report and a sender, in an installed, personal session. Preview, the nested desktop and a session from the USB drive have no row. `LUMEN_WELCOME_HELPER` names a stand-in helper for tests, as it does for Welcome.

The shell asks the helper, never the form: `helper report` for the text and the day, and `helper send` with the text the sheet showed on its standard input. So what is sent from Settings is exactly what was read, by the same one program, and Welcome and Settings cannot disagree about what was sent.

**Copy System Info** on the same page is another thing. It is a longer summary for the person's own use, it can include the serial number once revealed, and it goes to the clipboard and nowhere else. The report row has its own heading, says that it has no names or serial numbers, and says that Copy System Info is separate.

## Tests

```bash
./lumen welcome-test             # the checks below, no VM
bash welcome/app/unit-test       # decisions, words, the report and the helper
bash welcome/app/ui-test         # every page, by keyboard, with screenshots in build/welcome-ui
bash welcome/app/ui-test compact # one scenario
bash welcome/session-test        # after packaging: the packaged session, signed in to four times
bash desktop/about-ui-test       # the report row and sheet in System Settings, with a made-up report
```

Nothing here touches a real account, a real accounts service or the network. **No test posts to the real form.** Every one that sends names a stand-in, `welcome/test/fake-form`, on the same computer.

- `welcome/app/tests.m` covers the order of the steps, the network first where there is one to join, leaving one out, going back, the two camera pages, where Finding your way comes and what the last page lists, the network and the Google Drive line included.
- `kit/copy-lint.py` reads the catalog: no technical words and no key missing or unused.
- `welcome/test_report.py` builds a made-up computer with planted serial numbers, addresses and names, and checks that the report describes the computer and carries none of them. It also lists every file the report may open and fails when another is opened, so reading a new field is a decision. A chip with a driver and nothing to show for it, a radio switched off either way, a battery that reports nothing and a reader Debian cannot run each say so.
- `welcome/test_send_report.py` runs the sender against the stand-in endpoint in both form-urlencoded (`report-form.json`) and Cloudflare JSON (`report-cloudflare.json`) modes: one post with the three answers and nothing that tells computers apart, an endpoint that refuses, redirects, is slow or is not there, text that is not a report, and an address that is not `https`. It reads the live config files and connects to nothing external.
- `welcome/test_helper.py` runs the real helper against stand-ins on a private bus: an accounts service, an accounts hub, a sender, the form, System Settings and the shell's network helper. A network is offered only offline and with Wi-Fi, a slow or senseless answer offers none, and a request to join reaches the stand-in unread, as the person. `desktop/setup-network-test` covers the network helper itself against a stand-in `nmcli`, a refusal by NetworkManager's rules included. A report that was sent is remembered until the computer or the LumenStep version changes, a damaged record counts as none, and a record that cannot be written leaves the send a success. It names the cameras itself, so the computer that runs it is not asked about its own.
- `desktop/test_hardware_report.py` runs System Settings' side of its private channel against the real helper and the real sender, with the stand-in form: About is offered the report, what is sent is the text the sheet showed, the day appears afterwards, a form that refuses changes nothing and says nothing, and a session that is not an installed sign-in is offered nothing.
- `desktop/about-ui-test` drives the row and the sheet in the real System Settings through AT-SPI, by keyboard and by pointer, with a made-up report and no helper: Return and Escape send nothing, Tab reaches **Send** and the report, Select All and Copy leave the sheet open, the sending and sent rows, no row without a report, and dark and 320-pixel captures.
- `desktop/test_first_sign_in.py` covers the once-only rule, including an upgraded account, a live session and a record that cannot be written.
- `welcome/app/ui-test.py` drives the real app under Xvfb against `welcome/app/test/fake-helper`: skipping everything with Return, doing everything, a refused picture and an unreadable file, a sign-in window that is closed, offline then online, the network page (a wrong then a right password, a cable plugged in part way, a join that is refused or fails, no network in reach, and no page with no Wi-Fi, when online, or once a connection has appeared), a failed send, missing services, a report already sent, a photo taken, retaken and used, the ways back from the camera, a locked screen closing the camera and **Turn On Camera** opening it, a camera that gives no picture and a computer with none, leaving by Not Now, Escape and closing the window, Tab and Shift+Tab around a page, Finding your way by keyboard, and the regular, 360 × 640, dark and Reduce Motion variants, with Finding your way at the smallest window as well.
- `welcome/session-test` installs the built packages in a throwaway container and signs a made-up person with an empty home in to the real session, headless. Welcome opens by itself, a Wi-Fi password typed on its page reaches a stand-in for the shell's network helper as a request to join as the person, a picture chosen with the arrow keys reaches a stand-in for the account service, **Yes, set it up** opens System Settings, **Send this report** posts the report once, as shown, to a stand-in form in the container, Finding your way is captured in front of the dock, the panel and the star it describes (`4-finding-your-way.png`, to compare by eye), and **Done** closes it. The next sign-in stays quiet. In it the packaged helper says the report is on record, and System Settings → About shows the day. With the record changed to another LumenStep version, About offers the report again: Return in its sheet sends nothing, and **Send** posts the same report through the packaged helper and records it. A sign-in with the first-sign-in record removed, which is what an account from before Welcome looks like, stays quiet too. A sign-in whose Welcome never appeared is offered it again, and Return on every page of it, the report's included, sends nothing.
- `./lumen iso-test install` meets Welcome at the first sign-in of a newly installed system, chooses a picture through the real account service and checks that it is recorded. It leaves the report on **Don't send**, so nothing is posted. An ISO built before Welcome existed is noted and passed over.

**No test opens a camera.** `LUMEN_CAMERA_SOURCE` names a drawn picture that stands in for one, or a camera that gives no picture, and the tests see the camera open and close through the app's own thread for it. `./lumen kit-test` covers the camera class itself, with minimizing, the lock, the window on no screen and a camera left on, for which a test sets the three minutes short with `LUMEN_CAMERA_UNUSED`. No test locks a screen either: the lock is that file, made in the test's own runtime folder. Welcome's window is taken out of sight by a real compositor only through the kit's other user: `bash desktop/users-photo-ui-test` minimizes System Settings from the dock, switches workspaces under it and turns its screen off.

Not covered by any of these: a real camera, beyond one check by hand on a laptop's built-in camera that read only numbers (pictures arrive, change, are the mirrored middle square, and the device is let go), so external, hot-plugged and other makers' cameras are untested; a real join through NetworkManager, a real Google sign-in, the assistant vendors' own installers, a post to the real form, and the report on hardware other than the sample and the computers it has been run on by hand. To check the real form, choose **Send this report** in a virtual machine and look for the row. Automated tests must not.

The network page was checked by hand against a real NetworkManager, in the session test's virtual machine with its two simulated radios (`login/vm-wifi`), no network card, the built packages and a new account in no group but its own, signed in through greetd: Welcome opened on the network page, a wrong password was explained beside the field and left no saved network, the right one joined with an address from the access point, and the network was saved with `user:` and that account's name as its only permission. Repeat it that way after changing `desktop/setup-network` or the rights it joins with. The stand-ins cannot tell you what NetworkManager allows.

## Not done yet

- **A fingerprint and a PIN.**
- **A camera that is plugged in while Welcome is open.** The picture page offers a photo when Welcome starts with a camera present.
- **Translations.** The app picks up any `.lproj` it is given.
