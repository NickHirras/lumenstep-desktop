// SPDX-License-Identifier: GPL-2.0-or-later
// Favorites are ordered bookmarks. Mount discovery and filesystem protection
// always use the independent system list, even when a bookmark is removed.
- (NSArray *)locationNames
{
    NSArray *names = favorites();
    NSArray *locations = [names subarrayWithRange:NSMakeRange(4,[names count]-4)];
    return installedSession() ? [locations arrayByAddingObject:FilesConnect] : locations;
}

- (void)appendDefaultFavorites
{
    // The disposable Studio lives in /tmp and keeps no document history.
    if ([self shouldPersist] && ![favoritePaths containsObject:FilesRecents]) [favoritePaths addObject:FilesRecents];
    NSArray *names = favorites();
    for (NSUInteger i = 0; i < 4; i++) {
        NSString *path = LMFSReal(favoritePath([names objectAtIndex:i]));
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
        if ([value isEqual:FilesRecents]) {
            if (![favoritePaths containsObject:value]) [favoritePaths addObject:value];
            continue;
        }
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
        [defaults setObject:[NSArray arrayWithArray:favoritePaths] forKey:@"LumenFilesFavorites"];
        [defaults synchronize];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesFavoritesChanged" object:nil];
}

- (void)restoreFavorites:(id)sender
{
    [self appendDefaultFavorites];
    [self saveFavorites];
    [self showStatus:@"Default Favorites restored"];
}

- (NSString *)favoriteName:(NSString *)path
{
    if ([path isEqual:documentsRoot()] && installedSession()) return @"Home";
    return displayPathName(path);
}

- (NSString *)pinnableFolderPath
{
    if ([self inRecents]) return FilesRecents;
    if ([[collection selectedKeys] count] > 1) return nil;
    NSString *candidate = (selection && [selection isDirectory]) ? [selection path] : [self currentPath];
    if (LMArchiveIsVirtualPath(candidate)) return nil;
    NSString *real = LMFSReal(candidate);
    return isInsideRoot(real) && !isTrashDirectory(real) ? real : nil;
}

// Validate the entire offer. A mixed selection must not partially bookmark
// folders or fall through to a transfer on the row under the pointer.
- (NSArray *)favoriteFolders:(NSArray *)paths
{
    NSMutableArray *folders = [NSMutableArray array];
    for (NSString *path in paths) {
        if (LMArchiveIsVirtualPath(path)) return nil;
        NSString *real = LMFSReal(path);
        BOOL dir = NO;
        if (!isInsideRoot(real) || isTrashDirectory(real) ||
            !LMFSExists(real, &dir) || !dir) return nil;
        if (![folders containsObject:real]) [folders addObject:real];
    }
    return folders;
}

- (NSString *)favoriteSummary:(NSArray *)folders
{
    if ([folders count] == 1) return [self favoriteName:[folders firstObject]];
    return [NSString stringWithFormat:@"%lu folders", (unsigned long)[folders count]];
}

// Slots refer to the visible list before removing existing shortcuts.
- (void)placeFavorites:(NSArray *)folders atSlot:(NSUInteger)slot
{
    NSUInteger index = slot, added = 0;
    for (NSString *path in folders) {
        NSUInteger old = [favoritePaths indexOfObject:path];
        if (old == NSNotFound) added++;
        else if (old < slot) index--;
    }
    [favoritePaths removeObjectsInArray:folders];
    [favoritePaths insertObjects:folders atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(index,[folders count])]];
    [self saveFavorites];
    NSString *name = [self favoriteSummary:folders];
    if (added == [folders count]) {
        [self showStatus:[NSString stringWithFormat:@"Added %@ to Favorites", name]];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPin: pinned %@ (count=%lu)",name,(unsigned long)[favoritePaths count]);
    } else {
        [self showStatus:[NSString stringWithFormat:@"%@ in Favorites at position %lu",name,(unsigned long)index+1]];
    }
}

- (BOOL)pinFolderPath:(NSString *)path
{
    NSArray *folders = [path isEqual:FilesRecents] ? [NSArray arrayWithObject:path]
        : [self favoriteFolders:[NSArray arrayWithObject:path]];
    if (![folders count] || [favoritePaths containsObject:[folders firstObject]]) return NO;
    [self placeFavorites:folders atSlot:[favoritePaths count]];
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
    if (sender != inspectorFavoriteButton) [inspectorFavoriteButton acknowledgePress];
    NSString *path = [self pinnableFolderPath];
    if (!path) return;
    if ([favoritePaths containsObject:path]) [self unpinFolderPath:path];
    else [self pinFolderPath:path];
    [self layoutControls];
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

- (NSRect)sidebarRect
{
    CGFloat nav = [self navigationWidth];
    if (nav <= 0) return NSZeroRect;
    CGFloat top = [self workTop];
    return LMLogicalRect([self bounds], NSMakeRect(0, top, nav, MAX(0, NSHeight([self bounds]) - top)), LMViewIsRTL(self));
}
- (BOOL)pointInSidebar:(NSPoint)p
{
    return NSPointInRect(p, [self sidebarRect]);
}
- (CGFloat)sidebarViewportHeight
{
    return MAX(0, NSHeight([self bounds]) - [self workTop]);
}
- (CGFloat)sidebarContentHeight
{
    return 36 + MAX(1, [favoritePaths count]) * 34 + 44 + [[self locationNames] count] * 34 + 12;
}
- (CGFloat)sidebarScrollLimit
{
    return MAX(0, [self sidebarContentHeight] - [self sidebarViewportHeight]);
}
- (CGFloat)sidebarScrollerWidth
{
    if ([self navigationWidth] <= 0) return 0;
    return [self sidebarScrollLimit] > 0.5 ? [NSScroller scrollerWidth] : 0;
}
- (CGFloat)favoriteTop { return [self workTop] + 36 - sidebarOffset; }
- (CGFloat)locationsTop { return [self favoriteTop] + MAX(1,[favoritePaths count])*34 + 44; }
- (NSRect)sideRow:(NSUInteger)i favorite:(BOOL)favorite
{
    NSRect sb = [self sidebarRect];
    if (NSIsEmptyRect(sb)) return NSZeroRect;
    CGFloat top = favorite ? [self favoriteTop] : [self locationsTop];
    BOOL rtl = LMViewIsRTL(self);
    CGFloat barW = [self sidebarScrollerWidth];
    CGFloat leadX = NSMinX(sb) + (rtl ? (11 + barW) : 10);
    return NSMakeRect(leadX, top + i * 34, MAX(24, NSWidth(sb) - 21 - barW), LMSizeTarget);
}
- (NSUInteger)favoriteSlotAt:(NSPoint)p
{
    if (![self pointInSidebar:p] || p.y >= [self locationsTop] - 26) return NSNotFound;
    NSInteger raw = (NSInteger)llround((p.y - [self favoriteTop]) / 34.0);
    NSUInteger slot = (NSUInteger)MAX(0, raw);
    return MIN([favoritePaths count], slot);
}

// The trailing eject target of a volume row, a square as tall as the row.
- (NSRect)ejectRectInRow:(NSRect)pill
{
    return LMLogicalRect(pill, NSMakeRect(NSMaxX(pill) - NSHeight(pill), NSMinY(pill), NSHeight(pill), NSHeight(pill)),
        LMViewIsRTL(self));
}

- (NSString *)sidebarRowKeyAt:(NSPoint)p outPath:(NSString **)outPath
{
    if (outPath) *outPath = nil;
    if (![self pointInSidebar:p]) return nil;
    for (NSUInteger i = 0; i < [favoritePaths count]; i++) {
        if (NSPointInRect(p, [self sideRow:i favorite:YES])) {
            NSString *path = [favoritePaths objectAtIndex:i];
            if (outPath) *outPath = path;
            return [@"fav:" stringByAppendingString:path];
        }
    }
    NSArray *places = [self locationNames];
    for (NSUInteger i = 0; i < [places count]; i++) {
        if (NSPointInRect(p, [self sideRow:i favorite:NO])) {
            NSString *name = [places objectAtIndex:i];
            if ([name isEqual:FilesConnect]) return @"connect";
            if (outPath) *outPath = favoritePath(name);
            if ([volumeRoots objectForKey:name] && NSPointInRect(p, [self ejectRectInRow:[self sideRow:i favorite:NO]]))
                return [@"eject:" stringByAppendingString:name];
            return [@"loc:" stringByAppendingString:name];
        }
    }
    return nil;
}

- (NSString *)sidebarPathAt:(NSPoint)p
{
    NSString *path = nil;
    [self sidebarRowKeyAt:p outPath:&path];
    return path;
}

- (void)favoritesChanged:(NSNotification *)note
{
    sidebarOffset = MAX(0, MIN(sidebarOffset, [self sidebarScrollLimit]));
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)drawSidebar:(CGFloat)height
{
    NSRect sb = [self sidebarRect];
    if (NSIsEmptyRect(sb)) return;
    CGFloat sx = NSMinX(sb), width = NSWidth(sb);
    BOOL rtl = LMViewIsRTL(self);
    BOOL keyWin = [[self window] isKeyWindow];
    BOOL canHover = keyWin && ![LMReview activeIn:[self window]];
    LMPalette palette = LMPaletteCurrent();
    [LMRawColor(palette.sidebarBg) setFill];
    NSRectFill(sb);
    palette.accentSoft = LMSelectionOnSurface(&palette, palette.sidebarBg, keyWin);
    BOOL inserting = (reordering && insertion != NSNotFound) || dropTargetKind == DropTargetPinFavorite;

    CGFloat ruleX = rtl ? NSMinX(sb) : (NSMaxX(sb) - LMStrokeRule);
    [LMRawColor(palette.border) setFill];
    NSRectFill(NSMakeRect(ruleX, NSMinY(sb), LMStrokeRule, NSHeight(sb)));

    if (![self needsToDrawRect:sb]) return;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(sb);

    unsigned headingColor = LMEnsureContrast(inserting ? palette.ink : palette.mutedStrong, palette.sidebarBg, palette.dark, 4.5);
    unsigned mutedOnSidebar = LMEnsureContrast(palette.mutedStrong, palette.sidebarBg, palette.dark, 4.5);

    CGFloat barW = [self sidebarScrollerWidth];
    NSString *heading = reordering && inserting ? @"Reorder Favorites" : (favoriteDropHeading ?: @"Favorites");
    if (dropTargetKind == DropTargetPinFavorite) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName];
        if ([dropHint sizeWithAttributes:attrs].width <= width - 32 - barW) heading = dropHint;
    }
    NSRect favHdr = LMLogicalRect(sb, NSMakeRect(sx + 20, [self favoriteTop] - 22, MAX(16, width - 32 - barW), 16), rtl);
    NSRect locHdr = LMLogicalRect(sb, NSMakeRect(sx + 20, [self locationsTop] - 22, MAX(16, width - 32 - barW), 16), rtl);
    LMDrawLabel(heading, favHdr, LMFont(11, YES), LMRawColor(headingColor));
    LMDrawLabel(@"Locations", locHdr, LMFont(11, YES), LMRawColor(mutedOnSidebar));
    if (![favoritePaths count]) {
        NSRect emptyRect = LMLogicalRect(sb, NSMakeRect(sx + 20, [self favoriteTop] + 6, MAX(16, width - 32 - barW), 18), rtl);
        LMDrawLabel(@"Drag a folder here", emptyRect, LMFont(LMTypeCaptionSize, NO), LMRawColor(mutedOnSidebar));
    }

    NSArray *places = [self locationNames];
    NSCountedSet *names = [[[NSCountedSet alloc] init] autorelease];
    for (NSString *path in favoritePaths) [names addObject:[self favoriteName:path]];
    NSUInteger count = [favoritePaths count];
    NSRect selectedPill = NSZeroRect;
    BOOL drewActive = NO;

    for (NSUInteger i = 0; i < count + [places count]; i++) {
        BOOL favorite = i < count;
        NSRect pill = [self sideRow:favorite ? i : i - count favorite:favorite];
        CGFloat y = NSMinY(pill);
        if (y > height || y + LMSizeTarget < NSMinY(sb)) continue;
        NSString *name = favorite ? nil : [places objectAtIndex:i - count];
        BOOL connect = [name isEqual:FilesConnect];
        NSString *path = favorite ? [favoritePaths objectAtIndex:i] : (connect ? nil : favoritePath(name));
        NSString *rowKey = favorite ? [@"fav:" stringByAppendingString:path]
                                    : connect ? @"connect" : [@"loc:" stringByAppendingString:name];
        if (favorite) name = [self favoriteName:path];
        BOOL remote = !favorite && [driveRoots objectForKey:name] != nil;
        BOOL volume = !favorite && [volumeRoots objectForKey:name] != nil;
        BOOL active = remote ? [driveRoot([self currentPath]) isEqual:path]
            : volume ? [volumeName([self currentPath]) isEqual:name] : [[self currentPath] isEqual:path];
        if (active && !drewActive) {
            selectedPill = pill;
            drewActive = YES;
        } else if (active && drewActive) {
            // Avoid highlighting both a Favorite and a Location simultaneously for the same path.
            active = NO;
        }

        BOOL isHovered = canHover && hoveredSidebarKey && [hoveredSidebarKey isEqual:rowKey] && !reordering;
        BOOL isPressed = canHover && pressedSidebarKey && [pressedSidebarKey isEqual:rowKey] && !reordering;
        FilesMotionBox *mBox = [self motionBoxForSidebarKey:rowKey create:(isHovered || isPressed)];
        CGFloat rowWash = 0.0, rowPress = 0.0;
        if (mBox) {
            LMControlUpdate(&mBox->motion, self, YES, isHovered, isPressed, active);
            rowWash = mBox->motion.wash.value;
            rowPress = MAX(0.0, MIN(1.0, mBox->motion.press.value));
        }

        if (active || (favorite && [dragFavorite isEqual:path] && reordering)) {
            LMCollectionDrawSelection(pill, active, favorite && [dragFavorite isEqual:path] && reordering, palette);
        }
        if (rowWash > 0.001) {
            CGFloat rad = LMInterpolateRadius(LMRadiusSelection, LMRadiusControlPressed, rowPress);
            CGFloat alpha = active ? MAX(0.0, rowWash - LMOpacityHover) : rowWash;
            if (alpha > 0.001) {
                [[LMRawColor(palette.ink) colorWithAlphaComponent:alpha] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:rad yRadius:rad] fill];
            }
        }
        if (!favorite && dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:path]) {
            [self drawDropOutline:pill radius:7];
        }

        LMIcon icon = [path isEqual:FilesRecents] ? LMIconHistory : (connect || (volume && networkVolume(name))) ? LMIconGlobe : volume ? (volumeImage(name) ? LMIconArchive : LMIconDrive) : [path isEqual:documentsRoot()] ? LMIconHome :
            [name isEqual:@"Pictures"] || [name isEqual:@"Assets"] ? LMIconImage :
            [name isEqual:@"Notes"] || [name isEqual:@"Documents"] ? LMIconDocument :
            [name isEqual:@"Archive"] || [name isEqual:@"File System"] ? LMIconArchive :
            [name isEqual:@"Trash"] ? LMIconTrash : LMIconFolder;

        CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * rowPress);
        CGFloat iconSide = 18.0 * iconScale;
        NSRect iconSlot = LMLogicalRect(pill, NSMakeRect(NSMinX(pill) + 9, NSMidY(pill) - 9, 18, 18), rtl);
        NSRect iconDraw = NSMakeRect(NSMidX(iconSlot) - iconSide * 0.5, NSMidY(iconSlot) - iconSide * 0.5, iconSide, iconSide);
        unsigned rowBg = active ? palette.accentSoft : palette.sidebarBg;
        unsigned iconHex = active
            ? LMEnsureContrast(palette.accentText, rowBg, palette.dark, 3.2)
            : LMEnsureContrast(palette.mutedStrong, rowBg, palette.dark, 3.2);
        LMDrawIcon(icon, iconDraw, LMRawColor(iconHex), rtl);

        unsigned rowInk = LMEnsureContrast(palette.ink, rowBg, palette.dark, 4.5);
        unsigned rowSub = LMEnsureContrast(active ? palette.ink : palette.mutedStrong, rowBg, palette.dark, 4.5);

        CGFloat starReserve = (favorite && (active || isHovered)) ? 18.0 : 0.0;
        if (starReserve > 0) {
            NSRect starRect = LMLogicalRect(pill, NSMakeRect(NSMaxX(pill) - 20, NSMidY(pill) - 6, 12, 12), rtl);
            LMDrawStar(starRect, YES, palette, rowBg);
        }

        if (volume) {
            // Always visible: the control is how a person learns the volume can be released.
            NSString *ejectKey = [@"eject:" stringByAppendingString:name];
            BOOL over = canHover && [hoveredSidebarKey isEqual:ejectKey], down = canHover && [pressedSidebarKey isEqual:ejectKey];
            FilesMotionBox *box = [self motionBoxForSidebarKey:ejectKey create:(over || down)];
            NSRect target = [self ejectRectInRow:pill];
            if (box) {
                LMControlUpdate(&box->motion, self, YES, over, down, NO);
                CGFloat wash = box->motion.wash.value;
                if (wash > 0.001) {
                    [[LMRawColor(palette.ink) colorWithAlphaComponent:wash] setFill];
                    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(target, 4, 4)] fill];
                }
            }
            BOOL busy = [ejecting objectForKey:name] != nil;
            LMDrawIcon(LMIconEject, NSInsetRect(target, 9, 9),
                [LMRawColor(over && !busy ? rowInk : rowSub) colorWithAlphaComponent:busy ? LMOpacityDisabledInk : 1.0], rtl);
            starReserve = NSHeight(pill) - 8;
        }
        CGFloat textLead = 34.0;
        CGFloat textW = MAX(16, NSWidth(pill) - textLead - 8 - starReserve);
        if (favorite && ([failedPath isEqual:path] || [names countForObject:name] > 1)) {
            NSString *parent = [path stringByDeletingLastPathComponent];
            NSRect r1 = LMLogicalRect(pill, NSMakeRect(NSMinX(pill) + textLead, y + 1, textW, 15), rtl);
            NSRect r2 = LMLogicalRect(pill, NSMakeRect(NSMinX(pill) + textLead, y + 15, textW, 15), rtl);
            LMDrawLabel(name, r1, LMFont(12, YES), LMRawColor(rowInk));
            LMDrawLabel([failedPath isEqual:path] ? @"Unavailable" : [self favoriteName:parent],
                        r2, LMFont(11, NO), LMRawColor(rowSub));
        } else if ((volume && networkVolume(name)) || (remote && [name hasPrefix:@"Google Drive · "])) {
            NSString *title = @"Google Drive", *detail = nil;
            if (volume) {
                title = name;
                detail = [[[volumeRoots objectForKey:name] objectForKey:@"network"] uppercaseString];
                // Make room for both parts of GVfs names like “Family on studio”.
                NSRange on = [name rangeOfString:@" on " options:NSBackwardsSearch];
                if (on.location != NSNotFound) {
                    title = [name substringToIndex:on.location];
                    detail = [NSString stringWithFormat:@"%@ · %@", detail, [name substringFromIndex:NSMaxRange(on)]];
                }
            } else detail = [name substringFromIndex:[@"Google Drive · " length]];
            NSRect r1 = LMLogicalRect(pill, NSMakeRect(NSMinX(pill) + textLead, y + 1, textW, 15), rtl);
            NSRect r2 = LMLogicalRect(pill, NSMakeRect(NSMinX(pill) + textLead, y + 15, textW, 14), rtl);
            LMDrawLabel(title, r1, LMFont(12, YES), LMRawColor(rowInk));
            LMDrawLabel(detail, r2, LMFont(10.5, NO), LMRawColor(rowSub));
        } else {
            NSRect r1 = LMLogicalRect(pill, NSMakeRect(NSMinX(pill) + textLead, y + 6, textW, 20), rtl);
            LMDrawLabel(name, r1, LMFont(13, active), LMRawColor(rowInk));
        }
    }

    // Traveling leading accent bar across active sidebar rows (LMSpringSpatialDefault).
    if (drewActive && !NSIsEmptyRect(selectedPill)) {
        NSTimeInterval now = LMMotionNow();
        BOOL snap = !sidebarMarkReady || fabs(sidebarMarkOffset - sidebarOffset) > 0.5 ||
            fabs(sidebarMarkX - NSMinX(selectedPill)) > 0.5 || !keyWin || LMReducedMotion();
        sidebarMarkReady = YES;
        sidebarMarkOffset = sidebarOffset;
        sidebarMarkX = NSMinX(selectedPill);
        LMSpringTargetSpatial(&sidebarMarkY, NSMinY(selectedPill), now, LMSpringSpatialDefault, 0.25, snap);
        BOOL moving = LMSpringAdvance(&sidebarMarkY, now);
        if (keyWin) {
            CGFloat barH = LMSpace4;
            CGFloat barInset = floor((NSHeight(selectedPill) - barH) * 0.5);
            CGFloat barX = rtl ? (NSMaxX(selectedPill) - LMStrokeFocusGap - LMStrokeFocus)
                               : (NSMinX(selectedPill) + LMStrokeFocusGap);
            NSRect bar = NSMakeRect(barX, round(sidebarMarkY.value) + barInset, LMStrokeFocus, barH);
            unsigned barHex = LMEnsureContrast(palette.accentFocus, palette.accentSoft, palette.dark, 3.0);
            [LMRawColor(barHex) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:LMStrokeFocus * 0.5 yRadius:LMStrokeFocus * 0.5] fill];
        }
        if (moving) LMRequestFrame(self, &sidebarMarkRequested);
    } else {
        sidebarMarkReady = NO;
    }

    if (inserting) {
        CGFloat lineY = [self favoriteTop] + 34 * insertion - LMStrokeFocus;
        unsigned insHex = LMEnsureContrast(palette.accentFocus, palette.sidebarBg, palette.dark, 3.0);
        [LMRawColor(insHex) setFill];
        NSRect insLine = LMLogicalRect(sb, NSMakeRect(sx + LMSpace3, lineY, MAX(16, width - 2 * LMSpace3 - barW), LMStrokeFocus), rtl);
        NSRectFill(insLine);
        CGFloat dotX = rtl ? (NSMaxX(insLine) - 3) : (NSMinX(insLine) - 3);
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(dotX, lineY - 2, 6, 6)] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}
