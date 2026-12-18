// SPDX-License-Identifier: GPL-2.0-or-later
// Each inactive tab retains its own document, history, draft writer and view.
// Only the selected tab lends its writer and lock to the controller.
- (CGFloat)additionalBarHeight {
    return tabRowHeight +
        (finding && NSWidth([surface bounds])<1010 ? LMSizeHeader : 0);
}

- (void)layoutTabs {
    tabRowHeight = LMLayoutHeaderStrip(surface,tabStrip,[tabs count]>1,kHeaderH,LMSpace8,4*LMSizeTarget);
    if ([tabs count]<2) return;
    CGFloat w = [tabStrip contentSize].width;
    CGFloat width = MIN(w,MIN(264,MAX(176,floor(w/[tabs count]))));
    NSView *bar = [tabStrip documentView];
    [bar setFrameSize:NSMakeSize(MAX(w,width*[tabs count]),LMSizePanel+LMSpace1)];
    CGFloat x=0;
    NSRect selected = NSZeroRect;
    for (LPPreviewTab *tab in tabs) {
        BOOL on = tab==activeTab;
        NSString *title = [tab->doc fileName];
        [tab->button configure:[tab->doc filePath] label:title selected:on palette:LMPaletteCurrent()];
        [tab->button setTabDirty:[tab->doc isDirty]];
        [tab->button setFrame:NSMakeRect(x,4,width-LMSizeTarget,LMSizeTarget)];
        [tab->closeButton configure:[@"Close " stringByAppendingString:title] label:@"×" selected:NO palette:LMPaletteCurrent()];
        [tab->closeButton setFrame:NSMakeRect(x+width-LMSizeTarget,4,LMSizeTarget,LMSizeTarget)];
        if (on) selected = NSMakeRect(x,0,width,LMSizePanel+LMSpace1);
        x+=width;
    }
    if (!tabMark) {
        tabMark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
        [bar addSubview:tabMark];
    }
    BOOL animate = NSEqualRects([bar bounds],[tabMark frame]);
    [tabMark setFrame:[bar bounds]];
    [tabMark selectRect:selected color:LMPaletteCurrent().accentText animated:animate];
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
    [inspectorView syncControlsFromDocument];
    [inspectorView scrollPoint:NSZeroPoint];
    [self layoutMainWindow];
    [self scrollToPage:tab->page];
    if (!fitting) [canvasView scrollPoint:tab->origin];
    [window makeFirstResponder:canvasView];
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
    if ([tabs count]<=1) { [window performClose:nil]; return; }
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
    [self activateTab:[tabs objectAtIndex:MIN(index,[tabs count]-1)]];
}
