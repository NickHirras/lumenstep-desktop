# Lumen Calculator

Type `sin(30)+sqrt(16)*3` in Degrees. The preview shows **12.5**. Press Return to save the result in History. Press Ctrl+Z to bring the expression back for editing.

![Lumen Calculator with scientific functions and calculation history](../docs/screenshots/tour/calculator.webp)

Calculator is a GNUstep AppKit utility based on EdenMath. It uses LumenKit for the unified 48-unit header, tactile squircle key physics, analytical spring motion, window lifetime, menus, design tokens and live appearance. Closing the window exits the app.

## Working with calculations

| Task | Controls |
| --- | --- |
| Change the keypad | Ctrl+1 for Standard, Ctrl+2 for Scientific. Calculator starts in Standard and then keeps your choice. Scientific also shows the angle unit, which is always in the **Angle** menu. At 320 units, switch between **Functions** and **Numbers** without losing your expression. |
| Calculate | Type numbers, operators, parentheses and function names. Press Return or =. Click to place the caret, drag to select, then extend with Shift+Arrow. Home and End move to the boundaries. Backspace removes the selection or the preceding character. Escape leaves the current control or page, then clears the calculation. |
| Navigate | Tab and Shift+Tab move between controls. F6 moves between regions. Arrows change mode or angle and move within the keypad. Space or Return presses a focused button. |
| Reverse a change | Use **Undo** on the keypad or Ctrl+Z. Edit names the next Undo and Redo actions. Ctrl+Shift+Z restores the actual result, including a random value. |
| Copy or paste | Ctrl+C copies selected text or the result. Ctrl+A selects the expression and Ctrl+X cuts the selection. Ctrl+Shift+C copies the expression, including after evaluation. Ctrl+V replaces the selection in one edit. Unsupported characters and multi-line input reject the entire paste. |
| Use history | Ctrl+H shows or hides History. Up and Down from the calculation recall expressions. In the sidebar click a result to insert it or double-click to edit the expression. On the compact page select a row and choose **Use result** or **Edit expression**. With a row focused, Return uses the unrounded result and Space restores the expression and its angle unit. Right-click or Shift+F10 offers Copy Result, Copy Expression and Copy Both. Drag a result to Editor. Delete removes the focused row and Ctrl+Z restores it. |
| Use memory | M+ adds the current value, M− subtracts it, MR recalls it and MC clears it. |

The [shared mode transition](../kit/README.md#change-layout-as-one-action) keeps the expression, result and History in place. The scientific keys slide out at the left while the same number keys expand. Reverse the change at any point with Ctrl+2. At compact widths the selector still moves, and **Functions** and **Numbers** share one grid. Reduced motion goes straight to the destination.

## Resizing and History

Drag a window edge for immediate reflow. With History enabled at its default width, Scientific uses these widths in logical units in landscape. A portrait window uses the History page even when wide enough to dock.

| Width | Layout |
| --- | --- |
| 320–599 | One bank. Ctrl+H opens History as a page. Escape returns to the keys. |
| 600–759 | One bank beside docked History. Use **Functions** and **Numbers** to switch. |
| 760 and above | Both banks beside History. Standard keeps the same result and History positions. |

Drag the divider to resize History. Drag toward the window edge to fold it. Click the edge grip or drag inward to restore the chosen width. Escape cancels a drag. **View → Reset History Pane** restores automatic sizing. Visiting the compact page leaves the docked preference alone.

Hiding docked History with Ctrl+H makes both banks available from 480 units. Maximize uses the available height, then centers the controls. Key rows stop at an 88-unit pitch and the keypad stops at 960 units wide. Docked History grows from 280 to 360 units. Restore preserves the calculation. The default minimum window is 320 × 504. Enlarged text and touch targets increase the minimum and move the docking thresholds. Use GNUstep defaults `-LumenTextScale 2 -LumenTouch YES -LumenHighContrast YES -LumenRightToLeft YES` to exercise the large mirrored layout. Math and the keypad retain their conventional reading order.

Physical input lights the matching key. A committed or recalled value settles into the display over 180 ms. The answer is available to Copy immediately. Reduced motion removes travel and key compression.

The unfinished expression, selection, keypad mode, preferred History width and visibility, normal size, maximized state, latest 100 calculations, last answer, memory and angle unit are saved in `$XDG_CONFIG_HOME/lumenstep/calculator.plist` (normally under `~/.config`). Calculator starts a private checkpoint within 750 ms of the first change and flushes on close. Ctrl+S retries a failed save. Cancel keeps the window open. **Close Without Saving** abandons changes after the last successful checkpoint. Undo history belongs to the running session. Clearing History and clearing memory are separate, reversible actions. The app does not log expressions or clipboard contents.

The recursive-descent parser supports precedence, right-associative powers, implicit multiplication (`2pi`, `3(4+5)`), scientific notation, factorials, percentages, roots, logs, permutations, combinations and trigonometry in degrees, radians and gradians. Use **2nd** for alternate functions. Parser limits are 1,024 bytes and 64 levels of nesting. A percentage that is added or taken away is a part of what is before it, so `200+10%` is 220. In a product or in brackets it is a number, so `50+(10%)` is 50.1. Whole numbers show every digit up to 15. A failed calculation leaves the expression available for correction.

## Build and test

Run `./lumen calculator` from the repository root to launch the nested desktop. The desktop image builds the app through [build.sh](build.sh). [start](start) prefers the installed app and supports a local build through `LUMEN_CALCULATOR_APP`.

Run `bash calculator/test.sh` with the existing `localhost/lumen-desktop` image or set `LUMEN_TEST_IMAGE` to a compatible image ID. The test builds Calculator in a rootless, network-isolated container, runs engine and controller tests, and exercises keyboard, pointer, clipboard, recovery and clean exit in a private Wayland session. It also checks a simulated crash, an unwritable checkpoint, native Editor exchange and 200% text. Captures and logs go under `build/calculator/`. AppKit accessibility labels and announcements still need a working GNUstep to AT-SPI bridge for Orca.

## Licensing

GPL-2.0-or-later. Adapts EMResponder from Debian [EdenMath 1.1.1a](UPSTREAM-COPYRIGHT). See [dependencies](deps.txt).
