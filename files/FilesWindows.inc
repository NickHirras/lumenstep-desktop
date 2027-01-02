// SPDX-License-Identifier: GPL-2.0-or-later
- (CGFloat)headerHeight
{
    return LMHeaderClass() ? LMSizeHeader : 0;
}

- (BOOL)tabsVisible
{
    return [tabs count] > 1 || showTabBar;
}

- (BOOL)docksInspector
{
    NSRect bounds = [self bounds];
    return NSWidth(bounds) >= NSHeight(bounds) &&
        NSWidth(bounds) >= LMLayoutNavigationMin + LMLayoutDetailMin + Preview;
}

- (LMColumnOptions)sidebarOptions
{
    return (LMColumnOptions){ .hasNavigation = YES, .page = LMDetail,
        .navigationWidth = LMLayoutNavigationMin,
        .detailMin = LMLayoutDetailMin + ([self docksInspector] ? [self inspectorWidth] : 0) };
}

- (CGFloat)navigationWidth
{
    return NSWidth(NSIntersectionRect([self bounds], sidebarFrame));
}

- (void)repositionRename
{
    if (renamingPath && selection && [LMFSReal([selection path]) isEqual:renamingPath])
        renamingRect = [self renameFieldRectForNode:selection];
}

- (void)sidebarChanged:(BOOL)finished
{
    [self layoutControls];
    [self setNeedsDisplay:YES];
    if (finished) {
        FilesTab *tab = [self activeTab];
        if (tab && tab->viewMode != ViewColumns) tab->scrollOffset = MIN(tab->scrollOffset, [self scrollLimit]);
        [self ensureColumnVisible];
        [self revealFocus];
        [self collectionChanged];
        if ([self shouldPersist]) {
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            [defaults setFloat:sidebarPrefs.navigationWidth forKey:@"LumenFilesSidebarWidth"];
            [defaults setBool:sidebarPrefs.navigationHidden forKey:@"LumenFilesSidebarHidden"];
        }
    }
    [self repositionRename];
}

- (void)presentSidebar
{
    [self sidebarChanged:NO];
}

- (void)toggleSidebar:(id)sender
{
    if (sender != locationsButton) [locationsButton acknowledgePress];
    if (LMSinglePage([self bounds], [self sidebarOptions], YES)) {
        [self locations:sender];
        return;
    }
    sidebarPrefs.navigationHidden = !sidebarPrefs.navigationHidden;
    [self sidebarChanged:YES];
}

- (void)resetSidebar:(id)sender
{
    sidebarPrefs = (LMPanePreferences){0};
    [self sidebarChanged:YES];
}

- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished
{
    if (!resizingSidebar) {
        sidebarBeforeDrag = sidebarPrefs;
        sidebarStartWidth = [self navigationWidth];
    }
    resizingSidebar = !finished;
    CGFloat available = NSWidth([self bounds]) - [self sidebarOptions].detailMin;
    sidebarPrefs = LMTrackPane(self, self, @selector(presentSidebar), sidebarBeforeDrag, pane, sidebarStartWidth,
        delta, LMLayoutNavigationMin, MIN(LMLayoutNavigationMax, available), finished);
    [self sidebarChanged:finished && delta];
}

- (BOOL)compactBar
{
    CGFloat width = NSWidth([self bounds]);
    return width < 740 || width - [self navigationWidth] < 740 - LMLayoutNavigationMin;
}
- (CGFloat)actionBarHeight { return [self compactBar] ? 88 : LMSizeHeader; }
- (CGFloat)workTop { return [self headerHeight] + separateTabHeight; }
- (CGFloat)toolbarHeight { return [self workTop] + [self actionBarHeight]; }
- (CGFloat)reviewHeaderHeight { return LMHeaderClass() ? LMSizeHeader : [self contentTop]; }

- (CGFloat)contentStartX
{
    if (!LMViewIsRTL(self)) return [self navigationWidth];
    return [self docksInspector] ? [self inspectorWidth] : 0;
}

- (NSRect)actionBarBand
{
    CGFloat nav = [self navigationWidth];
    return LMLogicalRect([self bounds],
        NSMakeRect(nav, [self workTop], MAX(0, NSWidth([self bounds]) - nav), [self actionBarHeight]),
        LMViewIsRTL(self));
}

- (LMBarButton *)barButton:(SEL)action icon:(NSInteger)icon outlined:(BOOL)outlined
{
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button setTarget:self];
    [button setAction:action];
    if (icon >= 0) [button setIcon:icon];
    [button setOutlined:outlined];
    [self addSubview:button];
    return button;
}

- (void)chooseLocation:(NSMenuItem *)sender
{
    [[self window] makeFirstResponder:self];
    [self navigate:[sender representedObject] record:YES];
}

- (void)locations:(id)sender
{
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Places"] autorelease];
    NSCountedSet *names = [[[NSCountedSet alloc] init] autorelease];
    for (NSString *path in favoritePaths) [names addObject:[self favoriteName:path]];
    for (NSString *path in favoritePaths) {
        NSString *title = [self favoriteName:path];
        if ([names countForObject:title] > 1)
            title = [NSString stringWithFormat:@"%@ · %@", title, [self favoriteName:[path stringByDeletingLastPathComponent]]];
        id item = [menu addItemWithTitle:title action:@selector(chooseLocation:) keyEquivalent:@""];
        [item setTarget:self]; [item setRepresentedObject:path];
    }
    if (![favoritePaths containsObject:FilesRecents])
        [[menu addItemWithTitle:@"Recents" action:@selector(goRecents:) keyEquivalent:@""] setTarget:self];
    [menu addItem:[NSMenuItem separatorItem]];
    for (NSString *name in [self locationNames]) {
        if ([name isEqual:FilesConnect]) {
            [[menu addItemWithTitle:name action:@selector(connectServer:) keyEquivalent:@"k"] setTarget:self];
            continue;
        }
        id item = [menu addItemWithTitle:name action:@selector(chooseLocation:) keyEquivalent:@""];
        [item setTarget:self]; [item setRepresentedObject:favoritePath(name)];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Go to Location…" action:@selector(beginPathEdit:) keyEquivalent:@"l"] setTarget:self];
    [[menu addItemWithTitle:@"Restore Default Favorites" action:@selector(restoreFavorites:) keyEquivalent:@""] setTarget:self];
    [locationsButton showMenu:menu];
}

- (void)chooseMode:(id)sender
{
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    if ([self isBrowsingArchive]) {
        [[menu addItemWithTitle:@"Extract All" action:@selector(extractAllFromCurrentArchive:) keyEquivalent:@""] setTarget:self];
        [[menu addItemWithTitle:@"Extract to Folder…" action:@selector(presentExtractDestinationSheet:) keyEquivalent:@""] setTarget:self];
        if ([[self extractableSelectedVirtualNodes] count] > 0) {
            [[menu addItemWithTitle:@"Extract Selected" action:@selector(extractSelectedFromCurrentArchive:) keyEquivalent:@""] setTarget:self];
        }
        [menu addItem:[NSMenuItem separatorItem]];
    }
    FilesViewMode cur = [self activeTab] ? [self activeTab]->viewMode : ViewList;
    NSArray *titles = [NSArray arrayWithObjects:@"As List", @"As Icons", @"As Columns", nil];
    for (NSInteger i = 0; ![self inRecents] && i < 3; i++) {
        id item = [menu addItemWithTitle:[titles objectAtIndex:i] action:@selector(setLayout:) keyEquivalent:@""];
        [item setTarget:self];
        [item setTag:i];
        [item setState:(i == (NSInteger)cur) ? NSOnState : NSOffState];
    }
    if (![self inRecents]) [menu addItem:[NSMenuItem separatorItem]];
    if (cur == ViewGrid) {
        [self addZoomCommandsToMenu:menu];
        [menu addItem:[NSMenuItem separatorItem]];
    }
    id previewsItem = [menu addItemWithTitle:@"Show Icon Previews" action:@selector(toggleIconPreviews:) keyEquivalent:@""];
    [previewsItem setTarget:self];
    [previewsItem setState:showIconPreviews ? NSOnState : NSOffState];
    [[menu addItemWithTitle:@"Refresh" action:@selector(reloadFolder:) keyEquivalent:@"r"] setTarget:self];
    BOOL inspOpen = [self docksInspector] ? inspectorVisible : compactInspector;
    [[menu addItemWithTitle:inspOpen ? @"Hide Inspector" : @"Show Inspector" action:@selector(toggleInspector:) keyEquivalent:@"i"] setTarget:self];
    [[menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"] setTarget:self];
    [[menu addItemWithTitle:@"File Activity" action:@selector(showActivity:) keyEquivalent:@"A"] setTarget:self];
    [[menu addItemWithTitle:@"Go to Location…" action:@selector(beginPathEdit:) keyEquivalent:@"l"] setTarget:self];
    [[menu addItemWithTitle:([self inRecents] ? @"Search Recents" : @"Search This Folder") action:@selector(searchFolder:) keyEquivalent:@"f"] setTarget:self];
    if (![self inRecents]) [[menu addItemWithTitle:@"Search Subfolders" action:@selector(searchSubfolders:) keyEquivalent:@"F"] setTarget:self];
    [modeButton showMenu:menu];
}

- (void)layoutTabStripForWidth:(CGFloat)w animated:(BOOL)animated
{
    BOOL vis = [self tabsVisible];
    BOOL rtl = LMViewIsRTL(self);
    LMPalette p = LMPaletteCurrent();

    if (LMHeaderClass()) {
        CGFloat minHeaderW = LMTabStripHeaderMinimum([tabs count], 80.0, 1.0, separateTabHeight > 0);
        separateTabHeight = LMLayoutHeaderStrip(self, tabStrip, vis, LMSizeHeader, 36, minHeaderW);
    } else {
        separateTabHeight = vis ? 36 : 0;
        [tabStrip setHidden:!vis];
        if (vis) [tabStrip setFrame:NSMakeRect(0, 0, w, 36)];
    }
    if (!vis) return;

    [tabStrip syncTabs:tabs activeIndex:activeTabIndex palette:p rtl:rtl animated:animated];
}

- (void)layoutInspectorControlsForWidth:(CGFloat)w height:(CGFloat)h palette:(LMPalette)p rtl:(BOOL)rtl
{
    CGFloat iw = [self inspectorWidth];
    BOOL open = iw > 1;
    [inspectorControlsClip setHidden:!open];
    if (!open) return;

    CGFloat top = [self contentTop];
    CGFloat paneH = MAX(0, h - top - Footer);
    NSRect openFrame = LMLogicalRect([self bounds], NSMakeRect(w - Preview, top, Preview, paneH), rtl);
    NSRect visFrame = LMLogicalRect([self bounds], NSMakeRect(w - iw, top, iw, paneH), rtl);
    [inspectorControlsClip setFrame:visFrame];
    [inspectorControlsClip setBoundsOrigin:NSMakePoint(rtl ? (Preview - iw) : 0, 0)];
    BOOL accepting = ([self docksInspector] ? inspectorVisible : compactInspector) && iw >= Preview - 2;
    [inspectorControlsClip setAcceptingInput:accepting];
    NSUInteger selCount = [[collection selectedKeys] count];
    [revealButton setHidden:YES];
    if (selCount > 1 || ([self inRecents] && !selection)) {
        [inspectorQuickLookButton setHidden:YES];
        [inspectorOpenWithButton setHidden:YES];
        [inspectorFavoriteButton setHidden:YES];
        [inspectorDeleteButton setHidden:YES];
        if ([self inRecents]) { [inspectorArchiveButton setHidden:YES]; return; }
        NSString *multiArcTitle = nil;
        NSString *multiArcTip = nil;
        BOOL multiPrimary = NO;
        if ([self isBrowsingArchive] && [[self extractableSelectedVirtualNodes] count] > 1) {
            multiArcTitle = [NSString stringWithFormat:@"Extract %lu Items", (unsigned long)selCount];
            multiArcTip = @"Extract Selected Items from Archive";
            multiPrimary = YES;
        } else if ([[self extractableSelectedArchiveFiles] count] == selCount) {
            multiArcTitle = [NSString stringWithFormat:@"Extract %lu Archives", (unsigned long)selCount];
            multiArcTip = @"Extract Selected Archives";
            multiPrimary = YES;
        } else if ([[self compressibleSelectedPaths] count] == selCount) {
            multiArcTitle = [NSString stringWithFormat:@"Compress %lu Items", (unsigned long)selCount];
            multiArcTip = @"Create ZIP Archive of Selected Items";
            multiPrimary = NO;
        }
        if (multiArcTitle && paneH >= 320) {
            CGFloat ay = MIN(paneH - 44, 435);
            [inspectorArchiveButton setHidden:NO];
            [inspectorArchiveButton setPrimary:multiPrimary];
            [inspectorArchiveButton setOutlined:!multiPrimary];
            [inspectorArchiveButton setIcon:LMIconArchive];
            [inspectorArchiveButton setFrame:NSMakeRect(16, ay, Preview - 32, 32)];
            [inspectorArchiveButton configure:multiArcTip label:multiArcTitle selected:NO palette:p];
        } else {
            [inspectorArchiveButton setHidden:YES];
        }
        return;
    }

    BOOL browsingArc = [self isBrowsingArchive];
    BOOL showReveal = [self inRecents] && selection;
    BOOL selectedDiskArc = (!showReveal && !browsingArc && selection && [selection isArchive]);
    BOOL selectedImage = !showReveal && [self writableDiskImage] != nil;
    BOOL showArchiveBtn = browsingArc || selectedDiskArc || selectedImage;
    NSString *pinTarget = [self pinnableFolderPath];
    BOOL showPin = (!selection || [selection isDirectory]) && pinTarget != nil;
    NSString *defAppName = nil;
    NSArray *openWithHandlers = nil;
    if (selection && ![selection isDirectory] && !browsingArc) {
        NSString *ctype = filesContentTypeForNode(selection);
        if ([ctype length]) openWithHandlers = filesHandlersForContentType(ctype, NULL, &defAppName);
    }
    BOOL showOpenWith = [openWithHandlers count] > 0;
    BOOL inTrash = isTrashDirectory([self currentPath]);
    BOOL canDeletePerm = inTrash && selection && ![selection isLink] && !isProtectedItemPath([selection path]);
    NSUInteger buttonCount = 1 + (showReveal ? 1 : 0) + (showArchiveBtn ? 1 : 0) + (showOpenWith ? 1 : 0) + (showPin ? 1 : 0) + (canDeletePerm ? 1 : 0);
    CGFloat stackH = buttonCount * 32 + (buttonCount - 1) * 6;
    CGFloat maxY = paneH - stackH - 12;
    CGFloat startY = MIN(maxY, 435);
    if (startY < 180 || startY + stackH > paneH - 8) {
        [inspectorQuickLookButton setHidden:YES];
        [inspectorArchiveButton setHidden:YES];
        [inspectorOpenWithButton setHidden:YES];
        [inspectorFavoriteButton setHidden:YES];
        [inspectorDeleteButton setHidden:YES];
        return;
    }

    CGFloat bx = 16, bw = Preview - 32;
    BOOL isMedia = selection && ![selection isDirectory] && isMediaExtension(extension(selection));
    [inspectorQuickLookButton setHidden:NO];
    [inspectorQuickLookButton setIcon:isMedia ? LMIconPlay : LMIconSearch];
    [inspectorQuickLookButton setFrame:NSMakeRect(bx, startY, bw, 32)];
    [inspectorQuickLookButton configure:@"Quick Look (Space)" label:@"Quick Look"
                               selected:(previewWindow && [previewWindow isVisible]) palette:p];
    startY += 38;

    if (showReveal) {
        [revealButton setHidden:NO];
        [revealButton setFrame:NSMakeRect(bx, startY, bw, 32)];
        [revealButton configure:@"Reveal in Folder (Alt+Up)" label:@"Reveal in Folder" selected:NO palette:p];
        startY += 38;
    }

    [inspectorArchiveButton setHidden:!showArchiveBtn];
    if (showArchiveBtn) {
        NSString *arcLabel = nil;
        NSString *arcTip = nil;
        if (browsingArc) {
            arcLabel = selection ? @"Extract Selected" : @"Extract All";
            arcTip = selection ? @"Extract Selected Entry from Archive" : @"Extract Entire Archive";
        } else if (selectedImage) {
            arcLabel = @"Write to Drive…";
            arcTip = @"Write This Image to a USB Drive or Disc";
        } else {
            NSString *parentDir = LMFSReal([[selection path] stringByDeletingLastPathComponent]);
            BOOL writable = [self isWritableExtractionDirectory:parentDir];
            arcLabel = writable ? @"Extract Here" : @"Extract to Folder…";
            arcTip = writable ? @"Extract Archive into Current Folder" : @"Choose Folder to Extract Archive";
        }
        [inspectorArchiveButton setPrimary:browsingArc];
        [inspectorArchiveButton setOutlined:!browsingArc];
        [inspectorArchiveButton setIcon:selectedImage ? LMIconDrive : LMIconArchive];
        [inspectorArchiveButton setFrame:NSMakeRect(bx, startY, bw, 32)];
        [inspectorArchiveButton configure:arcTip label:arcLabel selected:NO palette:p];
        startY += 38;
    }

    [inspectorOpenWithButton setHidden:!showOpenWith];
    if (showOpenWith) {
        NSString *owLabel = [defAppName length] ? [NSString stringWithFormat:@"Opens with %@", defAppName] : @"Always Open With…";
        NSString *owTip = [defAppName length]
            ? [NSString stringWithFormat:@"Default application: %@ (click to change)", defAppName]
            : @"Choose default application for this file type";
        [inspectorOpenWithButton setFrame:NSMakeRect(bx, startY, bw, 32)];
        [inspectorOpenWithButton configure:owTip label:owLabel selected:NO palette:p];
        startY += 38;
    }

    [inspectorFavoriteButton setHidden:!showPin];
    if (showPin) {
        BOOL pinned = [favoritePaths containsObject:pinTarget];
        inspectorFavoriteButton->starFilled = pinned;
        [inspectorFavoriteButton setFrame:NSMakeRect(bx, startY, bw, 32)];
        NSString *pinLabel = pinned ? @"Remove from Favorites" : @"Add to Favorites";
        [inspectorFavoriteButton configure:[pinLabel stringByAppendingString:@" (Ctrl+D)"]
                                     label:pinLabel selected:pinned palette:p];
        startY += 38;
    }

    [inspectorDeleteButton setHidden:!canDeletePerm];
    if (canDeletePerm) {
        [inspectorDeleteButton setFrame:NSMakeRect(bx, startY, bw, 32)];
        [inspectorDeleteButton configure:@"Delete Permanently" label:@"Delete Permanently…" selected:NO palette:p];
    }
    (void)openFrame;
}

- (void)layoutControls
{
    if (!searchField || ![tabs count]) return;
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    BOOL rtl = LMViewIsRTL(self);
    BOOL sizeChanged = fabs(w - previousWidth) > 0.5;
    LMPalette p = LMPaletteCurrent();

    // Retain the full navigation frame as it slides offscreen. Only the
    // exposed part takes space from the file browser and its action bar.
    LMColumnOptions options = [self sidebarOptions];
    options.rtl = rtl;
    sidebarFrame = LMAnimatedColumns(self, self, @selector(presentSidebar), bounds, options, sidebarPrefs, YES).navigation;
    [self layoutTabStripForWidth:w animated:!sizeChanged];

    FilesTab *tab = [self activeTab];
    FilesViewMode mode = tab ? tab->viewMode : ViewList;
    BOOL narrow = [self compactBar];
    NSRect band = [self actionBarBand];
    NSString *query = [searchField stringValue] ?: @"";
    BOOL hasQuery = [query length] > 0;
    BOOL inTrash = isTrashDirectory([self currentPath]);
    BOOL inArchive = [self isBrowsingArchive];
    NSString *curReal = resolveBrowsePath([self currentPath]);
    BOOL canBack = [self lumenNavigationTitle:-1 at:NSZeroPoint] != nil;
    BOOL canFwd = [self lumenNavigationTitle:1 at:NSZeroPoint] != nil;
    BOOL recents = [self inRecents];
    BOOL canUp = recents ? [[collection selectedKeys] count] == 1 : ![curReal isEqual:(remoteRoot([self currentPath]) ?: navigationRoot())];

    [locationButton setIcon:recents ? LMIconHistory : inArchive ? LMIconArchive : LMIconFolder];
    pathContainer->leadIcon = inArchive ? LMIconArchive : LMIconFolder;

    [backButton setEnabled:canBack];
    [forwardButton setEnabled:canFwd];
    [upButton setEnabled:canUp];
    [backButton configure:@"Back (Alt+Left)" label:@"" selected:NO palette:p];
    [forwardButton configure:@"Forward (Alt+Right)" label:@"" selected:NO palette:p];
    [upButton configure:(recents ? @"Reveal in Folder (Alt+Up)" : @"Enclosing Folder (Alt+Up)") label:@"" selected:NO palette:p];

    FilesActivity *job = [FilesActivity shared];
    BOOL hasLiveJob = (job->registration != nil);
    BOOL jobAttention = !hasLiveJob && [job canRetry];
    BOOL inspOpen = ([self docksInspector]) ? inspectorVisible : compactInspector;

    [newTabButton configure:@"New Tab (Ctrl+T)" label:@"" selected:NO palette:p];
    [activityButton configure:jobAttention ? @"File Activity — Retry Available (Ctrl+Shift+A)" : @"File Activity (Ctrl+Shift+A)"
                        label:@"" selected:(hasLiveJob || jobAttention) palette:p];
    [inspectorButton configure:inspOpen ? @"Hide Inspector (Ctrl+I)" : @"Show Inspector (Ctrl+I)"
                         label:@"" selected:inspOpen palette:p];

    searchContainer->palette = p;
    searchContainer->focused = ([searchField currentEditor] != nil);
    searchContainer->hasError = NO;
    NSString *wantPlaceholder = recents ? @"Search Recents" : (tab && tab->searchRecursive) ? @"Search subfolders" : @"Search";
    if (![searchField currentEditor] && ![[[searchField cell] placeholderString] isEqual:wantPlaceholder]) {
        [[searchField cell] setPlaceholderString:wantPlaceholder];
    }

    pathContainer->palette = p;
    pathContainer->focused = ([pathField currentEditor] != nil) || pathEditing;
    pathContainer->hasError = pathEditError;

    BOOL places = LMSinglePage(bounds, [self sidebarOptions], YES);
    BOOL shown = !places && !sidebarPrefs.navigationHidden;
    CGFloat switchW = places ? 86 : LMSizeTarget;
    [locationsButton setIcon:places ? LMIconFolder : LMIconSidebarLeading];
    [locationsButton configure:places ? @"Places (Ctrl+B)" : shown ? @"Hide Sidebar (Ctrl+B)" : @"Show Sidebar (Ctrl+B)"
                         label:places ? @"Places" : @"" selected:shown palette:p];
    if (narrow) {
        [viewSegments setHidden:YES];
        [scopeSegments setHidden:YES];
        [newTabButton setHidden:YES];
        [activityButton setHidden:YES];
        [inspectorButton setHidden:YES];
        [copyLocationButton setHidden:YES];
        [restoreTrashButton setHidden:YES];
        [emptyTrashButton setHidden:YES];
        [extractArchiveButton setHidden:YES];

        CGFloat y1 = NSMinY(band) + 8;
        CGFloat y2 = NSMinY(band) + 48;
        CGFloat x = NSMinX(band) + 8;
        [locationsButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, switchW, LMSizeControl), rtl)];
        x += switchW + LMSpace1;
        [backButton setHidden:NO];
        [forwardButton setHidden:NO];
        [upButton setHidden:NO];
        [backButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, 32, LMSizeControl), rtl)];
        [forwardButton setFrame:LMLogicalRect(band, NSMakeRect(x + 36, y1, 32, LMSizeControl), rtl)];
        [upButton setFrame:LMLogicalRect(band, NSMakeRect(x + 72, y1, 32, LMSizeControl), rtl)];
        x += 108;

        [modeButton setHidden:NO];
        LMIcon modeIcon = (mode == ViewGrid) ? LMIconGrid : (mode == ViewColumns ? LMIconColumns : LMIconList);
        NSString *modeTitle = (mode == ViewGrid) ? @"Icons" : (mode == ViewColumns ? @"Columns" : @"List");
        [modeButton setIcon:modeIcon];
        [modeButton configure:@"View and Search Options" label:modeTitle selected:NO palette:p];
        CGFloat modeX = NSMaxX(band) - 8 - 88;
        [modeButton setFrame:LMLogicalRect(band, NSMakeRect(modeX, y1, 88, LMSizeControl), rtl)];

        CGFloat locAvail = modeX - 6 - x;
        BOOL showCompactLoc = !pathEditing && locAvail >= 76;
        [locationButton setHidden:!showCompactLoc];
        if (showCompactLoc) {
            NSString *folderTitle = placeTitle([self currentPath]) ?: @"Files";
            [locationButton configure:[NSString stringWithFormat:@"%@ — Edit Location (Ctrl+L)", [self currentPath]]
                                label:folderTitle selected:NO palette:p];
            [locationButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, locAvail, LMSizeControl), rtl)];
        }

        [searchContainer setHidden:pathEditing];
        [pathContainer setHidden:!pathEditing];
        [pathGoButton setHidden:!pathEditing];
        [pathCancelButton setHidden:!pathEditing];
        if (pathEditing) {
            CGFloat cancelX = NSMaxX(band) - 8 - 32;
            CGFloat goX = cancelX - 4 - 48;
            CGFloat boxW = MAX(80, goX - 6 - (NSMinX(band) + 8));
            CGFloat nudge = LMReducedMotion() ? 0 : round(pathErrorSpring.value);
            [pathContainer setFrame:LMLogicalRect(band, NSMakeRect(NSMinX(band) + 8 + nudge, y2, boxW, LMSizeControl), rtl)];
            [pathContainer layoutField:pathField actionButton:pathCopyButton showAction:YES rtl:rtl];
            [pathCopyButton configure:@"Copy Path" label:@"" selected:NO palette:p];
            [pathGoButton configure:@"Go to Location" label:@"Go" selected:NO palette:p];
            [pathCancelButton configure:@"Cancel Location Edit (Esc)" label:@"" selected:NO palette:p];
            [pathGoButton setFrame:LMLogicalRect(band, NSMakeRect(goX, y2, 48, LMSizeControl), rtl)];
            [pathCancelButton setFrame:LMLogicalRect(band, NSMakeRect(cancelX, y2, 32, LMSizeControl), rtl)];
        } else {
            [searchContainer setFrame:LMLogicalRect(band, NSMakeRect(NSMinX(band) + 8, y2, MAX(80, NSWidth(band) - 16), LMSizeControl), rtl)];
            [searchContainer layoutField:searchField actionButton:clearSearchButton showAction:hasQuery rtl:rtl];
            [clearSearchButton configure:@"Clear Search (Esc)" label:@"" selected:NO palette:p];
        }
    } else {
        [modeButton setHidden:YES];
        CGFloat y = NSMinY(band) + 8;
        CGFloat bx = NSMinX(band) + 12;
        [backButton setHidden:NO];
        [forwardButton setHidden:NO];
        [upButton setHidden:NO];
        [backButton setFrame:LMLogicalRect(band, NSMakeRect(bx, y, 32, LMSizeControl), rtl)];
        [forwardButton setFrame:LMLogicalRect(band, NSMakeRect(bx + 36, y, 32, LMSizeControl), rtl)];
        [upButton setFrame:LMLogicalRect(band, NSMakeRect(bx + 72, y, 32, LMSizeControl), rtl)];
        CGFloat leadEnd = bx + 112;
        [locationsButton setFrame:LMLogicalRect(band, NSMakeRect(leadEnd, y, switchW, LMSizeControl), rtl)];
        leadEnd += switchW + LMSpace1;

        if (pathEditing) {
            [locationButton setHidden:YES];
            [copyLocationButton setHidden:YES];
            [scopeSegments setHidden:YES];
            [viewSegments setHidden:YES];
            [newTabButton setHidden:YES];
            [activityButton setHidden:YES];
            [inspectorButton setHidden:YES];
            [restoreTrashButton setHidden:YES];
            [emptyTrashButton setHidden:YES];
            [searchContainer setHidden:YES];

            [pathContainer setHidden:NO];
            [pathGoButton setHidden:NO];
            [pathCancelButton setHidden:NO];
            CGFloat cancelX = NSMaxX(band) - 12 - 32;
            CGFloat goX = cancelX - 6 - 52;
            CGFloat boxW = MAX(100, goX - 8 - leadEnd);
            CGFloat nudge = LMReducedMotion() ? 0 : round(pathErrorSpring.value);
            [pathContainer setFrame:LMLogicalRect(band, NSMakeRect(leadEnd + nudge, y, boxW, LMSizeControl), rtl)];
            [pathContainer layoutField:pathField actionButton:pathCopyButton showAction:YES rtl:rtl];
            [pathCopyButton configure:@"Copy Path" label:@"" selected:NO palette:p];
            [pathGoButton configure:@"Go to Location" label:@"Go" selected:NO palette:p];
            [pathCancelButton configure:@"Cancel Location Edit (Esc)" label:@"" selected:NO palette:p];
            [pathGoButton setFrame:LMLogicalRect(band, NSMakeRect(goX, y, 52, LMSizeControl), rtl)];
            [pathCancelButton setFrame:LMLogicalRect(band, NSMakeRect(cancelX, y, 32, LMSizeControl), rtl)];
        } else {
            [pathContainer setHidden:YES];
            [pathGoButton setHidden:YES];
            [pathCancelButton setHidden:YES];
            [searchContainer setHidden:NO];
            [newTabButton setHidden:NO];
            [activityButton setHidden:NO];
            [inspectorButton setHidden:NO];

            CGFloat rx = NSMaxX(band) - 12;
            CGFloat available = NSWidth(band) + LMLayoutNavigationMin;
            CGFloat searchW = available >= 980 ? 192 : (available >= 840 ? 160 : 136);
            rx -= searchW;
            [searchContainer setFrame:LMLogicalRect(band, NSMakeRect(rx, y, searchW, LMSizeControl), rtl)];
            [searchContainer layoutField:searchField actionButton:clearSearchButton showAction:hasQuery rtl:rtl];
            [clearSearchButton configure:@"Clear Search (Esc)" label:@"" selected:NO palette:p];
            rx -= 8;

            rx -= 32;
            [inspectorButton setFrame:LMLogicalRect(band, NSMakeRect(rx, y, 32, LMSizeControl), rtl)];
            rx -= 4;
            rx -= 32;
            [activityButton setFrame:LMLogicalRect(band, NSMakeRect(rx, y, 32, LMSizeControl), rtl)];
            rx -= 4;
            rx -= 32;
            [newTabButton setFrame:LMLogicalRect(band, NSMakeRect(rx, y, 32, LMSizeControl), rtl)];
            rx -= 8;

            BOOL showTrashBtns = inTrash && (rx - leadEnd >= 350);
            [emptyTrashButton setHidden:!showTrashBtns];
            [restoreTrashButton setHidden:!showTrashBtns];
            if (showTrashBtns) {
                [emptyTrashButton setEnabled:[self trashHoldsAnything:[self currentPath]]];
                [restoreTrashButton setEnabled:selection != nil];
                [emptyTrashButton configure:@"Empty Trash" label:@"Empty Trash…" selected:NO palette:p];
                [restoreTrashButton configure:@"Restore Selected from Trash" label:@"Restore" selected:NO palette:p];
                rx -= 130;
                [emptyTrashButton setFrame:LMLogicalRect(band, NSMakeRect(rx, y, 130, LMSizeControl), rtl)];
                rx -= 6;
                rx -= 92;
                [restoreTrashButton setFrame:LMLogicalRect(band, NSMakeRect(rx, y, 92, LMSizeControl), rtl)];
                rx -= 8;
            }

            BOOL showArchiveBtn = !inTrash && inArchive && (rx - leadEnd >= 270);
            [extractArchiveButton setHidden:!showArchiveBtn];
            if (showArchiveBtn) {
                CGFloat splitW = 148;
                [extractArchiveButton setEnabled:YES];
                [extractArchiveButton configure:@"Extract All" label:@"Extract All" menuLabel:@"Extract Options" palette:p];
                rx -= splitW;
                [extractArchiveButton setFrame:LMLogicalRect(band, NSMakeRect(rx, y, splitW, LMSizeControl), rtl)];
                rx -= 8;
            }

            BOOL canShowScope = !recents && hasQuery && !remoteRoot([self currentPath]) && (rx - leadEnd >= 290);
            BOOL fullViewLabels = (w >= 1020) && !canShowScope && !showTrashBtns && !showArchiveBtn && (rx - leadEnd >= 380);
            CGFloat segW = fullViewLabels ? 270 : 108;
            NSInteger targetSeg = segmentIndexForViewMode(mode);
            [viewSegments setHidden:recents];
            [viewSegments setSymbolSize:fullViewLabels ? 15 : 16 aboveTitle:NO];
            if (!recents) rx -= segW;
            [viewSegments setFrame:LMLogicalRect(band, NSMakeRect(rx, y, segW, LMSizeControl), rtl)];
            if ([viewSegments selectedIndex] != targetSeg) [viewSegments setSelectedIndex:targetSeg];
            NSArray *segNames = [NSArray arrayWithObjects:@"Icons (Ctrl+2)", @"List (Ctrl+1)", @"Columns (Ctrl+3)", nil];
            NSArray *segLabels = [NSArray arrayWithObjects:@"Icons", @"List", @"Columns", nil];
            for (NSInteger s = 0; s < 3; s++) {
                LMBarButton *sb = (LMBarButton *)[viewSegments buttonAtIndex:s];
                [sb configure:[segNames objectAtIndex:s]
                        label:fullViewLabels ? [segLabels objectAtIndex:s] : @""
                     selected:(s == targetSeg) palette:p];
            }
            [viewSegments setNeedsDisplay:YES];
            rx -= 8;

            [scopeSegments setHidden:!canShowScope];
            if (canShowScope) {
                NSInteger scopeIdx = (tab && tab->searchRecursive) ? 1 : 0;
                rx -= 168;
                [scopeSegments setFrame:LMLogicalRect(band, NSMakeRect(rx, y, 168, LMSizeControl), rtl)];
                if ([scopeSegments selectedIndex] != scopeIdx) [scopeSegments setSelectedIndex:scopeIdx];
                [(LMBarButton *)[scopeSegments buttonAtIndex:0] configure:@"Search This Folder (Ctrl+F)"
                    label:@"This Folder" selected:(scopeIdx == 0) palette:p];
                [(LMBarButton *)[scopeSegments buttonAtIndex:1] configure:@"Search Subfolders (Ctrl+Shift+F)"
                    label:@"Subfolders" selected:(scopeIdx == 1) palette:p];
                [scopeSegments setNeedsDisplay:YES];
                rx -= 8;
            }

            CGFloat availLoc = rx - leadEnd;
            BOOL showCopy = !recents && availLoc >= 124;
            CGFloat maxLocW = MAX(56, availLoc - (showCopy ? 36 : 0));
            NSString *folderTitle = placeTitle([self currentPath]) ?: @"Files";
            if (maxLocW < 110 && [[self currentPath] isEqual:driveRoot([self currentPath])]) {
                folderTitle = @"Drive";
            }
            CGFloat textW = ceil([folderTitle sizeWithAttributes:
                [NSDictionary dictionaryWithObject:LMFont(13.5, YES) forKey:NSFontAttributeName]].width);
            CGFloat locW = MIN(maxLocW, MAX(84, textW + 46));
            [locationButton setHidden:availLoc < 52];
            [locationButton configure:[NSString stringWithFormat:@"%@ — Edit Location (Ctrl+L)", [self currentPath]]
                                label:folderTitle selected:NO palette:p];
            [locationButton setFrame:LMLogicalRect(band, NSMakeRect(leadEnd, y, locW, LMSizeControl), rtl)];

            [copyLocationButton setHidden:!showCopy];
            if (showCopy) {
                [copyLocationButton configure:@"Copy Folder Path (Ctrl+Shift+C)" label:@"" selected:NO palette:p];
                [copyLocationButton setFrame:LMLogicalRect(band, NSMakeRect(leadEnd + locW + 4, y, 32, LMSizeControl), rtl)];
            }
        }
    }

    // List columns button ("List Columns" accessible name preserved for AT-SPI tests).
    BOOL showColBtn = !recents && (mode == ViewList) && ([self docksInspector] || !compactInspector);
    [columnButton setHidden:!showColBtn];
    if (showColBtn) {
        CGFloat colX = rtl ? [self contentStartX] : ([self contentStartX] + [self bodyWidth] - LMSizeTarget);
        [columnButton setFrame:NSMakeRect(colX, [self contentTop], LMSizeTarget, LMSizeTarget)];
        [columnButton setIcon:LMIconEllipsis];
        [columnButton configure:@"List Columns" label:@"" selected:NO palette:p];
    }

    // Directory-load wavy progress bar tucked along the action bar seam (zero layout shift).
    CGFloat contentX = [self contentStartX], contentW = [self bodyWidth];
    [directoryProgress setFrame:NSMakeRect(contentX + 12, [self contentTop] - LMSizeProgressHeight * 0.5,
                                           MAX(48, contentW - 24), LMSizeProgressHeight)];

    // Footer inline transfer wavy progress + Cancel button when a background transfer is live.
    CGFloat footY = h - Footer;
    NSRect footerBand = LMLogicalRect(bounds, NSMakeRect([self navigationWidth], footY, MAX(0, w - [self navigationWidth]), Footer), rtl);
    // A file being opened can be stopped from the same place as a transfer.
    BOOL stoppable = !hasLiveJob && (connecting || (openingShown && opening));
    [footerCancelButton setHidden:!hasLiveJob && !stoppable];
    [footerCancelButton setAction:stoppable ? (connecting ? @selector(stopServer:) : @selector(stopOpening:)) : @selector(cancelTransfer:)];
    [self layoutWaitingControls:p];
    if (stoppable) {
        CGFloat cancelW = 68;
        [footerCancelButton configure:connecting ? @"Stop Connecting" : @"Stop Opening" label:@"Stop" selected:NO palette:p];
        [footerCancelButton setEnabled:YES];
        [footerCancelButton setFrame:LMLogicalRect(footerBand,
            NSMakeRect(NSMaxX(footerBand) - 10 - cancelW, footY + 4, cancelW, Footer - 8), rtl)];
        filesLogButton(@"Stop", footerCancelButton);
    }
    if (hasLiveJob) {
        CGFloat cancelW = 68;
        CGFloat cx = NSMaxX(footerBand) - 10 - cancelW;
        [footerCancelButton configure:@"Cancel Transfer" label:job->stopping ? @"Stopping" : @"Cancel" selected:NO palette:p];
        [footerCancelButton setEnabled:!job->stopping];
        [footerCancelButton setFrame:LMLogicalRect(footerBand, NSMakeRect(cx, footY + 4, cancelW, Footer - 8), rtl)];
        CGFloat progW = MIN(124, MAX(48, NSWidth(footerBand) * 0.22));
        [transferProgress setFrame:LMLogicalRect(footerBand,
            NSMakeRect(cx - 8 - progW, footY + round((Footer - LMSizeProgressHeight) * 0.5), progW, LMSizeProgressHeight), rtl)];
    }

    [self layoutInspectorControlsForWidth:w height:h palette:p rtl:rtl];
    [self updateScrollers];
    NSRect area = NSMakeRect(0, [self workTop], w, MAX(0, h - [self workTop]));
    if (!places && !shown) [sidebarDivider placeFoldedInBounds:area rtl:rtl];
    else {
        NSRect side = [self sidebarRect];
        [sidebarDivider placeAt:rtl ? NSMinX(side) : NSMaxX(side) inBounds:area rtl:rtl visible:shown];
    }
    [self rebuildKeyViewLoop];
    previousWidth = w;
}

- (void)rebuildKeyViewLoop
{
    if (![self window] || pathEditing || renamingPath || LMWindowHasActiveSheet([self window])) return;
    NSArray *candidates = [NSArray arrayWithObjects:
        locationsButton, backButton, forwardButton, upButton,
        locationButton, copyLocationButton,
        ![scopeSegments isHidden] ? (id)[scopeSegments selectedButton] : (id)[NSNull null],
        ![viewSegments isHidden] ? (id)[viewSegments selectedButton] : (id)[NSNull null],
        modeButton, newTabButton, activityButton, inspectorButton,
        ![extractArchiveButton isHidden] ? (id)[extractArchiveButton primaryButton] : (id)[NSNull null],
        ![extractArchiveButton isHidden] ? (id)[extractArchiveButton menuButton] : (id)[NSNull null],
        restoreTrashButton, emptyTrashButton,
        searchField, clearSearchButton,
        self, columnButton,
        inspectorQuickLookButton, revealButton, inspectorArchiveButton, inspectorOpenWithButton, inspectorFavoriteButton, inspectorDeleteButton,
        waitingRetryButton, waitingBackButton, footerCancelButton, nil];
    NSView *first = nil, *prev = nil;
    for (id item in candidates) {
        if (item == [NSNull null]) continue;
        NSView *v = (NSView *)item;
        if ([v isHiddenOrHasHiddenAncestor]) continue;
        if ([v isKindOfClass:[NSControl class]] && ![(NSControl *)v isEnabled]) continue;
        if (!first) first = v;
        if (prev) [prev setNextKeyView:v];
        prev = v;
    }
    if (prev && first) [prev setNextKeyView:first];
}

- (void)seatFocus:(NSNotification *)note
{
    if ([[note object] integerValue] == [[self window] windowNumber] && [[self window] windowNumber] > 0)
        [self consumeReveal];
}

- (void)consumeReveal
{
    if (!getenv("LUMEN_DESKTOP") || pathEditing || renamingPath || LMWindowHasActiveSheet([self window])) return;
    NSDictionary *env = [[NSProcessInfo processInfo] environment];
    NSString *runtime = [env objectForKey:@"LUMEN_RUN"] ?: [env objectForKey:@"XDG_RUNTIME_DIR"];
    if (![runtime isAbsolutePath]) return;
    NSString *request = [runtime stringByAppendingPathComponent:@"lumen-reveal.json"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (!LMFSExists(request, NULL)) return;
    NSData *data = [NSData dataWithContentsOfFile:request];
    if (!data || ![fm removeItemAtPath:request error:NULL]) return;
    id entry = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![entry isKindOfClass:[NSDictionary class]]) return;
    NSString *target = [entry objectForKey:@"path"];
    NSNumber *stamp = [entry objectForKey:@"time"];
    if (![stamp isKindOfClass:[NSNumber class]] || fabs([[NSDate date] timeIntervalSince1970]-[stamp doubleValue]) > 10 ||
        ![target isKindOfClass:[NSString class]] || ![target isAbsolutePath]) return;
    // On a place that has not said yet it is shown in its folder, which says how the wait stands.
    BOOL directory = NO, late = LMFSUnknown(target);
    if (!isInsideRoot(target) || (!late && !LMFSExists(target, &directory))) {
        [self showStatus:@"File unavailable in this workspace"];
        return;
    }
    if (directory) {
        [self openTargets:[NSArray arrayWithObject:target] action:nil reuseInitialTab:NO animatedInspector:YES];
        return;
    }
    [self revealFile:target];
}

+ (FilesDemo *)demoInWindow:(NSWindow *)win
{
    if (!win) return nil;
    NSView *content = [win contentView];
    if ([content isKindOfClass:[NSScrollView class]])
        content = [[[(NSScrollView *)content documentView] subviews] firstObject];
    for (NSView *child in [content subviews]) {
        if ([child isKindOfClass:[FilesDemo class]]) return (FilesDemo *)child;
    }
    return nil;
}

+ (FilesDemo *)bestWindow
{
    FilesDemo *demo = [self demoInWindow:[NSApp keyWindow]];
    if (demo) return demo;
    for (NSWindow *win in [NSApp orderedWindows]) {
        if ([win isVisible] && ![win isMiniaturized]) {
            demo = [self demoInWindow:win];
            if (demo) return demo;
        }
    }
    for (NSWindow *win in [NSApp windows]) {
        if ([win isVisible] && ![win isMiniaturized]) {
            demo = [self demoInWindow:win];
            if (demo) return demo;
        }
    }
    for (NSWindow *win in [NSApp windows]) {
        if ([win isMiniaturized]) {
            demo = [self demoInWindow:win];
            if (demo) return demo;
        }
    }
    return nil;
}

// Keep the header, compact search row, list and footer above a docked
// keyboard in landscape. Open Beside must use the same floor as the window.
static NSSize filesMinimumWindowSize(void)
{
    return NSMakeSize(LMLayoutCompactMin, 360);
}

+ (FilesDemo *)createDocumentWindowWithSize:(NSSize)size template:(FilesDemo *)source
{
    NSWindow *window = [[LMDocumentWindow alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:YES];
    [window setTitle:@"Files"];
    [window setContentMinSize:filesMinimumWindowSize()];
    [window setResizeIncrements:NSMakeSize(1, 1)];
    [window setAcceptsMouseMovedEvents:YES];
    NSView *root = [window contentView];
    FilesDemo *view = [[[FilesDemo alloc] initWithFrame:[root bounds] secondary:(source != nil)] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    if (source) {
        [view->favoritePaths release];
        view->favoritePaths = [source->favoritePaths retain];
        view->showHidden = source->showHidden;
        view->showIconPreviews = source->showIconPreviews;
        view->inspectorVisible = source->inspectorVisible;
        view->sidebarPrefs = source->sidebarPrefs;
        [view refresh];
    }
    [view->inspectorMotion setExpanded:[view docksInspector] && view->inspectorVisible animated:NO];
    [root addSubview:view];
    if (!source) [view installCommands];
    [LMHeaderClass() attachTo:view title:@"Files"];
    [view layoutControls];
    [window setInitialFirstResponder:view];
    [window makeFirstResponder:view];
    return view;
}

- (BOOL)isBusyForExternalOpen
{
    return LMWindowHasActiveSheet([self window]) || (renamingPath != nil);
}

- (void)ensureInspectorVisible:(BOOL)animated
{
    BOOL wide = [self docksInspector];
    if (wide) {
        if (!inspectorVisible) {
            inspectorVisible = YES;
            [inspectorMotion setExpanded:YES animated:animated && !LMReducedMotion()];
            [self persistState];
            if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesInspector: shown");
            [self layoutControls];
            [self setNeedsDisplay:YES];
        } else if (inspectorProgress < 0.99) {
            [inspectorMotion setExpanded:YES animated:animated && !LMReducedMotion()];
            [self layoutControls];
            [self setNeedsDisplay:YES];
        }
    } else if (!compactInspector) {
        compactInspector = YES;
        [inspectorMotion setExpanded:YES animated:animated && !LMReducedMotion()];
        [self layoutControls];
        [self setNeedsDisplay:YES];
    }
}

- (NSUInteger)tabIndexForPath:(NSString *)realPath
{
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        FilesTab *tab = [tabs objectAtIndex:i];
        if ([resolveBrowsePath(tab->currentPath) isEqual:realPath]) return i;
    }
    return NSNotFound;
}

- (BOOL)openTargets:(NSArray *)urls action:(NSString *)action reuseInitialTab:(BOOL)reuseInitialTab animatedInspector:(BOOL)animatedInspector
{
    if (![urls count]) return NO;
    NSString *normAction = ([action isKindOfClass:[NSString class]] && [action length]) ? action : nil;
    BOOL isSelect = [normAction isEqual:@"select"];
    BOOL isProperties = [normAction isEqual:@"properties"];
    BOOL revealMode = isSelect || isProperties;

    if (pathEditing) [self endPathEditAndFocusSelf:YES];
    if (previewWindow && [previewWindow isVisible]) [self quickLookClose];

    NSString *navRoot = LMFSReal(navigationRoot());

    NSMutableArray *groupOrder = [NSMutableArray array];
    NSMutableDictionary *groupItems = [NSMutableDictionary dictionary];
    NSMutableDictionary *groupLogPath = [NSMutableDictionary dictionary];
    NSString *lastError = nil;

    for (id entry in urls) {
        NSString *raw = [entry isKindOfClass:[NSURL class]] ? [(NSURL *)entry absoluteString]
                      : ([entry isKindOfClass:[NSString class]] ? (NSString *)entry : nil);
        if (![raw length]) continue;
        // External requests always need a deliberate Connect before contacting a server.
        if (installedSession() && serverLocation(raw)) {
            if ([urls count] == 1 && !revealMode && !connecting && !LMWindowHasActiveSheet([self window])) {
                NSString *error = nil;
                NSString *address = serverAddress(raw, @"smb", &error);
                [self showServerForm:address error:error];
                return YES;
            }
            lastError = @"Open one server address at a time.";
            continue;
        }
        NSString *resolved = localPathFromURIOrPath(raw);
        if (!resolved) {
            lastError = @"File unavailable in this workspace";
            if (getenv("LUMEN_FILES_TEST")) {
                NSLog(@"FilesOpen: rejected action=%@ path=%@ reason=invalid-uri",
                      normAction ?: @"open", raw);
            }
            continue;
        }
        if (!isInsideRoot(resolved)) {
            lastError = @"Path is outside workspace";
            if (getenv("LUMEN_FILES_TEST")) {
                NSLog(@"FilesOpen: rejected action=%@ path=%@ reason=outside-workspace",
                      normAction ?: @"open", resolved);
            }
            continue;
        }
        // A place that has not said yet is gone to like a folder, as from the
        // path field. The pane there says how the wait stands and what the
        // path turned out to be. To show a file there its folder is gone to.
        BOOL late = LMFSUnknown(resolved), isDir = late && !revealMode;
        if (!late && !LMFSExists(resolved, &isDir)) {
            lastError = revealMode ? @"File unavailable in this workspace" : @"Folder not found";
            if (getenv("LUMEN_FILES_TEST")) {
                NSLog(@"FilesOpen: rejected action=%@ path=%@ reason=not-found",
                      normAction ?: @"open", resolved);
            }
            continue;
        }

        // Show the image in its folder, then step into it once it is open.
        if (!revealMode && !isDir && installedSession() && [[LMFSNode nodeWithPath:resolved] isDiskImage])
            [self openDiskImageAtPath:resolved];
        NSString *containerDir = nil;
        NSString *selectPath = nil;
        if (!revealMode && isDir) {
            containerDir = resolved;
        } else if (!revealMode && !isDir && LMArchiveIsFilename(resolved)) {
            NSString *arcErr = nil;
            if (LMFSArchive(resolved, &arcErr, NULL)) {
                containerDir = LMArchiveVirtualRootPath(resolved);
            } else {
                lastError = arcErr ?: @"This archive is damaged or cannot be read.";
                if (getenv("LUMEN_FILES_TEST")) {
                    NSLog(@"FilesOpen: rejected action=%@ path=%@ reason=invalid-archive",
                          normAction ?: @"open", resolved);
                }
                continue;
            }
        } else if ([resolved isEqual:@"/"] || [resolved isEqual:navRoot]) {
            containerDir = resolved;
        } else {
            NSString *parent = LMFSReal([resolved stringByDeletingLastPathComponent]);
            BOOL parentIsDir = NO;
            if (isInsideRoot(parent) && (late || (LMFSExists(parent, &parentIsDir) && parentIsDir))) {
                containerDir = parent;
                selectPath = resolved;
            } else {
                containerDir = resolved;
            }
        }

        NSMutableArray *list = [groupItems objectForKey:containerDir];
        if (!list) {
            list = [NSMutableArray array];
            [groupOrder addObject:containerDir];
            [groupItems setObject:list forKey:containerDir];
            [groupLogPath setObject:resolved forKey:containerDir];
        }
        if (selectPath && ![list containsObject:selectPath]) {
            [list addObject:selectPath];
        }
    }

    if (![groupOrder count]) {
        if (lastError) [self showStatus:lastError];
        return NO;
    }

    BOOL canReuse = reuseInitialTab;
    for (NSString *containerDir in groupOrder) {
        NSArray *selectPaths = [groupItems objectForKey:containerDir];
        BOOL hiddenChanged = NO;
        for (NSString *p in selectPaths) {
            if ([[p lastPathComponent] hasPrefix:@"."] && !showHidden) {
                showHidden = YES;
                hiddenChanged = YES;
            }
        }
        if (hiddenChanged) [self persistState];

        NSUInteger existingIdx = [self tabIndexForPath:containerDir];
        if (existingIdx != NSNotFound) {
            if (LMArchiveIsVirtualPath(containerDir)) LMRecentRecord([groupLogPath objectForKey:containerDir], @"Files");
            BOOL wasActive = (existingIdx == activeTabIndex);
            if (!wasActive) [self selectTabAtIndex:existingIdx];
            if (([selectPaths count] > 0 || !revealMode) && [[searchField stringValue] length] > 0) {
                [self clearSearch:self];
            } else if (wasActive) {
                [self refresh];
            }
            canReuse = NO;
        } else if (canReuse) {
            [self navigate:containerDir record:YES];
            FilesTab *tab = [self activeTab];
            if (tab && [resolveBrowsePath(tab->currentPath) isEqual:containerDir]) {
                [tab->history setArray:[NSArray arrayWithObject:containerDir]];
                tab->historyIndex = 0;
                [tab->visits removeAllObjects];
                [self layoutControls];
                [self persistState];
            }
            canReuse = NO;
        } else {
            [self openNewTabAtPath:containerDir];
        }

        if ([selectPaths count] > 0) {
            NSMutableIndexSet *idxs = [NSMutableIndexSet indexSet];
            NSUInteger primaryIndex = NSNotFound;
            NSString *primaryPath = [selectPaths objectAtIndex:0];
            NSSet *wantSet = [NSSet setWithArray:selectPaths];
            for (NSUInteger i = 0; i < [items count]; i++) {
                FSNode *n = [items objectAtIndex:i];
                NSString *nReal = LMFSReal([n path]);
                if ([wantSet containsObject:nReal]) {
                    [idxs addIndex:i];
                    if (primaryIndex == NSNotFound || [nReal isEqual:primaryPath]) {
                        primaryIndex = i;
                    }
                }
            }
            if ([idxs count] > 0) {
                [collection setIndexes:idxs];
                if (primaryIndex != NSNotFound) [collection focusIndex:primaryIndex];
                [self syncSelection];
                [self revealFocus];
            } else {
                // Its folder is still on its way: the file is selected when it is listed.
                [self revealWhenListed:primaryPath];
            }
        }

        if (isProperties) {
            [self ensureInspectorVisible:animatedInspector];
        }

        if (getenv("LUMEN_FILES_TEST")) {
            BOOL inspOpen = ([self docksInspector]) ? inspectorVisible : compactInspector;
            NSLog(@"FilesOpen: action=%@ path=%@ tabs=%lu active=%lu inspector=%d",
                  normAction ?: @"open",
                  [groupLogPath objectForKey:containerDir] ?: containerDir,
                  (unsigned long)[tabs count],
                  (unsigned long)(activeTabIndex + 1),
                  inspOpen ? 1 : 0);
        }
    }

    if (lastError) [self showStatus:lastError];
    return YES;
}

- (void)consumeColdOpenTargets
{
    const char *rawOpen = getenv("LUMEN_FILES_OPEN");
    const char *rawAction = getenv("LUMEN_FILES_ACTION");
    NSString *openStr = (rawOpen && rawOpen[0]) ? [NSString stringWithUTF8String:rawOpen] : nil;
    NSString *actionStr = (rawAction && rawAction[0]) ? [NSString stringWithUTF8String:rawAction] : nil;
    unsetenv("LUMEN_FILES_OPEN");
    unsetenv("LUMEN_FILES_ACTION");
    BOOL guarded = getenv("LUMEN_FILES_GUARDED") != NULL;
    unsetenv("LUMEN_FILES_GUARDED");
    if (![openStr length]) return;

    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *line in [openStr componentsSeparatedByString:@"\n"]) {
        if ([line length]) [urls addObject:line];
    }
    if (![urls count]) return;
    if (guarded) {
        [FilesDemo handleOpenURLs:urls action:actionStr options:[NSDictionary dictionaryWithObject:@"yes" forKey:@"lumen-guarded"]];
        return;
    }
    BOOL canReuseDefault = (!restoredInitialTabs && [tabs count] == 1);
    [self openTargets:urls action:actionStr reuseInitialTab:canReuseDefault animatedInspector:NO];
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options
{
    (void)options;
    NSWindow *win = [self window];
    if (!win) return NO;
    if ([win isMiniaturized]) [win deminiaturize:nil];
    [win makeKeyAndOrderFront:nil];
    return YES;
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options
{
    if (![urls count]) return [self lumenActivateWithOptions:options];
    if ([self isBusyForExternalOpen]) {
        FilesDemo *fresh = [FilesDemo createDocumentWindowWithSize:NSMakeSize(1110, 645) template:self];
        NSWindow *win = [fresh window];
        [win center];
        [fresh openTargets:urls action:action reuseInitialTab:YES animatedInspector:NO];
        [win makeKeyAndOrderFront:nil];
        [win makeFirstResponder:fresh];
        return YES;
    }
    [self openTargets:urls action:action reuseInitialTab:NO animatedInspector:YES];
    NSWindow *win = [self window];
    if (win) {
        if ([win isMiniaturized]) [win deminiaturize:nil];
        [win makeKeyAndOrderFront:nil];
        [win makeFirstResponder:self];
    }
    return YES;
}

+ (BOOL)handleActivateWithOptions:(NSDictionary *)options
{
    FilesDemo *target = [self bestWindow];
    if (!target) {
        target = [self createDocumentWindowWithSize:NSMakeSize(1110, 645) template:nil];
        [[target window] center];
    }
    return [target lumenActivateWithOptions:options];
}

// A place that Assistant names is shown only when it is not where sign-ins and keys are kept, and a link
// may have taken its place since Assistant looked. So it is found again here, off the main thread.
static NSDictionary *filesMCPError(NSString *text);
static id filesFindForAssistant(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context;
    NSString *real = nil;
    int held = LMHoldPlace(path, &real);
    if (held < 0) {
        [ask fail:errno reason:@"File unavailable in this workspace"];
        return nil;
    }
    close(held);
    if (!LMPlaceIsPrivate(path) && !LMPlaceIsPrivate(real)) return real;
    [ask fail:EACCES reason:LMPrivateRefusal(path, real)];
    return nil;
}

static NSDictionary *filesShownForAssistant;   // what came of the last one

+ (NSDictionary *)openForAssistant:(NSString *)raw operation:(NSString *)op
{
    NSString *path = localPathFromURIOrPath(raw);
    if (![path length] || !isInsideRoot(path)) return filesMCPError(@"Path is outside this workspace.");
    if (LMArchiveIsVirtualPath(path)) return [self showForAssistant:path operation:op];
    [filesShownForAssistant release];
    filesShownForAssistant = nil;
    [[LMDisk shared] carryOut:filesFindForAssistant path:path context:op target:self then:@selector(foundForAssistant:)];
    return filesShownForAssistant ?: [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok", path, @"path",
        [NSNumber numberWithBool:YES], @"loading", nil];
}

+ (void)foundForAssistant:(LMDiskAsk *)ask
{
    [filesShownForAssistant release];
    if ([ask answer]) {
        // What was read there before may be about what stood in its place.
        [[LMDisk shared] forget:[ask answer]];
        filesShownForAssistant = [[self showForAssistant:[ask answer] operation:ask->context] retain];
        return;
    }
    filesShownForAssistant = [filesMCPError([ask failure]) retain];
    [[self bestWindow] showStatus:[ask failure]];
}

+ (NSDictionary *)showForAssistant:(NSString *)path operation:(NSString *)op
{
    if (![op isEqual:@"open_folder"]) {
        BOOL ok = [self handleOpenURLs:[NSArray arrayWithObject:path] action:[op isEqual:@"reveal"] ? @"select" : nil options:nil];
        return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:ok], @"ok", path, @"path", nil];
    }
    if (![self bestWindow]) [self handleActivateWithOptions:nil];
    FilesDemo *view = [self bestWindow];
    if (!view || [view isBusyForExternalOpen]) return filesMCPError(@"Files is waiting for a decision or an edit.");
    return [view mcpOpenFolder:path];
}

+ (BOOL)handleOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options
{
    if (![urls count]) return [self handleActivateWithOptions:options];
    if ([[options objectForKey:@"lumen-guarded"] isEqual:@"yes"]) {
        for (id url in urls) [self openForAssistant:[url description] operation:[action isEqual:@"select"] ? @"reveal" : @"open_directory"];
        return YES;
    }
    FilesDemo *target = [self bestWindow];
    if (!target || [target isBusyForExternalOpen]) {
        FilesDemo *fresh = [self createDocumentWindowWithSize:NSMakeSize(1110, 645) template:target];
        NSWindow *win = [fresh window];
        [win center];
        [fresh openTargets:urls action:action reuseInitialTab:YES animatedInspector:NO];
        [win makeKeyAndOrderFront:nil];
        [win makeFirstResponder:fresh];
        return YES;
    }
    return [target lumenOpenURLs:urls action:action options:options];
}

+ (NSDictionary *)handleMCPContext
{
    FilesDemo *best = [self bestWindow];
    if (!best) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            @"", @"active_directory",
            [NSArray array], @"selected_paths",
            [NSArray array], @"tabs",
            nil];
    }
    NSMutableArray *selPaths = [NSMutableArray array];
    for (FSNode *node in [best selectedNodes]) {
        if ([node path]) [selPaths addObject:[node path]];
    }
    NSMutableArray *tabList = [NSMutableArray array];
    for (NSUInteger i = 0; i < [best->tabs count]; i++) {
        FilesTab *ft = [best->tabs objectAtIndex:i];
        [tabList addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            (ft->currentPath ?: @""), @"path",
            [NSNumber numberWithBool:(i == best->activeTabIndex)], @"active",
            nil]];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:
        ([best currentPath] ?: @""), @"active_directory",
        selPaths, @"selected_paths",
        tabList, @"tabs",
        nil];
}

+ (NSDictionary *)handleMCPPerform:(NSString *)op arguments:(NSDictionary *)args
{
    if ([op isEqualToString:@"open_directory"] || [op isEqualToString:@"reveal"]) {
        NSString *path = [[args objectForKey:@"path"] isKindOfClass:[NSString class]] ? [args objectForKey:@"path"] : @"";
        if (![path length]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Missing path.", @"error", nil];
        }
        return [self openForAssistant:path operation:op];
    }
    if ([op isEqualToString:@"trash"]) {
        NSArray *paths = [args objectForKey:@"paths"];
        if (![paths isKindOfClass:[NSArray class]] || ![paths count]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"No paths provided to move to Trash.", @"error", nil];
        }
        FilesDemo *target = [self bestWindow];
        if (!target) {
            target = [self createDocumentWindowWithSize:NSMakeSize(1110, 645) template:nil];
            [[target window] center];
        }
        if ([target isBusyForExternalOpen]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Files is busy with an active review or transfer.", @"error", nil];
        }
        NSMutableArray *batch = [NSMutableArray array];
        for (id p in paths) {
            if (![p isKindOfClass:[NSString class]] || ![p length]) continue;
            NSString *resolved = [p stringByStandardizingPath];
            if (!isInsideRoot(resolved) || isTrashDirectory(resolved)) continue;
            if (LMFSExists(resolved, NULL)) [batch addObject:resolved];
        }
        if (![batch count]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"No eligible local files found to trash.", @"error", nil];
        }
        [target trashPaths:batch];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [NSNumber numberWithUnsignedInteger:[batch count]], @"count",
            nil];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Unknown Files MCP operation.", @"error", nil];
}

- (void)becameKey:(NSNotification *)note
{
    if ([note object] != [self window]) return;
    if (LMHeaderClass()) [self installCommands];
    [self consumeReveal];
    if ([self inRecents] && recentRecords) [self loadRecentsKeepingOrder:YES];
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)resignedKey:(NSNotification *)note
{
    if ([note object] != [self window]) return;
    [hoveredSidebarKey release]; hoveredSidebarKey = nil;
    [pressedSidebarKey release]; pressedSidebarKey = nil;
    [hoveredItemKey release]; hoveredItemKey = nil;
    [self setNeedsDisplay:YES];
}

- (void)ownerClosing:(NSNotification *)note
{
    if ([note object] != [self window]) return;
    closingWindow = YES;
    [self stopServer:nil];
    [self teardownDirectoryWatches];
    [self persistState];
    [statusTimer invalidate]; statusTimer = nil;
    [self cancelSpring];
    [driveTimer invalidate]; driveTimer = nil;
    [continuityTimer invalidate]; continuityTimer = nil;
    [previewWindow close];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self stopOpening:nil];
    [directoryProgress setWorkingDelayed:NO];
    [transferProgress setWorkingDelayed:NO];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if ([FilesActivity shared]->registration) [[FilesActivity shared] show:self];
}

- (void)openBeside:(id)sender
{
    if ([[collection selectedKeys] count] == 1) [self openBesidePath:[selection path]];
}
- (void)openContextBeside:(id)sender { [self openBesidePath:contextTargetPath]; }

- (void)openBesidePath:(NSString *)path
{
    BOOL dir = NO;
    if ([path isEqual:FilesRecents]) {
        dir = YES;
    } else if (LMArchiveIsVirtualPath(path)) {
        LMFSNode *vn = [LMFSNode nodeWithPath:path];
        if (!isInsideRoot(path) || !vn || ![vn isValid]) return;
        dir = [vn isDirectory];
    } else if (!isInsideRoot(path) || !LMFSExists(path, &dir)) {
        return;
    }
    path = [[path copy] autorelease];
    NSString *folder = dir ? path : (LMArchiveIsVirtualPath(path) ? [[LMFSNode nodeWithPath:path] parentPath] : [path stringByDeletingLastPathComponent]);
    NSWindow *source = [self window];
    FilesDemo *other = nil;
    if (LMCanOpenBeside(source, filesMinimumWindowSize())) {
        other = [FilesDemo createDocumentWindowWithSize:NSMakeSize(780,645) template:self];
        NSWindow *window = [other window];
        [window makeKeyAndOrderFront:self];
        if (!LMPlaceBeside(source,window,LMViewIsRTL(self))) {
            [window close];
            other = nil;
        }
    }
    if (other) {
        [other navigate:folder record:YES];
    } else {
        [self openNewTabAtPath:folder];
        [self showStatus:@"Split unavailable. Opened in a new tab."];
        other = self;
    }
    if (!dir) {
        NSUInteger index = [[other->collection keys] indexOfObject:path];
        if (index != NSNotFound) {
            [other selectNodeAtIndex:index extend:NO toggle:NO];
            [other revealFocus];
        }
    }
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesBeside: %@",other == self ? @"tab" : @"window");
}
