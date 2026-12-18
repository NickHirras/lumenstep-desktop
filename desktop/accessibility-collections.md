# Accessible native collections

A painted list or grid can expose virtual items without a child view per row.
Implement the selectors below on its first-responder view. The bridge discovers
them at runtime. Keep the model, focus, range anchor and selection in the app.
No ATK or D-Bus dependency is needed in the client.

```objc
- (NSString *)accessibilityLabel;
- (NSArray *)lumenAccessibilityItemIDs;
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i;
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i;
- (NSIndexSet *)lumenAccessibilitySelection;
- (NSUInteger)lumenAccessibilityFocusIndex;
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes;
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i;
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i;

// Optional
- (BOOL)lumenAccessibilityIsGrid;                   // defaults to NO
- (BOOL)lumenAccessibilityAllowsMultipleSelection;  // defaults to YES
```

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
[[NSNotificationCenter defaultCenter]
    postNotificationName:@"LumenAccessibilityCollectionChanged" object:self];
```

AT-SPI reports a list box with list items or icons. Its virtual items occupy
the first child indices. Visible real subviews such as rename and search fields
follow them and retain their own focus and text interfaces. Only virtual
indices participate in Selection. The bridge materializes items on demand,
keeps their handles through reordering and retires removed handles.

An ordinary NSTableView also exposes row focus and selection. Names come from
plain NSString columns with standard text cells. The bridge skips hidden,
secure, custom and formatted cells and avoids reading values when a delegate
can replace their presentation. Native tables supply neither durable model
keys nor a reliable way to synthesize clickedRow. A changed row at a given
index loses its handle. Use the selectors above for stable identity across
sorts, custom drawing or activation.

Run `bash desktop/accessibility-test` for the private Wayland, AT-SPI and Orca
walkthrough. The [fixture](accessibility-test.m) includes a mixed list and
search field, grid reflow, 10,000 items and an ordinary native table.
