// SPDX-License-Identifier: GPL-2.0-or-later
- (CGFloat)headerHeight
{
    return LMHeaderClass() ? LMSizeHeader : 0;
}

- (BOOL)tabsVisible
{
    return [tabs count] > 1 || showTabBar;
}

- (CGFloat)navigationWidth
{
    return NSWidth([self bounds]) >= LMLayoutNavigationMin + LMLayoutDetailMin ? LMLayoutNavigationMin : 0;
}

- (BOOL)compactBar { return NSWidth([self bounds]) < 740; }
- (CGFloat)actionBarHeight { return [self compactBar] ? 88 : LMSizeHeader; }
- (CGFloat)workTop { return [self headerHeight] + separateTabHeight; }
- (CGFloat)toolbarHeight { return [self workTop] + [self actionBarHeight]; }
- (CGFloat)reviewHeaderHeight { return LMHeaderClass() ? LMSizeHeader : [self contentTop]; }

- (CGFloat)contentStartX
{
    if (!LMViewIsRTL(self)) return [self navigationWidth];
    return NSWidth([self bounds]) >= 875 ? [self inspectorWidth] : 0;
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
    if ([favoritePaths count]) [menu addItem:[NSMenuItem separatorItem]];
    for (NSString *name in [self locationNames]) {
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
    FilesViewMode cur = [self activeTab] ? [self activeTab]->viewMode : ViewList;
    NSArray *titles = [NSArray arrayWithObjects:@"As List", @"As Icons", @"As Columns", nil];
    for (NSInteger i = 0; i < 3; i++) {
        id item = [menu addItemWithTitle:[titles objectAtIndex:i] action:@selector(setLayout:) keyEquivalent:@""];
        [item setTarget:self];
        [item setTag:i];
        [item setState:(i == (NSInteger)cur) ? NSOnState : NSOffState];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    BOOL inspOpen = NSWidth([self bounds]) >= 875 ? inspectorVisible : compactInspector;
    [[menu addItemWithTitle:inspOpen ? @"Hide Inspector" : @"Show Inspector" action:@selector(toggleInspector:) keyEquivalent:@"i"] setTarget:self];
    [[menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"] setTarget:self];
    [[menu addItemWithTitle:@"File Activity" action:@selector(showActivity:) keyEquivalent:@"A"] setTarget:self];
    [[menu addItemWithTitle:@"Go to Location…" action:@selector(beginPathEdit:) keyEquivalent:@"l"] setTarget:self];
    [[menu addItemWithTitle:@"Search This Folder" action:@selector(searchFolder:) keyEquivalent:@"f"] setTarget:self];
    [[menu addItemWithTitle:@"Search Subfolders" action:@selector(searchSubfolders:) keyEquivalent:@"F"] setTarget:self];
    [modeButton showMenu:menu];
}

- (void)layoutTabStripForWidth:(CGFloat)w animated:(BOOL)animated
{
    BOOL vis = [self tabsVisible];
    BOOL rtl = LMViewIsRTL(self);
    LMPalette p = LMPaletteCurrent();

    if (LMHeaderClass()) {
        CGFloat minHeaderW = LMTabStripHeaderMinimum([tabs count], 72.0, 1.0, separateTabHeight > 0);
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
    BOOL accepting = (w >= 875 ? inspectorVisible : compactInspector) && iw >= Preview - 2;
    [inspectorControlsClip setAcceptingInput:accepting];
    if ([[collection selectedKeys] count] > 1) {
        [inspectorQuickLookButton setHidden:YES];
        [inspectorFavoriteButton setHidden:YES];
        [inspectorDeleteButton setHidden:YES];
        return;
    }

    NSString *pinTarget = [self pinnableFolderPath];
    BOOL showPin = (!selection || [selection isDirectory]) && pinTarget != nil;
    BOOL inTrash = isTrashDirectory([self currentPath]);
    BOOL canDeletePerm = inTrash && selection && ![selection isLink] && !isProtectedItemPath([selection path]);
    NSUInteger buttonCount = 1 + (showPin ? 1 : 0) + (canDeletePerm ? 1 : 0);
    CGFloat stackH = buttonCount * 32 + (buttonCount - 1) * 6;
    CGFloat maxY = paneH - stackH - 12;
    CGFloat startY = MIN(maxY, 435);
    if (startY < 180 || startY + stackH > paneH - 8) {
        [inspectorQuickLookButton setHidden:YES];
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

    [self layoutTabStripForWidth:w animated:!sizeChanged];

    FilesTab *tab = [self activeTab];
    FilesViewMode mode = tab ? tab->viewMode : ViewList;
    BOOL narrow = [self compactBar];
    NSRect band = [self actionBarBand];
    NSString *query = [searchField stringValue] ?: @"";
    BOOL hasQuery = [query length] > 0;
    BOOL inTrash = isTrashDirectory([self currentPath]);
    NSString *curReal = [[self currentPath] stringByResolvingSymlinksInPath];
    BOOL canBack = tab && tab->historyIndex > 0;
    BOOL canFwd = tab && (tab->historyIndex + 1 < (NSInteger)[tab->history count]);
    BOOL canUp = ![curReal isEqual:(driveRoot([self currentPath]) ?: navigationRoot())];

    [backButton setEnabled:canBack];
    [forwardButton setEnabled:canFwd];
    [upButton setEnabled:canUp];
    [backButton configure:@"Back (Alt+Left)" label:@"" selected:NO palette:p];
    [forwardButton configure:@"Forward (Alt+Right)" label:@"" selected:NO palette:p];
    [upButton configure:@"Enclosing Folder (Alt+Up)" label:@"" selected:NO palette:p];

    FilesActivity *job = [FilesActivity shared];
    BOOL hasLiveJob = (job->registration != nil);
    BOOL jobAttention = !hasLiveJob && [job canRetry];
    BOOL inspOpen = (w >= 875) ? inspectorVisible : compactInspector;

    [newTabButton configure:@"New Tab (Ctrl+T)" label:@"" selected:NO palette:p];
    [activityButton configure:jobAttention ? @"File Activity — Retry Available (Ctrl+Shift+A)" : @"File Activity (Ctrl+Shift+A)"
                        label:@"" selected:(hasLiveJob || jobAttention) palette:p];
    [inspectorButton configure:inspOpen ? @"Hide Inspector (Ctrl+I)" : @"Show Inspector (Ctrl+I)"
                         label:@"" selected:inspOpen palette:p];

    searchContainer->palette = p;
    searchContainer->focused = ([searchField currentEditor] != nil);
    searchContainer->hasError = NO;
    NSString *wantPlaceholder = (tab && tab->searchRecursive) ? @"Search subfolders" : @"Search";
    if (![searchField currentEditor] && ![[[searchField cell] placeholderString] isEqual:wantPlaceholder]) {
        [[searchField cell] setPlaceholderString:wantPlaceholder];
    }

    pathContainer->palette = p;
    pathContainer->focused = ([pathField currentEditor] != nil) || pathEditing;
    pathContainer->hasError = pathEditError;

    if (narrow) {
        [viewSegments setHidden:YES];
        [scopeSegments setHidden:YES];
        [newTabButton setHidden:YES];
        [activityButton setHidden:YES];
        [inspectorButton setHidden:YES];
        [copyLocationButton setHidden:YES];
        [restoreTrashButton setHidden:YES];
        [emptyTrashButton setHidden:YES];

        CGFloat y1 = NSMinY(band) + 8;
        CGFloat y2 = NSMinY(band) + 48;
        CGFloat x = NSMinX(band) + 8;
        BOOL showPlaces = ([self navigationWidth] <= 0);
        [locationsButton setHidden:!showPlaces];
        if (showPlaces) {
            [locationsButton setIcon:LMIconFolder];
            [locationsButton configure:@"Locations" label:@"Places" selected:NO palette:p];
            [locationsButton setFrame:LMLogicalRect(band, NSMakeRect(x, y1, 86, LMSizeControl), rtl)];
            x += 90;
        }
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
            NSString *folderTitle = displayPathName([self currentPath]) ?: @"Files";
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
        [locationsButton setHidden:YES];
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
            CGFloat searchW = (w >= 980) ? 192 : (w >= 840 ? 160 : 136);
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
                [emptyTrashButton setEnabled:[items count] > 0];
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

            BOOL canShowScope = hasQuery && !driveRoot([self currentPath]) && (rx - leadEnd >= 290);
            BOOL fullViewLabels = (w >= 1020) && !canShowScope && !showTrashBtns && (rx - leadEnd >= 380);
            CGFloat segW = fullViewLabels ? 270 : 108;
            NSInteger targetSeg = segmentIndexForViewMode(mode);
            [viewSegments setHidden:NO];
            [viewSegments setSymbolSize:fullViewLabels ? 15 : 16 aboveTitle:NO];
            rx -= segW;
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
            BOOL showCopy = availLoc >= 124;
            CGFloat maxLocW = MAX(56, availLoc - (showCopy ? 36 : 0));
            NSString *folderTitle = displayPathName([self currentPath]) ?: @"Files";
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
    BOOL showColBtn = (mode == ViewList) && !(w < 875 && compactInspector);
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
    [footerCancelButton setHidden:!hasLiveJob];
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
    [self rebuildKeyViewLoop];
    previousWidth = w;
}

- (void)rebuildKeyViewLoop
{
    if (![self window] || pathEditing || renamingPath || [LMReview activeIn:[self window]]) return;
    NSArray *candidates = [NSArray arrayWithObjects:
        locationsButton, backButton, forwardButton, upButton,
        locationButton, copyLocationButton,
        ![scopeSegments isHidden] ? (id)[scopeSegments selectedButton] : (id)[NSNull null],
        ![viewSegments isHidden] ? (id)[viewSegments selectedButton] : (id)[NSNull null],
        modeButton, newTabButton, activityButton, inspectorButton,
        restoreTrashButton, emptyTrashButton,
        searchField, clearSearchButton,
        self, columnButton,
        inspectorQuickLookButton, inspectorFavoriteButton, inspectorDeleteButton,
        footerCancelButton, nil];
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
    if (!getenv("LUMEN_DESKTOP") || pathEditing || renamingPath || [LMReview activeIn:[self window]]) return;
    NSDictionary *env = [[NSProcessInfo processInfo] environment];
    NSString *runtime = [env objectForKey:@"LUMEN_RUN"] ?: [env objectForKey:@"XDG_RUNTIME_DIR"];
    if (![runtime isAbsolutePath]) return;
    NSString *request = [runtime stringByAppendingPathComponent:@"lumen-reveal.json"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:request]) return;
    NSData *data = [NSData dataWithContentsOfFile:request];
    if (!data || ![fm removeItemAtPath:request error:NULL]) return;
    id entry = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![entry isKindOfClass:[NSDictionary class]]) return;
    NSString *target = [entry objectForKey:@"path"];
    NSNumber *stamp = [entry objectForKey:@"time"];
    if (![stamp isKindOfClass:[NSNumber class]] || fabs([[NSDate date] timeIntervalSince1970]-[stamp doubleValue]) > 10 ||
        ![target isKindOfClass:[NSString class]] || ![target isAbsolutePath]) return;
    BOOL directory = NO;
    if (!isInsideRoot(target) || ![fm fileExistsAtPath:target isDirectory:&directory] || directory) {
        [self showStatus:@"File unavailable in this workspace"];
        return;
    }
    [self revealFile:target];
}

- (void)becameKey:(NSNotification *)note
{
    if ([note object] != [self window]) return;
    if (LMHeaderClass()) [self installCommands];
    [self consumeReveal];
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
    [driveTimer invalidate]; driveTimer = nil;
    [previewWindow close];
    remoteNavigation++;
    loadingDirectory = NO;
    [directoryProgress setWorkingDelayed:NO];
    [transferProgress setWorkingDelayed:NO];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if ([FilesActivity shared]->registration) [[FilesActivity shared] show:self];
    viewer = nil;
}

- (void)openBeside:(id)sender
{
    if ([[collection selectedKeys] count] == 1) [self openBesidePath:[selection path]];
}
- (void)openContextBeside:(id)sender { [self openBesidePath:contextTargetPath]; }

- (void)openBesidePath:(NSString *)path
{
    BOOL dir = NO;
    if (!isInsideRoot(path) || ![[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&dir]) return;
    path = [[path copy] autorelease];
    NSString *folder = dir ? path : [path stringByDeletingLastPathComponent];
    NSWindow *source = [self window];
    NSSize minimum = NSMakeSize(LMLayoutCompactMin,440);
    FilesDemo *other = nil;
    if (LMCanOpenBeside(source,minimum)) {
        NSWindow *window = [[LMDocumentWindow alloc] initWithContentRect:NSMakeRect(0,0,780,645)
            styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
            backing:NSBackingStoreBuffered defer:NO];
        [window setReleasedWhenClosed:YES];
        [window setTitle:@"Files"];
        [window setContentMinSize:minimum];
        [window setAcceptsMouseMovedEvents:YES];
        NSView *root = [window contentView];
        other = [[[FilesDemo alloc] initWithFrame:[root bounds] viewer:nil] autorelease];
        [other setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        [root addSubview:other];
        [LMHeaderClass() attachTo:other title:@"Files"];
        [other layoutControls];
        [window makeFirstResponder:other];
        [window makeKeyAndOrderFront:self];
        if (!LMPlaceBeside(source,window,LMViewIsRTL(self))) {
            [window close];
            other = nil;
        }
    }
    if (other) {
        [other->favoritePaths release]; other->favoritePaths = [favoritePaths retain];
        other->showHidden = showHidden;
        FilesTab *tab = [other activeTab];
        tab->viewMode = [self activeTab]->viewMode;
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
