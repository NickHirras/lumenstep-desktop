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
    CGFloat cell = (w - 22) / cols;
    return (LMCollectionLayout){{startX+11,top+15-t->scrollOffset},{cell,124},{cell-5,116},cols,[items count]};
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
    return [NSString stringWithFormat:@"%@, %lu %@, sorted by %@ %@%@",
        displayPathName([self currentPath]),(unsigned long)[items count],[items count] == 1 ? @"item" : @"items",sort,
        tab->sortAscending ? @"ascending" : @"descending",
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
