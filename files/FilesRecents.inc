// SPDX-License-Identifier: GPL-2.0-or-later
// A virtual location. Only file paths from the published snapshot are actionable.
// Headings take layout space, but never participate in selection or keyboard moves.
- (BOOL)inRecents { return [[self currentPath] isEqual:FilesRecents]; }

- (void)goRecents:(id)sender { [self navigate:FilesRecents record:YES]; }

- (void)revealRecent:(id)sender
{
    if (![self inRecents] || [[collection selectedKeys] count] != 1) return;
    NSString *path = [[[selection path] copy] autorelease];
    if (!LMFSUnknown(path) && !LMFSExists(path, NULL)) {
        [self showStatus:@"This file is no longer available."];
        [self reloadFolder:self];
        return;
    }
    [self revealFile:path];
}

- (void)forgetRecents:(id)sender
{
    if (![self inRecents] || ![[collection selectedKeys] count]) return;
    NSArray *paths = [[self selectedNodes] valueForKey:@"path"];
    if (!LMRecentForget(paths)) {
        [self showStatus:@"Could not update recent files. Try again."];
        return;
    }
    [self quickLookClose];
    [self reloadFolder:self];
    [self showStatus:@"Removed from Recents. Files are unchanged."];
}

// Read the local store and third-party bookmarks away from AppKit. A later
// navigation, tab switch or refresh supersedes this result.
- (void)readRecents:(NSNumber *)generation
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSArray *records = LMRecentItems();
    NSArray *reply = [NSArray arrayWithObjects:generation, records,
        [LMRecentPreferences() objectForKey:@"enabled"], nil];
    [self performSelectorOnMainThread:@selector(recentsReady:) withObject:reply waitUntilDone:NO];
    [pool drain];
}

- (void)loadRecentsKeepingOrder:(BOOL)stable
{
    if (!directoryReads) {
        directoryReads = [NSOperationQueue new];
        [directoryReads setMaxConcurrentOperationCount:2];
    }
    keepRecentOrder = stable;
    NSNumber *generation = [NSNumber numberWithUnsignedInteger:++recentGeneration];
    NSInvocationOperation *op = [[NSInvocationOperation alloc] initWithTarget:self
        selector:@selector(readRecents:) object:generation];
    [directoryReads addOperation:op];
    [op release];
}

- (void)recentsReady:(NSArray *)reply
{
    if (closingWindow || ![self inRecents] || [[reply firstObject] unsignedIntegerValue] != recentGeneration) return;
    NSArray *records = [reply objectAtIndex:1];
    recentEnabled = [[reply lastObject] boolValue];
    // Never move a row underneath the pointer after Open. Still apply privacy
    // changes immediately. A fresh visit or explicit Refresh adopts the new order.
    if (keepRecentOrder && [recentRecords count]) {
        NSSet *allowed = [NSSet setWithArray:[records valueForKey:@"path"]];
        NSMutableArray *kept = [NSMutableArray array];
        for (NSDictionary *record in recentRecords)
            if ([allowed containsObject:[record objectForKey:@"path"]]) [kept addObject:record];
        records = kept;
    }
    [recentRecords release];
    recentRecords = [records copy];
    if (pendingRecentSelection) {
        [collection release];
        collection = pendingRecentSelection; pendingRecentSelection = nil;
        [self activeTab]->scrollOffset = pendingRecentScroll;
    }
    [self refresh];
}

static NSString *recentWhere(NSString *path, CGFloat width)
{
    NSString *parent = [path stringByDeletingLastPathComponent];
    NSString *root = documentsRoot();
    if ([parent isEqual:root]) return installedSession() ? @"Home" : [root lastPathComponent];
    if ([parent hasPrefix:[root stringByAppendingString:@"/"]]) parent = [parent substringFromIndex:[root length]+1];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeCaptionSize,NO) forKey:NSFontAttributeName];
    if ([parent sizeWithAttributes:attrs].width <= width) return parent;
    // Preserve the project or folder nearest the file when its ancestors do not fit.
    NSString *suffix = [parent lastPathComponent];
    NSString *candidate = [parent stringByDeletingLastPathComponent];
    while ([candidate length] && ![candidate isEqual:@"/"]) {
        NSString *longer = [[candidate lastPathComponent] stringByAppendingPathComponent:suffix];
        if ([[@"…/" stringByAppendingString:longer] sizeWithAttributes:attrs].width > width) break;
        suffix = longer;
        candidate = [candidate stringByDeletingLastPathComponent];
    }
    return [@"…/" stringByAppendingString:suffix];
}

- (void)filterRecents:(NSString *)query into:(NSMutableArray *)visible
{
    NSArray *terms = [query componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSCalendarDate *now = [NSCalendarDate calendarDate];
    NSCalendarDate *today = [NSCalendarDate dateWithYear:[now yearOfCommonEra] month:[now monthOfYear]
        day:[now dayOfMonth] hour:0 minute:0 second:0 timeZone:[now timeZone]];
    NSDate *yesterday = [today dateByAddingYears:0 months:0 days:-1 hours:0 minutes:0 seconds:0];
    NSDate *week = [today dateByAddingYears:0 months:0 days:-8 hours:0 minutes:0 seconds:0];
    NSMutableDictionary *times = [NSMutableDictionary dictionary];
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    NSString *last = nil;
    for (NSDictionary *entry in recentRecords) {
        NSString *path = [entry objectForKey:@"path"];
        BOOL matches = YES;
        for (NSString *term in terms) {
            if ([term length] && [path rangeOfString:term options:NSCaseInsensitiveSearch].location == NSNotFound) {
                matches = NO; break;
            }
        }
        if (!matches || !isStrictlyInsideRoot(path)) continue;
        FSNode *node = [LMFSNode nodeWithPath:path];
        if (![node isPlain] || [node isLink]) continue;
        NSCalendarDate *used = [NSCalendarDate dateWithTimeIntervalSince1970:[[entry objectForKey:@"timestamp"] doubleValue]];
        NSString *group = [used compare:today] != NSOrderedAscending ? @"Today"
            : [used compare:yesterday] != NSOrderedAscending ? @"Yesterday"
            : [used compare:week] != NSOrderedAscending ? @"Previous 7 Days" : @"Earlier";
        if (![group isEqual:last]) {
            [groups setObject:group forKey:[NSNumber numberWithUnsignedInteger:[visible count]]];
            last = group;
        }
        [times setObject:[used compare:yesterday] == NSOrderedAscending ? LMFormatDate(used,nil,LMDateYear)
            : LMFormatTime(used,nil,NO) forKey:path];
        [visible addObject:node];
    }
    [recentTimes release]; recentTimes = [times copy];
    [recentGroups release]; recentGroups = [groups copy];
}

- (CGFloat)headingOffsetAtIndex:(NSUInteger)i
{
    CGFloat offset = 0;
    for (NSNumber *start in recentGroups)
        if ([start unsignedIntegerValue] <= i) offset += LMSizeTarget;
    return offset;
}

- (NSUInteger)itemAtPoint:(NSPoint)p
{
    if (![self inRecents]) return LMCollectionIndexAtPoint([self collectionLayout],p);
    // Undo the four possible header offsets before using the shared hit test.
    CGFloat y = p.y;
    for (NSNumber *start in recentGroups) {
        CGFloat bottom = NSMinY([self itemRect:[start unsignedIntegerValue]]);
        if (p.y >= bottom) y -= LMSizeTarget;
        else if (p.y >= bottom - LMSizeTarget) return NSNotFound;
    }
    p.y = y;
    return LMCollectionIndexAtPoint([self collectionLayout],p);
}

- (void)drawRecentFields:(FSNode *)node row:(NSRect)row ink:(NSColor *)ink detail:(NSColor *)detail active:(BOOL)active
{
    BOOL rtl = LMViewIsRTL(self);
    CGFloat w = NSWidth(row);
    BOOL compact = w < LMLayoutDetailMin + 2*LMSpace6;
    CGFloat when = w >= 310 ? 104 : 0;
    CGFloat where = compact ? 0 : floor((w-when)*0.43);
    CGFloat name = w - when - where;
    CGFloat y = NSMinY(row);
    CGFloat x = NSMinX(row);
    NSString *parent = node ? recentWhere([node path], compact ? name-54 : where-12) : nil;
    if (node) {
        NSRect icon = LMLogicalRect(row, NSMakeRect(x+12,y+7,27,27),rtl);
        drawNodeVisual(node, NSMinX(icon), NSMinY(icon), 27, showIconPreviews, NO);
    }
    LMDrawLabel(node ? displayNodeName(node) : @"Name",
        LMLogicalRect(row, NSMakeRect(x+48,y+(node && compact ? 2 : 10),name-54,19),rtl),
        LMFont(node ? LMTypeLabelSize : LMTypeCaptionSize, !node || active), ink);
    if (where || (node && compact)) {
        NSRect context = compact ? NSMakeRect(x+48,y+21,name-54,17) : NSMakeRect(x+name,y+11,where-12,18);
        LMDrawLabel(node ? parent : @"Where", LMLogicalRect(row,context,rtl), LMFont(LMTypeCaptionSize,!node),detail);
    }
    if (when) LMDrawLabel(node ? [recentTimes objectForKey:[node path]] : @"Last Used",
        LMLogicalRect(row,NSMakeRect(x+w-when,y+11,when-4,18),rtl),LMFont(LMTypeCaptionSize,!node),detail);
}
