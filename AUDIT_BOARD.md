# Audit board

The hardening and polish sprint that began on 27 December 2026. LumenStep is for everyday people, so each screen has to be friendly, calm, fast and dependable. This board says what is being looked at, what was fixed and what was redesigned.

A lead from a scan becomes a finding only when it is confirmed in the code. A fix counts when it compiles, passes the tests for its area and, where one is feasible, has a test that fails without it. Security problems appear here once they are fixed.

## Slices

| Wave | Slice | Covers | Status |
| --- | --- | --- | --- |
| 1A | Foundation | `kit`, `theme`, `wayland`, `gallery` | Merged |
| 1B | Settings and hardware state | System Settings, Quick Settings, power, sound, network, displays, media keys | Merged |
| 2A | Shell | Dock, launcher, panel, notifications, switcher, widgets, capture, clipboard, session, greeter | Merged |
| 2B | Assistant and automation | Assistant, actions, MCP, console, dictation, captions | Merged |
| 2C | Files and Preview | `files`, `open`, `preview`, `restore` | Merged |
| 2D | People and accounts | `mail`, `contacts`, `calendar`, `google` | Merged |
| 2E | Media | `music`, `tv`, `camera`, `recorder`, casting | Merged |
| 2F | Store and system | `store`, `virtual-machines`, `activity`, `installer`, `first-start`, `welcome`, `protection` | Merged |
| 2G | Editor, Terminal, Reader and small apps | `editor`, `terminal`, `reader`, `dictionary`, `calculator`, `chess`, `fonts`, `projectcenter`, `gorm` | Merged |

## First scan

- No application code runs a command through a shell string.
- Worker threads that were opened have an autorelease pool. No leak was confirmed in the C allocations that were sampled.
- Most of the weight is in words: raw system errors, package names and protocol names reach people in Watch, Store, Virtual Machines, Camera, Reader and Terminal, often with no next step.
- State that jumps: the display brightness slider goes to the new value, back to the old one, then forward again.

## Fixed

### Foundation (1A)

- **Sliders that jump back.** A late reading replaced the value a person had just set. Kit sliders now hold the new value until the computer agrees, or for a second, and then make one move to the true value. `LMChosenValue` offers the same rule to switches and other controls. Covered by `kit/transport-test.m`.
- **Big and damaged archives.** A zip with a hundred thousand files took minutes to open, and two links that named each other crashed the app. Covered by `kit/archive-test.m`.
- **Canceling Print while it looks for printers** could crash the app. Covered by `kit/print-test.m`.
- **Dragging, copying or dropping more than 1,024 files** did nothing, without a word. Covered by `wayland/test-pasteboard.m`.
- **Menus** left a surface behind each time they opened, and one that the desktop dismissed could take the app down. Covered by `wayland/popup-test.m`.
- **Choosing a large photo in an Open panel** stopped the app for a third of a second, and the panel kept every photo it had shown in memory. Covered by `theme/tests/panel.sh` and `kit/disk-test.m`.
- **An item that goes away by itself** handed its place to its neighbour, so Return acted on something else. Covered by `kit/selection-test.m` and `desktop/clipboard-test`.
- **Typing a whole path in an Open panel** left **Open** disabled, and a damaged GIF crashed whichever app showed it. Covered by `theme/tests/panel.sh`.
- **Question marks for arrows, ticks and small triangles.** The Wayland backend now takes them from another installed font. Covered by `wayland/glyphs-test.m`.
- **Ctrl+Shift with a letter** could run the plain Ctrl command, and Caps Lock turned shortcuts off. Covered by `theme/tests/type.sh`.
- **Keep on Desktop and casting from Files** stopped the app while Widgets or the television took its time. Covered by `kit/widget-pin-test.m` and `kit/cast-test.m`.
- **Icons in dark appearance** nearly vanished where an app had already picked a color for it, as five in Listen's sidebar did, and secondary text was as strong as the rest. Covered by `theme/tests/appearance_unit.m`.
- **Commands that cannot be used now** stayed on in the menus of Activity Monitor, Store and others. Covered by `recorder/tests.m` and `desktop/test_selector_compare.py`.
- **Open apps that nobody used** kept the computer awake. In a test session Files woke over a thousand times a second, Assistant 38 and Listen 41. Files wakes 15 times now, and the other two fewer than 10. Cursors and progress indicators rest while the keyboard is in another app. `desktop/profile-apps` measures every app and fails when one does not rest. See `docs/app-performance.md`.
- **System Settings and Assistant** opened with an empty window or buttons without names. They open with their content.
- **First start, the installer and Welcome ignored the large text setting**, and in a small window some words were cut off. They follow it on every page now, and a page with more than fits scrolls while its buttons stay in reach. Covered by `kit/setup-test.m` and the large-text scenarios of each app's `ui-test`.
- **Return in a sheet with only a menu to choose from**, such as Extract Archive or a server's shared folders, canceled it. Such a sheet starts on the choice now. Covered by `kit/form-sheet-test.m` and `files/network-ui-test`.

### Settings and hardware state (1B)

- **The brightness slider** jumped to the new value, back to the old one, then forward again. One rule in `desktop/live_values.py` now decides what the panel, Quick Settings, System Settings and the keys show for brightness, volume, mute, sound device, Wi-Fi, Bluetooth and power mode, so they also agree with each other. Covered by `desktop/test_live_values.py` and `desktop/level-test.m`.
- **Dragging a slider** changed nothing until the hand let go. It is now heard and seen at once, every 40 ms, and always ends where it was let go.
- **A session helper that hangs** made each step of a slider wait a quarter of a second and opened an error window for each. There is now one plain message and the slider returns to the true level.
- **One failed reading** stopped the panel's status for the rest of the session. The next reading now follows.
- **The Auto-rotate tile** also started Dictation, and the Dictation tile did nothing.
- The panel no longer waits for the battery service on its main loop.
- **Changing a display, turning the screen and two clipboard buttons** stopped the panel for up to a second. They no longer do, and the previous display settings still come back by themselves if nobody chooses to keep the new ones. Covered by `desktop/test_displays.py` and `desktop/test_autorotate.py`.
- **A damaged picture as the wallpaper** closed System Settings as soon as Desktop & Dock opened. Covered by `desktop/test_row_notes_ui.py`.
- **Check marks were drawn as question marks** in Theme & Colors, panel menus and the Wi-Fi list, and the words on device buttons stayed small with large text. Covered by `desktop/test_service_names.py` and `desktop/test_row_notes_ui.py`.

- **Passwords typed in first start, the installer and Files** reached the on-screen keyboard as ordinary text, so it could suggest words for them and learn them. Covered by `wayland/touch-test.m`.
- **Every password field had the same name** in a screen reader, and the sheet that asks for a TV's code said nothing at all. Covered by `desktop/test_password_ui.py` and `desktop/test_row_notes_ui.py`.
- **A TV had a laptop beside it** in Settings and in the Cast panel. Covered by `desktop/test_casting.py`.

### Store and system (2F)

- **Store's pictures of apps** were kept in a folder in `/tmp` that every account shares, so another account could choose what Store showed or where it wrote. They are now in the account's own cache, and only a PNG or JPEG of a sensible size is opened. Covered by `store/offline-test`.
- **Activity Monitor could stop the wrong app.** When the selected process ended, the one beside it became selected. Nothing is selected now until the person chooses. Covered by `activity/test.sh`.
- **A virtual machine that went away by itself** handed its place to the first one, so the next command could start or delete another machine. Nothing is selected now until the person chooses. Covered by `virtual-machines/test-selection.m`.
- **Suspending the window manager** froze the whole desktop with no way back. It is refused, and quitting it warns that this signs the person out.
- **Priority** changed only one thread of an app, VPN traffic was counted twice, and Services never refreshed.
- **A virtual machine that is slow to answer** became "Unavailable" and could not be turned off. It keeps its name and can be forced off. Copies cut short by a power cut no longer block Trash and restore points or fill the disk. A long copy no longer holds up the library.
- **A new app source was thrown away** when a different one was broken. It is judged by itself now, and the broken one is named with what to do. Covered by `store/test.sh`.
- **Deleting a restore point** needed free space, so it failed on the full disk it was meant to help. It needs none now, and one that was cut off is finished later. Covered by `virtual-machines/test_engine.py`.
- **Activity Monitor** read the same files several times for each process. It uses about a third less of the processor while it is open. Covered by `activity/tests.m`.
- **Clone This Computer** stopped with an error on every Ubuntu 26.04 computer, because it did not know how its kernel modules are compressed.
- **Store could wait forever** for a small program that had already ended, and then showed "Reading…" for good. Nine apps waited in the same way. They share one wait now that cannot hang, and a change is never repeated. Covered by `kit/task-test.m` and `store/offline-test`.
- **Virtual Machines** chose another machine when the selected one went away by itself, so the next command could reach it. Covered by `virtual-machines/test-selection.m`.
- **Activity Monitor's rows** traded places under the pointer. They hold still while someone points at them, and names are shown whole.

### Shell (2A)

- **Signing in could delete a folder.** The new reader of `~/.profile` removed its temporary folder by a variable's name, and a profile that set the same name pointed it at a folder of the person's. It was on `main` for under an hour and in no release. Covered by `login/greeter/profile-test`.
- **A computer locked by itself did not go to sleep**, and a lock screen that crashed left a locked screen with nothing to type into. It now comes back, and the desktop stays private until the right password. Covered by `login/locker/recovery-test`.
- **A media player that hangs** stalled the whole desktop for more than half a second at a time. Covered by `desktop/activities-test`.
- **Emptying Trash from the Dock** asked nothing. It now asks, and Return alone never says yes. Large copies and drops no longer stop the Dock. Covered by `desktop/dock-stacks-test`.
- **Every open app woke ten times a second** for a screen reader that was not there.
- **One program could crowd out or imitate the notifications of others**, or fill the panel with icons. Covered by `desktop/notification-test` and `desktop/test_tray.py`.
- **A held Backspace** went on deleting after the on-screen keyboard was gone.
- **A screen recording** could outlive its stop button, and its parts were hidden files when the disk was too full to join them. Covered by `desktop/test_capture.py`.
- **A widget's name could point at another folder**, which Remove then deleted. Such names are refused. Covered by `desktop/test_widgets.py`.
- **Widgets** that read a slow folder or a slow server no longer hold up the desktop, and the cards come back after a crash.
- **Copied passwords** stayed in the clipboard helper's memory after they were forgotten.
- **An idle desktop woke all the time.** The shell service woke 63 to 88 times a second and wakes 9 times now, and an idle app went from 33 to about 8. Menus follow a change in a tenth of a second, sooner than before. See `docs/shell-performance.md`.
- **Signing out during a recording** took six seconds and takes a tenth of one. The recording is still saved. Covered by `desktop/test_capture.py`.
- **Copied pictures** stopped being kept once the shell had restarted. Covered by `desktop/clipboard-test`.
- **A copy to a Dock folder** that was cut off left half a file with the right name. It gets its name only when it is whole. Covered by `desktop/test_dock_stacks.py`.
- **Another program could pose as the network menu** in the panel. Covered by `desktop/test_tray.py`.
- **A damaged picture** closed the widgets or the wallpaper. It is shown as no picture. Covered by `desktop/test_backgrounds.py`.
- **A small file that unpacks to an enormous picture** could end the desktop from a message, a tray icon or the media controls. It is shown as no picture. Covered by `desktop/picture-test`.
- **A picture made to fill the memory** in a message, a tray icon, Quick Look or the media controls could take the desktop's shell with it, and a large photo was kept whole to be shown small. Each is kept at the size it is shown, and one that is too large is shown as no picture. Covered by `desktop/picture-test`.
- **Text read from the screen** was gone after signing out. It is kept as a draft in Editor.
- **A copy to Trash that was cut off** left items without the place they came from, so they could not be put back. That is written first now. Covered by `desktop/test_home_screen.py`.
- **A phone's photo** lay on its side in Clipboard History. Covered by `desktop/test_clipboard.py`.
- **Casting a window** waited for the displays on the panel's main loop. Covered by `desktop/test_status_controls.py`.
- **Defining a word in the launcher** read the whole dictionary for each letter typed, which a slow computer could not keep up with. It takes a sixth of the time now. Covered by `desktop/test_reference_mcp.py` and `desktop/test_native_launcher.py`.

### Assistant and automation (2B)

- **A question could hide part of the action**, and a yes could cover a different command or a file that was swapped meanwhile. Everything is shown now, a yes covers only that, and it is checked again after the answer. A command too long to show whole does not run. Covered by `desktop/test_lumen_mcp.py`.
- **Programs outside Assistant** could use desktop tools with their switch off, when new conversations start in Full Access. Covered by `desktop/test_lumen_mcp.py`.
- **Files with sign-ins and keys** of browsers, mail apps and command-line tools are shielded in Safe Mode, also inside a folder that is copied or moved.
- **Stop** left some agents running, and an agent that asked something unknown waited for good. Covered by `desktop/test_assistant_drivers.py`.
- **An Assistant window that stopped reading** held up the desktop. Only the first 40 conversations were saved.
- **New Tab** could jump back to the old conversation. Covered by `desktop/assistant-states-test`.
- **Dictation** lost the start of long speech without a pause, and a stuck speech helper blocked Stop. It also ends when the microphone is unplugged. Covered by `desktop/test_dictation.py`.
- **Replace** put half of a long answer in place of the whole selection, and a note made from a selection was gone after signing out. Covered by `desktop/test_actions.py`.
- **"Sent" and "Connected"** were said when nothing had happened. Files now go to phones through KDE Connect. Covered by `desktop/test_continuity.py`.
- **A question to Grok** could be read by other accounts on the computer while it was being answered. It now travels in a private file. Covered by `desktop/test_assistant_drivers.py`.
- **Dictation could type into a password field** of a browser or an administrator prompt. It refuses to start in one it recognizes, stops when the keyboard moves to one, and says why. Covered by `desktop/dictation-test`.
- **The on-screen keyboard** offered and learned words in password fields, and offered none in ordinary text of several lines. Covered by `desktop/test_osk.py`.
- **An Actions result** that could not be put in place was lost, and a long selection was left as it was. The result now stays until it is copied or closed. Covered by `desktop/actions-test`.
- **Words with accents** could not be looked up. Covered by `desktop/test_reference_mcp.py`.
- **Files and messages from a phone** showed their names on the screen while it was being shared. They wait without a banner now, while sharing, casting, presenting or recording. Covered by `desktop/test_privacy_pill.py`.
- **KDE Connect went on running** after Continuity was turned off. It stops now, unless another desktop started it, and then the page says so and offers to stop it. Covered by `desktop/test_continuity.py`.
- **An app that hangs** no longer stops the desktop when Assistant or search asks it to show something. The screen says what it waits for. Covered by `desktop/test_opening.py`.
- **Voice Dictation** wrote into the password questions of `sudo` and `ssh` in a terminal. It refuses there, never records what the computer plays in place of a missing microphone, and says on the screen why it does not start. Covered by `desktop/test_dictation.py` and `terminal/tests/test_bridge.m`.

### Files and Preview (2C)

- **Writing a USB drive or disc** could be reported as finished when nobody had seen how the writer ended. Files says that it could not confirm it. Covered by `files/disk-test.m`.
- **Copying a folder changed the permissions of files outside it** when a link in the folder led to them. Files never follows a link now while it copies, moves or deletes. Covered by `files/tree-test.m`.
- **A folder could not be moved to another drive**, or deleted from Trash unless it was empty. Both work now and can be stopped half way. An original goes only when its copy is on the disk and the same, and anything that changed meanwhile stays. Covered by `files/tree-test.m`.
- **A copy that will not fit** says so at once, with how much room is missing, and not after an hour.
- **Every photo shown stayed in memory** at full size. Files keeps the last few, no larger than the screen, and shows them the right way up. Covered by `files/preview-test.m`.
- **A long log or a file of short lines** stopped Quick Look for seconds. It shows the beginning and says how long the file is. Text from an older Windows can be read.
- **A heavy PDF page froze Preview** for as long as it took. Pages are drawn away from the window now, and only the ones that are looked at. Covered by `preview/LPTests.m`.
- **A damaged GIF or TIFF** could crash Files or Preview, and a small file could take all the memory. Covered by `kit/photo-test.m`.
- **A copy that was cut off** by a drive that was pulled out left a hidden folder as large as the copy. The next copy to that place clears it away, and never one that is still being written. Covered by `files/tree-test.m`.
- **Hidden items stayed in Trash** after Empty Trash, and an item whose name is in an old encoding was missing without a word. Files says how many there are, and offers to give them readable names.
- **A name can no longer pass a program off as a photo** in Files. Hidden marks in it are left out, and a warning says what kind of file it is.
- **Searching a PDF or copying its text** froze Preview on a page made to never end. Both have a thread of their own and can be canceled. Covered by `preview/LPTests.m`.
- **A new folder on a busy disk** was not selected, so the letters typed for its name were taken as commands.
- **The cover picture inside a song or film** was decoded at any size it claimed, and a moving GIF was read whole to show its first picture.

### People and accounts (2D)

- **Google Drive could stay open after logging out** and keep the next login out of it until the computer restarted. A session ends all its Drives together now, also when it is cut off, a login clears what an earlier one left, and what was not uploaded goes up then. Covered by `google/sign-in-test Logout`.
- **Reminders never fired.** Nothing had turned them on. They now come when they are due, for each date of a repeating event too, and Today moves on at midnight. Covered by `calendar/test-dates`.
- **A damaged calendar or address book** opened empty, and the next save wrote over it. The file is now set aside and named in the window. Covered by `calendar/test-dates` and `contacts/test-local-recovery`.
- **One event that repeats every second**, in an invitation from a stranger, kept a whole online calendar from loading. Covered by `google/test_eds.py`.
- **Emoji disappeared** from every message sent, **Reply All** answered one person, and **Forward** left the attachments behind without a word. Mail now writes to up to 20 people with Cc and Bcc. Covered by `mail/core-test.m` and `google/test_mailbox_service.py`.
- **Sent mail** had no copy in Sent on servers that do not make one. A message that never left says "Nothing was sent.", and one that may have left is never sent again by itself. Covered by `google/test_hub.py`.
- **Attachment names** can no longer hide their real ending, and a mail server that trickles cannot hold up a mailbox for good.
- **Editing the notes** of a three-day event cut it to one day, and importing a calendar file dropped its repeats. Repeating events can be deleted, with Undo.
- **A contact the service refused** could never be saved again, and one with only a phone number or an email address could not be saved at all.
- Calendar's **reminders** were seen only by someone looking at Calendar. They are desktop notifications now, with **Snooze 5 Minutes**, and answering one here or in Calendar answers both. Covered by `calendar/test-notifications`.
- A change to an online event that was **deleted elsewhere** stayed out of sight. It opens as a new event with the reason.
- Mail tells a message that **never left** from one that may have been sent, so nobody has to guess whether to send it again.
- A damaged or sideways **picture in a message or a contact** shows safely and upright. A contact's photo is kept at the size it is drawn, not the tens of megabytes of the original.
- A full Trash no longer blocks **deleting a contact**: Contacts names what would make room and asks.
- A full Calendar draws quickly, because it remembers which days an event falls on.
- **Reminders came only while Calendar was open.** A small program without a window gives them now, once each, also after a sleep, a change of the clock or time zone, or a crash. Covered by `calendar/test-reminders`.
- **An edited contact** could not be saved while Trash was full. Covered by `contacts/test-local-recovery`.

### Media (2E)

- **A recording was lost** when Recorder crashed, and deleted when the disk was full. It is now written as it is made, and found again at the next start. Without a microphone Recorder says so, where it used to save silence. Covered by `recorder/tests.m`.
- **Miracast showed the screen to whoever connected first.** Only the TV that was chosen gets it. Covered by `desktop/test_casting.py`.
- **A cast to a TV that was switched off** was still called casting, and one malformed answer stopped it from ever noticing. Answers without end no longer hang. Covered by `desktop/test_casting.py`.
- **An AirPlay cast** ends when its device is switched off, and what belongs to a stopped cast never touches the next one. Only devices on this network are listed, a Wi-Fi Direct screen is offered on that link alone, and a device that merely goes by a paired TV's name gets nothing. Covered by `desktop/test_casting.py`.
- **A channel that dropped or froze** stayed dead. It opens again by itself. Channel lists from the internet can no longer name files on the computer. Covered by `tv/tests_resilience.m`.
- **Recording a channel** stops before the disk is full.
- **Listen** read every song again at each start, and forgot the library when its drive was not plugged in. Covered by `music/tests_engine.m`.
- **An unplugged webcam** stayed "on" in Camera. Covered by `camera/tests_camera.m`.
- **Recorder** kept a whole recording in memory and stopped answering after **Stop** while it made the transcript. A recording is playable at once now, and the words follow in the background, with progress, **Cancel** and **Try Again**. Covered by `recorder/tests.m`.
- **A podcast feed, playlist or song tag made to be hostile** could freeze Listen for minutes. Covered by `music/tests_engine.m` and `music/test_sources.py`.
- **Listen's icons** could not be seen in dark, and several buttons in Listen and Watch showed a question mark where a symbol was missing from the typeface.
- **A Google Cast device was trusted by its name.** It now has to prove that it is the one that was cast to before, and gets nothing if it cannot. Covered by `desktop/test_casting.py`.
- **Listen and Watch stopped** for up to a second and a half at each cast command. They go on playing until the television has answered. Covered by `tv/tests_tv.m` and `music/services-test`.
- **Recorder wrote down every language as English.** It finds the language spoken now, and says so when its model knows only English. Covered by `recorder/tests.m`.
- **A wrong password in Connect to Library** closed the sheet in Listen and lost what was typed.

### Editor, Terminal, Reader and small apps (2G)
- **ProjectCenter and Interface Builder** emptied a project when the disk was full, and ProjectCenter emptied source text in an older encoding. Files are now written whole before they take the place of the old ones, and another app's change is kept beside yours. Covered by `projectcenter/test-safe.sh` and `gorm/tests/safe`.
- **Editor** wrote over a file that another app had changed since. It asks which text to keep, and the other stays in Version History. Covered by `editor/tests/workspace.m`.
- **Editor's Auto Save on leaving the window** did nothing in a LumenStep session when a person went to another app. It saves now. Covered by `editor/tests/workspace.m` and `editor/tests/relaunch.sh`.
- **Editor stayed open** when the system asked it to end while a question was on the screen. It ends, and keeps every text.
- **Terminal closed** when it was made narrower than a very long line. Covered by `terminal/tests/test_session.m`.
- **A large Reader library** kept the window from opening, Mark All Read stopped it for a second and a half, and so did the first search. Covered by `reader/tests.m`.
- **Dictionary** told a screen reader it was still searching after the search had ended, and Copy right after Return took the word in place of its definition. Covered by its session test.
- **Fonts** could not change favorites again once their list was damaged, and installed the same font twice. Covered by `fonts/catalog-test.m`.

- **Editor kept showing an old text** after another app changed the file. It now follows the file, and never replaces text with unsaved changes. A file that was removed is kept as unsaved text. Covered by `editor/tests`.
- **Saving to a network drive or an online account** failed because such drives rename a file after each upload. Covered by `editor/tests/buffer.m`.
- **A damaged list of open documents** stopped Editor from starting. The drafts now come back in untitled tabs. Covered by `editor/tests/session.m`.
- **Closing a Terminal window** could wait for a program that would not end, and a full scrollback of short lines takes a fraction of the memory. Covered by `terminal/tests/test_session.m`.
- **Reader accepts the address of a site** and finds its feed. A small download can no longer unpack into a huge one, and a mistake in an article's markup no longer hides the rest of it. Covered by `reader/tests.m`.
- **Calculator** takes a percentage the way a shop does, so 50 + 10% is 55, and shows no rounding dust. Covered by `calculator/tests.m`.
- **Chess** refuses positions that cannot be played, and its engine rests while nobody plays. Covered by `chess/tests/test_engine.m`.

## Redesigned

- **Settings → Network** was a menu of percentages and security codes beside a password field that was always there. It now looks for networks by itself, and each has its own row with **Connect**, **Join…** or **Forget…**. The password is asked for under the network it belongs to.
- **Settings → Power** groups its settings by purpose, in plain words, and Quick Settings uses the same words. Searching for the old names still finds them.
- **Settings → Theme & Colors** asked for two times on a 24-hour clock that did nothing most of the time. **Light from** and **Dark from** are lists now and appear with Automatic, where they matter.
- **Settings → Users** changes a password in a sheet that says in plain words what to do when it is refused. It used to open Terminal. Ubuntu's own `passwd` still does the work, so the sign-in keyring takes the new password too. Covered by `desktop/change-password-test`, `desktop/password-ui-test` and `login/test-keyring`.
- **Settings → Casting** starts with the TVs and speakers nearby. The choices follow in plain words, and port numbers and the name of the video encoder are gone.
- **Pairing codes** for Bluetooth, phones and TVs are asked for in one sheet that follows text size, narrow windows, touch and reading direction. It takes only the digits the device can show, the On-Screen Keyboard opens on its digits, and a device that gives up takes the sheet with it and says so on the page. Covered by `desktop/row-notes-ui-test` (`ROW_NOTES_ONLY=pairing`) and `desktop/connectivity-ui-test`.
- **Device names in Settings** wrap at a large text size instead of being cut, and what a device says is inside its own card. Casting says TV, Speaker or Mac, and Google Cast or AirPlay 2 only to tell two entries apart. `desktop/settings-walk-test` walks every page at 200% text and in the smallest window.
- **Switches in Settings** are named for what they turn on, "Suspend" is the one word for it everywhere, and searching for the old names still finds them.
- **Store** shows apps first, under their real names, and calls everything else a system component. Installed counted 474 "apps" where there were 3. A failure says what happened and what to do, with the raw output behind **Show Details**. The pages are now System Software, App Sources, Devices and Open a File. App Sources says first what is not working, and uses names such as "Ubuntu security updates".
- **Virtual Machines and Activity Monitor** say what is wrong and what to do in plain words. Process numbers and technical names are behind **Show Details**.
- **Store's search** forgives a typing mistake, takes words in any order and says what it looked for instead. App Sources says once that the computer is offline, with **Try Again**, and versions are shown as their makers write them.
- **Continuity** is for phones and tablets now. It offered to pair two computers, but that never carried a file and did not check who was on the other end. A phone pairs through KDE Connect with a code on both screens, sends and receives files, and shows its files in Files.
- **Assistant** starts with one step, **Install…** or **Sign In…**, in place of suggestions nothing could answer. A question is as tall as its content and says what **Allow in Thread** covers. A failed reply gives its whole reason and puts the message back in the composer.
- **Mail** has a calmer toolbar while reading, and shows Previous and Next only when the list is hidden. **Discard** acts at once and can be undone for 30 days. Without an account, **Accounts…** stands where **Send** would be.
- **Files** says what a job did in one sentence, such as "3 items copied to “Notes”", where it counted "3 complete, 0 failed, 0 skipped, 0 pending". A name that is already in use shows both items with their size and date, and says which is newer.
- **Places in Files** go by the names in the sidebar. Trash no longer reads "Home, .local, share, Trash".
- **Preview** says in the middle of the window why a file did not open and what to do, where it used to show an empty window with small print.
- **Preview's tools** are called Box, Pen and Marks, and the size of a page is in inches or centimeters.
- **Listen** says what is missing on an empty page and what to do, finds radio by a kind of music or a place, such as jazz or Vermont, and tells no internet from no match.
- **Watch** opens on "What would you like to watch?" with free TV, a video or a link, where it used to ask for playlists and guides. A channel that fails says so where the picture would be, with **Try Again** and **Next Channel**.
- **Notifications** look like the calendar beside them. With nothing to read there is no search field and no footer, only "All caught up".
- **Widgets, search, the overview and the Dock's menus** say things once and in everyday words. A widget has one sentence about what it is for, where it listed grid sizes and refresh modes.
- **A widget's menu** had up to 25 commands in one list. It has a few now, and Size, Show On, Workspace and When to Show each open a short list. **Workspace** is the one word for what was also called a desk or a desktop.
- **A screenshot** says where it was saved, with **Show in Files**. **Change Wallpaper…** is where the desktop is right-clicked, and Applications shows a scroller when there is more.
- **Clipboard History** says what it keeps, for how long, and that passwords can end up in it, before it is turned on.
- **Editor, Terminal, Reader, Chess and Fonts** say what happened and what to do, in place of system errors, "faces", "lingering" and HTTP numbers.
- **Calculator** starts with the plain keypad, an empty **Reader** offers Subscribe, and **Dictionary** suggests the words a person may have meant.

## Open

- Moving a virtual machine to Trash needs a little free space, and its settings still use words such as UEFI.
- When a full-screen program runs in Terminal and the window is made shorter, a few wrong lines can end up in the scrollback.
- The panel, Dock, launcher, menus and title bars keep their size when Large Text is on.
- Enter pressed in the launcher before the names of files are found can search the web instead.
- Files, Contacts, Mail and Store cannot be opened on a search, so the launcher does not offer it.
- Icons view in Files shows the same icon for every photo.
- The town search for a time zone does not forgive typing mistakes, as Store's now does.
- Store's memory grows slowly while it stays open.
- An app looks for its commands once a second for the menu bar, which costs Activity Monitor most of what it uses while paused.
- Nothing in System Settings turns Large Text on for LumenStep's own apps. They follow the setting when it is there.
- Events of an online calendar have no reminders.
- Deleting an online contact while Trash is full says only to free space and try again.
- In Calendar's week, the focus ring can sit a few pixels off its event after scrolling.
