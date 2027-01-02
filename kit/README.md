# Building a LumenStep app

Start with the task a person will come back to. Read [Native app architecture and quality](../docs/hig/native-apps.md), the [HIG layout rules](../docs/hig/README.md#5-app-layouts), [controls](../docs/hig/controls.md) and [shared workflows](../docs/hig/workflows.md). Pick a walkthrough that would fail if focus, selection or a pending edit were lost. Use it to test the app before and after each change.

![Controls Gallery showcasing LumenKit components on native Wayland](../docs/screenshots/native-gallery.png)

Recent shared expressive additions include optical & weight typography (`LMFontWeight` with `Google Sans Flex` `< 20` / `Google Sans Flex Display` `≥ 20` and `400`/`500`/`600`/`700`), zero-jitter weight transitions (`LMStableTextWidth`), tabular numeric readouts (`LMTabularDigitAdvance`, `LMMeasureTabularString`, `LMDrawTabularString`, `LMFitTabular`), analytical spring physics (`LumenMotion.h`: `LMSpring`, `LMControlMotion`, `LMMarkEdges`, `LMSpringImpulse`), velocity-preserving `LMDisclosure` (`LumenTransition.h`), `LMBarButton` (`-setIcon:`, `-setOutlined:`, `-setDestructive:`, `-acknowledgePress`), `LMSplitButton` and connected `LMButtonGroup` (`LumenBar.h` / `LumenBar.inc`), `LMPillMark` and `LMVerticalPillMark` (`LumenBar.h`), RTL-aware `LMSegments` (`-setEnabled:`, `-setSegmentFont:`), `LMRowList` (`-setTracksHoveredRow:`), `LMTabSidebar` vector icons, `LMDrawStar` / `LMDrawLabel`, shape-morphing `LMLoadingIndicator` (uncontained inline and contained tonal circle) for short unquantified waits, and linear/circular wavy or flat `LMProgress` (`-[LMProgress setStyle:]`, `-[LMProgress setWorkingDelayed:]`) for measurable or sustained work. All `kit/*.inc` files carry `#pragma once` guards.

## Choose a starting point

* **A small form in code.** In [ProjectCenter](../projectcenter/README.md) choose **New project… → LumenKit form**. Run the reading time calculator. Change the fields, validation and calculation in [AppController.m](../projectcenter/template/Application/AppController.m). The project has no interface archive.
* **A window you can edit visually.** Choose **New visual app…**. [Interface Builder](../gorm/README.md) opens the new project's own `Resources/MainMenu.gorm`. Try replacing Sam with Robin. Save in Interface Builder and run in ProjectCenter with Ctrl+R. Clicking **Greet** should produce “Hello, Robin!” Inspect [the controller](../projectcenter/template/Visual/AppController.m) and its [outlets](../projectcenter/template/Visual/AppController.h). Interface Builder owns geometry and connections for these objects. Don't rebuild those views on launch.
* **A collection with a reader.** Choose **New project… → Collection with reader**. The [field guide](../projectcenter/template/Reader/AppController.m) supplies sample content and stable keys. Select Sanderling, press Return, narrow to 320 and use Back to Shorebirds. The reader keeps its text selection and viewport.
* **A more specialized collection or document.** Use the layout helper below around the app's existing views. Keep one instance of each editor, scroll view and collection. Move the focus out of a pane before hiding it.

The code-built and visual starters have distinct sources. Interface Builder edits archived AppKit controls in `.gorm` bundles. It cannot reconstruct a hierarchy created by Objective-C code. To mix the two, put a plain host view in Interface Builder, connect an outlet, and add the code-built child in `awakeFromNib`. Only the host is editable on the canvas.

## Component map

| Need | Use | App responsibility |
| --- | --- | --- |
| Live appearance, typography and custom drawing | [LumenKit.h](LumenKit.h) · `LMPaletteCurrent()`, `LMRawColor`, `LMFont`, `LMFontWeight`, `LMStableTextWidth`, `LMTabularDigitAdvance`, `LMMeasureTabularString`, `LMDrawTabularString`, `LMFitTabular`, `LMAppearanceDidChangeNotification` | Resolve semantic roles again when notified. Preserve authored content colors. Use `LMFontWeight` for `Google Sans Flex`/`Google Sans Flex Display` optical sizing and `LMStableTextWidth` / tabular helpers for zero-jitter controls and live numeric readouts. Pass `LMLabel`, `LMLine` and `LMColor` a color of the palette, which they draw as it is, or a literal of a light design, which they adapt. |
| Spacing, size, type, palette, opacity, motion, time, scroll and drag metrics | [LumenTokens.h](LumenTokens.h) | Use named constants. `LMSpace4` means index 4 of the spacing scale. Timings are milliseconds. Convert once at the timer boundary. |
| RGB colors | [LumenKit.h](LumenKit.h) · `LMColorFromHex`, `LMHexFromColor` | Accept three or six RGB digits with an optional `#` and format as `#RRGGBB`. Use the shared AppKit Colors panel for [screen sampling](../docs/hig/capture.md#sample-a-color). |
| Mixed preference rows | [LumenPreferences.inc](LumenPreferences.inc) · `LMPreferences`, `LMPreferenceRow`, `LMPreferenceChoice` | Enable `-setGrouped:YES` for shared rounded group plates, start a separate plate with `groupHeader=YES` on its title row, attach inline muted subtitles with `-[LMPreferenceRow setDetail:]`, put what a row says about itself now under it with `-setNote:error:under:key:`, set `hugControls=YES` for intrinsic-width button bars and `ungrouped=YES` for self-framed hero/card views, keep the command model in the app and [reflow on resize](#build-a-preference-pane). |
| Single-selection list and plain-text detail | [LumenReader.h](LumenReader.h) and [LumenReader.inc](LumenReader.inc) · `LMReader`, `LMArticle` | Supply ordered local snapshots, unique keys and a localized reading sample. Use `showReader:` and `showList:` for menu commands. |
| Custom list and grid selection | [LumenSelection.h](LumenSelection.h) and [LumenSelection.inc](LumenSelection.inc) · `LMSelection`, `LMCollectionLayout` | Publish ordered snapshots of unique, stable string keys. Keep the model per view and draw your own item contents. An item that goes by itself leaves [nothing selected](../docs/hig/controls.md#collection-selection). Call `expectRemoval:` when the person deletes items, and the neighbor is selected once they are gone. |
| Private utility recovery | [LumenCheckpoint.h](LumenCheckpoint.h) and [LumenCheckpoint.inc](LumenCheckpoint.inc) | One bounded, private property list per owner. Use a document workflow for user files. |
| Model-owned Copy and Cut | [LumenClipboard.h](LumenClipboard.h) | Publish plain text and use the theme’s selection pulse or invoker check. |
| Send to Notes | [LumenNotesReference.h](LumenNotesReference.h) and [LumenNotesCapture.h](LumenNotesCapture.h) · `LMNotesReference`, `LMNotesFileReference` | Import the capture header once after `LumenSend.inc`. Check `LMNotesAvailable()` and hand an explicit user selection to `[LMSend notesCapture:target:then:]`. Send an exact local reference with a title. Include a transcript only by explicit choice. The private Inbox opens in Notes. Never retry a save automatically. |
| Keep on Desktop | [LumenWidgetPin.h](LumenWidgetPin.h) · `LMWidgetPinRequest`, `LMWidgetBindRequest`, `LMWidgetPreviewRequest` | Send bounded plain text or a local path, never credentials or markup, with `[LMSend widget:target:then:]`. Show `LMWidgetSendMessage` for the `widgetResult`, which separates delivered, queued and failed. |
| Wireless casting | [LumenCast.h](LumenCast.h) · `LMCastTargets`, `LMCastActiveSession`, `LMCastPopulateMenu`, `LMCastMediaCommand`, `LMCastPlaybackCommand`, `LMCastStopCommand` | Populate **Cast to Device** menus with `LMIconCast` and send the commands with `[LMSend cast:target:then:]` over the private `$XDG_RUNTIME_DIR/lumenstep-casting/control.sock` IPC channel. The television has its say before the answer comes, so `LMCastStartMedia`, `LMCastControlPlayback` and `LMCastStop`, which wait for it up to 1.5 seconds, do not belong on a main thread. |
| Ask a service without waiting | [LumenSend.h](LumenSend.h) and [LumenSend.inc](LumenSend.inc) · `LMSend` | Hand over a cast command or a Widgets request. They go out in order from a worker, and the action gets the `LMSend` on the main thread. When the wait may be noticed, say what is under way first, as [Files](../files/FilesDemo.m) does with “Connecting to …”. |
| Standard text field Undo | [Lumen theme](../theme/Lumen.m) · one history per field editing session | End editing before discarding a panel and close its window. Hiding a window with `orderOut:` alone can leave an editor active. Keep document Undo on the document model. |
| Toolbar symbols and file illustrations | [LumenIcons.h](LumenIcons.h) · `LMDrawIcon`, `LMDrawAnimatedIcon`, `LMDrawAnimatedStar`, `LMDrawFileIcon` | Supply the symbol, bounds, text color, layout direction, and optional `spatialFast` state/pulse progress (`0–1`). Resolve file types and thumbnails in the app. |
| Accessible custom rows and tiles | [LumenAccessibleCollection.h](LumenAccessibleCollection.h) · `LMAccessibleCollection` | Expose an ordered snapshot and route requests through the same commands as keyboard input. |
| Document windows | [LumenUtility.h](LumenUtility.h) · `LMDocumentWindow` | Use automatic lifetime registration, shared geometry and wheel routing with an app-owned Close and Quit policy. Implement `lumenDocumentTitle` for an in-window title independent of the shell title. |
| Shared document views | [LumenDocument.h](LumenDocument.h) · `LMDocumentViewState` | Keep one instance per logical view. Store each view state under one document identity. |
| Recent documents | [LumenRecents.h](LumenRecents.h) · `LMRecentRecord`, `LMRecentItems`, `LMRecentForget`, `LMRecentClearForApp` | Record successful, deliberate opens with their original local paths. The shared store applies privacy settings and exposes newest-first rows with per-app timestamps. |
| Open Beside | [LumenBeside.h](LumenBeside.h) · `LMCanOpenBeside`, `LMPlaceBeside` | Let the compositor place the new window. Fall back to a linked tab when unavailable. |
| Local versions | [LumenVersions.h](LumenVersions.h) · `LMVersions` | Preserve the predecessor before replacement. Keep checkpoints and version storage separate. |
| Version comparison | [LumenComparison.h](LumenComparison.h) · `LMComparison` | Supply text and newest-first metadata. The application owns restore, copy destinations and reviewed deletion. |
| Bounded numeric controls | [LumenValue.h](LumenValue.h) and [LumenValue.inc](LumenValue.inc) · `LMValueSlider` | Set the range, name, target and action. Pair it with an exact value and visible unit. |
| Playback and volume | [LumenTransport.h](LumenTransport.h) and [LumenTransport.inc](LumenTransport.inc) | Publish seconds, duration and a new identity for each load. The player owns the queue and validates commands. |
| Joined choices | [LumenSegments.inc](LumenSegments.inc) · `LMSegments` | Use `initWithFrame:labels:target:action:`, read `selectedIndex` in the action and set it silently on refresh. Call `setEqualWidths:NO` for proportional intrinsic segment widths and check `minimumSingleLineWidth` before compact step-downs. Where many short labels must share a line, `setSegmentPadding:` takes the room beside each down to `LMSpace2`. Use `setEnabled:` / `setSegmentFont:` to disable or scale segments and `setSegment:hidden:` to leave out one that does not apply. Put `selectedButton` in a custom Tab loop. For illustrations override `drawSymbolAtIndex:inRect:color:` and call `setSymbolSize:aboveTitle:`. See [Capture](../desktop/LumenCapture.m) and [System Settings](../desktop/LumenSettings.m). |
| Illustrated sub-page tabs | [LumenSegments.inc](LumenSegments.inc) · `LMPageTabs` | Override `drawSymbolAtIndex:inRect:color:` and supply full and optional compact titles to `initWithTitles:compactTitles:target:action:`. Use the height from `configureForWidth:scale:` on resize. When `isIconOnly`, show `selectedTitle` as the heading below. See **Input Devices** and **Actions & AI** in [System Settings](../desktop/LumenSettings.m). |
| Action bars and tabs | [LumenBar.h](LumenBar.h) · `LMBarButton`, `LMBarField`, `LMBarMark`, `LMPillMark`, `LMVerticalPillMark` | Use real controls with optional vector icons (`setIcon:`) and the [button roles](../docs/hig/controls.md#button-roles): `setPrimary:` for the one accent fill, `setOutlined:` or `setTonal:` for the rest, `setPrimary:` with `setDestructive:` for the red fill that confirms a permanent loss and `setOutlined:` with `setDestructive:` only for the destructive alternative beside a safe primary. `setStatus:` colors only the icon of a button that reports a state (`LMBarStatusCaution`, `LMBarStatusCritical`), and its words must say the same. Also `acknowledgePress` for shortcut feedback, live field-editor theme sync and one moving underline or horizontal/vertical variable-width pill mark per group. `LMPillMark` and `LMVerticalPillMark` both subclass `LMBarMark` with `-presentedRect` and `-destinationRect`. See [Editor](../editor/LEViews.m), [Preview](../preview/LPViews.m) and [LMTabSidebar](LumenTabSidebar.inc). |
| Split action buttons | [LumenBar.h](LumenBar.h) and [implementation](LumenBar.inc) · `LMSplitButton`, `LMSplitButtonMenuProvider` | Pairs a leading verb button (primary, tonal or outlined) with a connected chevron disclosure trigger (`LMSizeGroupGap` = 2 gap, `LMRadiusGroupInner` = 4 inner corners, `LMRadiusControlSelected` = 12 latched open + 180° chevron rotation on `spatialFast`). Supply either `setAttachedMenu:` or a dynamic `menuProvider`, plus `setPrimaryLabel:` / `setMenuLabel:`. Mirrors in RTL via `LMLogicalRect`, exposes both buttons and the open popup menu's named items via AT-SPI, and settles in 0 ms under Reduce Motion. |
| Connected button groups | [LumenBar.h](LumenBar.h) and [implementation](LumenBar.inc) · `LMButtonGroup` | Groups 2+ related action or independent multi-toggle `LMBarButton` items in one capsule cluster (distinct from mutually-exclusive `LMSegments`). Outer endcaps default to pill radius (`LMRadiusButton`, `18`, clamped to half-height); inner seams use `LMRadiusGroupInner` (`4`) with `LMSizeGroupGap` (`2`); latched toggles morph to `LMRadiusControlSelected` (`12`) pillows with tonal accent fill + accent stroke. Supports Primary, Tonal and Outlined styles, RTL, disabled skipping, hidden-item reflow, arrow/Home/End focus traversal, and AT-SPI children exposure. |
| Floating creation action and contextual toolbar | [LumenFloating.h](LumenFloating.h) and [implementation](LumenFloating.inc) · `LMFloatingAction`, `LMFloatingBar` | Desktop-scoped floating creation action (`LMFloatingAction`: `48`-unit squircle/extended capsule with `spatialDefault` scroll collapse, `+[LMFloatingAction recommendedScrollBottomInset]` list padding, and optional 2–5 item upward FAB menu on icon triggers) and pill-shaped horizontal/vertical contextual toolbar (`LMFloatingBar`, `NSAccessibilityToolbarRole`) for reading, media and canvas stages. |
| Scrollable horizontal tabs | [LumenTabStrip.h](LumenTabStrip.h) and [implementation](LumenTabStrip.inc) · `LMTabScrollView`, `LMTabDocumentView`, `LMTabItemButton`, `LMTabCloseButton`, `LMTabOverflowButton` | Shared adaptive header promotion (`LMTabStripHeaderMinimum` with 8-unit hysteresis), tab shrinking (`LMTabStripMeasure` from `LMSizeTabMax` to `LMSizeTabMin`), trailing soft-fade label clipping and structured suffix fitting (`LMDrawTabLabel` / `LMFitTabLabel` on `LMTabItemButton`), non-interactive `LMSizeTabFade` edge fades, wheel/touchpad horizontal routing with momentum coasting, `spatialDefault` auto-reveal on selection and keyboard focus, drag-to-reorder and drag-to-detach (`LMTabStripDragDelegate`) with drag-edge auto-scroll, subordinate muted `LMTabCloseButton` (always visible on the active tab, revealed on hover or focus on inactive tabs, with circular danger hover pill and middle-click close), and morphing tonal/outlined count+chevron overflow pill. Used by [Terminal](../terminal/LTBar.inc), [Files](../files/FilesDemo.m), [Editor](../editor/LEViews.m), [Preview](../preview/LPTabs.inc) and [ProjectCenter](../projectcenter/src/Editor.m). |
| Collapsible vertical tabs | [LMTabSidebar](LumenTabSidebar.h) and [implementation](LumenTabSidebar.inc) | Uses vector-icon `LMBarButton` chrome, `LMVerticalPillMark` selection travel, 48-unit retract clamping and live `LMSyncTextFieldEditor` theme sync. Supply unique occurrence IDs and titles. Add the sidebar above the page view, use the page rectangle returned by `layoutIn:minimumPage:` and repeat on resize or pin changes. Forward mouse moves to `trackPointer:` from the containing window. Implement `tabIconForID:` for collapsed icons and `tabDetailForID:` to show and search a second line. Connect Search Tabs to `searchTabs:`, forward key downs to `handleSearchKey:` and call `endSearch` when leaving the strip. The app owns selection, close policy and group persistence. Opt into groups with `tabGroupIDForID:` and optional `tabGroupTitleForID:`; provide `tabSearchTextForID:` for message-body search. Implement `tabSidebar:moveID:ontoID:` and `tabSidebar:ungroupID:` for drop-to-join and drop-to-ungroup. Group members should be adjacent in the supplied IDs. Implement `tabActivityForID:` to opt into the [folder overview](LumenTabFolders.inc), with working and attention states, a direct member shortcut and `openGroup` for creating a new item in the visible folder. Return a fresh command from `tabRenameItemForID:` or `tabRenameItemForGroup:` for the context menu, F2 and the open group’s pencil. Bind it to the stable identity and return nil for read-only rows. Short pointer motion keeps normal click behavior, Escape cancels a drag, and the sidebar draws destination feedback. For reversible archives implement both `isArchivedTabID:` and `canArchiveTabID:`, place archived IDs last, archive on `closeTabID:` and restore on `selectTabID:`. |
| Rows that report on work | [LMRowStatus and LMStatusMark](LumenRowStatus.h) and [implementation](LumenRowStatus.inc) | State, start time and words for one row of a list, with the short and spoken forms of its age and a small mark that turns while work goes on. Return one from `tabStatusForID:` to give [LMTabSidebar](LumenTabSidebar.h) two-line rows, folder and rail marks, large text and a once-a-minute refresh that rests out of sight; a delegate without it is unchanged. Search finds a row by its words, and only times on screen wake the app. Keep it consistent with `tabActivityForID:`. Follow [the pattern](../docs/hig/controls.md#rows-that-report-on-work): pass only words the app writes, never a string from an agent or a tool. See [Assistant](../desktop/AssistantSidebar.inc). |
| Single-purpose window and menus | [LumenUtility.h](LumenUtility.h), [LumenUtility.inc](LumenUtility.inc) and [LumenMenu.h](LumenMenu.h) | Use `LMUtilityWindow` and add task commands to the menu returned by `LMUtilityMenu`. Leave archived menus in Interface Builder (`.gorm`). |
| Window and job lifetime | [LumenLifetime.h](LumenLifetime.h) and [LumenLifetime.inc](LumenLifetime.inc) | Register independent windows and operations. Keep decisions about saving, stopping and returning with the owner. |
| Editable single-line math | [LumenExpression.h](LumenExpression.h) and [LumenExpression.inc](LumenExpression.inc) · `LMExpressionView` | Own the expression, valid edits, history and clipboard commands. Supply the error range and remedy. |
| Archived text entry | [LumenField.inc](LumenField.inc) · `LMLabeledField` | Connect `fieldLabel` to the visible label. Both the programmatic and archived fields read their accessible name from it. |
| Owner-local review and form sheets | [LumenForm.h](LumenForm.h) and [LumenForm.inc](LumenForm.inc) · `LMReview`, `LMFormSheet` | Supply the consequence, verb and command for `LMReview` (pass `confirm:nil` for a read-only preview with Done, or `setHighlightView:` to spotlight one pane). The sheet assigns the [button roles](../docs/hig/controls.md#button-roles): the verb is the red fill at the trailing edge, and Cancel beside it holds focus, Return and Escape. Call `setConstructive:YES` when the verb loses nothing, such as **Open** or **Move to Trash**, and it becomes the accent primary. Where that verb also changes nothing at all and only moves the person forward, such as **Find an App**, call `setConfirmsOnReturn:YES` and it holds focus and Return as the HIG's [default answer](../docs/hig/README.md#3-dialogs-and-feedback). The sheet refuses this for any other verb and beside a safe alternative. Use `LMFormSheet` when an owner-bound sheet needs validated text fields and in-surface controls such as `LMChoice` (for example **Create Archive…** or **Extract to Folder…**). Say what a chosen value means in the help under its control, and change it with `setHelp:forKey:` when the value changes (as **Format Drive…** does for **Use with**). For reversible consent, use a fieldless `LMFormSheet` and call `requireExplicitConfirmation` to focus Cancel while keeping the forward action accent-filled. A sheet whose body holds controls of its own returns them from `bodyControls`, and Tab reaches them after the actions and scrolls each into view (Assistant’s **Usage…**). `[LMReview activeIn:window]` covers both. |
| A question with no window to ask in | [LumenQuestion.h](LumenQuestion.h) and [LumenQuestion.inc](LumenQuestion.inc) · `LMQuestionWindow` | The HIG's [detached modal](../docs/hig/README.md#3-dialogs-and-feedback), for a program that has no window of its own, such as `lumen-open` started by the dock or a browser. Make one with `windowWithTitle:`, `ask:explanation:confirm:target:action:` for an `LMReview` to shape as in a sheet (`setConstructive:`, `offerAlternative:`), then `present`. The window is the question: as wide as a sheet, exactly as tall as the words and answers, with Minimize and Maximize disabled and the keyboard on the question's default answer from the first key. Ask again from the action to follow with another question in the same window. Otherwise it closes, so observe `NSWindowWillCloseNotification`. Give the program a border-only rule in [rc.xml](../desktop/config/rc.xml) so the session draws one header. Never present a sheet on an empty window instead. |
| Owner-bound Print sheet and spooler | [LumenPrint.h](LumenPrint.h) and [LumenPrint.inc](LumenPrint.inc) · `LMPrintSheet`, `LMTextPrintSource`, `LMImagePrintSource`, `LMPrintToast` | Supply a frozen `LMPrintSource` snapshot (`LMTextPrintSource`, with `setLayoutManagerClass:` when the app lays out its own text, `LMImagePrintSource`, or custom `drawPrintPage:inRect:settings:` / `printPDFDataForPages:settings:error:`). Presents a two-column owner sheet with **Save as PDF**, CUPS discovery, live sheet preview, range validation, `LMActivity` spooling, `"Queued on …"` toast, and **Check Queue** recovery on uncertain acknowledgement. Cancel active print sheets in `windowShouldClose:` via `[LMPrintSheet cancelActiveIn:window]`. |
| Archive indexing, virtual paths, creation and smart extraction | [LumenArchive.h](LumenArchive.h) and [LumenArchive.inc](LumenArchive.inc) · `LMArchiveFormat`, `LMArchiveEntry`, `LMArchiveIndex`, `LMArchiveCreate`, `LMArchiveExtract` | Recognize archive filenames and compound extensions (`.tar.gz`, `.tar.xz`, `.tar.bz2`, `.tar.zst`), parse virtual browse paths, index entries with synthesized intermediate folders, read bounded preview bytes, create streaming `.zip` / `.tar.*` / `.7z` archives and extract atomically with smart root-folder wrapping and traversal/symlink/space protection. Link `-larchive` when importing `LumenArchive.inc`. |
| Utility with a trailing pane | [LumenLayout.h](LumenLayout.h) · `LMUtilityCanDock`, `LMUtilitySplit` | Supply expanded minimum, pane preference and progress. Use the compact flag to fold controls once as space decreases. |
| Pane geometry, dividers and inspector mode | [LumenLayout.h](LumenLayout.h) · `LMColumns`, `LMAdaptiveColumns`, `LMPageInset`, [LMPaneDivider](LumenPaneDivider.inc) | Use [LMSidebarColumns](LumenSidebar.inc) for leading navigation and [LMUtilityPane](LumenUtilityPane.inc) for trailing history. Supply measured minima and a return path. |
| Labeled text entry and consistent validation | [LumenForm.h](LumenForm.h) and [LumenForm.inc](LumenForm.inc) · `LMForm` | Provide field definitions, synchronous validation and a single submit command. Supply text scale and coarse input with `setTextScale:touch:`. |
| One question per page: first run and install | [LumenSetup.h](LumenSetup.h) and [LumenSetup.inc](LumenSetup.inc) · `LMSetupFlow`, `LMSetupPage`, `LMOptionList`, `LMOptionGrid`, `LMOptionPicker`, `LMSetupEmblem`, `LMSetupCarried`, and the page bodies `LMSetupChooser`, `LMSetupGallery`, `LMSetupDocument`, `LMSetupNote`, `LMSetupWaiting`, `LMSetupPane` | [Build each page](#build-a-setup-flow) from your model, decide the order and what Back means, and write the copy. Keep every answer in the app so a page can be rebuilt on return. Do the irreversible work only after the consequence page. |
| Dates, times and numbers as the place writes them | [LumenFormats.h](LumenFormats.h) with the generated [LumenFormatsTable.h](LumenFormatsTable.h) · `LMFormatDate`, `LMFormatTime`, `LMFormatDateTime`, `LMFormatClock`, `LMFormatHour`, `LMFormatFigures`, `LMFormatInteger`, `LMFormatNumber`, `LMParseDateParts`, `LMParseClock`, `LMParseNumber`, `LMClock24`, `LMWeekStart`, `LMWeekColumn`, `LMUnitsUS`, `LMPaperLetter` | Foundation only, and nothing to link. Write every date, time and grouped number a person reads with these, and read what they type with the matching `LMParse…`. Never use `NSDateFormatter`, `NSNumberFormatter`, `NSCalendar`'s first weekday or a pattern of your own for that: Foundation follows the language alone, and the panel would show something else. Prefer words (`LMFormatDate`) to figures. Offer hours as `LMClock24()` says, and start a week at `LMWeekStart()`. A date for a machine keeps its fixed form. Follow [Dates, times and numbers](../docs/hig/workflows.md#dates-times-and-numbers). The account's own choice of country (System Settings, Formats) comes before the session's variables and is read again when it changes; the theme then draws every window again and posts `LMFormatsDidChangeNotification` for text an app wrote earlier. `LMFormatsPreview` writes in another place's formats until `LMFormatsEndPreview`, for an example before a choice is made. Follow [Formats](../docs/hig/workflows.md#formats). |
| Calendar dates and wall times | [LumenDate.h](LumenDate.h) and [LumenDate.inc](LumenDate.inc) · `LMDatePicker`, `LMParseCivilDay`, `LMFormatCivilDay`, `LMWallTimes`, `LMUTCOffset` | Use `openFrom:day:target:action:` in a flipped content view. Read `civilDay` on acceptance. Show a day in a field with `LMFormatCivilDay` and read it with `LMParseCivilDay`, which also takes 2026-12-25 and a month by name. Keep dates as components, persist a named zone and chosen instant for timed values. Zero matches means a gap. Offer every match with its offset when there are two. |
| Towns, time zones and their everyday names | [LumenPlaces.h](LumenPlaces.h) and [LumenPlaces.inc](LumenPlaces.inc) · `LMPlaces`, `LMPlaceChoice`, `LMZoneName`, `LMZoneClock`, `LMZoneClockIn` | Foundation only. Ask `choicesFor:near:limit:` for what to list: a country's time zones while nothing is typed, then matching zones and towns. Show `LMZoneName` ("Central Time"), never the zone's identifier, and store `LMPlaceZone` of the chosen key. `countryNames` gives every country by its two-letter code, for a list of countries. `LMZoneClock` is on the account's clock. Follow [Time zone](../docs/hig/workflows.md#time-zone). |
| The rows of a time zone list, worded once | [LumenPlaceOptions.h](LumenPlaceOptions.h) and [LumenPlaceOptions.inc](LumenPlaceOptions.inc) · `LMPlaceOptions` | Give it the places and the country to start from, then `supply:hint:` an `LMOptionPicker`. It lists the country's zones, then matching zones and towns with their state or country and zone, and keeps the choice on top when a search is cleared. Read the zone with `LMPlaceZone` from the chosen key. An app with a string catalog gives the notes' wording with `setSameAs:town:where:`. |
| A setup step that several flows ask the same way | [LumenSetupStep.h](LumenSetupStep.h), [LumenConnect.h](LumenConnect.h) and [LumenTimeZone.h](LumenTimeZone.h), each with its `.inc` · `LMConnectStep`, `LMTimeZoneStep`, `LMSetupStepOwner`, and the page bodies `LMSetupClock`, `LMSetupTryField`, `LMSetupFormPane` | [Share the step](#share-a-step-between-flows): give it words for its roles from your own catalog, name the helper command, show the pages it hands you and act on how it ends. Decide what comes before and after, and what is done with the answer. |
| The rules for a new account | [LumenAccount.h](LumenAccount.h) and [LumenAccount.inc](LumenAccount.inc) · `LMAccountPlainName`, `LMAccountLoginFromName`, `LMAccountLoginIsValid`, `LMAccountLoginsTaken`, `LMAccountComputerName`, `LMAccountComputerNameIsValid`, `LMAccountComputerNameFromTyped`, `LMAccountPasswordIsValid` | Foundation only. Read `/etc/passwd` and `/etc/group` into `LMAccountLoginsTaken` and add any name of your own that must stay free. Propose the sign-in name from the full name until someone edits it. Validate with these in the form, and again in whatever creates the account. |
| One choice from a long list, asked in a sheet | [LumenOptionSheet.h](LumenOptionSheet.h) and [LumenOptionSheet.inc](LumenOptionSheet.inc) · `LMOptionSheet` | Present it over the owner, fill its `picker`, then `setCurrent:`. Answer `setChoiceAction:` with the line under the list through `setCaption:`, and call `setChangesNothing:` when a choice is the current value under another name. Give the sheet the window's key-down events first, as for any `LMReview`. The target hears once, with `confirmed` and `selectedKey`. Apply the choice and report a refusal yourself. |
| A picture file shown upright and small | [LumenPhoto.h](LumenPhoto.h) · `LMPhotoLook`, `LMPhotoMake`, `LMPhotoUpright` | Give `LMPhotoMake` the bytes and the longest edge you show, away from the main thread. A phone's portrait photo comes out the right way up, a photo takes the memory of what is shown, and a file made to fill the memory is refused by its header. The image keeps the size in pixels of the whole picture. Ask `LMPhotoIsPlain` first about a file you have no reason to trust: only PNG, JPEG, GIF and WebP go on to a decoder. Of a GIF or WebP that moves only the first frame is decoded (`LMPhotoStill`), and `LMPhotoMoves` says that a WebP does. The theme keeps the damaged files from crashing any app that hands them to `NSImage`. |
| Formatted Markdown | [LumenMarkdown.inc](LumenMarkdown.inc) · `renderMarkdown`, `renderMarkdownAs`, `LumenMarkdownTextView`, `LumenMarkdownFlow`, `LumenMarkdownSpots`, `LumenMarkdownPlainText` | `renderMarkdown` is for reading, as Quick Look does. `renderMarkdownAs(source, scale, pictures)` sets the text size, and with an object that answers `fillPicture:` its links can be followed and its pictures shown: `LumenMarkdownSpots` says where each one is drawn, in reading order. A view that draws the text itself calls `LumenMarkdownDrawUnder` before the glyphs and `LumenMarkdownDrawOver` after them. Copy with `LumenMarkdownPlainText`, which keeps the addresses and drops the marks for line breaks. Task boxes and hollow bullets are drawn, since few fonts have them. Reading a picture is the app's work, away from the main thread. |
| A link in text somebody else wrote | [LumenLink.h](LumenLink.h) and [LumenLink.inc](LumenLink.inc) · `LMLink` | Says what an address is (`kind`), where it leads (`destination`), why it is refused (`reason`) and whether its words mislead (`warningForText:`). It opens web and mail addresses with `openAddress`. Files are left to the app, with their `path` and `line`. Make the link of a bare path with `placeNamed:from:` once, and open that one: read again as an address, the same words can name another file. Follow [Links in selectable text](../docs/hig/README.md#text-selection). |
| A file that an agent names | [LumenPrivate.h](LumenPrivate.h) · `LMHoldPlace`, `LMPlaceIsPrivate`, `LMPrivateRefusal`, `LMHeldPath` | Take hold of the file away from the main thread, refuse it when its name or the place it leads to is one where sign-ins and keys are kept, and read what you hold. `LMPlaceIsPrivate` asks the disk, so never call it on the main thread. `LMPrivateRefusal(path, real)` has the words. This is only for what Assistant hands over: a file that a person opens is theirs to open. Editor, Files and Preview do this for `-LumenGuarded YES`, for `lumen-guarded` in the platform data of a running app, and for the operations of `org.lumenstep.MCP`. |
| A photo from this computer's camera | [LumenCamera.h](LumenCamera.h) and [LumenCamera.inc](LumenCamera.inc) · `LMCamera`, `LMCameraView`, `LMSetupPhoto`, `LMDetectPortraitFocus`, `LMCameraSavePhoto`; [LumenPhotoSheet.h](LumenPhotoSheet.h) and [LumenPhotoSheet.inc](LumenPhotoSheet.inc) · `LMPhotoSheet` | Follow [Take a photo](../docs/hig/workflows.md#take-a-photo) and link `libv4l2`. Negotiates unemulated V4L2 sensor frame sizes so `Retake` preserves true aspect ratio, retains the full frame for `LMDetectPortraitFocus` smart head-and-shoulders framing plus interactive drag-to-pan and wheel/key zoom (`setInteractiveCrop:YES`), and exposes `+[LMPhotoSheet presentCropIn:header:image:title:explanation:use:target:action:]` for framing chosen image files. Offer **Take a Photo…** only when there is a camera, pass its device path, supply accessible state strings via `setName:starting:live:silent:still:`, and call `LMCameraForgetPhotos` once saved. The view closes the camera when nobody can see its picture (window minimized or on no screen, app hidden, screen locked) and when its window has had no key and no pointer for `LMTimeCameraUnused`, becomes `LMCameraPaused` and posts `LMCameraDidPauseNotification`. It never reopens by itself: give `setPausedSentence:`, turn your primary into the action that calls `startWithDevice:` again, and in a sheet pass both to `setPausedSentence:turnOn:`. In tests, name a picture or folder in `LUMEN_CAMERA_SOURCE`; any other value simulates a silent camera. `LUMEN_CAMERA_UNUSED`, in milliseconds, turns a camera that is left on off sooner. |
| Open a file in its app, or say that no app opens it | [LumenOpen.h](LumenOpen.h) and [LumenOpen.inc](LumenOpen.inc) · `LMOpener` | Call `openPath:owner:header:target:action:` wherever a person opens a file that is not the app’s own. It returns at once, because telling a file's kind reads its first bytes and a [slow place](../docs/hig/workflows.md#never-wait-for-a-disk) hands those over late. Say that the file is being opened after the activity delay, call `stop` to give up, and read `result` in the action. The [decision and the words](../docs/hig/workflows.md#a-file-with-no-app) come from `lumen-open`, so every app asks alike. Record a recent item on `LMOpenOpened`, do nothing more on `LMOpenAsked` because the sheet finishes on its own, and fall back to your own opening on `LMOpenUnavailable`. Give the returned sheet your text scale. See [Files](../files/FilesDemo.m) and [Mail](../mail/LumenMail.m). |
| Ask a disk without waiting for it | [LumenDisk.h](LumenDisk.h) and [LumenDisk.inc](LumenDisk.inc) · `LMDisk`, `LMDiskAsk` | Follow [Never wait for a disk](../docs/hig/workflows.md#never-wait-for-a-disk) for anything that reads or changes a folder a person chose. `ask:path:context:work:` runs a C function on a reader thread and returns at once: finished when the place is prompt, else with the last answer or none. Observe `LMDiskDidAnswerNotification` and ask again about what the view shows now. Never keep a reply to apply later. `carryOut:path:context:target:then:` is for changes: it runs once and its owner always hears. `outdate:` after a change keeps the old listing on screen while the folder is read again, `cancelUnder:` gives up a drive's questions before an eject, `letGo:` drops one answer too large to remember, such as a file's bytes, once the view has what it needs, and `stateOfPath:` says when a place has been silent for `LMDiskSilence`. One place gets six readers, so a drive that hangs cannot use them all up. Quit does not wait for reads still out. [LMFSNode](../files/LMFSNode.h) in Files is the model built on it. `kit/disk-test.m` covers it with work that is late on purpose. `mayAnswerLate:` says from the kernel's table whether a path is on a place other than the computer's own disk, for what an app opens by itself at launch: read that with `LMLoad` once the window is up. |
| Open a document a person chose | [LumenLoad.h](LumenLoad.h) and [LumenLoad.inc](LumenLoad.inc) · `LMLoad`, `LMLoadBytes` | An app that shows a file itself reads it with `open:work:context:in:target:action:`. The work is a C function on a reader thread that does everything that touches the file and returns what the window will show. The action arrives on the main thread: before the call returns when the place is prompt, later when it is not. Meanwhile the window carries on, and after the activity delay a notice at its foot says **Opening “Plan.md”…** with **Stop**, then names the place that is not answering. Stop, Escape and closing the window give up, and the action then sees `isStopped` and changes nothing. Show `failureMessage` when there is no `result`. Parse from the bytes you were given, never from the path again. `LMLoadBytes` is the work for a document shown from its bytes. See [Editor](../editor/LEFiles.m), [Preview](../preview/LPViews.m), [Music](../music/LMViews.m), a saved game in [Chess](../chess/LCWindow.m), and the imports in [Mail](../mail/LumenMail.m), [Contacts](../contacts/ContactsDemo.m), [Calendar](../calendar/AgendaDemo.m) and [Reader](../reader/LRWindow.m). `kit/load-test.m` covers it with work that is late on purpose. |
| Wait for a program away from the main thread | [LumenTask.h](LumenTask.h) · `LMTaskEnded` | Read what the program writes, then ask `LMTaskEnded` in place of `waitUntilExit`, which can wait forever there and lose a program another thread starts. It returns `NO` when nobody saw how the program ended: ask again if it only read something, and never repeat a change. |
| Say that a place is late, in the same words everywhere | [LumenWaiting.h](LumenWaiting.h) · `LMWaitPhaseAfter`, `LMWaitHeading`, `LMWaitHint`, `LMWaitPlaceName` | The phases and sentences of [Never wait for a disk](../docs/hig/workflows.md#never-wait-for-a-disk): nothing for the activity delay, **Opening “Holiday 2026”…**, **Google Drive is not answering** after `LMDiskSilence`, and what went wrong when the disk refused. A drive or account is named as the sidebar of Files names it. Files, the Open and Save panel and `LMLoad` all take their words from here. Use it for any view of your own that shows a folder or file a person chose. |
| Show the name of a file from somewhere else | [LumenNames.h](LumenNames.h) · `LMNameWithoutMarks`, `LMNameMarkHides` | Takes out the marks that show as nothing and can turn a name around, so that a program cannot read as a PDF. Mail uses it for attachments and Files for what a folder holds. |
| Measure a window that stops answering | [LumenStall.h](LumenStall.h) · `LMStallWatchStart` | For tests. The theme starts it in every app, so nothing has to call it. When `LUMEN_STALL_LOG` names a file, every stretch of `LUMEN_STALL_MS` or more in which the main run loop did not turn is appended there with where the main thread was. `bash files/slow-test` and `bash theme/panel-slow-test` build their tables from it. |
| Choice menu within a Wayland surface | [LumenChoice.h](LumenChoice.h) · `LMChoice` | Supply items and target/action. ProjectCenter uses this for template selection. Call `setShowsNotes:YES` to draw a string `representedObject` as a short note after its title, such as **Used up until 6:21 PM** after an agent. The note is spoken with the title. Without it a represented object stays the app’s own. Tab moves past it. Space, Return, Up, Down or a letter opens it. [Finding by typing](#find-an-item-by-typing) and the search field of a menu with more than 20 items need nothing from the app. To make an editable field with a list, put a subclass at the field’s trailing end, override `choiceRect` to span the field and `choiceFocus` to return the field, and open it on Down. [Lumen Greeter](../login/greeter/LumenGreeter.m) does this for usernames. |
| Visual placement in Interface Builder | [GormPlacement.h](../gorm/src/GormPlacement.h) | Designer-only geometry uses the same generated tokens. Save regular AppKit frames. Keep designer code out of the built app. |
| Configurable list headers | [LMTableColumns](LumenTableColumns.h) | Stable field order, pinned identity, widths, overflow and a property-list snapshot. |
| Drawn, single-selection lists | [LMRowList](LumenRowList.h) | Publish stable row keys. Supply names, frames, selection and activation. Enable `setTracksHoveredRow:YES` for built-in spring hover washes. The kit handles keyboard movement, focus and accessibility. |
| A line that opens in place: a log or an outline | [LumenDisclosureRow.h](LumenDisclosureRow.h) and [LumenDisclosureRow.inc](LumenDisclosureRow.inc) · `LMDisclosureRow` | Follow [Logs that open in place](../docs/hig/controls.md#logs-that-open-in-place). Supply the label, an optional symbol and how it went, and answer the action by laying out what belongs under the row. Keep what is open by a stable key and call `setExpanded:`. The row turns its chevron, cuts only the label, mirrors itself and speaks its state. [Assistant](../desktop/AssistantWorkLog.inc) uses it for the work behind a reply and for a checkpoint. |
| Drawn views with live figures | [LMScene](LumenScene.h) and [LumenScene.inc](LumenScene.inc) | Describe text, fills, charts and arcs in `composeScene:inRect:` and call `update` for new figures. Only the places that differ are redrawn, a hidden view waits until it is shown, and `LMRequestFrame` takes a scene in place of a view. The view is opaque and writes `LM_SCENE_VIEW`. Call `setNeedsDisplay:` for a new size, theme or text scale. [Activity Monitor](../activity/ActivityViews.m) uses it for its lists and charts. |
| Photo grids and filmstrips | [LMImageCollection](LumenImageCollection.h) | One ordered selection, shared geometry, virtual items and activation. |
| Transfer feedback | [LMTransferStatus](LumenProgress.h) | Reserve a status line next to progress and recovery controls. |
| Object alignment and snapping | [LumenCanvas.h](LumenCanvas.h) · `LMCanvasProject`, `LMCanvasArrange`, `LMCanvasSnapDelta` | [Move canvas objects](#canvas-zoom) in document coordinates. |
| Pressure-sensitive ink | [LumenInk.h](LumenInk.h) · `LMInkSample`, `LMInkStyledOutline`, `LMInkWeightedOutline`, `LMInkDistanceToSegment` | Keep the original samples and [fill a derived path](#ink-on-a-canvas). |
| Live measurements | [LumenChart.h](LumenChart.h) · `LMChartMeasure`, `LMChartPoint`, `LMChartDraw` | Supply a fixed number of time slots in a flipped view. Send samples oldest first with `NAN` for missing observations. Keep the sampling interval, visible units and accessible summary in the app. See the [Activity Monitor example](../activity/README.md#using-the-chart-in-another-view). |
| Short unquantified waits (`< 5 s`) | [LMLoadingIndicator](LumenProgress.h) | Expressive 7-shape morphing busy indicator (`setContained:NO` inline or `setContained:YES` tonal circle). Pair with a concise verb label and gate behind `setWorkingDelayed:YES`. |
| How much is left | [LMMeter](LumenMeter.h) | A level, not progress: a battery or an allowance. `setLeft:` takes whole percent, `setLabel:` the one sentence assistive technology reads, and the tone follows the HIG at 20 and 10. A battery adds `setCharging:held:`. A drawn card takes its tone from `LMMeterToneForBattery` or, from a service's word, `LMMeterToneNamed`. Show no meter for an unknown amount. A view that draws its own card calls `LMDrawMeter`. See [agent usage](../desktop/AssistantUsageCards.inc). |
| Measured and sustained work | [LMProgress](LumenProgress.h) | Linear (`LMProgressStyleLinear`) or circular (`LMProgressStyleCircular`), wavy (`setWavy:YES`) or flat (`setWavy:NO`), confirmed units, traveling wave and accessible counts. The owner supplies the operation, result and recovery. |
| Press, release, switches and custom movement | [LumenMotion.h](LumenMotion.h) · `LMControlUpdate`, `LMSpringTarget`, `LMMotionStart`, `LMRequestFrame`, `LMRedrawAtFrame` | Standard AppKit buttons and switches get feedback through the theme. Keep the model immediate and animate the painted detail only. Ask for each step with `LMRequestFrame` and never with a timer of your own: on Wayland the step comes when the compositor has shown the last one, at the display's own rate, and a few times a second while nobody can see the window. A view that is handed something new to show many times a second, a level or a reading or a picture it draws itself, calls `LMRedrawAtFrame` where it would call `setNeedsDisplay:`, and is drawn no more often than its window is shown. |
| A film, a channel or another moving picture | [LumenPicture.h](LumenPicture.h) · `LMPictureShow`, `LMPictureClear`, `LMPictureHide` | Give each frame to the compositor as the decoder made it (`BGRx`) and leave the window clear where it shows: the compositor scales it and the window is not redrawn for a frame. Redraw the view for its captions, controls and state only. Keep drawing the frame yourself for when it answers `NO`: another display server, or a picture that would reach a rounded corner of its window. `LUMEN_PICTURE_DRAWN=1` keeps every picture in its window, to compare. See [Drawing](../wayland/README.md#drawing). |
| Coordinated layout changes | [LumenTransition.h](LumenTransition.h) and [LumenTransition.inc](LumenTransition.inc) · `LMTransition`, `LMRevealView`, `LMSelectionMark` | [Declare the two layouts](#change-layout-as-one-action), update commands and keep focus on a surviving view. |
| Scrollable content and kinetic flicks | [LumenScroll.h](LumenScroll.h), [LumenScroll.inc](LumenScroll.inc) and [LumenFling.h](LumenFling.h) · `LMScrollView` | Pass system text scale through `setScrollTextScale:`. `Lumen.theme` and `LMWindow` route 1:1 touchpad deltas and Android/Chromium spline + flywheel coasting across `LMScrollView`, standard `NSScrollView` and custom views implementing `lumenCanScrollMomentumAtPoint:`. |
| Existing fixed-size content that needs a scroll fallback | [LumenViewport.h](LumenViewport.h) · `LMViewport` | In-tree only. Prefer reflow for new forms. |
| Shared panels, menus, title bar and native input | [Theme](../theme/Lumen.m), [menus](../desktop/LumenMenus.m), [header](../desktop/LumenHeader.m), [Wayland](../wayland/) | Use AppKit controls and one command target. `LMOpenPanel` automatically provides a responsive `224`-unit trailing live file preview pane (`LMFilePreviewView`) for images, text snippets, folders and file metadata at widths `≥ 620`. Let the backend translate shortcuts. |

The [installer](install-headers) lists the public files in `lumenstep-kit-dev`. They live in `/usr/include/LumenStep` in developer installs. In-tree apps can import headers from `kit/`. This is source integration with GNUstep. There is no additional library to link. Import declarations in headers and **import each implementation file once per executable**. LumenUtility.inc includes LumenLifetime.inc. LumenForm.inc includes LumenField.inc. LumenForm.inc, LumenReader.inc and LumenViewport.h import LumenScroll.inc. Keep them together in one implementation file. LumenChoice.h also defines classes, so include it in only one implementation file. Avoid compiling duplicate classes into multiple bundles loaded in the same process.

Use `LMLogicalRect(bounds, frame, rtl)` to mirror a leading-edge layout within a pane. Pass both rectangles in the same coordinate space. Use the resulting frame for drawing, hit testing and accessibility. Keep directional text and images upright.

## Disclosures, guest views and helper jobs

Use `[sheet addDetailsDisclosure:@"Customize hardware"]` before the last group of fields on an `LMFormSheet`. The sheet owns expansion, tab order and reopening the group on a validation error. Keep consequential choices above it. See [Forms and records](../docs/hig/controls.md#forms-and-records).

GNUstep starts a partial redraw at the nearest opaque ancestor and dispatches tracking and cursor rectangles by geometry without checking `hitTest:` occlusion. When `Lumen.theme` is active, shared overrides in [theme/Lumen.m](../theme/Lumen.m) protect every sibling overlay across all apps:

- `_overrideNSViewMethod_opaqueAncestor`, `_overrideNSViewMethod_displayRect:` and `_overrideNSViewMethod_displayIfNeededInRect:` widen partial redraws (`setNeedsDisplay:`, `[view display]`, `[view displayIfNeeded]`) whenever a visible later sibling overlaps the dirty rectangle.
- `_overrideNSClipViewMethod_scrollToPoint:` temporarily disables `copiesOnScroll` while an overlapping sibling covers the clip view so scrolling behind a scrim or card never smears backing-store pixels.
- `_overrideNSWindowMethod_sendEvent:` and `-[NSWindow lumenRefreshOccludedTracking]` suppress `mouseEntered:`/`mouseExited:` and cursor updates on views covered by a later sibling, and `LMControlTracking -lmPointerInside` checks `hitTest:` occlusion on redraw.

To integrate cleanly with those guarantees, custom overlays and apps follow one shared contract:

- **Overlays** (`LMReview`, `LMFormSheet`, `LMPrintSheet`, `LMDatePopover`, `LMChoiceMenu`, `LMFloatingMenuOverlay`, and app-local sheets): absorb `mouseDown:`, `rightMouseDown:`, `otherMouseDown:`, `scrollWheel:` and `mouseMoved:`; report `accessibilityRole` as `NSAccessibilitySheetRole` (for blocking sheets); return `YES` from `lumenBlocksScrollMomentum`; and call `LMWindowRefreshOccludedTracking(window)` immediately after adding the overlay view.
- **Apps**: gate hover updates, background shortcuts and menu/toolbar commands with `LMWindowHasActiveSheet(window)` and `LMViewAcceptsPointerAtWindowPoint(view, pt)` rather than checking only `[LMReview activeIn:]`. Preserve z-order when reparenting views (use `sortSubviewsUsingFunction:context:` or `positioned:NSWindowBelow relativeTo:`).
- **Unthemed tests** (such as `virtual-machines/test-display.m`): keep the shared content view opaque and let covered custom views inherit the default `isOpaque` of `NO`. See [Virtual Machines](../virtual-machines/main.m).

For [guest screens](../docs/hig/workflows.md#embedded-guest-screens), check `LMWindowSupportsFullScreen()`, request a change with `LMWindowSetFullScreen(window, flag)` and read `LMWindowIsFullScreen(window)` on `LumenToplevelStateDidChange`. The compositor confirms the state. A focused view can implement `lumenWantsPhysicalKeys` for guest scan codes. Release all inputs before yielding focus.

[LMHelper](LumenHelper.h) accepts `launch:input:mergeReports:` for helpers that write JSON progress on standard error and a final JSON result on standard output. Use `requestCancellation` to signal the process and wait for its final report before ending the activity.

## Window headers

Attach `[LMHeaderClass() attachTo:surface title:name]` once, then lay out a horizontal tab strip from the surface's layout method. The header owns the first 48 units. Keep the strip above the header in view order. Pass a minimum that fits usable tab controls at the current text scale. Include the call on the transition back to one document.

```objc
CGFloat top = LMSizeHeader;
CGFloat minHeader = LMTabStripHeaderMinimum(documents.count, trailingWidth, textScale, separateRow);
top += LMLayoutHeaderStrip(surface, strip, documents.count > 1, top, LMSpace8, minHeader);
// Lay out content starting at top.
```

The return value is additional height below the header. The strip fits after `LMHeaderLeadingInset()` (48 units, clearing the leading app chip) and before `LMHeaderControlsInset() + 48` (116 units for the trailing window controls plus 48 units of clear drag space). When it cannot fit comfortably at `LMSizeTabHeaderMin` per tab, it moves intact to its own full-width row below the header and the caption shows the app name supplied at attachment. Use `LMHeaderStripFrame` for measurement, `LMTabStripMeasure` for shrinking from `LMSizeTabMax` to `LMSizeTabMin`, and `LMDrawTabLabel` / `LMFitTabLabel` for soft-faded or suffix-preserved labels. Wrap overflowing tabs in `LMTabScrollView` with `LMPillMark` beneath the tab and close buttons, and `LMTabOverflowButton` for the count + chevron overflow menu. In a strip’s `hitTest:`, return `LMHeaderStripHit(self, [super hitTest:point])` so dragging unused space moves the window. Leave focus tint to the header. Keep the window title updated for the shell.

A document window can supply `-lumenDocumentTitle` and `-lumenDocumentMenu`. Return a freshly validated NSMenu with the same targets and actions as File, or nil for the normal window menu. See [Editor](../editor/LEWindow.m) and [Preview](../preview/LPViews.m).

## Typography, zero-jitter sizing and tabular numerals

See [Controls and navigation](../docs/hig/controls.md#typography-optical-sizing-and-tabular-numerals) for the full design contract.

* **`LMCodeFont(size, bold)`** selects Geist Mono for code and technical output. **`LMItalicFont(size, bold)`** selects the slanted text cuts for emphasis. Preserve authored font choices.
* **`LMFontWeight(size, weight)`.** Resolves exact GNUstep `Google Sans Flex` optical faces (`GoogleSansFlex-Regular` `400`, `GoogleSansFlex-Medium` `500`, `GoogleSansFlex-SemiBold` `600`, `GoogleSansFlex-Bold` `700`) below `LMTypeOpticalDisplayMin` (`20` pt) and `Google Sans Flex Display` (`GoogleSansFlexDisplay-*`) at `≥ 20` pt, falling back to Google Sans Flex text, Inter and system sans. `LMFont(size, bold)` calls `LMFontWeight(size, bold ? 600 : 400)`.
* **`LMStableTextWidth(text, size, maxWeight)`.** Returns the widest integer advance across weights `400..maxWeight`. `LMBarButton`, `LMSplitButton`, `LMButtonGroup`, `LMSegments`, `LMTabItemButton`, `LMTabSidebar`, and `Lumen.theme` buttons/segments/tabs reserve this width so hover (`500`) and selection (`600`) produce **0.0 units** of layout shift.
* **`LMTabularDigitAdvance`, `LMMeasureTabularString`, `LMDrawTabularString`, `LMFitTabular`.** Center ASCII digits `0–9` inside uniform cells while keeping natural kerning across non-digit runs. Used by `LMLevelSlider`, `LMTransferStatus`, `LMTabOverflowButton`, and `LMMeasurePlaybackClock` / `LMDrawPlaybackClock` in `LumenTransport.inc`. Covered by [typography-test.m](typography-test.m) in `./lumen kit-test`.

## Numeric values

Import `LumenValue.inc` once. `LMValueSlider` accepts keyboard focus, exposes its bounds, value and increment to AT-SPI and routes changes to the same target as a drag. Set a tooltip for the accessible name. The arrow keys step by one unit. Override `lumenAccessibilityStep` for a different interval. Home and End reach the limits. Windows that dispatch navigation before AppKit can call `adjustForKey:` and pass unhandled keys on.

**A value the person just set outranks an older reading.** A slider for the brightness or the volume changes at once, while the change is still on its way. A poll or signal from before it then carries the old value, and shown, it makes the thumb jump back and forth. Give every reading to `displayReading:` instead of `setDoubleValue:`. During a drag, and for `LMTimeValueSettle` (1000 ms) after a change, a reading that differs waits. If nothing newer takes its place by then, it is what the change came to, and the slider shows it. Call `forgetChosenValue` when the change was refused or the slider stands for another device. `LMLevelSlider` and `LMPlaybackTime` do this themselves, by their identity. For a switch or a control of your own, keep one zero-initialized `LMChosenValue` beside it with 0 and 1 as its values: `LMChosenSet` when the person acts, `LMChosenOutranks` before showing a reading, `LMChosenDue` after the wait and `LMChosenForget` on a refusal. The rule is in [Controls](../docs/hig/controls.md#values-that-change-elsewhere).

Keep validation, precision and units with the setting. See [Fonts](../fonts/FontViews.m) for a live specimen paired with an exact point size and [System Settings](../desktop/LumenSettings.m) for a preferences form. The [external client test](transport-test.m) covers bounds, disabled state and action dispatch.

## Playback controls

Import `LumenBar.inc` and `LumenTransport.inc` once. Set the target and action of each `LMTransportButton`. Use `setSymbol:name:` for Play, Pause, Previous and Next, including a localized action name and shortcut. Refresh enabled states alongside menu commands.

Give `LMPlaybackTime` a seek action that reads `doubleValue` in seconds and a separate `setToggleAction:` for Space. Call `displaySeconds:duration:identity:` with a stable token until the next load. A new token cancels a drag even if the file and duration are identical. Pass zero duration to disable seeking. On capture loss call `cancelTrackingTime`. The control accepts clock updates during a drag and sends one action on release. Keep ordinary ticks out of live status messages.

For volume use `LMTransportSlider` with a percentage range and a paired numeric field. Both sliders expose AT-SPI values, bounds, step and increment/decrement actions through the native bridge. The default step is one unit. Playback uses `LMMediaSeekStepMs`. See [Listen](../music/LMViews.m) and the [external-client test](transport-test.m).

For a route with a percentage readout use `LMLevelSlider` from the same transport files. Set a descriptive tool tip, target and action, and optionally call `setMaximumLevel:` when a route supports boost past `100%` (such as `150%` microphone input gain, which marks and snaps gently at `100%` unity). Call `displayLevel:muted:identity:` with a stable route and instance key, or nil for unavailable. On capture loss call `cancelLevel`. The action receives an integer in `0..maximumLevel` on release, exact entry, arrow or accessibility adjustment. Mute remains the caller’s separate command.

For a measured signal send `observePeak:at:` to `LMPeakMeter` with a linear 0–1 peak and a monotonic timestamp in seconds. Call `reset` when stopping or changing inputs. The meter requests no samples or timers. The owner controls permission, capture and lifetime. See [Media Controls](../docs/hig/media-controls.md) and [the external client tests](transport-test.m).

## Find an item by typing

[Type to find](../docs/hig/controls.md#type-to-find) has the behavior. What an app does for it:

| Where | What to do |
| --- | --- |
| `LMChoice`, menus of the theme, `LMFloatingMenu` | Nothing. A choice menu with more than `LMLayoutChoiceSearch` items also gets a search field. The app may refill the control while its menu is open: the search stays |
| `LMRowList` | Override `findTitleForRow:` with the name of the row, without its state or count. Nil, the default, leaves letters alone. A list with its own `keyDown:` calls `findByTyping:` first and returns when it says YES. Rows without a name, such as an option that is unavailable, are passed over. Override `goToFoundRow:` where an arrow key only moves the focus |
| A list or menu of your own | Import `LumenTypeToFind.h`. Keep one `LMTypeToFind`, give each key to `LMTypeToFindKey` with the current index, the count and a function that names an item (nil for what can't be chosen), and move to the index it returns. Call `LMTypeToFindReset` when the list opens |
| A view that must have a plain key before the window's shortcuts | Answer `lumenTakesKey:` with YES for it while it is the first responder |
| A view that passes function keys to another program | Like Terminal, answer `lumenWantsFunctionKeys` with YES to keep F10. A guest that already requests physical keys keeps it too. Other native windows can leave bare F10 to the theme to focus the app menu |

`LMFindFold` drops case and accents, and `LMFindRankOf` tells how well a folded name answers a folded text, for a filter of your own. In tests, `[menu isSearchable]`, `[menu query]` and `setQuery:` of the open `LMChoiceMenu` stand for the field. See [the test](choice-test.m).

## A drawn list with one selection

For a list such as Mail’s folders or message previews, subclass `LMRowList`. Import `LumenSelection.inc` and `LumenRowList.inc` once in the executable. Give the list an `accessibilityLabel`. Override `rectForRow:` and `lumenAccessibilityLabelAtIndex:` with the visible row’s geometry and full spoken name. Exclude section headers from the ordered keys. Include the account and collection in keys when object identifiers are only unique within a source.

After replacing the rows or changing selection, call `publishRows:selected:` with the complete ordered keys and the selected key or nil. In drawing, use `drawSelectionForRow:inRect:` before the content. Implement `selectRow:` for arrows and accessibility selection, including `NSNotFound` for clearing where supported. Implement `activateRow:` to open a particular item on Return. Both hooks must return whether the command was accepted. The owner still handles pointer hit testing, nested controls and navigation back from detail.

**Check focus independently.** Select the first message, focus the second through AT-SPI or Ctrl+Down, then press Return. Only the second message opens. Reorder the same keys and check that focus follows the object. The [row list probe](row-list-test.m) covers reorder, invalid requests and clearing. [Mail’s private Wayland test](../mail/native-test) drives a real assistive client.

## Custom list and grid selection

Use `[selection publish:orderedKeys]` after each model change. Supply the whole filtered result, including scrolled-out rows. Use the same key when an item changes position. When removing a focused item, the model finds a surviving neighbor in the previous order. Use `replaceSelection:` for accessibility requests that leave keyboard focus and the range anchor intact. Use `setIndexes:` when restoring a selection and moving focus to its first row. Copy the model to save a navigation visit. Keep a new model for a different directory or account.

Pass one flipped `LMCollectionLayout` to `LMCollectionRect`, `LMCollectionIndexAtPoint` and `LMCollectionMove`. Include scrolling in its origin and gaps in its stride. Send a resulting index to `selectIndex:extend:toggle:` for plain, range and toggle selection. Use `focusIndex:` to move independently and `contextIndex:` for secondary click. `LMCollectionDrawSelection` takes selection and focus independently. The app scrolls, updates accessibility and resolves commands against the current snapshot. See the [standalone tests](selection-test.m) and [Files integration](../files/FilesCollection.inc).

Use `LMCollectionNavigate(layout, current, key, &next)` in a custom grid’s key handler. It accepts arrows, Home and End and leaves unrelated keys to the responder chain. Pass display indexes, including after rotation. The [Chess board](../chess/LCBoardView.m) maps them to stable square IDs and moves focus independently of the selected piece. [Image collections](LumenImageCollection.inc) apply their modifier and range rules to the same result.

For configurable lists, import `LumenTableColumns.inc` once. Initialize `LMTableColumns` with stable keys, the default order and a saved snapshot. The first key stays pinned. Pass the viewport and a dictionary of preferred widths to `layoutWidth:preferred:minimumPinned:`. Use the same `originForKey:` and `columnWidth:` to draw and hit-test. Clip the remaining fields after `pinnedWidth`. Apply `toggle:`, `move:by:` or `setWidth:forKey:`, lay out again, reveal the changed key and persist `snapshot` on commit. See [Files](../files/FilesList.inc) and [column tests](table-columns-test.m).

## Image collections and transfers

Import `LumenSelection.inc` and `LumenImageCollection.inc` once. Subclass `LMImageCollection` as a scroll view's document. Override the image drawing, label and activation hooks. Bind a published `LMSelection` with `useSelection:` and call `layoutInViewport:filmstrip:minWidth:captionHeight:` with the clip size on redraw or reflow. The grid uses 3∶2 wells with room for captions. The horizontal filmstrip omits captions. Override `selectionChanged` to update the preview and command state, then call super to reveal focus and notify AT-SPI. See [Camera](../camera/LCViews.m).

Use `[button setPrimary:YES]` for the committing `LMBarButton`. Import `LumenProgress.inc` once for both the progress bar and `LMTransferStatus`. On the main thread send `setOperation:completed:total:` to the status view for verified counts and `setMessage:error:` for outcomes. Large batches announce quarter milestones while retaining exact counts as accessible help. Keep item reasons, the retry set and cancellation state in the owner.

## Ink on a canvas

Use the [pen and touch callbacks](../wayland/README.md#pens-and-touch-canvases) in an opt-in canvas. Preserve raw points and normalized pressure in document space. Use pressure 1 for a fixed-width pen. Keep a gesture private until lift, then publish a single edit. On cancellation discard the preview.

```objc
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenInk.h>
LMInkSample stroke[] = {{{12, 18}, .3}, {{24, 19}, .9}, {{36, 26}, .4}};
[LMColorInk() setFill];
[LMInkOutline(stroke, 3, 3.0) fill];
```

For stabilization, pass `LMInkRaw`, `LMInkBalanced` or `LMInkSteady` to `LMInkStyledOutline(samples, count, width, tilts, grain, fountain, smoothing)`. The optional tilt array has one pair of degrees per sample. Pass a second path for pencil grain or set `fountain` for a tapered elliptical nib. `LMInkWeightedOutline` takes one more array, a weight from 0 to 1 for each sample that thins the line there: [the test area for a pen](../docs/hig/pen.md#try-the-pen-where-it-is-set) uses it to let ink fade from where it began. The original `LMInkOutline` uses Balanced. Keep the choice with each stroke and reuse it in export.

Fill once so a translucent marker has even opacity. For PDF or SVG export using Cairo, import [LumenInkCairo.h](LumenInkCairo.h), call `LMInkAppendPath(cr, path)` and fill. See [Notes](../notes/LNCanvas.m) for anchored zoom and pen selection and [the test](ink-test.m) for dots, pressure and reversals.

### Show the tip on hover

A canvas that draws its own tip returns `YES` from `- (BOOL)lumenDrawsPenCursor`. This lets the Wayland backend hide the tablet cursor while that view owns the pen. Leave the mouse cursor alone. On enter, hover, lift or a tool change, invalidate both the previous and current `LMInkCursorBounds(kind, point, width, tilt)`. Clear the old bounds on departure or cancellation. At contact let the ink take over. Keep the eraser ring visible while erasing.

Draw the preview last in flipped view coordinates, after restoring the document transform. Use the nominal brush diameter multiplied by the current zoom and the sample tilt in degrees. For the eraser use the diameter of its hit area. Pass the unmodified ink color, including for the highlighter. The renderer applies its translucency. Use `LMColorInk()` for non-writing tools.

```objc
LMDrawInkCursor(LMInkCursorFountain, tip, nibWidth * zoom, tilt, inkColor);
```

Choose `LMInkCursorPen` for both fine and broad round tips. At `LMSizeInkCursorRing` the solid dot becomes an outline. `LMInkCursorPencil` widens with tilt. The crosshair, selection arrow, open hand and text cursor keep their size as the page zooms. Keep all these previews out of stored marks, undo and export.

## Initial keyboard focus

Follow [Initial keyboard focus](../docs/hig/controls.md#initial-keyboard-focus). Choose the target in the app, after layout has determined the visible pane. Set the initial responder in Interface Builder or with `[window setInitialFirstResponder:recordingListView]` before ordering a new window front. For a new page in an existing window, use `[window makeFirstResponder:searchField]` on entry. A text field uses a shared editor, so check `[searchField currentEditor]` when testing focus.

Keep this choice out of redraws, routine data updates and window activation callbacks. Preserve explicit destinations, such as an open document or a field named by a link. Test the first keystroke before and after asynchronous data arrives.

## Touch and the on-screen keyboard

Follow [touch selection](../docs/hig/README.md#text-selection) and [keyboard adaptation](../docs/hig/README.md#touchscreen-on-screen-keyboard-and-auto-rotation). Ordinary selectable AppKit fields and text views get the theme’s caret, handles, magnifier and editing actions automatically. Leave the app’s shortcuts and edit validation in place.

* Give an `LMInputField` its purpose before focus, for example `[phone setInputPurpose:LMInputPhone hints:LMInputNoHints]`. Use `LMProseView` for a document or message body. An existing text subclass can return `lumenTextInputPurpose` and `lumenTextInputHints` directly. Multiline alone does not request sentence capitals. Use a secure field for passwords and mark other secrets with `LMInputSensitive`. The backend reports the field metadata and caret rectangle to Wayland. Ordinary text editors confirm only the latest insertion from the input method. Existing text and hardware typing stay in the app. Password, PIN, sensitive and terminal fields never send surrounding text.
* For custom text drawing, implement the source methods in [LumenTouchText.h](LumenTouchText.h). Keep selection, hit testing, scrolling and commands in the view. Exclude links and controls with `lumenTouchTextAt:`. Return a short fragment for the lens, with a UTF-16 caret offset even if the view indexes cells. Return nil for private content. See [Terminal](../terminal/LTTerminalView.m) and [Preview](../preview/LPSelection.inc).
* Scroll views participate automatically. A custom scroll surface advertises `lumenTouchScrollAxes` in [LumenScroll.h](LumenScroll.h). Menus with tap-to-choose rows can use `lumenDefersTouchClick` so a scroll or a tap to stop momentum never activates a row.

Run `bash theme/tests/text.sh` for field editing and `./lumen touch-test` for the Wayland path. With Terminal and Preview built and a current desktop image, `bash terminal/tests/touch-selection-test` checks both custom readers through the clipboard.

## Back and Forward

Use [LumenNavigation.h](LumenNavigation.h) for [navigation commands](../docs/hig/controls.md#back-and-forward). The theme asks the nearest participating view under the pointer or along the keyboard focus path, then its window and controller. Implement both methods together. Keep the query cheap and free of side effects. A nil title ends lookup. Recheck availability in the action and share the same code with buttons and menus.

```objc
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (editing) return nil;
    return direction == LMNavigateBack ? [self previousTitle] : [self nextTitle];
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction == LMNavigateBack) [self goBack:self];
    else [self goForward:self];
}
```

Points are in window coordinates. Keyboard commands supply (-1, -1). A custom canvas can veto swipes with `lumenAllowsNavigationSwipeAt:`. A popover on a larger layer reports its visible rectangle with `lumenNavigationBounds`. For a view reused across tabs return a stable `lumenNavigationIdentity` so a pending gesture cannot move to a different tab.

Wayland recognizes the touchpad or touchscreen gesture. Let the shared navigation cue track finger travel, reversal and the commit threshold. Under Reduce Motion the cue stays put and changes its fill. The theme checks the destination at the start and again on release. Read-only labels can pass swipes through to their containing view. Editable text keeps control by default. An editor can return YES from `lumenAllowsNavigationOutsideEditor` when pointer navigation elsewhere preserves its document, draft, selection and keyboard focus. Assistant uses this for its composer and forwards navigation over the conversation to the same LMTabSidebar that handles **All chats**.

Keep [visit snapshots](../docs/hig/workflows.md#returning-to-a-place) in the app. `LMNavigationPush` and `LMNavigationPop` operate on an app-owned mutable array, retaining up to 64 visits and coalescing adjacent duplicates. Clear Forward on a new visit. LMReader already handles returning to its compact collection and reopening the last valid detail.

## Content zoom

Import [LumenScroll.h](LumenScroll.h) and implement the two opt-in methods on the view that displays the content. The native theme handles Ctrl+wheel and the Wayland backend delivers pinch. Neither needs a global shortcut or an event monitor in the app. Return zero when the content is unavailable. For a view that also draws its own controls implement `lumenCanZoomAtPoint:` to accept only the content region. The point is local to the receiving view.

```objc
- (CGFloat)lumenZoomScale { return article ? readingScale : 0; }
- (void)lumenSetZoom:(CGFloat)value at:(NSPoint)point phase:(NSInteger)phase {
    if (phase == LMZoomBegin || phase == LMZoomStep)
        anchor = LMTextAnchorAtPoint(self, point);
    if (phase == LMZoomBegin) return;
    if (phase != LMZoomEnd) {
        readingScale = LMZoomTextScale(value);
        [self reflowArticleAtScale:readingScale];
        LMTextRestore(self, &anchor);
    }
    if (phase == LMZoomEnd || phase == LMZoomStep) [self rememberReadingSize];
}
```

The requested scale is absolute. A pinch sends Begin, zero or more Change updates and either End or Cancel. Cancel supplies the initial scale. Save the original scroll position, Fit mode and content identity at Begin when needed. A canvas can implement `lumenPanZoomBy:` to apply cumulative movement relative to the start after each update, in logical units with positive y down. A wheel step arrives alone as `LMZoomStep`. Retain fractional scales through layout and round only for display with `LMZoomLabel`. Route keyboard and menu actions through the same view command. `LMZoomKey` distinguishes in, out, reset, Fit and unrelated keys. Respect the command's context before consuming it.

## Canvas zoom

Use [LumenScroll.h](LumenScroll.h) with [Zoom without losing the point](../docs/hig/README.md#zoom-without-losing-the-point). The theme uses `LMZoomSteps(event)` and `LMZoomBySteps(scale, steps)`. A detent or 100 surface units makes one step. Preserve fractions. Ignore momentum when zooming.

For a canvas, call `LMCanvasFit(usable, content, widthOnly)` after laying out the clip view. Zero means Fit is unavailable. Keep the displayed scale as the initial floor if it is below 25%. On manual zoom capture the clip origin, pointer relative to that origin and the old page origin. Relayout once, then scroll to `LMZoomOrigin(origin, pointer, oldPage, newPage, newScale/oldScale)`. AppKit clamps at the edges. The two page origins account for centering, gutters and preceding pages. Use the viewport center for keyboard commands.

For alignment, project each selected rectangle onto one axis with `LMCanvasProject`. Apply the offsets from `LMCanvasArrange` by original index. Cache unselected target rectangles at press time. On each drag, pass the starting selection bounds, total displacement and `LMDragThreshold / zoom` to `LMCanvasSnapDelta`. Draw only finite guide coordinates. Recompute attached endpoints from the resulting geometry. See [Notes arrangement](../notes/LNArrange.h) and the [pen guidelines](../docs/hig/pen.md).

## Loading and progress

Import `LumenProgress.inc` once. Choose between `LMLoadingIndicator` and `LMProgress` using the [HIG duration and measurability rules](../docs/hig/controls.md#loading-and-progress-indicators). Both hold still while the keyboard is in another app and move again when it returns. A value you set still shows:

* **Short unquantified waits (`300 ms – 5 s`, no unit count) — `LMLoadingIndicator`.** Use a `20 × 20` (`LMSizeLoading`) uncontained frame inline beside a status label, or call `[loader setContained:YES]` with a `36 × 36` (`LMSizeLoadingContainer`) frame for a tonal circular plate over empty stages, lightboxes or sign-in cards. Set `[loader setLabel:operation]` for AT-SPI, call `[loader setWorkingDelayed:YES]` to stay invisible for `< 300 ms` operations, and call `[loader setWorkingDelayed:NO]` (or `[loader setActive:NO]`) when done.
* **Measurable (`total > 0`) or sustained (`> 5 s`) jobs — `LMProgress`.** Default style is `LMProgressStyleLinear` (`LMSizeProgressHeight` frame, `LMSizeProgressTrack` thickness); pass `[bar setStyle:LMProgressStyleCircular]` with an `LMSizeProgressCircular` (`28 × 28`, or compact `20 × 20`) square frame for toolbar pills and compact slots. Use `setThickness:` and `setWavy:` (`YES` expressive wave, `NO` flat track) as needed. On the main thread, send `[bar setCompleted:done total:count label:operation]` (zero total sweeps continuously across the track or ring until a denominator arrives). Call `[bar setWorking:running]` when work starts or pauses, `[bar setWorkingDelayed:YES]` to reveal after `LMTimeActivityDelay` (300 ms) and `[bar setActive:NO]` on completion. Show exact counts and [outcomes](../docs/hig/controls.md#loading-and-progress-indicators) in the owning row. Both controls manage their own frame requests and stationary Reduced Motion rendering. See [File Activity](../files/FilesActivity.inc), [Store](../store/StoreViews.m), [ProjectCenter](../projectcenter/src/Workspace.m) and [progress tests](progress-test.m).

## Motion and interaction

Open **Controls → Motion** to replay the actual sampled response. Use **Slow motion** to examine one curve without affecting the desktop. Choose **System Settings → Appearance → Reduce motion** to set `LumenReducedMotion` in the GNUstep global domain. Read `LMReducedMotion()` at transition start. Set `LUMEN_REDUCED_MOTION=YES` before launching a test app to force reduced motion for that process. The motion preview remains scrubbable. Reduced motion settles immediately.

* Let the theme draw standard buttons, checkboxes, radio controls and switches. For a custom key, store a zero-initialized `LMControlMotion` in the view. During drawing call `LMControlUpdate(&motion, self, enabled, hovered, pressed, on)`. Blend the wash by `motion.wash.value` and scale just the symbol by `1 - LMSpringCompression * motion.press.value`. The helper schedules another paint while moving. See [Calculator](../calculator/LMCalcViews.m).
* Call `LMControlActivate(&motion, key)` for an accepted keyboard command or accessibility action without a pointer press. It gives the original face release feedback and never dispatches the command. For a result, keep a zero-initialized `LMValueMotion`, call `LMValueChanged(&arrival, self)` once at commit, then add `LMValueOffset(&arrival, self)` to its painted y in a flipped view. Clear the struct on direct edits.
* For a painted segmented control, keep one zero-initialized `LMSegmentMark`. Draw `LMSegmentMarkRect(&mark, self, track, target)` behind stationary glyphs. Supply both rectangles in view coordinates. The edges travel independently within the track and reverse with their current velocities.
* For pane markers, start `LMMotionStart(&marker, destination, LMMotionReorder, LMReducedMotion())` when selection changes. Advance with `LMMotionTick(&marker)` and paint `marker.value` even on the final tick. Request another frame only while running. Never delay focus, selection or commands.
* Import `LumenBar.inc` once. Keep the same button for a command. Pass a meaningful command name, compact visible label and current state to `configure:label:selected:palette:`. A tooltip supplies the spoken name when the label is abbreviated. Use `showMenu:` for a fresh AppKit menu on activation. Give the active item and Close independent targets. Place a noninteractive `LMBarMark` over the group, then call `selectRect:color:animated:` with the selected frame in group coordinates. Snap during resize and animate on selection changes.
* Present a single `LMReview` in its owner only at a genuine point of no return. Pass the reserved header height, then set `setTextScale:touch:rightToLeft:`. Gate commands with `[LMReview activeIn:window]`, and start `windowShouldClose:` with `if ([LMReview cancelActiveIn:window]) return NO;`. For a safe third choice such as Keep Both, use `offerSafeDefault:` and check `choseSave`. Return chooses that action and Escape cancels. The safe choice takes the accent fill at the trailing edge and the verb moves to the leading edge, in red ink when it loses something (**End Session** beside **Keep Running**) and in ink after `setConstructive:YES` (**Skip** beside **Keep Both**). For one more answer that loses nothing, such as **Review Each** or **Back**, call `offerAlternative:` and test `choseAlternative` before the others. It is a plain button at the leading edge and takes a row of its own when four do not fit. `offerOption:` adds an unchecked checkbox under the explanation for an answer that can cover more, read with `optionChecked` in the action. When the person must read something in full before answering, such as exactly what would be sent, give it to `setDocument:`: plain text on a plate under the explanation, shown whole, selectable and never editable, with Tab reaching it and Select All and Copy working there. Read `document` in the action so what is done is what was shown, and name the safe answer in the decision's own words with `setDismissTitle:` (**Don't Send** beside **Send**). In a split window where the decision targets one pane, call `setHighlightView:` so sibling panes dim while the destination pane stays illuminated with an accent outline. Use `offerSave:` when explicitly retiring the last view of an unsaved document tab (`Ctrl+W` / tab Close), testing `choseSave` first and then `confirmed` for explicit discard. Never prompt with `offerSave:` when closing an app's window, quitting or logging out; flush workspace and draft checkpoints silently instead, and call `[LMReview presentCheckpointFailureIn:header:explanation:target:action:]` only if flushing local recovery storage fails. See [Editor close decisions](../editor/LEFiles.m) and [Gallery](../gallery/Workflows.inc).
* Use `[review offerDetails:text]` for optional technical information in a review or read-only preview. It takes the alternative button slot. The text appears only when the person chooses **Show Details** and can be selected and copied. Use `setDocument:` instead when seeing the exact text is essential to consent.
* Use `LMIconUpdates` for software updates, `LMIconChip` for firmware and `LMIconRefresh` for rereading a view.

## Linked views and local versions

Import each component's matching `.inc` once in the application. Comparison also uses the shared bar and scrolling implementations. See [Editor workspace](../editor/LEWorkspace.m), [document model](../editor/LESession.m) and [version commands](../editor/LEVersions.m).

* Create one document model and undo target for every editable identity. Subclass `LMDocumentViewState` for view-specific choices. Call `applyEdit:replacementLength:` once per view on every mutation, including undo. Use UTF-16 offsets and set the initiating caret after transforming inactive selections. Capture a viewport character and pixel offset before edits. Call `placeInWindow:index:selected:geometry:` before serializing `viewState`. On restore call `restoreViewState:length:` and regroup by window and tab index.
* Probe `LMCanOpenBeside(source, minimum)` on the main thread. Order the new `LMDocumentWindow` front, then call `LMPlaceBeside(source, target, rtl)`. On refusal retire the provisional window and present the same view in a tab. No client placement coordinates are required.
* Initialize `LMVersions` at a private absolute path per account. Use a stable object key. For local files resolve `keyForPath:fingerprint:error:` against the prior disk fingerprint. Call `preserve:forKey:reason:automatic:error:` with a property list before a changed write. Stop on failure. Recheck the disk revision during atomic publication. Bind the same key to the new fingerprint and retain it for retry if binding fails. The binding and the file are separate commits.
* Feed `versionsFor:error:` to `configureTitle:current:versions:target:`. An empty array means no versions. A nil result means storage failed. Implement `comparisonText:` and `comparisonCommand:version:`. Keep the non-owning target alive, call `focusSelection` after attaching the view and route keys through `handleKey:` after any active review. Hide the source controls during comparison. Validate the preview revision before restore and use `clear:matching:error:` with the exact reviewed entries after permanent loss confirmation.

## Change layout as one action

Use `LMDisclosure` for a bar with multiple heights, such as Find and Replace. Pass a layout delegate, call `setHeight:animated:` with the measured destination and use the disclosure's `height` in the callback to move the clipping edge and adjacent content together. Its pixel-space analytical spring preserves instantaneous velocity across mid-flight reversals and multi-step height changes, and exposes `velocity` and `isRunning`. Keep the controls at their natural size. Call `invalidate` before releasing the delegate.

Use [LMTransition](LumenTransition.h) for two stable layouts. Store the group on the owning view. Import `<LumenStep/LumenTransition.inc>` in one implementation file. A mode change uses `[LMTransition new]` (220 ms). An ordinary sidebar or inspector uses `initWithMotion:LMMotionReorder` (180 ms). The app chooses the participating views, endpoints, physical edge and named preset. LumenKit owns timing, clipping, reversal, rounding and reduced motion.

```objc
// In layout, after measuring both arrangements with LMColumns.
// inspector is an LMRevealView with its children laid out at full size.
[change stop];
[change release];
change = [[LMTransition alloc] initWithMotion:LMMotionReorder];
[change move:editor from:closed.detail to:open.detail];
[change reveal:inspector frame:open.inspector edge:NSMaxXEdge];
[change setExpanded:showInspector animated:NO];

// In the command handler, after updating selection, focus and commands.
[change setExpanded:showInspector animated:YES];
```

* Keep the group alive between commands. Rebuild it on geometry changes and stop and release it on teardown. It retains its views. Omit anchors such as the result, active document heading or History. Keep one owner for each frame.
* Place a decorative `LMSelectionMark` behind transparent mode buttons and move it with the same group. The horizontal edges spring independently, carrying their velocities across reversals. Give each button a selected state. For a keypad, `LMGridCell(rect, columns, rows, index, gap)` returns a row-major cell with aligned edges. See [Calculator](../calculator/LMCalcViews.m).
* `LMRevealView` is flipped. Position children in its open local coordinates. Pass the open frame in the parent’s coordinates. Resolve leading and trailing edges for writing direction. On collapse the panel stops accepting clicks immediately. Move focus out and retire keyboard and accessibility actions in the command handler.
* For two banks in one slot, use `[change exchange:numbers with:functions frame:slot]`. Each is an `LMRevealView` with children laid out at full size. Expanding brings in the second bank from the left. The two clips meet along one seam.
* A resizable work area can implement `LMTransitionLayout` and register with `setLayoutDelegate:`. In `transition:layoutAtProgress:`, pass the eased fraction to `LMUtilitySplit(content, expandedMinimum, prefersPane, progress)`. Lay out views without reloading the model. The delegate is non-owning. Detach it on teardown. During live resize stop playback and use the requested endpoint.
* Reversing retraces the painted path of the controls. Repeating a destination keeps its deadline. Use `seek:` only for direct manipulation or a preview. It stops playback and takes normalized time from 0 to 1 before easing. Try **Controls → Motion → Mode** and drag the slider to inspect the two panes.

## Build a preference pane

Import `LumenPreferences.inc` once. It includes `LumenField.inc` and `LumenChoice.h`. Install an `LMPreferences` document view in an `LMScrollView`. Keep the control for each stable setting ID and reconcile it with the latest model value, leaving an active text editor alone. For a switch, the visible label activates the same control. For a choice, `LMPreferenceChoice` exposes the label and selected value together.

```objc
[page beginUpdates];
[page addRow:@"Play a chime" controls:[NSArray arrayWithObject:chime]];
LMPreferenceRow *row = [page addRow:@"Mail" controls:[NSArray arrayWithObject:delivery]];
row->minimum = LMLayoutNavigationMin;
row->gap = LMSpace4;
[page endUpdates];

NSSize viewport = [scroll contentSize];
[page fitWidth:viewport.width minimumHeight:viewport.height scale:textScale rtl:rightToLeft];
[page scrollRectToVisible:[page rowForView:delivery]];
```

What a row has to say about itself now goes [under that row](../docs/hig/controls.md#what-a-row-says), not in a strip under the page. Give the note at every update, with an empty string when the row has nothing to say, under a key that stays the same while the row is the same setting:

```objc
[page beginUpdates];
[page addRow:@"Drive" controls:[NSArray arrayWithObject:drive]];
[page setNote:failed ? reason : waiting ? @"Google asks once more in your browser." : @"Turn on to see your Google Drive in Files."
    error:failed under:drive key:@"drive"];
[page endUpdates];
```

The form draws an error in the danger color with its mark and everything else muted, announces words that take the place of others once, and keeps the most room the row has needed, so the label and the control never move. Call `-forgetNotes` when the person leaves the page. After the layout, `-rowWithNewNote` is the row whose words just changed: bring it wholly into view if it is already partly in view.

Recompute frames after a resize or text scale change. Reveal the row only when moving focus. The form removes retired controls at `endUpdates`. It lays out rows in reading order, stacks wide labels and wraps groups of buttons. Use `row->stacked = YES` to keep the label above linked controls. Supply a slider followed by its numeric entry for exact adjustments. For an all-text form use `LMForm` below. See [System Settings](../desktop/LumenSettings.m) for compact navigation, service updates and reserved feedback.

## Declare a form

Use `addSecureField:label:help:remedy:` for a required password or token. It starts empty, uses an `NSSecureTextFieldCell` and follows the same focus order and validation as other fields. Read the untrimmed value through `stringForKey:` on submit. An `LMFormSheet` empties and overwrites its secure fields after its action, or at once when it is canceled. Clear an `LMForm`'s yourself. Keep a password out of help, validation messages, logs and recovery state. See [Listen’s server connection](../music/LMServices.inc).

For a short code that another device shows, use `addCodeField:label:digits:help:remedy:` on an `LMFormSheet`. It stays visible, keeps only the digits it asks for, tells the On-Screen Keyboard that it is a PIN and is wiped like a secure field. `setCode:` shows a code to compare or to type elsewhere, and `withdraw` takes a sheet away without an answer when what it asked about is over. See [the pairing sheet](../desktop/NativePairing.inc) and [A code from another device](../docs/hig/workflows.md#a-code-from-another-device).

On an `LMFormSheet`, `offerReveal:` adds the one checkbox that shows them. When only the work can say whether the answers were right, keep the sheet open for it: return `NO` from `formSheetMayClose:`, call `setWorking:` with a sentence, stop in `formSheetStopWork:`, and end with `finishWork`, `answerProblem:forKey:` or `setWorking:nil` and `cancel:`. Set the validator before the sheet is seen, so the line for that sentence has its room. Import `LumenProgress.inc` for the activity indicator beside it. See [the password sheet](../desktop/NativePassword.inc).

A controller adopts `LMFormDelegate`. Give the delegate a lifetime at least as long as the form. The form stores a non-owning reference. This example assumes `window` is the app's content window.

```objc
#import <LumenStep/LumenForm.inc>

- (void)buildForm {
    LMForm *form = [[[LMForm alloc] initWithFrame:[[window contentView] bounds]
        title:@"Greeting" action:@"Greet" resultExample:@"Hello, Alexandra!"
        delegate:self] autorelease];
    NSTextField *name = [form addField:@"name" label:@"Name" required:YES value:@"Sam"
        help:@"Use a first name." remedy:@"Enter a name of up to 12 characters."];
    [window setContentView:form];
    [window setInitialFirstResponder:name];
}
- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key {
    return [value length] <= 12;
}
- (void)submitForm:(LMForm *)form {
    [form showResult:[NSString stringWithFormat:@"Hello, %@!", [form stringForKey:@"name"]]];
}
```

Use stable keys independent of translated labels. Empty required fields fail automatically. Blank optional fields skip the delegate. A changed field validates on exit. Submission checks every field, including the live editor, and reveals the first error. The hint reserves enough space for either help or remedy. When what is wrong depends on the value, as with a password that is too short and one that was refused, answer `form:remedyForKey:value:` with the sentence for that value. Nil shows the field's own remedy. Provide a representative longest localized result for the result area. Keep longer operations and their retry state in the app. See [New Project](../projectcenter/src/Welcome.m) for a leading choice and secondary actions. Route menu commands through the same `submit:` entry point.

System Settings opens at 872 units and folds to one pane when the columns no longer fit. The [wide-window rule](../docs/hig/README.md#wide-windows) caps the centered content at 720 after margins. `LMFormWidth` and `LMReadingWidth` use the generated tokens. Supply an effective font and a stable localized sample for the 72-character prose measure.

## Edit an expression

Import `<LumenStep/LumenExpression.inc>` once. Use a plain scroll view without scrollers. The text view follows its width and grows horizontally to keep a long expression on one line. Size the row for the chosen font.

```objc
NSScrollView *pane = [[[NSScrollView alloc] initWithFrame:row] autorelease];
[pane setDrawsBackground:NO];
LMExpressionView *input = [[[LMExpressionView alloc] initWithFrame:[[pane contentView] bounds]] autorelease];
[pane setDocumentView:input];
[input setCommandTarget:self];
[input setAlignment:NSRightTextAlignment];
[input setExpressionFont:font color:LMRawColor(LMPaletteCurrent().ink)];
[input setExpression:@"(24+3)" selection:NSMakeRange(6,0)];
[host addSubview:pane];
```

Implement `LMExpressionCommands` on the controller. In `expressionView:replaceRange:withString:`, validate the proposed replacement and return NO to reject it. On acceptance, update the model and its undo history, call `setExpression:selection:` synchronously and return YES. Use the same path for keypad and clipboard edits. Publish single-line text and UTF-16 ranges. Read `selectedRange` before replacing the current selection. Reapplying unchanged text and selection preserves the active edge.

The view highlights the matching parentheses at the caret. Call `setErrorRange:` to underline a diagnostic and pass `NSMakeRange(NSNotFound,0)` to clear it. Refresh the font and color on appearance changes. The controller handles Return, =, Escape, Tab, Backtab, F6, Up and Down through `keyDown:` and owns shortcut routing. The theme presents the view’s Edit menu. Clear the non-owning command target before releasing the controller.

### Copy and contextual commands

Call `LMCopyPlainText(text, input, NSZeroRect)` for an editor selection. Pass a control and an anchor rectangle in its coordinates for a result or row. Preserve the range on Copy. On Cut delete only when publishing succeeds. For a custom collection implement `-lumenContextMenuForEvent:` returning an NSMenu or nil and `-lumenContextMenuAnchor` returning an NSRect in local coordinates. The theme presents the menu inside its owner on Wayland. Supply `menuForEvent:` as the AppKit fallback. [Calculator History](../calculator/LMCalcHistory.inc) binds actions to the original entry.

## Build a setup flow

Import `LumenSetup.inc` once. Put one `LMSetupFlow` in an `LMUtilityWindow` sized with `LMSetupWindowSize`, which is `LMLayoutSetupWidth` × `LMLayoutSetupHeight` and larger for large text, and follow [Setup flows](../docs/hig/workflows.md#setup-flows) for what belongs on a page. The flow owns the symbol, the title and explanation, the body's frame, the action buttons, Return and Escape, focus on arrival and the movement between pages. The app owns the pages' order and every answer.

```objc
LMOptionPicker *picker = [[[LMOptionPicker alloc] initWithFrame:NSZeroRect name:@"Drive"
                                                     searchable:NO compact:NO] autorelease];
[picker setOptions:drives selected:chosenDrive];   // LMOption: key, title, detail, icon, disabled

LMSetupPage *page = [LMSetupPage pageWithIdentifier:@"drive" title:@"Where should LumenStep go?"
                                            message:@"Nothing is erased until you confirm on the next step."];
page->body = picker;
page->icon = LMIconComputer;
page->shape = 3;
page->primary = @"Continue";
page->secondary = @"Back";
[flow present:page forward:YES animated:YES];
```

`setupFlow:perform:` reports `LMSetupActionPrimary`, `LMSetupActionSecondary` or `LMSetupActionLeading`. Validate there and present the next page, or leave the page and show the reason next to the decision. `primary` is always the way forward and `leading` the way back. On an `LMSetupToneConsequence` page the flow paints `primary` as the page's one red button and holds it disabled for `LMTimeConfirmArm`, and `leading` is the safe default that takes focus, Return and Escape. `LMSetupToneCommit` guards a lasting change that loses nothing in the same way and keeps `primary` accent. Use `LMSetupToneStopped` with one next step when the flow cannot continue, and `LMSetupToneDone` for the outcome.

* A body reports the height it needs for a width. `LMOptionList -heightForWidth:` measures without changing anything, and `LMOptionPicker -restingHeightForWidth:` lets a line about the choice sit directly under a short list. Long titles wrap. A list row with an `image` uses it in the icon tile and preserves its aspect ratio. Give the row a clear title even when the image is familiar. Below `LMLayoutDetailMin` a list drops its icon tiles.
* The flow and its ready-made bodies follow the large text setting, `LMSetupTextScale()`, from 1 to 2. In a body of the app's own, take fonts from `LMSetupFont`, line heights from `LMSetupLine` and the height of a button or field from `LMSetupControl`, and measure words instead of assuming one line. An `LMSetupPane` with fixed content answers `heightForWidth:`. A body that can do with less answers `lumenSetupLeastHeightForWidth:`. Where the page has less room than that, all of it scrolls above the actions and follows the keyboard. Call `fitPage` after changing words that can need more lines.
* A searchable picker keeps the typed text out of the selection until Return or a click chooses the highlighted match. The flow asks the body `lumenSetupConsumeReturn` first, so the same key never both chooses and continues.
* For a set too large to list, such as every town, give the picker a source with `setSource:options:hint:`. The source answers each search with the options to show, best first, decides what to suggest before anything is typed and caps how many matches are listed. The choice is kept when the list no longer shows it. A compact row shows its note beside the title, and under it when both would not fit.
* Start with the ready-made bodies. `LMSetupChooser` is a list with a line under it for what the choice means or what is missing. `LMSetupNote` is a statement with one quiet action and a status line, and `setHeading:text:` changes what it says once the action has done something. `LMSetupGallery` is a grid of pictures (`LMOptionGrid`, an `LMOption` with an `image` per tile) with one quiet action for a picture of the person's own, such as **Choose a File…**, and room for a second with `setSecondAction:target:selector:`, such as **Take a Photo…**. The two share a row and stack when it cannot hold both. Give every tile a title: it is the tile's spoken name. `LMSetupPhoto` ([LumenCamera.h](LumenCamera.h)) is the camera's picture, or the photo, with a line under it. `LMSetupDocument` shows a text in full above the choice about it, for asking before something is sent. `LMSetupWaiting` is a short wait with its reason. Each keeps room for its status line, so showing it moves nothing. Subclass `LMSetupPane` for a body of your own: add labels with `label:font:role:` so they follow the appearance, and lay out in `arrange`. In one column the page's symbol stays while the body has three option rows of height. A body that needs more, as `LMSetupDocument` does for its text, answers `lumenSetupNeededHeightForWidth:` and the symbol gives way to it.
* Do privileged or long work in a helper program and run it with `LMHelper` ([LumenHelper.h](LumenHelper.h), import `LumenHelper.inc` once). The helper reports JSON objects, one per line. Secrets go to its standard input, never its arguments. Name the helper through `commandFromEnvironment:standard:action:` so a test can put a stand-in in its place.
* Call `setBusy:YES` around a short check. Actions keep their place and ignore input until `setBusy:NO`.
* For a shared element, call `carry:from:to:` with a view that adopts `LMSetupCarried` before `present:…`. Use `bodyFrameForPage:` to find where it will land. The view is removed when the page settles.
* `LUMEN_REDUCED_MOTION` and the system setting both make `present:…` show the final page at once. Never wait on `setupFlowDidSettle:` for correctness.

[Install LumenStep](../installer/app/main.m) is the reference: it rebuilds each page from its model, so going back never loses an answer. Its [UI test](../installer/app/ui-test.py) drives the flow with the keyboard alone in regular, compact, dark and reduced-motion variants. [Restore LumenStep](../restore/app/main.m) is a second, smaller flow built from the ready-made bodies alone. [Welcome](../welcome/app/main.m) is a flow of [optional steps](../docs/hig/workflows.md#setup-flows): a step is left out when its service is missing, and a failed act puts the choice back. Keep every word in a string catalog and check it with [copy-lint.py](copy-lint.py), which fails on technical words and on a key that is missing or unused. Run `./lumen kit-test` for option wrapping, measuring, the picker, the picture grid and its two actions, page actions and the compact layout, and for the camera: the square, mirrored picture, a photo and its file, a camera that gives no picture, and every way the camera closes.

## Share a step between flows

Some questions are asked by more than one flow: the installer on the USB drive, [Welcome](../docs/welcome.md) at a first sign-in, and the first start of a computer set up for someone else. A question that takes several pages, a helper and a timer is a **step**, written once here. The step owns its pages, their state and the helpers it runs. The app owns the flow: what comes before and after, the words, who the helper acts as, and what is done with the answer.

| Step | Pages, by identifier | Ends forward when |
| --- | --- | --- |
| [LMConnectStep](LumenConnect.h) | `internet` (the networks), `internet.password`, `internet.none` (no Wi-Fi here, or nothing in reach) | The computer is online, or the person chose to go on without. `isOnline` says which. |
| [LMTimeZoneStep](LumenTimeZone.h) | `place.guess` (an estimate to confirm), `place` (a country's zones and every town) | `zone` holds the answer, such as `America/Chicago`. |

```objc
#import <LumenStep/LumenHelper.inc>
#import <LumenStep/LumenConnect.inc>    // LumenTimeZone.inc also needs LumenPlaces.inc

// The controller adopts LMSetupFlowDelegate and LMConnectOwner.
connect = [[LMConnectStep alloc] initWithFlow:flow owner:self words:MYConnectWords()];
[connect check];                      // Look at the connection early. -connectStepDidCheck: follows.

- (NSArray *)connectStep:(LMConnectStep *)step commandFor:(NSString *)action {
    NSArray *command = [LMHelper commandFromEnvironment:"MYAPP_NETWORK"
        standard:[NSArray arrayWithObject:@"/usr/lib/lumenstep/setup-network"] action:action];
    // Who the network is saved for is the app's to say. See the helper below.
    return [action isEqual:@"join"] ? [command arrayByAddingObjectsFromArray:
        [NSArray arrayWithObjects:@"--as", @"person", nil]] : command;
}
- (void)setupStep:(id)step present:(LMSetupPage *)page forward:(BOOL)forward {
    [flow setBusy:NO];
    [flow present:page forward:forward animated:[flow page] != nil];
}
- (void)setupStep:(id)step finished:(LMSetupStepOutcome)outcome {
    if (outcome == LMSetupStepBack) [self showPageBefore];
    else [self showPageAfter];         // [connect isOnline] says whether a network was joined.
}
- (void)setupFlow:(LMSetupFlow *)view perform:(LMSetupAction)action {
    if ([connect owns:[view page]]) { [connect perform:action]; return; }
    // The app's own pages.
}
```

Arrive with `[connect enter:forward]`, from the page before or coming back from the page after. Call `stop` on every step before the app quits. `LMTimeZoneStep` is used the same way: `setPlaces:locale:words:` before it is entered and again when the language changes, `setCountry:` for where to start without an estimate, `lookUp:` with the helper's `zone` command whenever the computer is found online, then `enter:`, and read `zone` when it ends forward.

**Words.** A step shows no word of its own. The app gives a dictionary from the step's roles to the words, from its own string catalog, so `copy-lint.py` still sees every key as a literal in the app's sources and a translation covers the step with the rest of the app:

```objc
static NSDictionary *MYConnectWords(void) {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        MYText(@"internet.title"), @"title", MYText(@"internet.message"), @"message",
        MYText(@"internet.password.label"), @"passwordLabel", /* … one pair for every role … */ nil];
}
```

`+roles` lists what a step needs, and `LMSetupWordsMissing(words, [LMConnectStep roles])` is empty when the dictionary is complete: assert that in the app's own tests. A role without words shows nothing. Give the words again with `setWords:` when the language changes. The installer's catalog ([Localizable.strings](../installer/app/English.lproj/Localizable.strings), keys `internet.*` and `place.*`) is the wording to start from, and [LIConnectWords and LITimeZoneWords](../installer/app/main.m) pair each role with its key.

| `LMConnectStep` roles | What they say |
| --- | --- |
| `title`, `message`, `list` | The list page's title and explanation, and the list's spoken name |
| `connect`, `skip`, `continue`, `back` | The actions: join the chosen network, go on without one, go on once connected, go back |
| `looking`, `choose` | Under the list: while networks are looked for, and when nothing is chosen |
| `cable`, `online` | Under the list once connected, by a cable or by a network |
| `connecting`, `failed` | Formats with the network's name: while joining, and when it could not be joined |
| `refused` | Optional, and not in `+roles`: one sentence for a join the system's rules refuse to this person, the helper's `refused`. Without it the page says `failed`. |
| `detail`, `strong`, `good`, `weak`, `open`, `secured`, `connected`, `unsupported` | A network's row: `detail` is a format for signal and access, such as "%@ · %@". `unsupported` stands alone for a network that needs more than a password. |
| `passwordTitle`, `passwordMessage`, `passwordLabel`, `passwordHelp`, `passwordRemedy`, `passwordShort` | The password page. `passwordMessage` is a format with the network's name. `passwordRemedy` is shown for a password the network refused, and says nothing about length. `passwordShort` is shown for one too short to be tried, and is the only place the length belongs. |
| `offlineTitle`, `offlineMessage`, `offlineNext` | The page that says there is no way to connect, and what to do about it |
| `offlineContinue`, `offlineRetry`, `offlineChecking`, `offlineStill` | Its actions, the line while looking again, and the line when there is still no connection |

| `LMTimeZoneStep` roles | What they say |
| --- | --- |
| `title`, `message`, `list`, `search`, `empty`, `hint`, `choose` | The search page: title, explanation, the list's spoken name, the search field's placeholder, no match, what to type, and the line when nothing is chosen |
| `sameAs`, `town`, `where` | Formats for a row's note: "Same time as %@", "%@ · %@" (state or country, zone) and "%@, %@" (state, country) |
| `time`, `zoneOnly` | Formats for the line under the list: the zone with the time there, and the zone alone while the clock is not set |
| `guessTitle`, `guessMessage` | The estimate, asked as a time: "Is this the right time?" |
| `zoneTitle`, `zoneMessage` | The estimate, asked as a zone while the clock has not been set from the network |
| `change`, `continue`, `back` | The actions: search for another zone, accept, go back |

**The helper.** `LMConnectStep` never talks to NetworkManager. It runs the command the app names for `status`, `scan` and `join`, and `LMTimeZoneStep` runs the one given to `lookUp:`. The program is `/usr/lib/lumenstep/setup-network` ([desktop/setup-network](../desktop/setup-network)), installed by `lumenstep-shell` because it joins with the shell's own Wi-Fi code. It answers with JSON lines:

| Command | Answer |
| --- | --- |
| `setup-network status` | `{"event": "status", "online": true, "wifi": true, "connection": "…", "kind": "ethernet"}` |
| `setup-network scan` | `{"event": "networks", "networks": [{"ssid": "…", "signal": 86, "bars": 4, "mode": "password"}]}`. `mode` is `open`, `password`, `connected`, or `editor` for a network this page cannot join. |
| `setup-network join --as WAY` | Reads `{"ssid": "…", "password": "…"}` from standard input, with no password for an open network. Answers `{"event": "joined"}`, or `{"event": "failed", "code": "…"}` and a non-zero exit. `password` means the network refused the password: NetworkManager said so, or was still held at the network's key when nmcli stopped waiting. `refused` means NetworkManager's rules do not let this caller join. |
| `setup-network zone` | `{"event": "zone", "zone": "America/Chicago"}`: an estimate from the connection. See [Time zone](../docs/installer.md#time-zone) for what is asked of whom. |

A password travels on standard input only and is never in a command line, a log, a report or an error. A join that fails removes the profile it added. The caller chooses who joins and who the network is saved for:

| `--as` | Runs as | The network is saved for | For |
| --- | --- | --- | --- |
| `usb` | root, or anyone who may `sudo -n` | every account | The installer on the USB drive, which carries the network to the new system |
| `person` | the person signed in, by NetworkManager's own permissions, as the panel joins | that person | Welcome. Refused as root. |
| `system` | root, and nothing is asked of `sudo` | every account | A root helper acting for a flow with no rights of its own, before any account exists. Refused to anyone else. |

For `system`, the flow's own process (a system user with no session) sends its root helper the request, and the root helper runs `setup-network join --as system` with that request as its standard input, unchanged. The password is then in no argument list on the way. As root the program takes nothing from its environment: commands come from the system's folders and the Wi-Fi code from `/usr/lib/lumenstep/desktop`. `status` and `zone` need no rights. NetworkManager may refuse `scan` to a user without a session, so a root helper can run that too. [setup-network-test](../desktop/setup-network-test) covers every way against a stand-in `nmcli`, the root ones in a container.

**Other shared pieces.** `LMSetupTryField` is a field to try something out in, such as a keyboard layout: give it as an `LMSetupChooser`'s `setExtra:`. `LMSetupClock` shows a time over the name of its zone, or the zone alone. `LMSetupFormPane` puts a line under a hosted `LMForm`: `setWaiting:` for "Connecting…", and `setStatus:attention:` for one sentence about what became of the answer when no single field was at fault. The sentence sits under the last field, where the answer is, and at the foot of the pane only where the form has to scroll. [LumenAccount.h](LumenAccount.h) holds the rules for a new account's names and password.

[Install LumenStep](../installer/app/main.m) is the reference for both steps. `./lumen kit-test` runs [setup-step-test.m](setup-step-test.m), which drives them against stand-in helpers, and [account-test.m](account-test.m).

## Restore a utility

Set the content minimum and call `[window restoreUtilityGeometry:savedGeometry]` before ordering front. Put `[window utilityGeometry]` in the next checkpoint. LumenKit keeps the pre-maximize content dimensions and leaves placement to the compositor. `LMWindowIsMaximized(window)` reads the state the compositor sent, for this and the native header. Avoid comparing a window with its screen frame, which is in output pixels on scaled displays. Use `LMUtilitySplitForSize` for measured workspace minima, large text and a mirrored trailing pane. Save the user’s pane preference independently of temporary compact reflow.

Import `LumenCheckpoint.inc` once. Create one `LMCheckpoint` per private path with `initWithPath:byteLimit:`, read a saved non-empty dictionary on launch with `restore`, and clear an explicitly discarded or committed draft with `clear`. Submit an immutable property-list dictionary on the main thread with `enqueue:` within `LMTimeCheckpoint` of the first unsaved edit and on focus loss. The serial writer coalesces pending revisions, serializes off the event path and replaces the file from a private temporary file in its directory. Observe `LMCheckpointDidFinish` on the store and inspect `failed` on the main thread. Use `flush:` for explicit saves and silent window close. It waits for active writes, supersedes queued work and returns success synchronously. On failure keep the work in memory, offer retry and protect Close with `[LMReview presentCheckpointFailureIn:header:explanation:target:action:]`. Validate all fields on read and exclude secrets. The application owns the schema, revisions of the data format and recovery policy.

## People and addresses

Import `LumenPeople.h`. Pass the display name, full address and owning account to `LMPersonDescription` for a row’s accessible name. Keep the stable source and record IDs separately. Use `LMDrawPersonAvatar(name, photo, rect)` in flipped views. Contacts and Mail use the same first and last initials when a photo is missing. For a bare email address, initials come from the part before the @. Reuse `LMPersonFieldLabel(label, zeroBasedIndex)` for repeated addresses in forms and comparisons.

## Share symbols and expose drawn items

In a flipped AppKit view, center the symbol inside the control’s larger hit target. Use the same foreground as its label. The symbol follows its box as the view scales. Only directional symbols mirror. Give the control an accessible action name and tooltip.

```objc
#import <LumenStep/LumenIcons.h>

NSRect box = NSMakeRect(NSMidX(target) - LMSizeIcon/2, NSMidY(target) - LMSizeIcon/2,
                        LMSizeIcon, LMSizeIcon);
BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
LMDrawIcon(LMIconBack, box, LMColorInk(), rtl);
```

For a custom collection, adopt `LMAccessibleCollection` on the owning view. Publish one immutable array of unique string IDs in display order. Keep it available between changes so an assistive client can request one item without rebuilding every row. Names are localized descriptions, independent of private IDs. Return local visible bounds for each item and `NSZeroRect` offscreen. Virtual items precede real accessible subviews such as a search field.

Resolve indexes against that same snapshot. Selection replacement accepts the empty set. Focusing an item reveals it while preserving the selected group. Activation runs the focused-item command for the requested ID alone. Reject invalid requests and honor disabled states. Call `LMAccessibilityCollectionDidChange(self)` on the main thread after updating the snapshot, focus, selection or viewport. Coalesce related changes into one notification once all queries agree.

## Keep a reader in place

```objc
#import <LumenStep/LumenReader.inc>

LMReader *reader = [[[LMReader alloc] initWithFrame:[[window contentView] bounds]
    title:@"Notes" readingSample:@"A short line of representative prose."] autorelease];
[reader setArticles:[NSArray arrayWithObject:
    [LMArticle articleWithKey:@"lake-3" title:@"Lake" body:@"Rain at dawn."]]];
[window setContentView:reader];
[window setInitialFirstResponder:[reader listView]];
```

For rich text, keep a zero-initialized `LMTextAnchor` per article. Call `LMTextCapture(text, &anchor)` before changing the font, inset or frame and `LMTextRestore(text, &anchor)` after layout. Reset it when switching documents. For zoom, take a fresh `LMTextAnchorAtPoint(text, point)` in text-view coordinates before reflow. Pass the result to `LMTextRestore` to keep that character’s line at its previous height in the viewport. Dictionary uses this for pointer and keyboard zoom. LMReader and the RSS Reader use the same restoration path in LumenScroll.h.

Publish the next ordered snapshot on the main thread. Let the reader own its selection. Use `selectedKey` to resolve app commands and `selectKey:` to restore an existing ID. An unknown key returns NO. Changing order or appearance leaves unchanged text alone. Return enters detail, Escape returns to the row. Below the shared list and detail minimum a visible Back button restores the collection. The view keeps one table and one text view. Call `setTextScale:rightToLeft:` when the presentation changes. This component handles local plain text. For remote content, reject stale replies in the model before publishing a snapshot.

## Close and Quit

Follow [Purposeful Lifetime](../docs/hig/README.md#purposeful-lifetime) and [registration and recovery](../docs/hig/workflows.md#jobs-and-partial-completion). Use `LMDocumentWindow` for automatic registration and `LMUtilityWindow` for a utility. The base `LMWindow` leaves lifetime registration to its owner. In a tabbed app route `Ctrl+W` and tab Close to retire the current tab (prompting only when retiring the last view of an unsaved document that Auto Save has not written). Route header Close, `Alt+F4`, `Ctrl+Shift+W` (when closing the app's last window) and `Ctrl+Q` to flush workspace state and drafts silently and close without a modal, using `[LMReview presentCheckpointFailureIn:...]` only when local draft storage fails. Cancel and failed saves leave the window registered.

* For other windows call `[[LMLifetime shared] openWindow:window]` when opening an independent view. Normal close retires it. Call `retireWindow:` explicitly when replacing a view via `orderOut:`. Keep minimized windows registered. Leave attached panels and hidden toolkit windows out.
* Apps that own SIGTERM can call `[[LMLifetime shared] handleTerminationOnMainThread]` after launch. It routes termination to AppKit’s normal Quit path on the main run loop. When a command can spin a nested run loop, bracket dispatch with `beginCommand` and `endCommand` in `@try` and `@finally`. Calendar uses this while GNUstep tracks the Save button. Check the return value and leave an existing custom signal handler in charge if your app has one.
* Register accepted work with `[LMActivity begin:label owner:self show:@selector(returnToWork:) stop:@selector(stopWork:)]`. The registry retains the owner until `finish`. Use the object as the callback identity. Call `stopFailed` on a rejected stop. Finish only on worker acknowledgement. Run transitions on the main thread. LumenKit rechecks both sets on the next event turn before requesting exit.
* Report measurable progress and metadata with `-setProgressCompleted:total:` (and `-completedUnits` / `-totalUnits`), `-setStatusText:` (`-statusText`), `-setAppIdentifier:` (`-appIdentifier`, auto-resolving from bundle/process name when unset) and `-setActivityKind:` (`@"job"` or `@"playback"`). `[LMLifetime shared]` automatically publishes active items over a non-blocking UNIX domain socket (`$XDG_RUNTIME_DIR/lumen-activities.sock`, verified via kernel `SO_PEERCRED` in the shell broker), routes `show` and `stop` commands back on the main run loop, and republishes automatically after a shell restart. When the socket is absent (standalone app mode), `LMLifetime` continues operating locally with zero errors or delays.
* Keep a control path reachable. [ProjectCenter](../projectcenter/src/Workspace.m) provides a modeless Activity fallback. Its [Quit review](../projectcenter/src/Plugin.m) checks the operation list again before stopping. Durable job storage across app crashes remains an application responsibility.

## Lay out panes

For a list, a navigation pane or both, import [LumenSidebar.inc](LumenSidebar.inc) once in the implementation that owns the layout. Include [LumenBar.inc](LumenBar.inc) once in the app for the pane buttons. Add the content views first. Give the helper a stable host, an owner that outlives the host and a layout method with no arguments.

```objc
- (void)sidebarShowPage:(LMPane)destination { page = destination; }
- (void)arrange {
    LMColumnOptions options = {.hasList=YES, .page=page, .rtl=LMViewIsRTL(self)};
    LMLayout panes = LMSidebarColumns(self,self,@selector(arrange),[self bounds],options);
    [list setHidden:NSIsEmptyRect(panes.list)];
    [detail setHidden:NSIsEmptyRect(panes.detail)];
    if (![list isHidden]) [list setFrame:panes.list];
    if (![detail isHidden]) [detail setFrame:panes.detail];
}
```

Call the same method on resize and after navigation. The page callback updates state before layout. Keep selection, focus, Back and editing in the app. The helper owns the dividers, handles rotation and saves deliberate changes in the app’s defaults by owner class. Use `LMSidebarSeed` before the first layout to migrate old preferences. Call `LMSidebarSuspend` for an alternate workspace such as full-screen playback. `LMSidebarToggle` drives an existing toolbar button. After laying out the columns, call `LMSidebarHeaderButtons(host, @"Mail", @"Folders", @"Message List")` for a unified header or `LMSidebarButtons` at a custom position. Pass `nil` for an absent pane. Reserve the returned space and keep compact Back navigation available. The View menu targets the key window, using Ctrl+B when free. For an existing app command, define `LM_SIDEBAR_CUSTOM_MENU` before importing and route toggle and reset yourself.

For a trailing history pane, create an [LMUtilityPane](LumenUtilityPane.inc) after its siblings. Implement `toggleUtilityPane:` and `utilityPaneResized:`. Use `canDockWithMinimum:scale:` and `layoutIn:minimum:expanded:scale:rtl:progress:active:` for placement. Keep a compact history command available. See [Calculator](../calculator/LMCalcViews.m). Use [LMTabSidebar](LumenTabSidebar.h) for vertical tabs with a temporary list and rail.

For geometry alone, use the underlying functions directly.

```objc
#import <LumenStep/LumenLayout.h>

LMColumnOptions options = {
    .hasNavigation = YES, .hasList = YES, .page = LMDetail,
    .inspector = showProperties, .rtl = rightToLeft,
    .navigationWidth = preferredSidebar, .listWidth = preferredList
};
LMLayout layout = LMColumns([self bounds], options);
[reader setHidden:NSIsEmptyRect(layout.detail)];
if (!NSIsEmptyRect(layout.detail)) [reader setFrame:layout.detail];
```

Use inner content bounds after permanent chrome. Set `page` to the current compact destination. Zero-valued width preferences choose defaults. Omit the list for Files, or both side panes for a document. Apply the returned rectangles to the existing views. The owner supplies a Folders button or Back command, and Close or Escape for overlays. Grow `navigationMin`, `listMin` and `detailMin` for measured text. Persist only user adjustments. Resizing the window must never change selection or replace a preferred width.

Use `LMAdaptiveColumns` to separate deliberate folds from temporary ones. The last argument opts a writing surface into a one-page stack in portrait. Keep the current compact destination in the owner, and use `[bar setTouchTargets:YES]` before measuring a portrait `LMFloatingBar`. Restore standard targets when space is constrained and move secondary actions to overflow. See [Adaptive sidebars](../docs/hig/README.md#adaptive-sidebars).

For adjustable panes, import `LumenPaneDivider.inc` in the owner's implementation. Create each divider after adding the pane views. It adds itself above them and draws the grip. Keep the one-unit rule inside the preceding pane.

```objc
// In init, after adding the list and detail.
divider = [[[LMPaneDivider alloc] initWithOwner:self pane:LMList] autorelease];

// In layout, use the physical trailing edge of the list.
LMLayout panes = LMAnimatedColumns(self, self, @selector(arrange), bounds, options, preferences, YES);
if (preferences.listHidden && !LMSinglePage(bounds, options, YES))
    [divider placeFoldedInBounds:bounds rtl:options.rtl];
else
    [divider placeAt:options.rtl ? NSMinX(panes.list) : NSMaxX(panes.list)
            inBounds:bounds rtl:options.rtl
             visible:!NSIsEmptyRect(panes.list) && !NSIsEmptyRect(panes.detail)];
```

Implement `- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished` on the owner. On the first call, snapshot the preferences, displayed width and limits. Pass those same values and each new delta to `LMTrackPane(self, self, @selector(arrange), snapshot, pane, startWidth, delta, minimum, maximum, finished)`. Apply the returned preferences to `LMAnimatedColumns` on the same host. Use the returned origins even when negative so the full-size content slides behind the edge. Keep the layout callback safe to repeat during settling. The divider handles direction and measures movement from the original press even when the strip moves or folds. A zero delta restores the starting state, including on cancellation. Save changes only on the final call. Keep a keyboard command for adjusting or restoring the panes. See [Notes](../notes/LNWorkspace.m) for a three-pane example.

## Test and adopt incrementally

1. Change [tokens.json](../docs/hig/tokens.json) first for a new shared dimension. Run `python3 kit/tokens.py` and commit the generated header with the source. Extend the generator explicitly for new token types. Older palette and shell code still needs migration.
2. Run `./lumen kit-test`. This checks token drift, stages the public headers, compiles the form and reader starters plus the probe and exercises a disposable display. Inspect `build/kit/` for validation, recovery and the 320, 680 and 872 reader captures. `./lumen test` runs these checks and the existing gallery.
3. Run `projectcenter/run test` for any starter or the designer handoff. See [ProjectCenter setup](../projectcenter/README.md#build-start-and-test). Run the affected app's own command and [HIG acceptance cases](../docs/hig/README.md#acceptance-tests). Test on Wayland, including keyboard focus and accessible names. Exercise a second consumer for shared changes.
4. When converting an existing app, record a baseline, move one interaction at a time, and remove its old implementation after parity checks. Keep app state and commands stable. Follow the app from its launcher through container builds and Debian packages. Extend [install-headers](install-headers) when adding public includes.

Use the [native acceptance case and quality tiers](../docs/hig/native-apps.md#quality-tiers) to record what passed for each workflow. Repeat the third-item test across a reorder, appearance change and width transitions. Confirm last-window exit by process status. A missing process can also mean a crash. A tier needs the documented evidence, including actual assistive technology and performance checks where required.

**Coverage limits.** The lifetime probe checks repeated form teardown, independent window tracking and job transitions. It is not a general leak detector. The layout helper computes rectangles only. The checkpoint writer covers private utility state. Document recovery, job queues and cancellation services remain application responsibilities. Follow the [recovery contract](../docs/hig/README.md#6-save-and-resume) and [job rules](../docs/hig/workflows.md#jobs-and-partial-completion) for those features. Form validation does not authorize writes, resolve conflicts or provide draft recovery.

### Preparing for session exit

The [native menu bridge](../desktop/LumenMenus.m) runs a readiness check on the AppKit thread. Implement `- (BOOL)lumenPrepareSessionExit` on the application delegate for a shared model or on the delegate of each independent window. Write the latest **private** recovery state synchronously, then return YES only when it is safe to end the session. Return NO on a failed write or a decision that needs the user. The check can repeat. Keep the windows open and do not send mail, modify a named document, open a modal or call Quit. [Editor](../editor/LEFiles.m) and [Contacts](../contacts/ContactsDemo.m) demonstrate the two scopes.

The bridge reports a boolean and an edit counter. It checks modal windows and LMLifetime activities, then the shell revalidates the participant identity and edit counter before saving the layout. Native text changes, new key windows and closed windows advance the counter. Custom editors that change model state outside the text system should post `LumenSessionRevisionChanged` through the default notification center. This hook covers a normal session decision. Keep autosave and recovery running independently for crashes.

If a blocker can appear without a document edit, also implement `- (BOOL)lumenValidateSessionExit` on the same delegate. Use the same quick readiness check in both methods. For example, Files can start a transfer or disk operation after preparation, or Installer can begin writing to disk. Validation must return NO for that operation without rewriting the checkpoint, showing a dialog or changing focus. The desktop returns the user to the affected window for review.
