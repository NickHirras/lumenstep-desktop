// SPDX-License-Identifier: GPL-2.0-or-later
// Favorites are ordered bookmarks. Mount discovery and filesystem protection
// always use the independent system list, even when a bookmark is removed.
- (NSArray *)locationNames
{
    NSArray *names = favorites();
    return [names subarrayWithRange:NSMakeRange(4,[names count]-4)];
}

- (void)appendDefaultFavorites
{
    NSArray *names = favorites();
    for (NSUInteger i = 0; i < 4; i++) {
        NSString *path = [favoritePath([names objectAtIndex:i]) stringByResolvingSymlinksInPath];
        if (isInsideRoot(path) && ![favoritePaths containsObject:path]) [favoritePaths addObject:path];
    }
}

- (void)loadFavorites
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray *saved = [self shouldPersist] ? [defaults arrayForKey:@"LumenFilesFavorites"] : nil;
    if (!saved) {
        [self appendDefaultFavorites];
        if ([self shouldPersist]) saved = [defaults arrayForKey:@"LumenFilesPinnedFavorites"];
    }
    for (id value in saved) {
        if (![value isKindOfClass:[NSString class]] || ![value isAbsolutePath]) continue;
        // Do not require a removable or remote folder to be mounted at login.
        NSString *path = [value stringByStandardizingPath];
        if (isInsideRoot(path) && ![favoritePaths containsObject:path]) [favoritePaths addObject:path];
    }
}

- (void)saveFavorites
{
    // A rename or move can land on a previously unavailable bookmark.
    NSMutableSet *seen = [NSMutableSet set];
    for (NSUInteger i = 0; i < [favoritePaths count];) {
        NSString *path = [favoritePaths objectAtIndex:i];
        if ([seen containsObject:path]) [favoritePaths removeObjectAtIndex:i];
        else { [seen addObject:path]; i++; }
    }
    if ([self shouldPersist]) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setObject:favoritePaths forKey:@"LumenFilesFavorites"];
        [defaults synchronize];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesFavoritesChanged" object:nil];
}

- (void)restoreFavorites:(id)sender
{
    [self appendDefaultFavorites];
    [self saveFavorites];
    [self showStatus:@"Default folders restored"];
}

- (NSString *)favoriteName:(NSString *)path
{
    if ([path isEqual:documentsRoot()] && installedSession()) return @"Home";
    return displayPathName(path);
}

- (NSString *)pinnableFolderPath
{
    if ([[collection selectedKeys] count] > 1) return nil;
    NSString *candidate = (selection && [selection isDirectory]) ? [selection path] : [self currentPath];
    NSString *real = [candidate stringByResolvingSymlinksInPath];
    return isInsideRoot(real) && !isTrashDirectory(real) ? real : nil;
}

- (BOOL)pinFolderPath:(NSString *)path
{
    NSString *real = [path stringByResolvingSymlinksInPath];
    BOOL dir = NO;
    if (!isInsideRoot(real) || isTrashDirectory(real) || [favoritePaths containsObject:real] ||
        ![[NSFileManager defaultManager] fileExistsAtPath:real isDirectory:&dir] || !dir) return NO;
    [favoritePaths addObject:real];
    [self saveFavorites];
    [self showStatus:[NSString stringWithFormat:@"Added %@ to Favorites", [self favoriteName:real]]];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPin: pinned %@ (count=%lu)",[real lastPathComponent],(unsigned long)[favoritePaths count]);
    return YES;
}

- (BOOL)unpinFolderPath:(NSString *)path
{
    if (![favoritePaths containsObject:path]) return NO;
    path = [[path retain] autorelease];
    [favoritePaths removeObject:path];
    [self saveFavorites];
    [self showStatus:[NSString stringWithFormat:@"Removed %@ from Favorites", [self favoriteName:path]]];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPin: unpinned %@ (count=%lu)",[path lastPathComponent],(unsigned long)[favoritePaths count]);
    return YES;
}

- (void)togglePinFavorite:(id)sender
{
    NSString *path = [self pinnableFolderPath];
    if (!path) return;
    if ([favoritePaths containsObject:path]) [self unpinFolderPath:path];
    else [self pinFolderPath:path];
}

- (void)moveFavorite:(NSString *)path to:(NSInteger)index
{
    NSUInteger old = [favoritePaths indexOfObject:path];
    if (old == NSNotFound || index < 0 || index >= (NSInteger)[favoritePaths count] || old == index) return;
    path = [[path retain] autorelease];
    [favoritePaths removeObjectAtIndex:old];
    [favoritePaths insertObject:path atIndex:index];
    [self saveFavorites];
    [self showStatus:[NSString stringWithFormat:@"%@ moved to position %ld",[self favoriteName:path],(long)index+1]];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesFavorite: moved %@ to %ld",[path lastPathComponent],(long)index+1);
}

- (void)shiftFavorite:(NSString *)path by:(NSInteger)delta
{
    NSUInteger i = [favoritePaths indexOfObject:path];
    if (i != NSNotFound) [self moveFavorite:path to:(NSInteger)i+delta];
}

- (void)raiseFavorite:(id)sender { [self shiftFavorite:contextTargetPath by:-1]; }
- (void)lowerFavorite:(id)sender { [self shiftFavorite:contextTargetPath by:1]; }
- (void)removeFavorite:(id)sender { [self unpinFolderPath:contextTargetPath]; }
- (void)raiseCurrentFavorite:(id)sender { [self shiftFavorite:[self currentPath] by:-1]; }
- (void)lowerCurrentFavorite:(id)sender { [self shiftFavorite:[self currentPath] by:1]; }

- (CGFloat)favoriteTop { return (LMHeaderClass() ? 97 : 51) - sidebarOffset; }
- (CGFloat)locationsTop { return [self favoriteTop] + MAX(1,[favoritePaths count])*34 + 50; }
- (NSRect)sideRow:(NSUInteger)i favorite:(BOOL)favorite
{
    CGFloat top = favorite ? [self favoriteTop] : [self locationsTop];
    return NSMakeRect(11,top+i*34,[self navigationWidth]-23,LMSizeTarget);
}
- (NSString *)sidebarPathAt:(NSPoint)p
{
    if (p.x >= [self navigationWidth] || p.y < (LMHeaderClass() ? 59 : 0)) return nil;
    for (NSUInteger i = 0; i < [favoritePaths count]; i++)
        if (NSPointInRect(p,[self sideRow:i favorite:YES])) return [favoritePaths objectAtIndex:i];
    NSArray *places = [self locationNames];
    for (NSUInteger i = 0; i < [places count]; i++)
        if (NSPointInRect(p,[self sideRow:i favorite:NO])) return favoritePath([places objectAtIndex:i]);
    return nil;
}

- (void)favoritesChanged:(NSNotification *)note
{
    CGFloat limit = [self locationsTop] + sidebarOffset + [[self locationNames] count]*34 + 12 - NSHeight([self bounds]);
    sidebarOffset = MIN(sidebarOffset,MAX(0,limit));
    [self setNeedsDisplay:YES];
}

- (void)drawSidebar:(CGFloat)height
{
    CGFloat width = [self navigationWidth];
    LMFill(NSMakeRect(0,0,width,height),0xeef2f7,0);
    LMFill(NSMakeRect(width-1,0,1,height),Border,0);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(0,LMHeaderClass() ? 59 : 0,width,height));
    LMLabel(@"Favorites",20,[self favoriteTop]-24,140,11,YES,Muted);
    LMLabel(@"Locations",20,[self locationsTop]-24,140,11,YES,Muted);
    if (![favoritePaths count]) LMLabel(@"Drag a folder here",20,[self favoriteTop]+6,width-32,12,NO,Muted);
    NSArray *places = [self locationNames];
    NSCountedSet *names = [[[NSCountedSet alloc] init] autorelease];
    for (NSString *path in favoritePaths) [names addObject:[self favoriteName:path]];
    NSUInteger count = [favoritePaths count];
    for (NSUInteger i = 0; i < count + [places count]; i++) {
        BOOL favorite = i < count;
        NSRect pill = [self sideRow:favorite ? i : i-count favorite:favorite];
        CGFloat y = NSMinY(pill);
        if (y > height || y+32 < 0) continue;
        NSString *name = favorite ? nil : [places objectAtIndex:i-count];
        NSString *path = favorite ? [favoritePaths objectAtIndex:i] : favoritePath(name);
        if (favorite) name = [self favoriteName:path];
        BOOL remote = !favorite && [driveRoots objectForKey:name] != nil;
        BOOL active = remote ? [driveRoot([self currentPath]) isEqual:path] : [[self currentPath] isEqual:path];
        LMCollectionDrawSelection(pill,active,[dragFavorite isEqual:path] && reordering,LMPaletteCurrent());
        if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:path]) [self drawDropOutline:pill radius:7];
        Glyph icon = [path isEqual:documentsRoot()] ? Home :
            [name isEqual:@"Pictures"] || [name isEqual:@"Assets"] ? Image :
            [name isEqual:@"Notes"] || [name isEqual:@"Documents"] ? Document :
            [name isEqual:@"Archive"] || [name isEqual:@"File System"] ? Archive : Folder;
        glyph(icon,21,y+7,active ? Blue : 0x55718d);
        if (favorite && ([failedPath isEqual:path] || [names countForObject:name] > 1)) {
            NSString *parent = [path stringByDeletingLastPathComponent];
            LMLabel(name,47,y,width-60,12,YES,active ? Blue : Ink);
            LMLabel([failedPath isEqual:path] ? @"Unavailable" : [self favoriteName:parent],47,y+15,width-60,11,NO,active ? Blue : Muted);
        } else if (remote && [name hasPrefix:@"Google Drive · "]) {
            LMLabel(@"Google Drive",47,y,width-56,12,YES,active ? 0x175da4 : Ink);
            LMLabel([name substringFromIndex:[@"Google Drive · " length]],47,y+15,width-56,10,NO,active ? 0x175da4 : Muted);
        } else {
            LMLabel(name,47,y+6,width-64,13,active,active ? 0x175da4 : Ink);
        }
    }
    if (reordering && insertion != NSNotFound)
        LMFill(NSMakeRect(12,[self favoriteTop]+34*insertion-2,width-24,LMStrokeFocus),Blue,1);
    if (dropTargetKind == DropTargetPinFavorite) {
        LMFill(dropTargetRect,0xdceafd,6);
        LMLabel(@"Add to Favorites",20,NSMinY(dropTargetRect)+4,width-32,12,YES,Blue);
    }
    [NSGraphicsContext restoreGraphicsState];
}
