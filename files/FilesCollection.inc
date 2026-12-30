// SPDX-License-Identifier: GPL-2.0-or-later
// The active column, list and grid all expose the same ordered model.
- (LMCollectionLayout)collectionLayout
{
    FilesTab *t = [self activeTab];
    CGFloat top = [self contentTop];
    if (t->viewMode == ViewColumns) {
        CGFloat startX = [self contentStartX];
        NSUInteger column = [[self columnPaths] indexOfObject:[self currentPath]];
        CGFloat width = [self columnWidth];
        CGFloat colBarW = [self columnScrollerWidthForNodes:items];
        return (LMCollectionLayout){{startX + 6 + column * width - t->columnScrollX,
            top + 32 - [self columnOffsetForPath:[self currentPath]]}, {width,34}, {MAX(32, width - 13 - colBarW), 31}, 1, [items count]};
    }
    CGFloat w = [self contentBodyWidth], startX = [self contentItemsStartX];
    if (t->viewMode == ViewList)
        return (LMCollectionLayout){{startX+10,top+37-t->scrollOffset},{w,43},{MAX(24, w-20),41},1,[items count]};
    NSUInteger cols = [self columns];
    CGFloat cell = MAX(6, (w - 22) / cols);
    CGFloat step = [self gridRowStep];
    return (LMCollectionLayout){{startX+11,top+15-t->scrollOffset},{cell,step},{cell-5,step-8},cols,[items count]};
}

- (CGFloat)lumenZoomScale
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode != ViewGrid || [self inRecents] || renamingPath || pathEditing ||
        LMWindowHasActiveSheet([self window])) return 0;
    return tab->gridZoom;
}

- (NSRect)gridZoomViewport
{
    CGFloat top = [self contentTop] + 1;
    NSRect viewport = NSMakeRect([self contentItemsStartX], top, [self contentBodyWidth],
                                 MAX(0, NSHeight([self bounds]) - Footer - top));
    NSRect covered = NSIntersectionRect(viewport, [self overlayInspectorRect]);
    if (!NSIsEmptyRect(covered)) {
        if (NSMinX(covered) == NSMinX(viewport)) viewport.origin.x = NSMaxX(covered);
        viewport.size.width -= NSWidth(covered);
    }
    return viewport;
}

- (BOOL)lumenCanZoomAtPoint:(NSPoint)point
{
    return [self lumenZoomScale] > 0 && NSPointInRect(point, [self gridZoomViewport]);
}

- (NSUInteger)gridAnchorAtPoint:(NSPoint)point layout:(LMCollectionLayout)layout
{
    if (!layout.count) return NSNotFound;
    CGFloat col = floor((point.x - layout.origin.x) / layout.stride.width);
    CGFloat row = floor((point.y - layout.origin.y) / layout.stride.height);
    NSUInteger index = MAX(0, row) * layout.columns + MAX(0, MIN(layout.columns - 1, col));
    return MIN(index, layout.count - 1);
}

- (void)clearGridGesture
{
    [gridGestureKey release]; gridGestureKey = nil;
    [gridGesturePath release]; gridGesturePath = nil;
    [gridGestureTab release]; gridGestureTab = nil;
}

- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase
{
    if (phase == LMZoomEnd) { [self clearGridGesture]; return; }
    FilesTab *tab = [self activeTab];
    CGFloat current = [self lumenZoomScale];
    if (phase == LMZoomCancel) {
        if (gridGestureTab && gridGestureTab == tab && [gridGesturePath isEqual:tab->currentPath]) {
            tab->gridZoom = LMZoomTextScale(scale);
            if (tab->viewMode == ViewGrid) {
                tab->scrollOffset = MIN(gridGestureOffset, [self scrollLimit]);
                [self collectionChanged];
            }
        }
        [self clearGridGesture];
        return;
    }
    if (!current || !isfinite(scale)) return;
    if ((phase == LMZoomBegin || phase == LMZoomStep) && ![self lumenCanZoomAtPoint:point]) return;
    if (phase == LMZoomChange && (gridGestureTab != tab || ![gridGesturePath isEqual:tab->currentPath])) return;
    LMCollectionLayout old = [self collectionLayout];
    NSUInteger index = [self gridAnchorAtPoint:point layout:old];
    CGFloat fraction = index == NSNotFound ? 0 :
        (point.y - NSMinY(LMCollectionRect(old, index))) / old.stride.height;
    if (phase == LMZoomBegin) {
        [self clearGridGesture];
        gridGestureTab = [tab retain];
        gridGesturePath = [tab->currentPath copy];
        gridGestureOffset = tab->scrollOffset;
        gridGestureFraction = fraction;
        if (index != NSNotFound) gridGestureKey = [[[collection keys] objectAtIndex:index] retain];
        return;
    }
    scale = LMZoomTextScale(scale);
    if (scale == current) return;
    if (phase == LMZoomChange && gridGestureKey) {
        NSUInteger anchor = [[collection keys] indexOfObject:gridGestureKey];
        if (anchor != NSNotFound) { index = anchor; fraction = gridGestureFraction; }
    }
    tab->gridZoom = scale;
    if (index != NSNotFound) {
        NSRect row = [self itemRect:index];
        tab->scrollOffset += NSMinY(row) + fraction * [self gridRowStep] - point.y;
    }
    tab->scrollOffset = MAX(0, MIN(tab->scrollOffset, [self scrollLimit]));
    [self collectionChanged];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesZoom: grid %@", LMZoomLabel(scale));
}

- (LumenQuickLookWindow *)keyQuickLook
{
    id key = [NSApp keyWindow];
    return [key isKindOfClass:[LumenQuickLookWindow class]] ? key : nil;
}

- (void)zoomBy:(NSInteger)steps
{
    LumenQuickLookWindow *look = [self keyQuickLook];
    if (look) { [look zoomBy:steps]; return; }
    CGFloat current = [self lumenZoomScale];
    if (!current) return;
    NSRect viewport = [self gridZoomViewport];
    NSUInteger focus = [collection focusIndex];
    NSRect visibleFocus = focus < [items count] ? NSIntersectionRect([self itemRect:focus], viewport) : NSZeroRect;
    NSRect anchor = NSIsEmptyRect(visibleFocus) ? viewport : visibleFocus;
    [self lumenSetZoom:steps ? LMZoomBySteps(current, steps) : 1
                   at:NSMakePoint(NSMidX(anchor), NSMidY(anchor)) phase:LMZoomStep];
}

- (void)zoomIn:(id)sender { [self zoomBy:1]; }
- (void)zoomOut:(id)sender { [self zoomBy:-1]; }
- (void)resetZoom:(id)sender { [self zoomBy:0]; }
- (void)fitPreview:(id)sender { [[self keyQuickLook] fitPicture:sender]; }

- (void)addZoomCommandsToMenu:(NSMenu *)menu
{
    [[menu addItemWithTitle:@"Zoom In" action:@selector(zoomIn:) keyEquivalent:@"="] setTarget:self];
    [[menu addItemWithTitle:@"Zoom Out" action:@selector(zoomOut:) keyEquivalent:@"-"] setTarget:self];
    [[menu addItemWithTitle:@"Reset Zoom" action:@selector(resetZoom:) keyEquivalent:@"0"] setTarget:self];
}

- (BOOL)validateZoomItem:(NSMenuItem *)item
{
    LumenQuickLookWindow *look = [self keyQuickLook];
    CGFloat scale = look ? [look zoomScale] : [self lumenZoomScale];
    if (sel_isEqual([item action], @selector(fitPreview:))) return [look canFitPicture];
    if (sel_isEqual([item action], @selector(resetZoom:))) {
        [item setTitle:scale > 0 ? [NSString stringWithFormat:@"Reset Zoom (%@)", LMZoomLabel(scale)] : @"Reset Zoom"];
        return scale > 0 && scale != 1;
    }
    if (!scale) return NO;
    CGFloat next = LMZoomBySteps(scale, sel_isEqual([item action], @selector(zoomIn:)) ? 1 : -1);
    return look ? [look canZoomTo:next] : LMZoomTextScale(next) != scale;
}

- (NSRect)itemRect:(NSUInteger)i
{
    NSRect rect = LMCollectionRect([self collectionLayout],i);
    if ([self inRecents]) rect.origin.y += [self headingOffsetAtIndex:i];
    return rect;
}

- (NSString *)accessibilityLabel
{
    FilesTab *tab = [self activeTab];
    NSString *sort = [self inRecents] ? @"last used" : [[listKeys() objectAtIndex:tab->sortKey] lowercaseString];
    CGFloat zoom = [self lumenZoomScale];
    return [NSString stringWithFormat:@"%@, %lu %@, sorted by %@ %@%@%@",
        displayPathName([self currentPath]),(unsigned long)[items count],[items count] == 1 ? @"item" : @"items",sort,
        tab->sortAscending ? @"ascending" : @"descending",
        zoom > 0 && zoom != 1 ? [NSString stringWithFormat:@", zoom %@", LMZoomLabel(zoom)] : @"",
        statusMessage ? [@", " stringByAppendingString:statusMessage] : @""];
}
- (NSArray *)lumenAccessibilityItemIDs { return [collection keys]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i
{
    if (i >= [items count]) return nil;
    FSNode *node = [items objectAtIndex:i];
    NSMutableString *label = [NSMutableString stringWithString:displayNodeName(node)];
    if ([self inRecents]) {
        [label appendFormat:@", %@, last used %@", [node parentPath], [recentTimes objectForKey:[node path]]];
    } else if ([self activeTab]->viewMode == ViewList) {
        for (NSString *key in [listColumns visibleKeys]) {
            if ([key isEqual:@"name"]) continue;
            NSString *value = listValue(node,[listKeys() indexOfObject:key],showTime);
            if ([key isEqual:@"kind"]) [label appendFormat:@", %@",value];
            else [label appendFormat:@", %@ %@",listTitle(key),value];
        }
    } else [label appendFormat:@", %@",kind(node)];
    if ([self isPathCut:[node path]]) [label appendString:@", pending move"];
    return label;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i
{
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    CGFloat top = [self contentTop] + (vm == ViewGrid ? 1 : (vm == ViewColumns ? 29 : 32));
    CGFloat paneX = (vm == ViewColumns) ? [self contentStartX] : [self contentItemsStartX];
    CGFloat paneW = (vm == ViewColumns) ? [self bodyWidth] : [self contentBodyWidth];
    CGFloat paneH = (vm == ViewColumns)
        ? MAX(0, [self columnBodyHeight] - 29)
        : MAX(0, NSHeight([self bounds]) - top - Footer);
    return NSIntersectionRect([self itemRect:i], NSMakeRect(paneX, top, paneW, paneH));
}
- (NSIndexSet *)lumenAccessibilitySelection { return [collection indexes]; }
- (NSUInteger)lumenAccessibilityFocusIndex { return [collection focusIndex]; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return YES; }
- (BOOL)lumenAccessibilityIsGrid { return [self activeTab]->viewMode == ViewGrid; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes
{
    if ([LMReview activeIn:[self window]] || ![collection replaceSelection:indexes]) return NO;
    [self syncSelection];
    return YES;
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i
{
    if ([LMReview activeIn:[self window]] || i >= [items count] ||
        ![[self window] makeFirstResponder:self] || ![collection focusIndex:i]) return NO;
    [self revealFocus];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i
{
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self select:[items objectAtIndex:i]];
    [self openSelected:self];
    return YES;
}
- (void)revealFocus
{
    [self ensureColumnVisible];
    NSUInteger index = [collection focusIndex];
    if (index < [items count]) [self scrollSelectionIntoView:index];
    [self collectionChanged];
}

// Letters go to an item of the open folder by its name, as it is shown.
static NSString *itemTitle(id shown, NSInteger i) { return displayNodeName([(NSArray *)shown objectAtIndex:i]); }
- (BOOL)findByTyping:(NSEvent *)event
{
    NSUInteger focus = [collection focusIndex];
    // An item that has the focus and is not selected can still be found.
    NSInteger from = focus < [items count] && [self isNodeSelected:[items objectAtIndex:focus]] ? (NSInteger)focus : -1;
    BOOL used;
    NSInteger to = LMTypeToFindKey(&finding, event, from, [items count], itemTitle, items, &used);
    if (!used) LMTypeToFindReset(&finding);
    else if (to != from) {
        [self selectNodeAtIndex:to extend:NO toggle:NO];
        [self revealFocus];
    }
    return used;
}

- (BOOL)moveFocusForKey:(unichar)c modifiers:(NSUInteger)mods
{
    BOOL control = (mods & (NSCommandKeyMask|NSControlKeyMask)) != 0;
    BOOL extend = (mods & NSShiftKeyMask) != 0;
    if (control && extend && (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey)) {
        [self shiftFavorite:[self currentPath] by:c == NSUpArrowFunctionKey ? -1 : 1];
        return YES;
    }
    if ((mods & NSAlternateKeyMask) && !control) {
        if (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) {
            BOOL back = (c == NSLeftArrowFunctionKey);
            [(back ? backButton : forwardButton) acknowledgePress];
            [self step:back ? -1 : 1];
            return YES;
        }
        if (c == NSUpArrowFunctionKey) {
            [upButton acknowledgePress];
            [self goUp:self];
            return YES;
        }
    }
    if (control && c == ' ') {
        [self selectNodeAtIndex:[collection focusIndex] extend:NO toggle:YES];
        return YES;
    }
    BOOL horizontal = c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey;
    if (!horizontal && c != NSDownArrowFunctionKey && c != NSUpArrowFunctionKey &&
        c != NSHomeFunctionKey && c != NSEndFunctionKey) return NO;
    if (horizontal && ![self lumenAccessibilityIsGrid] && !control) return NO;
    NSUInteger i = LMCollectionMove([self collectionLayout],[collection focusIndex],c);
    if (i != NSNotFound) {
        if (control && !extend) [collection focusIndex:i];
        else [self selectNodeAtIndex:i extend:extend toggle:NO];
        [self revealFocus];
    }
    return YES;
}
