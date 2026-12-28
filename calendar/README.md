# Calendar

Calendar is a standalone GNUstep AppKit and LumenKit application (`LumenCalendar.app/LumenCalendar`) using a first-party RFC 5545 iCalendar local store (`LMAgendaStore`) in `~/GNUstep/Library/LumenCalendar/Stores/<Name>.ics`. Run `./lumen desktop-native` and open Calendar for native Wayland, or use `./calendar/run live` from an X11 or XWayland session with a separate profile in `build/calendar/profile`.

![Calendar displaying multiple calendars and the selected day’s agenda](../docs/screenshots/tour/calendar.webp)

Calendar uses the unified 48-unit header, an asymmetric spring `Month · Week · Day · Agenda` mode switcher (`AgendaModeSegments`), a 21-day chronological **Agenda** schedule view, `LMTransition` inspector and sidebar drawers, `LMReview` destructive confirmations, and wavy `LMProgress` sync feedback. Clicking the top-panel **Date & Clock** anywhere on the desktop opens a quick read-only calendar and agenda popover; right-clicking it opens Calendar directly.

## Moving through a schedule

- Choose **Month**, **Week**, **Day** or **Agenda** with the header segments or **1**, **2**, **3**, **4**. **M**, **W**, **D** also work. The selected date and event follow the change. Reduced motion places the pill and selection outline at their destination immediately. The destination accepts input throughout the transition.
- Use the arrow keys to change dates, **T** for today, **Ctrl+I** for the trailing Event Inspector drawer and **Return** to enter the selected day’s agenda. **Tab** or **F6** moves between date, agenda and filters. In a list, use Up and Down, then Return to open an event or Space to toggle a calendar. Right-click a calendar to cycle its color.
- On wider windows Week and Day show an all-day strip and a scrollable timeline with overlapping events side by side, while Agenda lists upcoming scheduled days chronologically. Open a **+N** indicator for the day. Press **Ctrl+P** (**File → Print…**) to print a 7-column **Month Calendar** grid or a multi-page chronological **Agenda Schedule** for the visible calendars. In a narrow window the toolbar moves below the 48-unit unified header and the agenda follows the month grid, week strip or day heading, with filters below. The status row keeps its space as notices and service errors change.

**File → Keep on Desktop** places the selected appointment on the desktop with its title, start time and location.

## Opening one event

Activities, the Assistant and `lumen-mcp` can open an exact event. So can the command line, in a new or already running Calendar:

`calendar/start -SelectEvent <UID or title> [-SelectDate YYYY-MM-DD]`

Calendar moves to the event’s day, selects it and shows its calendar if that was hidden. The date chooses one day of a repeating event and the nearest of several events with the same title. An online event is selected once its account answers. If nothing matches, Calendar says so and keeps the selection.

Over D-Bus, `org.lumenstep.MCP` offers `open_event` with `event_id`, `query` and `date`. `GetContext` reports the selected event’s `uid`.

## Editing and recovery

**+**, **N**, the Events menu and double-clicking an empty time open the same editor. Use **E**, Return on a selected event, double-click or **Edit** to change it. Choose the destination calendar explicitly when creating an event. Enter a local short date or YYYY-MM-DD, or use the date button. In the picker use arrows, Page Up or Page Down, then Return to choose or Escape to keep the typed date. Opening an `.ics` (`text/calendar`) file from Files or another app forwards to a running Calendar instance over `org.freedesktop.Application` (or launches Calendar), importing `VEVENT` entries into the first writable local calendar without duplicating existing `UID`s and navigating directly to the imported event. Daily, weekly, monthly and yearly rules come along. A rule Calendar cannot show, such as the second Tuesday of a month or a series with changed dates, adds only the first date and says so. Alarms in the file are left out.

For timed events select a time zone. A missing time stays editable. A repeated time requires choosing one of the two UTC offsets. Calendar stores local calendar components in RFC 5545 `.ics` files and remembers the chosen zone and instant for a matching local wall time in `LumenCalendar` user defaults. A local all-day event covers one civil date. The editor accepts years 1900 through 2200. A calendar file that cannot be read is named in the window and renamed to `….ics.unreadable-…` before the first save, never written over.

Editing one local occurrence creates a separate event in the same store. Its identity links it to the series and original date. The Calendar views hide the original instance while the exception exists. Undo or deletion of the exception reveals that instance again. This convention is local to Calendar. It does not change the underlying repeat rule or export a provider recurrence exception.

Use **View → Edit Local Notes and Repeat…** (**A**) or **File → New Local Appointment with Notes or Repeat…** for the native `Edit appointment` / `New appointment` window with notes, repeat rules and custom alarms. **Edit Entire Local Series…** explicitly opens the series. Use the regular editor for clock changes, validation and retry after a failed save.

- **Location suggestions** complete places in two tiers across both `New event` / `Edit event` and `New appointment` / `Edit appointment` without shifting form controls or blocking arbitrary text. As you type in **Location**, Calendar immediately suggests matching places from loaded local and online calendars alongside saved street addresses and organizations from `LumenContacts` (`~/GNUstep/Library/LumenContacts/AddressBook.plist`). In personal sessions, pausing on an unfamiliar place first offers a non-blocking **Look up places online?** prompt (**Never**, **Once** or **Always**, adjustable anytime under **Event → Online Location Suggestions**); disposable Preview and offline demos default to **Never (Local Only)**. When permitted, Calendar sends a single HTTPS lookup after typing stops to OpenStreetMap’s Photon geocoder (`https://photon.komoot.io/api/`, or `LUMEN_CALENDAR_PLACES_URL` for a custom/local endpoint), softly biased using offline coordinates from `/usr/share/zoneinfo/zone1970.tab` for the event’s selected time zone with no GPS or GeoClue access. Use **Up** / **Down** and **Return** (or click) to accept a suggestion in one **Ctrl+Z** undo step, **Escape** to dismiss suggestions first, or click **Save** directly to keep your typed text.
- **Close, Quit and Log Out** preserve unsaved edits in open event editors automatically in private storage at `GNUstep/Library/LumenCalendar/Drafts.plist` (0700/0600) without modifying the underlying calendar store or sending network requests. Closing an editor window (`×`, **Alt+F4**, **Ctrl+W**), quitting Calendar (**Ctrl+Q**) or logging out flushes dirty drafts silently with no confirmation prompt and returns ready to session exit; reopening the event or relaunching Calendar restores the draft right where you left it. If local draft storage fails while a draft has unsaved changes, Calendar offers **Cancel** or **Close Without Saving**. Clicking **Cancel** (or pressing **Escape**), **Save**, or **Delete** explicitly clears the draft.
- **Ctrl+Z** and **Ctrl+Shift+Z** undo and redo regular local changes during the session. In a text field they apply to that field. A failed write rolls back the in-memory edit and keeps the editor open. A storage error keeps the store unmodified and leaves the editor open for retry.
- **Delete** moves a local event to **View → Trash**. Restore keeps the original store and checks for conflicts. Private copies in `GNUstep/Library/LumenCalendar/Trash.plist` expire after 30 days and are pruned when Trash is read. If Calendar cannot keep a restorable copy, it leaves the event in place. Deleting a repeating event moves the whole series, and Undo brings it back.
- **R** opens device reminders. Use **1** through **6** for None, At start, 10 minutes, 15 minutes, 30 minutes or 1 hour before. **C** opens the custom alarm editor. Save a repeating instance separately before changing its reminder. Local events store alarms as `VALARM` entries in the `.ics` file. While Calendar is running, an alert appears in its window when it is due, for each date of a repeating event, and up to a day late if the computer slept through it. An alert that came due while Calendar was closed is not shown. **S** snoozes the current alert for five minutes and Escape dismisses it. Further alerts wait their turn. Snoozes are session-local. Calendar does not grant notification priority or provide a background alarm service.

## Online calendars

The installed personal session uses [Online Accounts](../google/README.md). It lists existing stores with events or tasks, or one empty Local calendar. The preview uses sample Studio, Personal and Travel calendars. Local events stay in their original stores.

The sidebar groups online calendars by account. Calendar loads the visible range, pages through results, responds to revision changes and refreshes periodically. A failed source offers Retry (**F5**) and Settings while the other calendars remain available. Save submits an edit to its selected source with the record identity and version. The service owns deletion review. Cancelling review keeps the draft and selection. Records marked restricted and read-only sources open as details. The installed EDS bridge marks expanded recurrence instances and events with attendees or organizers restricted. Other adapters may report different capabilities.

Saving an event, sending guest updates and scheduling reminders are separate operations. The installed editor does not send guest updates or configure online reminders. It never treats a successful save as an invitation receipt.

## Isolated verification

Run these from the repository root with the corresponding disposable test images. Screenshots and logs stay under ignored `build/`.

| Command | Coverage |
| --- | --- |
| `./calendar/run test` | Month, Week, Day, filtering, editing, text undo, persistence, local rollback, Trash, private event draft recovery across close/quit/relaunch, non-blocking session exit, checkpoint-failure review, explicit Cancel discard, simultaneous local alarms, snooze and stale callbacks, alerts given by the clock, imported rules and an unreadable calendar. The date tests request shutdown during Save of occurrence three of five, require a clean exit, restart, exercise Toronto’s missing and repeated times, and reopen an all-day date. |
| `bash calendar/test-appointment` | Advanced appointment controls, duration, all-day toggle, save, reopen and live appearance changes. |
| `bash calendar/test-locations` | Two-tier location suggestions across both editors: instant local Calendar and Contacts matches, first-use `Never / Once / Always` opt-in with zero premature network calls, hermetic mock Photon GeoJSON lookups with `zone1970.tab` coordinate bias, keyboard selection, Escape dismissal, one-step `Ctrl+Z` undo, single-click non-blocking Save, and Light/Dark themes. |
| `bash calendar/test-deep-links` | Exact records in Calendar, Contacts and Mail on native Wayland: cold start, forwarding to the running window, `desktop_search` chips, the open tools, stale and unknown ids, the screen lock and synthetic accounts. Screenshots go to `build/deep-links/`. |
| `bash calendar/online-test` | Production-shaped isolated hub responses, overlaps, range changes, recovery, stable event targets, review, restricted rows, read-only sources, online draft recovery with zero premature network writes and repeated editor teardown. |
| `bash calendar/online-test delivery` | Test-only capability, explicit update review, two synthetic guests, retry of only the rejected address and no retry for unknown acceptance. Ordinary responses and restricted occurrences cannot enable the action. |
| `LUMEN_CALENDAR_NATIVE_IMAGE=<private-accessibility-image> bash calendar/test-wayland` | Native labwc pointer and keyboard, real Orca focus and AT-SPI selection, 320-unit layout, light and dark appearance, reduced motion, 1.5× scale, save, exit and restart. |
| `./lumen kit-test` | LumenKit civil dates, both UTC offsets, keyboard and pointer picker navigation, resize, focus return and bounds. |

`CALENDAR_TEST_FIXTURES` enables disposable local fault injection and a simulated scheduler check. Only that check evaluates one-time cooldown eligibility after a reschedule. `CALENDAR_DELIVERY_FIXTURE` is compiled only by the separate delivery test and requires a matching explicit capability in the private hub response. Neither flag is present in the desktop build. The tests use disposable profiles, simulated addresses and isolated containers without network access.
