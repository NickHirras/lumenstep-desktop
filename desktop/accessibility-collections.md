# Accessible native collections

A painted list or grid can expose virtual items without a child view per row.
Adopt [`LMAccessibleCollection`](../kit/LumenAccessibleCollection.h) on the
first-responder view. Existing bundles implementing all required selectors
also work through runtime discovery. The app supplies the model and does
not need an ATK or D-Bus dependency.

* Return an immutable array of unique, stable NSString IDs in displayed reading
  order. Reuse the array until the order or membership changes. Include loaded
  items outside the viewport. Exclude filtered items. Scope IDs to their model
  so navigation cannot retarget an action. Duplicate or malformed IDs suspend
  item access until a valid snapshot arrives. IDs stay inside the process.
* Return a public label for each item. Omit private paths, secure data and
  hidden fields. Give the frame in local view coordinates clipped to the item
  viewport. Use NSZeroRect when scrolled out or covered. AT-SPI can still focus
  an offscreen item to reveal it before activation.
* Keep query methods synchronous, inexpensive and free of side effects. Return
  NSNotFound when there is no focused item. The selection setter replaces the
  entire set, including clearing it. Reject invalid changes. On focus, make
  the view first responder, reveal the item and preserve selection. Activation
  enters just that item through the same validated command as Return.
* Post the following notification on the AppKit thread after publishing a
  consistent change to items, names, geometry, selection or focus.

```objc
LMAccessibilityCollectionDidChange(self);
```

AT-SPI reports a list box with list items or icons. Its virtual items occupy
the first child indices. Visible real subviews such as rename and search fields
follow them and retain their own focus and text interfaces. Only virtual
indices participate in Selection. The bridge materializes items on demand,
keeps their handles through reordering and retires removed handles.

A collection that implements the optional `lumenAccessibilityMenuItemAtIndex:`
is an open menu. Its NSMenuItems supply availability, check marks and submenus.
Leave separators out. The highlighted item is reported as focused while the
view that opened the menu stays first responder. The [theme](../theme/Lumen.m)
does this for split buttons, bar buttons and context menus, and
[`LMChoice`](../kit/LumenChoice.h) for its option list, so apps need no code of
their own. A menu that takes first responder also implements
`lumenAccessibilityMenuOwner`. Menus opened directly with `popUpContextMenu:`
are not exposed.

An ordinary NSTableView also exposes row focus and selection. Names come from
plain NSString columns with standard text cells. The bridge skips hidden,
secure, custom and formatted cells and avoids reading values when a delegate
can replace their presentation. Native tables supply neither durable model
keys nor a reliable way to synthesize clickedRow. A changed row at a given
index loses its handle. Use the selectors above for stable identity across
sorts, custom drawing or activation.

Run `bash desktop/accessibility-test` for the private Wayland, AT-SPI and Orca
walkthrough. The [fixture](accessibility-test.m) includes a mixed list and
search field, grid reflow, 10,000 items, a progress bar and an ordinary native table.
The same run checks [Files](../files/FilesCollection.inc) with real folder rows,
configurable metadata, keyboard focus independent of selection, activation,
stale handles and navigation back to the original folder. The fixture also opens
a context menu with a submenu, check marks and an unavailable item, inside and
outside a review sheet, and a choice list inside one.
