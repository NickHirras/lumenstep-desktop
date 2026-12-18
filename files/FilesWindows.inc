// SPDX-License-Identifier: GPL-2.0-or-later
- (CGFloat)navigationWidth
{
    return NSWidth([self bounds]) >= LMLayoutNavigationMin + LMLayoutDetailMin ? LMLayoutNavigationMin : 0;
}
- (BOOL)compactBar { return NSWidth([self bounds]) < 750; }
- (CGFloat)toolbarHeight { return [self compactBar] ? 106 : 63; }

- (LMBarButton *)barButton:(SEL)action
{
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button setTarget:self]; [button setAction:action];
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
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Locations"] autorelease];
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
    [[menu addItemWithTitle:@"Restore Default Favorites" action:@selector(restoreFavorites:) keyEquivalent:@""] setTarget:self];
    [locationsButton showMenu:menu];
}

- (void)chooseMode:(id)sender
{
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    NSInteger i = 0;
    for (NSString *name in [NSArray arrayWithObjects:@"List",@"Grid",@"Columns",nil]) {
        id item = [menu addItemWithTitle:name action:@selector(setLayout:) keyEquivalent:@""];
        [item setTarget:self]; [item setTag:i++];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Show Inspector" action:@selector(toggleInspector:) keyEquivalent:@"i"] setTarget:self];
    [[menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"] setTarget:self];
    [[menu addItemWithTitle:@"Search This Folder" action:@selector(searchFolder:) keyEquivalent:@"f"] setTarget:self];
    [[menu addItemWithTitle:@"Search Subfolders" action:@selector(searchSubfolders:) keyEquivalent:@"F"] setTarget:self];
    [modeButton showMenu:menu];
}

- (void)layoutControls
{
    if (!searchField || ![tabs count]) return;
    CGFloat w = NSWidth([self bounds]);
    BOOL narrow = [self compactBar];
    BOOL folded = narrow && !pathEditing;
    [locationsButton setHidden:!folded || [self navigationWidth] > 0];
    [locationsButton setFrame:NSMakeRect(8,63,84,LMSizeTarget)];
    [locationsButton configure:@"Locations" label:@"Locations" selected:NO palette:LMPaletteCurrent()];
    [modeButton setHidden:!folded];
    [modeButton setFrame:NSMakeRect([self navigationWidth] ? [self navigationWidth]+8 : 96,63,78,LMSizeTarget)];
    FilesViewMode mode = [self activeTab]->viewMode;
    [modeButton configure:@"View and Search Options" label:mode == ViewList ? @"List ▾" :
        mode == ViewGrid ? @"Grid ▾" : @"Columns ▾" selected:NO palette:LMPaletteCurrent()];
    [columnButton setHidden:mode != ViewList || (w < 875 && compactInspector)];
    [columnButton setFrame:NSMakeRect([self navigationWidth]+[self bodyWidth]-LMSizeTarget,[self contentTop],LMSizeTarget,LMSizeTarget)];
    [columnButton configure:@"List Columns" label:@"⋯" selected:NO palette:LMPaletteCurrent()];
    [searchField setHidden:narrow && pathEditing];
    CGFloat left = [self navigationWidth] ? [self navigationWidth]+100 : 182;
    [searchField setFrame:narrow ? NSMakeRect(left+25,70,MAX(56,w-left-58),21) : NSMakeRect(w-172,22,132,21)];
    [tabMark setHidden:![self tabBarHeight]];
    [tabMark setFrame:[self bounds]];
    [tabMark selectRect:[self tabRectAtIndex:activeTabIndex width:w] color:LMPaletteCurrent().accent
        animated:w == previousWidth];
    previousWidth = w;
}

- (void)drawCompactBar:(CGFloat)w
{
    CGFloat x = LMLayoutNavigationMin;
    FilesTab *tab = [self activeTab];
    glyph(Back,x+6,23,tab->historyIndex ? Ink : Muted);
    glyph(Forward,x+38,23,tab->historyIndex+1 < (NSInteger)[tab->history count] ? Ink : Muted);
    glyph(Up,x+70,23,Ink);
    if (!LMHeaderClass() && w <= x+154)
        LMLabel(displayPathName([self currentPath]),16,19,x-24,17,YES,Ink);
    if (w > x+154) LMLabel(displayPathName([self currentPath]),x+100,19,w-x-116,17,YES,Ink);
    CGFloat left = [self navigationWidth] ? [self navigationWidth]+100 : 182;
    NSRect box = pathEditing ? [self pathBarRectForWidth:w] : NSMakeRect(left,63,w-left-8,LMSizeTarget);
    LMFill(box,0xffffff,LMRadiusControl);
    stroke([NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl],
        pathEditError ? 0xdc2626 : pathEditing || [searchField currentEditor] ? Blue : Border,1);
    glyph(pathEditing ? Folder : Search,NSMinX(box)+6,71,Muted);
    if (pathEditing) glyph(Copy,NSMaxX(box)-23,71,Blue);
    else if ([[searchField stringValue] length]) glyph(Close,NSMaxX(box)-23,71,Muted);
    else if (![searchField currentEditor]) LMLabel(tab->searchRecursive ? @"Subfolders" : @"Search",
        left+26,71,w-left-39,12,NO,Muted);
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
    [self setNeedsDisplay:YES];
}

- (void)ownerClosing:(NSNotification *)note
{
    if ([note object] != [self window]) return;
    [driveTimer invalidate]; driveTimer = nil;
    [previewWindow close];
    remoteNavigation++;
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
        NSView *root = [window contentView];
        other = [[[FilesDemo alloc] initWithFrame:[root bounds] viewer:nil] autorelease];
        [other setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        [root addSubview:other];
        [LMHeaderClass() attachTo:other title:@"Files" menuX:166];
        [window makeFirstResponder:other];
        [window makeKeyAndOrderFront:self];
        if (!LMPlaceBeside(source,window,[self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft)) {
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
