# How fast apps open, and what they cost at rest

`bash desktop/profile-apps` measures every LumenStep app in a disposable native session with sample data. Build first with `./lumen build` and the desktop image.

```sh
bash desktop/profile-apps open Files,Mail 5   # one cold start and five warm ones each
bash desktop/profile-apps idle all 30         # 30 seconds at rest in front, then minimized
```

`LUMEN_TEST_IMAGE` picks another image and `LUMEN_TEST_BUILD` the folder with its `Lumen.theme` and `Gallery.app`, to compare two versions. Results, and pictures of the first and the last frame, go to `build/app-profile/`.

- **Opens** counts from asking the shell for the app. The window is there when it covers its place on the screen, and complete at the last change that counts. Look at the first picture: a window that fills later, or shows a control without its name, is a fault even when it is fast. Run one app at a time on a quiet computer.
- **Work to open** is the processor time the app used until then. It hardly moves with other load, so compare this first.
- **Wakeups** are the times a second that a thread of the app, or of what it started, stops waiting. `idle` fails above the [limits](hig/native-apps.md#performance-checks) and names the threads. The gallery's own page of progress controls is left out, because it shows them at work.

## What to look for

- A key window is not the keyboard. Under Wayland AppKit keeps `isKeyWindow` and `isActive` when a person goes to another app or minimizes the window. The theme posts `LumenKeyboardFocus` with the number of the window that has the keyboard, or 0. Stop what blinks or spins then. The kit's progress indicators and every text field do so by themselves.
- Watch a file descriptor or a notification instead of asking on a timer. Where only asking works, ask often while something happens and seldom otherwise, as Listen and Watch do with their players.
- The menu bar does not look at an app's menus on a timer. It validates them a moment after an event, when an item is added, removed or changed, when a menu opens and once a second while it or Actions shows, and when a program reads them. So a command can change with no event, as when a job ends, and is right when someone looks. A title in the menu bar itself needs `setTitle:`, which the menu bar hears. A menu that is filled in `menuNeedsUpdate:` keeps its items when nothing changed. A menu that asks a disk about each item uses `rememberFor:` of [LMDisk](../kit/LumenDisk.h).
- GLib already runs in every app that has the menu bar. An app does not turn it a second time.

## Measured on 27 December 2026

The figures compare the work of that evening with the version before it, in a Podman virtual machine on a Mac that ran other tests at the same time. The opening times are therefore long and uneven, and were taken from the version before. Compare the work, the wakeups and the memory. Nothing was measured on a real computer with a real display, and no battery life.

| App | Opens cold / warm | Work to open | Wakeups in front | Minimized | Memory |
| --- | ---: | ---: | ---: | ---: | ---: |
| Files | 6.6 / 1.4 s | 789 ms | 1362.6 → 14.6 | 280.4 → 6.0 | 65 → 76 MiB |
| Calendar | 1.3 / 1.7 s | 386 ms | 7.0 → 7.2 | 4.3 → 4.3 | 49 → 59 MiB |
| Contacts | 3.7 / 1.4 s | 438 ms | 6.8 → 7.0 | 4.3 → 4.3 | 61 → 52 MiB |
| Mail | 3.7 / 1.3 s | 442 ms | 6.6 → 5.2 | 4.2 → 4.4 | 58 → 59 MiB |
| Editor | 2.9 / 1.6 s | 411 ms | 11.3 → 10.2 | 7.6 → 5.6 | 65 → 73 MiB |
| Assistant | 1.4 / 1.6 s | 477 ms | 38.5 → 8.7 | 35.8 → 4.3 | 58 → 60 MiB |
| Controls | 3.0 / 1.3 s | 569 ms | 99.0 → 13.9 | 126.7 → 4.3 | 52 → 63 MiB |
| Store | 6.5 / 4.0 s | 448 ms | 6.2 → 5.5 | 4.3 → 4.3 | 70 → 57 MiB |
| Preview | 4.9 / 2.6 s | 402 ms | 6.6 → 5.3 | 4.3 → 4.3 | 79 → 78 MiB |
| Reader | 4.4 / 1.8 s | 406 ms | 7.2 → 6.1 | 4.3 → 4.3 | 55 → 64 MiB |
| Listen | 10.0 / 2.1 s | 538 ms | 41.3 → 6.8 | 124.3 → 5.6 | 67 → 76 MiB |
| Camera | 0.9 / 0.5 s | 530 ms | 7.4 → 7.0 | 4.3 → 4.3 | 78 → 86 MiB |
| Fonts | 1.3 / 0.5 s | 314 ms | 6.7 → 6.8 | 4.3 → 4.3 | 62 → 59 MiB |
| Activity Monitor | 3.1 / 7.2 s | 442 ms | 11.0 → 10.7 | 8.3 → 6.7 | 63 → 65 MiB |
| Calculator | 3.4 / 2.8 s | 453 ms | 7.2 → 6.4 | 4.4 → 4.3 | 59 → 60 MiB |
| Dictionary | 4.5 / 4.2 s | 628 ms | 7.3 → 5.7 | 4.5 → 4.3 | 84 → 77 MiB |
| Chess | 3.8 / 2.5 s | 842 ms | 7.2 → 6.1 | 4.4 → 4.3 | 317 → 339 MiB |
| Terminal | 2.6 / 1.4 s | 360 ms | 15.6 → 10.7 | 13.3 → 10.2 | 54 → 62 MiB |
| Watch | 17.8 / 2.6 s | 427 ms | 34.0 → 7.2 | 61.1 → 5.6 | 68 → 70 MiB |
| Recorder | 4.5 / 2.0 s | 419 ms | 11.3 → 8.6 | 8.2 → 4.3 | 72 → 80 MiB |
| ProjectCenter | 3.1 / 1.4 s | 558 ms | 29.9 → 5.3 | 28.2 → 4.3 | 70 → 75 MiB |
| Interface Builder | 5.8 / 1.6 s | 542 ms | 6.7 → 6.3 | 4.3 → 4.3 | 89 → 89 MiB |
| Lumen | 3.0 / 2.8 s | 724 ms | 15.5 → 10.1 | 13.4 → 9.6 | 106 → 127 MiB |
| Settings | 5.4 / 2.0 s | 341 ms | 7.5 → 10.2 | 4.5 → 4.7 | 62 → 68 MiB |
| Clip | 3.1 / 1.9 s | 422 ms | 7.0 → 6.4 | 4.3 → 4.3 | 45 → 55 MiB |
| Virtual Machines | 1.2 / 0.5 s | 366 ms | 8.2 → 7.3 | 4.8 → 4.7 | 43 → 63 MiB |
| Restore LumenStep | 1.3 / 0.7 s | 426 ms | 7.8 → 7.4 | 4.3 → 4.3 | 51 → 61 MiB |
| Install LumenStep | 4.9 / 0.4 s | 328 ms | 7.4 → 7.0 | 4.3 → 4.3 | 55 → 66 MiB |
| Welcome | 1.6 / 0.4 s | 308 ms | 7.5 → 7.5 | 4.3 → 4.3 | 51 → 61 MiB |

Each wakeup figure is over 10 or 20 seconds, once per app. Files, Listen, Watch and the apps that did not change were measured on earlier builds of the same evening. Opening times come from one cold and four warm starts of the version before, with other tests running, so a difference of a second between two apps says little. Memory counts a shared page by how many programs hold it, so it moves with whatever else was open. Four of the wakeups of every app are the theme's look for a new appearance, which has its own change. Controls shows its indicators at work in front.

## What the numbers led to

- **Files** asked each of its menu's items for the same folder, and each question started the next. The menu asks once now.
- **Listen** and **Watch** looked at their players many times a second with nothing on, and refilled the Cast menu for as long as they were open. Looking at the menus gave GLib work, and serving GLib looked at the menus again.
- **Assistant** asked its broker for news 28 times a second. It waits for the broker's message now.
- **Assistant** made every picture of a conversation and kept it, and laid out every cell of a table again for each new line. It makes the pictures near the screen, keeps 48 MiB of the others, and draws the rows on screen. With 200 pictures it takes 54 MiB instead of 521, and with a table of 5,000 rows 94 MiB instead of 543. Laying the same table out again takes 0.07 seconds instead of 2.2, and with one more line 0.6 instead of 2.1 (`LUMEN_TEST_PARTS=measure bash desktop/reading-test`).
- **ProjectCenter** turned GLib a second time beside the menu bar.
- **Controls**, and any app with an indicator or a text field, went on drawing in a minimized window.
- **Settings** and **Assistant** showed a window before they had anything to put in it.
