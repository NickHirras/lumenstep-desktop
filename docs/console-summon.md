# Summon Lumen from the desktop

Press **Super+F12** or choose **✦ → Summon Lumen**. A floating [Lumen console](console.md) opens over the current workspace. Start typing a command, then press **Super+F12** again. The window minimizes and focus returns to the window you were using when it is still available. Summon Lumen again to finish the command.

Hiding keeps the same Terminal window and process alive, including drafts, tabs, conversations and running jobs. If another app has focus, the shortcut brings Lumen forward. On a different workspace it brings the same window with you. **Ctrl+D** at an empty prompt or **/exit** ends the console. Terminal and Lumen windows opened separately stay independent.

## Customize the window

* In the installed session, open **System Settings → Input Devices → Keyboard → Keyboard Shortcuts…** and search for **Summon Lumen**. Choose its shortcut to replace or remove it, or add an alternate. The system menu shows the current shortcut and remains available when the shortcut is off. **Super+Space** stays available for switching input layouts.
* **Lumen height** sets the starting height from 30% to 90% of the usable display area, with a default of 55%. Changes apply on the next summon. Drag an edge to resize the window for this session. Terminal's minimum size still applies.
* To keep Lumen visible while typing in another app, focus Lumen, press **Alt+Space** and choose **Always on Top**. Choose it again to unpin. The shortcut can still hide a pinned window.
* **Reduce motion** skips the window's slide into place. Hiding is immediate.

## What Lumen remembers

While the summoned console has focus, it can identify the app that was active when you summoned it. The shell keeps a reference in memory and rechecks the window, process, workspace and compositor connection before using it. The target response contains the window ID, app ID and app name. It omits the title, document path, selection, screen contents and command history.

The shell skips private browsing windows, credential prompts, Assistant, transient dialogs and protected windows. It withholds the app target while sharing privacy is active. Hiding, locking or closing the source clears the reference. The shortcut does nothing while locked or during a session exit dialog. Summoning requires LumenStep Terminal, included in the desktop and developer installations.

## Test in a disposable session

Run the profile and shell tests in `desktop/test_console_summon.py` with the desktop test dependencies. The `check_session()` walkthrough runs inside the headless console test after Editor opens. It starts a command, hides the window, checks focus and the cleared target, restores the same window, completes the command and exits. Repeat with Reduce motion enabled.

For a manual check, use the system menu, pin Lumen and click Editor. Lumen should stay visible while Editor receives typing. Unpin, resize, then hide and summon again. Switch to a new workspace and summon there. Verify one console, with no target carried over from the first workspace.
