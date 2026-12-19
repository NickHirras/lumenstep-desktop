// SPDX-License-Identifier: GPL-2.0-or-later
// The active column, list and grid all expose the same ordered model.
- (LMCollectionLayout)collectionLayout
{
    FilesTab *t = [self activeTab];
    CGFloat w = [self bodyWidth], top = [self contentTop], startX = [self contentStartX];
    if (t->viewMode == ViewColumns) {
        NSUInteger column = [[self columnPaths] indexOfObject:[self currentPath]];
        CGFloat width = [self columnWidth];
        return (LMCollectionLayout){{startX + 6 + column * width - t->columnScrollX,
            top + 32 - [self columnOffsetForPath:[self currentPath]]}, {width,34}, {width-13,31},1,[items count]};
    }
    if (t->viewMode == ViewList)
        return (LMCollectionLayout){{startX+10,top+37-t->scrollOffset},{w,43},{w-20,41},1,[items count]};
    NSUInteger cols = [self columns];
    CGFloat cell = (w - 22) / cols;
    return (LMCollectionLayout){{startX+11,top+15-t->scrollOffset},{cell,124},{cell-5,116},cols,[items count]};
}

- (NSRect)itemRect:(NSUInteger)i { return LMCollectionRect([self collectionLayout],i); }

- (NSString *)accessibilityLabel
{
    FilesTab *tab = [self activeTab];
    NSString *sort = [[listKeys() objectAtIndex:tab->sortKey] lowercaseString];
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
    if ([self activeTab]->viewMode == ViewList) {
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
    CGFloat top = [self contentTop] + ([self activeTab]->viewMode == ViewGrid ? 1 : 32);
    return NSIntersectionRect([self itemRect:i],NSMakeRect([self contentStartX],top,[self bodyWidth],NSHeight([self bounds])-top-Footer));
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
