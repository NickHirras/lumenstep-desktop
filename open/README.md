# Opening a file

`lumen-open` opens a file in its app. When no app on the computer opens that kind of file, it says so and leads to the Store, on the apps that do. Files, Mail, the dock and `xdg-open` all go through it, so a Word document met anywhere gets the same answer. The design is [A file with no app](../docs/hig/workflows.md#a-file-with-no-app) in the HIG.

| Command | What it does |
| --- | --- |
| `lumen-open FILE` | Opens the file, or asks in a small window of its own, which is the question and nothing else: LumenKit's [`LMQuestionWindow`](../kit/LumenQuestion.h). For callers with no window: the dock, a browser's downloads, `xdg-open` |
| `lumen-open --probe FILE` | Opens the file and exits 0, or prints the question as JSON (`title`, `message`, and `find` and `alternative` when they apply) and exits 3. For an app that asks in a sheet on its own window. Native apps use `LMOpener` in [kit/LumenOpen.h](../kit/LumenOpen.h), which does this |
| `lumen-open --find-apps FILE` | The answer **Find an App**: starts the Store with `-OpensKind TYPE -KindName WORDS -ForFile PATH` |
| `lumen-open --alternative FILE` | The answer **Open in Editor**, when the question offered it |
| `lumen-open --with APP.desktop FILE` | Opens the file in one app. The Store uses it after an install. If no app named the kind before, that app is remembered for it |
| `lumen-open --claims FOLDER` | Writes the hidden entry below into `FOLDER/applications` and prints how many kinds it names. The shell runs it. It shows nothing |

## What it decides

1. **An app names the kind: open it.** Only apps that list the kind themselves count. A Word document is a zip archive underneath and a drawing is text underneath, and neither makes Files or Editor the way to read one.
2. **Text opens in the text editor**, including lists, scripts and empty files, unless the kind is one of the well-known ones below.
3. **A program is explained, not offered apps.** Windows, Mac and Android programs and other executables get one sentence and **Done**.
4. **A file of no known kind is explained** the same way. There is nothing to search for.
5. **Everything else asks**: *No app opens “Budget.docx” yet*, with **Find an App**, **Cancel**, and **Open in Editor** when the file is text underneath. Return is **Find an App**, which only shows the Store. Escape and Close cancel.

The kind comes from the file's name first and its contents second, as everywhere else on the desktop. A document that has lost its extension is recognized when its contents say what it is (OpenDocument does, a Word document looks like any zip archive and opens in Files). The file is never changed, moved, copied or sent anywhere. The Store learns its kind and its path.

## Programs that ask the system

Firefox, and GTK and Qt apps, never run `xdg-open` for a file. They ask the system (GIO) which app opens that kind of file and start it. So `lumen-open` has a desktop entry of its own, `org.lumenstep.open.desktop`, that names the kinds it would ask or explain about: the well-known kinds in the table below and programs made for Windows, a Mac or Android, less every kind that an app on the computer names itself. A Word document clicked in Firefox's downloads list then arrives at the same small window. Firefox's own dialog offers it as **Open with Find an App**.

The entry steps aside by itself:

- **It comes last.** `login/installed-session` keeps it in a folder of the session (`LUMEN_OPEN_CLAIMS`, under the session's runtime folder) and lists that folder last in `XDG_DATA_DIRS`. Any app that names a kind is found before it, from the moment that app is installed.
- **It lets go.** The shell watches the installed apps ([desktop/open_claims.py](../desktop/open_claims.py)) and has `lumen-open --claims` write the entry again when they change. A kind an app now opens leaves the entry, so no list of apps for that kind names it, and comes back when the app is removed. Nothing is written when nothing differs.
- **It is not an app.** It is `NoDisplay`, so All Apps, search and the Dock leave it out. Files and Default Apps leave it out of their lists by name (`LMOpenerDesktopID` in [kit/LumenOpen.h](../kit/LumenOpen.h)), and `lumen-open` never counts it as an app that opens a file. It belongs to no package, so the Store has nothing to show for it.
- **It goes with the session.** Another desktop on the same computer never sees it, and nothing is written to the account's own choices of apps.

A drawing that Editor could show as text is asked about from Firefox too, with **Open in Editor** on offer, as it is from Files. Other executables (a program for another kind of Linux computer, say) are not in the entry: a program that asks about one gets the answer it always got.

## The table of well-known kinds

[kinds.json](kinds.json) is shared with the Store's lookup, [store/app_kinds.py](../store/app_kinds.py).

- `kinds` gives each well-known kind an ID, its types, the app to put first and the categories of app that suit it. The first match wins. `not` sets aside an app that says it opens the kind and is no use for it, such as an e-book editor for a letter.
- `apps` gives those apps a name, a launcher and one plain line, so the Store can name them on a computer that has never been online.
- `programs` lists the types that are programs for another system.
- `text` lists types that read as text though their names do not say so.

Each kind's everyday name is in [English.lproj/Localizable.strings](English.lproj/Localizable.strings) as `kind.ID.one` (“a Word document”) and `kind.ID.many` (“Word documents”). To add a kind, add it to both files. Kinds outside the table use the system's own description of the type.

## Where it is installed

`lumenstep-runtime` carries `LumenOpen.app` and `/usr/lib/lumenstep/bin/lumen-open`, which is first on the session's PATH. [login/xdg-open](../login/xdg-open) hands it every local file and leaves web addresses and other links to `gio open`. The dock's recent items call it in [desktop/dock_stacks.py](../desktop/dock_stacks.py).

## Tests

- `python3 -m unittest store/test_app_kinds.py` checks which apps are listed for a kind, from the sample catalog in `store/sample-catalog`.
- `bash open/ui-test` builds the opener, Files, Mail and the Store in a disposable container and drives them with sample files: what opens and what asks, the small window and that each capture of it is one surface with nothing under the answers, the sheet in Files and in Mail, the Store arriving on the list, and a made-up app installed from a made-up archive with the file opening in it, in light, dark and compact. Files, the window and the Store are driven by keyboard. Mail’s attachments have no keyboard path yet, so the pointer chooses them.
- `bash open/running-test` hands a kind of file to a Store that is already open on another page, through the Store’s own launcher, in a headless session. No second Store starts. `bash open/ui-test decisions` runs only the checks that need no window. Captures go to `build/open-ui`.
- `bash open/ui-test claims` covers the hidden entry with made-up apps: which kinds it names, what a program that asks the system is told, the small window reached through `gio open`, Files never listing it, and the shell's watcher letting go of Word documents when an app for them arrives and taking them back when it goes. `python3 -m unittest desktop/test_open_claims.py` covers when the shell asks for a rewrite.
- `bash open/firefox-test`, after packaging, signs a made-up person in to the packaged session in a disposable container with Mozilla's Firefox ESR and Thunar. A Word document is downloaded from a stand-in for webmail on the same computer and clicked in Firefox's downloads list, Firefox's **Open with** dialog is answered, and the document is double-clicked in Thunar and handed to `gio open`: each reaches the small window. Then the real LibreOffice Writer is installed from packages already in the image, the document opens in it from Firefox, the dock's opener and Files, and after Writer is removed the window is back. Firefox is driven through its own automation port and Thunar with the pointer. The question is answered by keyboard, and its first key has to be the answer: Return for **Find an App**, Escape to cancel. The test keeps one virtual keyboard for the whole session, as a computer has one from before sign-in: a headless session otherwise has no keyboard until a key is typed, and a window that opened before then hears only that key coming up. The opener runs with what the compositor sends it written to `opener-*.trace`, so a key that is not taken is reported with whether it ever reached the program. Ubuntu carries Firefox only as a snap, which a container cannot run, so the image takes Firefox ESR from Mozilla's own signed archive (`desktop/browser-source`). Building the image needs the network and the test itself has none. Captures go to `build/open-firefox`.
