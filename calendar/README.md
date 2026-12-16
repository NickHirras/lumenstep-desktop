# Calendar (SimpleAgenda)

Run `./lumen desktop-native` and click Calendar to use the native Wayland backend. Run `./calendar/run live` from an X11 or XWayland session, or `./calendar/run test` to verify all views, editing, reminders, and persistence under Xvfb.

Debian's SimpleAgenda executable runs with the Lumen GNUstep theme and the `AgendaDemo.bundle` AppKit bundle (`calendar/AgendaDemo.m`). The bundle wraps SimpleAgenda's `StoreManager`, `LocalStore`, `Event`, `Alarm`, `AlarmManager`, `SelectionManager`, and `AppointmentEditor` in a unified Lumen surface:

- **Month, Week, and Day views**: Switch via the top segmented control or keyboard (`1`/`m`, `2`/`w`, `3`/`d`). Month is the default view. Week and Day views provide an all-day strip and scrollable 24-hour timeline with side-by-side overlap layout, current-time indicator, click selection, and double-click to edit or create at a time slot.
- **Color-coded calendars**: Toggle `Studio`, `Personal`, and `Travel` in the sidebar; colors apply consistently across Month pills, Week/Day timeline cards, the agenda sidebar, and reminders.
- **Event editor**: Press Return, double-click an event or day/slot, click `+`, or use the sidebar `Edit` action to open SimpleAgenda's native `Edit appointment` dialog with locale-matched `9:30 AM` start time, duration/end-time controls, `All day` toggle, and live Light/Dark styling. `Delete` or Backspace removes the selected event. Run `bash calendar/test-appointment` for the focused appointment editor and live Light/Dark close/reopen regression test.
- **Reminders**: Seeded and user-configured alarms persist as iCalendar `VALARM` entries in `LocalStore`. Events with reminders display a bell indicator across all views and compact offsets in the agenda sidebar. Click the toolbar bell button (or press `r`) to open the Reminders popover for quick presets (`None`, `At start`, `10 min`, `15 min`, `30 min`, `1 hour`), SimpleAgenda's `AlarmEditor` (`Configure custom alarms…`), and jump-to-event scheduled reminders. Firing `SAEventReminderWillRun` notifications display an in-app banner with Snooze and Dismiss actions.
- **Agenda sidebar & Today navigation**: Mini-calendar with event dots, calendar filters, selected-day agenda list with quick actions, and `Today` (`t` or `Go to → Today`) across all views.

Live data stays in `build/calendar/profile` (or the user profile under `LUMEN_PERSONAL=1`). Tests run in an isolated profile with a fixed date (`LUMEN_CALENDAR_TEST_DATE=1`) and capture screenshots in `build/calendar/`.
