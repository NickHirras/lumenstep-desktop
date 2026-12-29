// SPDX-License-Identifier: GPL-2.0-or-later
// Each inactive tab retains its own document, history, draft writer and view.
// Only the selected tab lends its writer and lock to the controller.
- (NSArray *)previewTabs { return tabs; }
- (LPPreviewTab *)activePreviewTab { return activeTab; }
- (LMTabScrollView *)tabScrollView { return tabStrip ? tabStrip->tabScroll : nil; }
- (LMTabOverflowButton *)allTabsButton { return tabStrip ? tabStrip->allTabsButton : nil; }
- (BOOL)isBusyForTabs { return operation != nil || [LMReview activeIn:window] != nil || [LMPrintSheet activeIn:window] != nil; }

- (NSString *)titleForTab:(LPPreviewTab *)item {
    NSString *title = [item->doc fileName] ?: @"Untitled";
    NSString *itemPath = [item->doc filePath];
    for (LPPreviewTab *other in tabs) {
        if (other == item || ![[other->doc fileName] isEqual:title]) continue;
        NSString *parent = [[itemPath stringByDeletingLastPathComponent] lastPathComponent];
        if ([parent length]) return [NSString stringWithFormat:@"%@ · %@", title, parent];
    }
    return title;
}

- (CGFloat)additionalBarHeight {
    return tabRowHeight + (findBarView ? [findBarView currentHeight] : 0);
}

- (void)layoutTabs {
    if (!tabStrip) return;
    NSUInteger total = [tabs count];
    BOOL multiple = (total > 1);
    CGFloat minHeader = LMTabStripHeaderMinimum(total,
        [tabStrip pinnedTrailingWidthForCount:total], 1.0, tabRowHeight > 0);
    tabRowHeight = LMLayoutHeaderStrip(surface, tabStrip, multiple, kHeaderH, LMSpace8, minHeader);
    if (!multiple) {
        tabStrip->lastActiveTab = nil;
        tabStrip->lastTabCount = total;
        return;
    }
    if (tabRowHeight == 0 && LMHeaderClass() && ![tabStrip isHidden]) {
        NSRect f = [tabStrip frame];
        [tabStrip setFrame:NSMakeRect(NSMinX(f), 0, NSWidth(f), LMSizeHeader)];
    }

    BOOL rtl = LPRTL(surface);
    BOOL separate = (tabRowHeight > 0 || !LMHeaderClass());
    LMPalette pal = LMPaletteCurrent();
    NSRect stripBounds = [tabStrip bounds];
    CGFloat stripW = NSWidth(stripBounds), stripH = NSHeight(stripBounds);
    if (stripW <= 0 || stripH <= 0) return;

    CGFloat leadPad = separate ? LMSpace2 : LMSpace1;
    CGFloat trailPad = separate ? LMSpace2 : LMSpace1;
    CGFloat side = LMSizeTarget;
    CGFloat buttonY = floor((stripH - side) * 0.5);
    BOOL showAll = (total > 1);
    CGFloat allReserve = 0.0;
    if (showAll) {
        [tabStrip->allTabsButton configureTabCount:total overflowing:NO active:NO palette:pal textScale:1.0];
        allReserve = side + LMSpace1;
    }

    CGFloat avail = MAX(0.0, stripW - leadPad - trailPad - LMSpace3 - side - allReserve);
    LMTabStripMetrics m = LMTabStripMeasure(avail, total, 1.0);
    if (showAll && m.overflows) {
        [tabStrip->allTabsButton configureTabCount:total overflowing:YES active:NO palette:pal textScale:1.0];
        allReserve = [tabStrip->allTabsButton preferredWidthForScale:1.0] + LMSpace1;
        avail = MAX(0.0, stripW - leadPad - trailPad - LMSpace3 - side - allReserve);
        m = LMTabStripMeasure(avail, total, 1.0);
    }
    tabStrip->stride = m.stride;

    [tabStrip->tabScroll setRTL:rtl];
    [tabStrip syncFadeSurfaceForSeparateRow:separate keyWindow:[window isKeyWindow] palette:pal];
    [tabStrip->tabScroll setFrame:LMLogicalRect(stripBounds, NSMakeRect(leadPad, 0.0, m.viewportWidth, stripH), rtl)];
    CGFloat docW = MAX(m.viewportWidth, m.contentWidth);
    [tabStrip->docView setFrameSize:NSMakeSize(docW, stripH)];
    NSRect docBounds = [tabStrip->docView bounds];

    if (!tabMark) {
        tabMark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
        [tabStrip->docView addSubview:tabMark positioned:NSWindowBelow relativeTo:nil];
    } else {
        [tabMark retain];
        [tabMark removeFromSuperview];
        [tabStrip->docView addSubview:tabMark positioned:NSWindowBelow relativeTo:nil];
        [tabMark release];
    }

    NSUInteger activeIdx = [tabs indexOfObjectIdenticalTo:activeTab];
    NSInteger activeSlot = (activeIdx == NSNotFound) ? -1 : (NSInteger)activeIdx;
    NSInteger targetSlot = (tabStrip->dropIndex >= 0 && (NSUInteger)tabStrip->dropIndex < total)
        ? tabStrip->dropIndex : activeSlot;
    [tabStrip->docView setDividerSlots:total
                                stride:m.stride
                                   gap:m.gap
                           activeIndex:activeSlot
                          hoveredIndex:tabStrip->hoveredIndex
                             dropIndex:tabStrip->dropIndex
                                   rtl:rtl
                               palette:pal];

    NSRect activeRect = NSZeroRect;
    NSRect targetRect = NSZeroRect;
    for (NSUInteger idx = 0; idx < total; idx++) {
        LPPreviewTab *tab = [tabs objectAtIndex:idx];
        BOOL on = (tab == activeTab);
        BOOL dirty = [tab->doc isDirty];
        NSString *title = [self titleForTab:tab];
        NSString *tip = [NSString stringWithFormat:@"%@, %lu of %lu%@",
            title, (unsigned long)(idx + 1), (unsigned long)total, dirty ? @", Modified" : @""];
        CGFloat x = (CGFloat)idx * m.stride;
        NSRect slotRect = LMLogicalRect(docBounds, NSMakeRect(x, buttonY, m.tabWidth, side), rtl);
        NSRect closeRect = LMLogicalRect(docBounds,
            NSMakeRect(x + MAX(0.0, m.tabWidth - side - 2.0), buttonY, side, side), rtl);
        [tab->button setHidden:NO];
        [tab->button setTabDirty:dirty];
        [tab->button setReservesCloseSlot:YES];
        [tab->button setFrame:slotRect];
        [tab->button configure:tip label:title selected:on palette:pal];
        [tab->button setToolTip:tip];
        [tab->closeButton setHidden:NO];
        [tab->closeButton setTabActive:on];
        [tab->closeButton setTextScale:1.0];
        [tab->closeButton setFrame:closeRect];
        [tab->closeButton configure:[@"Close " stringByAppendingString:title] label:@"" selected:NO palette:pal];
        if ((NSInteger)idx == activeSlot) activeRect = slotRect;
        if ((NSInteger)idx == targetSlot) targetRect = slotRect;
    }

    CGFloat afterScroll = leadPad + m.viewportWidth + LMSpace3;
    [tabStrip->plusButton setHidden:NO];
    [tabStrip->plusButton configure:@"Open Document (Ctrl+O)" label:@"" selected:NO palette:pal];
    [tabStrip->plusButton setFrame:LMLogicalRect(stripBounds,
        NSMakeRect(MIN(MAX(0.0, stripW - trailPad - side), afterScroll), buttonY, side, side), rtl)];

    [tabStrip->allTabsButton setHidden:!showAll];
    if (showAll) {
        CGFloat allW = m.overflows ? [tabStrip->allTabsButton preferredWidthForScale:1.0] : side;
        CGFloat allX = MIN(MAX(0.0, stripW - trailPad - allW), afterScroll + side + LMSpace1);
        [tabStrip->allTabsButton setFrame:LMLogicalRect(stripBounds, NSMakeRect(allX, buttonY, allW, side), rtl)];
    }

    BOOL sameWidth = (tabStrip->lastWidth > 0 && fabs(tabStrip->lastWidth - stripW) < 0.5);
    BOOL animate = !resizingWindow && sameWidth && [window isVisible];
    [tabMark setFrame:docBounds];
    if (!NSIsEmptyRect(targetRect)) {
        [tabMark setHidden:NO];
        [tabMark selectRect:targetRect palette:pal animated:animate];
    } else {
        [tabMark setHidden:YES];
    }

    [tabStrip->tabScroll clampScrollOffset];
    BOOL shouldReveal = (activeTab != tabStrip->lastActiveTab) || (total != tabStrip->lastTabCount) ||
                        !sameWidth || (tabStrip->dropIndex >= 0);
    if (shouldReveal) {
        NSRect reveal = (tabStrip->dropIndex >= 0 && !NSIsEmptyRect(targetRect)) ? targetRect : activeRect;
        if (!NSIsEmptyRect(reveal)) {
            BOOL animReveal = animate && ((activeTab != tabStrip->lastActiveTab) || (total != tabStrip->lastTabCount));
            [tabStrip->tabScroll revealRect:reveal animated:animReveal];
        }
    }
    tabStrip->lastActiveTab = activeTab;
    tabStrip->lastTabCount = total;
    tabStrip->lastWidth = stripW;
}

- (void)moveTab:(LPPreviewTab *)item toIndex:(NSUInteger)index {
    if (!item || [self isBusyForTabs] || ![tabs containsObject:item] || index >= [tabs count]) return;
    NSUInteger cur = [tabs indexOfObjectIdenticalTo:item];
    if (cur == index) return;
    [item retain];
    [tabs removeObjectAtIndex:cur];
    [tabs insertObject:item atIndex:index];
    [item release];
    [self layoutTabs];
    [self enqueueSession];
}

- (void)moveTabLeft:(id)sender {
    (void)sender;
    if (!activeTab) return;
    NSUInteger idx = [tabs indexOfObjectIdenticalTo:activeTab];
    if (idx != NSNotFound && idx > 0) [self moveTab:activeTab toIndex:idx - 1];
}

- (void)moveTabRight:(id)sender {
    (void)sender;
    if (!activeTab) return;
    NSUInteger idx = [tabs indexOfObjectIdenticalTo:activeTab];
    if (idx != NSNotFound && idx + 1 < [tabs count]) [self moveTab:activeTab toIndex:idx + 1];
}

- (void)nextTabAction:(id)sender { (void)sender; [self cycleTab:NO]; }
- (void)previousTabAction:(id)sender { (void)sender; [self cycleTab:YES]; }

- (void)storeTab {
    if (!activeTab) return;
    if (checkpoint && [document isDirty]) [checkpoint flush:[document draft]];
    activeTab->page = currentPage;
    activeTab->origin = canvasView ? [canvasView visibleRect].origin : NSZeroPoint;
    activeTab->zoom = zoomScale;
    activeTab->floor = zoomFloor;
    activeTab->fit = fitting;
    activeTab->widthOnly = fitToWidth;
    activeTab->continuous = continuousScroll;
    activeTab->outline = thumbnailView ? [thumbnailView showOutline] : NO;
    activeTab->writer = checkpoint;
    activeTab->lock = draftLock;
    checkpoint = nil;
    draftLock = -1;
    [document invalidateAllCaches];
}

- (void)activateTab:(LPPreviewTab *)tab {
    if (!tab || tab==activeTab || operation) return;
    [self cancelPDFSearch];
    [self cancelCopy];
    [self refreshProgressIndicator];
    [self storeTab];
    pinchDocument = nil;
    activeTab = tab;
    [document release];
    document = [tab->doc retain];
    [window setRepresentedFilename:[document filePath] ?: @""];
    activeTool = LPToolSelect;
    finding = NO;
    fitting = tab->fit;
    fitToWidth = tab->widthOnly;
    continuousScroll = tab->continuous;
    zoomScale = tab->zoom;
    zoomFloor = tab->floor;
    currentPage = tab->page;
    [searchQuery release]; searchQuery = [@"" copy];
    [mutableSearchMatches removeAllObjects];
    [searchMatches release]; searchMatches = [NSArray new];
    currentMatchIndex = -1;
    [searchField setStringValue:@""];
    if (!window) {
        tab->loaded = YES;
        return;
    }
    [canvasView clearPendingCrop];
    [canvasView clearSelectedAnnotation];
    [self setStatusBanner:([document isLocked] ? @"This PDF is password-protected." : nil) isError:NO];
    if (tab->loaded) {
        checkpoint = tab->writer;
        draftLock = tab->lock;
        tab->writer = nil;
        tab->lock = -1;
        queuedRevision = [document revision];
    } else {
        tab->loaded = YES;
        [self attachDraft];
    }
    if (!LMHeaderClass()) [window setTitle:[NSString stringWithFormat:@"%@ — Preview",[document fileName]]];
    [thumbnailView setShowOutline:tab->outline];
    [sideModeSegments setSelectedIndex:tab->outline ? 1 : 0];
    [inspectorView syncControlsFromDocument];
    [inspectorView scrollPoint:NSZeroPoint];
    [self syncSubbarDisclosuresAnimated:NO];
    [self layoutMainWindow];
    [self scrollToPage:tab->page];
    if (!fitting) [canvasView scrollPoint:tab->origin];
    [window makeFirstResponder:canvasView];
    [self enqueueSession];
}

- (void)chooseTab:(id)sender {
    for (LPPreviewTab *tab in tabs) if (tab->button==sender) {
        [self activateTab:tab];
        return;
    }
}
- (void)cycleTab:(BOOL)backward {
    if ([tabs count]<2 || operation) return;
    NSUInteger index = [tabs indexOfObjectIdenticalTo:activeTab];
    [self activateTab:[tabs objectAtIndex:(index+[tabs count]+(backward?-1:1))%[tabs count]]];
}
- (void)closePreviewTab:(LPPreviewTab *)target {
    if (operation) return;
    if (![tabs count]) { [window performClose:nil]; return; }
    LPPreviewTab *victim = (target && [tabs containsObject:target]) ? target : activeTab;
    if (!victim) return;

    if (victim != activeTab && ![victim->doc isDirty]) {
        [self stopTextJobFor:victim->doc];
        if (victim->writer && ![victim->writer flush:[NSDictionary dictionary]]) {
            [self setStatusBanner:@"Your changes could not be kept. Save a copy before closing." isError:YES];
            return;
        }
        if (victim->lock >= 0) { close(victim->lock); victim->lock = -1; }
        [victim->writer release]; victim->writer = nil;
        [victim->button removeFromSuperview];
        [victim->closeButton removeFromSuperview];
        [tabs removeObjectIdenticalTo:victim];
        [self layoutMainWindow];
        [self flushSession];
        return;
    }

    if (victim != activeTab) [self activateTab:victim];
    if (![self requestCloseAll:NO]) return;
    [self stopTextJobFor:document];
    NSUInteger index = [tabs indexOfObjectIdenticalTo:activeTab];
    [self detachDraft];
    [activeTab->button removeFromSuperview];
    [activeTab->closeButton removeFromSuperview];
    activeTab = nil;
    [tabs removeObjectAtIndex:index];
    if ([tabs count]) {
        [self activateTab:[tabs objectAtIndex:MIN(index,[tabs count]-1)]];
        [self flushSession];
    } else {
        [self cancelPDFSearch];
        [self cancelCopy];
        [self refreshProgressIndicator];
        [document release];
        document = nil;
        [window setRepresentedFilename:@""];
        [window setDocumentEdited:NO];
        [self flushSession];
        [window performClose:nil];
    }
}
- (void)closeTab:(id)sender {
    LPPreviewTab *target = nil;
    for (LPPreviewTab *tab in tabs) {
        if (tab->closeButton == sender) {
            target = tab;
            break;
        }
    }
    [self closePreviewTab:target];
}
