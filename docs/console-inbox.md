# Notification inbox

Open `/inbox` in the [interactive console](console.md) to search the current session’s notifications. Try `/inbox north shore` or “Find notifications about North Shore”. Each word can match the app, subject, displayed body, section or time. Filtering happens in the terminal as you type.

## Catch up after quiet time

Ask “What did I miss while notifications were silenced?” or open `/inbox missed`. Add words to narrow it, for example `/inbox missed mail`.

**Missed** shows unseen arrivals from the current Focus or Do Not Disturb period, or the last completed period. Even one alert qualifies. The [bell’s summary card](notifications.md) needs at least two. Dismissing that card leaves the underlying alerts in history. Seen, snoozed, withdrawn and expired items leave the results. A replacement must qualify on its own.

**Quiet** is a separate section for low-priority alerts, quiet topics and History only deliveries. An ordinary message received during Do Not Disturb can appear in both **New** and **Missed**.

## Browse and dismiss

| Control | What happens |
| --- | --- |
| Type or paste | Filter locally. Ctrl+U clears the search. |
| Tab or Shift+Tab | Cycle through All, Missed, Needs attention, New, Later, Quiet and Earlier. |
| Up, Down, wheel or click | Select a notification. |
| Return or double-click | Read details. Use the arrow or page keys to scroll. Reading leaves the bell and mail read state unchanged. |
| Right or right-click | Show available actions. |
| Ctrl+R | Show new arrivals. Until then, the list keeps your place and removes withdrawn entries. |
| Delete | Review dismissal of one notification. Type **y** to dismiss or press Esc to keep it. Pasting cannot approve. |
| Esc or Left | Back out one level. Esc also clears a filter before leaving the inbox. |

Dismissal removes one alert from notification history. It never invokes an app action, deletes mail or cancels work. If the alert changes or disappears during review, select again. Use **Super+N** for Needs attention, snoozing and app actions.

## Privacy and limits

The inbox uses the local desktop connection. It keeps search text and rows in memory while open. No provider, saved index or Assistant conversation is needed. Screen sharing, capture, presentation, lock, a session dialog or lost desktop access clears the panel on the next check. Use **Ctrl+R** to retry once access returns. Agent sessions with a Desktop MCP token cannot use it.

The shell omits transient alerts and recognized private sources. It removes control characters, masks common credentials and hides recognized verification codes before sending rows to the terminal. Redaction cannot identify every secret. The displayed body is limited to 3,500 characters and ends with an ellipsis when shortened. Read the original in its app. Only alerts the LumenStep shell still holds are available. Session history ends at logout.
