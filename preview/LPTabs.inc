// SPDX-License-Identifier: GPL-2.0-or-later
// Each inactive tab retains its own document, history, draft writer and view.
// Only the selected tab lends its writer and lock to the controller.
- (CGFloat)additionalBarHeight {
    return tabRowHeight + (findBarView ? [findBarView currentHeight] : 0);
}

- (void)layoutTabs {
    tabRowHeight = LMLayoutHeaderStrip(surface,tabStrip,[tabs count]>1,kHeaderH,LMSpace8,4*LMSizeTarget);
    if ([tabs count]<2) return;
    BOOL rtl = ([surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft) ||
        [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"];
    BOOL separate = (tabRowHeight > 0);
    CGFloat lead = separate ? LMSpace2 : 0;
    CGFloat w = MAX(1, [tabStrip contentSize].width - lead * 2);
    CGFloat width = MIN(w,MIN(264,MAX(164,floor(w/[tabs count]))));
    NSView *bar = [tabStrip documentView];
    CGFloat totalW = MAX([tabStrip contentSize].width, lead * 2 + width * [tabs count]);
    [bar setFrameSize:NSMakeSize(totalW,LMSizePanel+LMSpace1)];
    NSRect barBounds = [bar bounds];
    CGFloat x = lead;
    NSRect selected = NSZeroRect;
    LMPalette pal = LMPaletteCurrent();
    NSUInteger idx = 0, total = [tabs count];
    for (LPPreviewTab *tab in tabs) {
        BOOL on = tab==activeTab;
        BOOL dirty = [tab->doc isDirty];
        NSString *title = [tab->doc fileName];
        [tab->button setTabDirty:dirty];
        [tab->button configure:[tab->doc filePath] label:title selected:on palette:pal];
        [tab->button setToolTip:[NSString stringWithFormat:@"%@, %lu of %lu%@",
            title, (unsigned long)(idx + 1), (unsigned long)total, dirty ? @", Modified" : @""]];
        NSRect btnRect = LMLogicalRect(barBounds, NSMakeRect(x,4,width-LMSizeTarget,LMSizeTarget), rtl);
        NSRect closeRect = LMLogicalRect(barBounds, NSMakeRect(x+width-LMSizeTarget,4,LMSizeTarget,LMSizeTarget), rtl);
        [tab->button setFrame:btnRect];
        [tab->closeButton configure:[@"Close " stringByAppendingString:title] label:@"×" selected:NO palette:pal];
        [tab->closeButton setFrame:closeRect];
        if (on) selected = LMLogicalRect(barBounds, NSMakeRect(x,0,width,LMSizePanel+LMSpace1), rtl);
        x += width;
        idx++;
    }
    if (!tabMark) {
        tabMark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
        [bar addSubview:tabMark];
    }
    BOOL animate = !resizingWindow && NSEqualRects(barBounds,[tabMark frame]);
    [tabMark setFrame:barBounds];
    [tabMark selectRect:selected color:pal.accentText animated:animate];
    [bar scrollRectToVisible:selected];
}

- (void)storeTab {
    if (!activeTab) return;
    if (checkpoint && [document isDirty]) [checkpoint flush:[document draft]];
    activeTab->page = currentPage;
    activeTab->origin = [canvasView visibleRect].origin;
    activeTab->zoom = zoomScale;
    activeTab->floor = zoomFloor;
    activeTab->fit = fitting;
    activeTab->widthOnly = fitToWidth;
    activeTab->continuous = continuousScroll;
    activeTab->outline = [thumbnailView showOutline];
    activeTab->writer = checkpoint;
    activeTab->lock = draftLock;
    checkpoint = nil;
    draftLock = -1;
    [document invalidateAllCaches];
}

- (void)activateTab:(LPPreviewTab *)tab {
    if (!tab || tab==activeTab || operation) return;
    [self cancelPDFSearch];
    [self cancelPageWarmup];
    [self storeTab];
    activeTab = tab;
    [document release];
    document = [tab->doc retain];
    [window setRepresentedFilename:[document filePath]];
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
    [canvasView clearPendingCrop];
    [canvasView clearSelectedAnnotation];
    [self setStatusBanner:nil isError:NO];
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
    [self startPageWarmup];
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
- (void)closeTab:(id)sender {
    if (operation) return;
    if (![tabs count]) { [window performClose:nil]; return; }
    for (LPPreviewTab *tab in tabs) if (tab->closeButton==sender) {
        [self activateTab:tab];
        break;
    }
    if (![self requestCloseAll:NO]) return;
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
        [self cancelPageWarmup];
        [document release];
        document = nil;
        [window setRepresentedFilename:@""];
        [window setDocumentEdited:NO];
        [self flushSession];
        [window performClose:nil];
    }
}
