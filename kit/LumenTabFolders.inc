// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
// A folder changes the scope of the list, never the selected document.
- (NSString *)openGroup { return openGroup; }
- (void)enterGroup:(NSString *)group {
    if (openGroup == group || [openGroup isEqual:group]) return;
    if (!openGroup) overviewScroll = [pane documentVisibleRect].origin;
    [openGroup release]; openGroup = [group copy];
    [hoverKey release]; hoverKey = nil;
    lmTabLastKey = NSNotFound; lmTabLastY = -1;
}
- (void)allTabs:(id)sender {
    LMBarButton *from = [groupHeadings objectForKey:openGroup];
    [self enterGroup:nil]; [self arrange];
    [list scrollPoint:overviewScroll];
    if ([[self window] firstResponder] == back) [[self window] makeFirstResponder:from];
}
- (void)hoverTab:(NSNumber *)key {
    if (hoverKey == key || [hoverKey isEqual:key]) return;
    [hoverKey release]; hoverKey = [key retain];
    if (folderNavigation) [self arrange];
}
- (void)placeSection:(NSTextField *)label title:(NSString *)title at:(CGFloat)y width:(CGFloat)width {
    [label setHidden:NO]; [label setStringValue:title];
    [label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [label setTextColor:label == collectionTitle ? LMColorInk() : LMColorMuted()];
    [label setFrame:NSMakeRect(LMSpace4,y,MAX(0,width-2*LMSpace4),LMTypeLabelHeight)];
    [label setToolTip:title];
}
- (void)arrangeFolders:(CGFloat)w palette:(LMPalette)p {
    CGFloat size = LMSizeTarget, inset = LMSpace2;
    CGFloat available = w-3*size-inset;
    if (openGroup) {
        [back setFrame:NSMakeRect(rtl ? w-available : inset,inset,available-inset,size)];
        [(LMTabItem *)back showTitle:available < 3*size ? @"Back" : @"All chats" icon:LMIconBack detail:NO count:0 arrow:-1];
        [back configure:@"All chats" label:@"" selected:NO palette:p];
    } else {
        [self placeSection:collectionTitle title:@"Chats" at:(LMSizeHeader-LMTypeLabelHeight)/2 width:available];
        if (rtl) [collectionTitle setFrameOrigin:NSMakePoint(w-available+LMSpace4,NSMinY([collectionTitle frame]))];
    }
    CGFloat x = inset;
    for (LMBarButton *control in [NSArray arrayWithObjects:create,find,pin,nil]) {
        [control setFrame:NSMakeRect(rtl ? x : w-x-size,inset,size,size)]; x += size;
    }
    [pin setIcon:LMIconSidebarTrailing];


    NSMutableArray *needs = [NSMutableArray array], *groups = [NSMutableArray array], *solo = [NSMutableArray array];
    NSMutableDictionary *members = [NSMutableDictionary dictionary], *names = [NSMutableDictionary dictionary];
    for (NSUInteger i=0; i<[keys count]; i++) {
        NSNumber *key = [keys objectAtIndex:i];
        [names setObject:[titles objectAtIndex:i] forKey:key];
        if (i >= openCount) continue;
        NSString *gid = [self groupID:key];
        BOOL waiting = [owner tabActivityForID:[key integerValue]] == LMTabNeedsAttention;
        if (waiting) [needs addObject:key];
        if (gid) {
            if (![members objectForKey:gid]) {
                [members setObject:[NSMutableArray array] forKey:gid];
                if (!openGroup) [groups addObject:gid];
            }
            [[members objectForKey:gid] addObject:key];
        }
        if (!waiting && ((!gid && !openGroup) || [gid isEqual:openGroup])) [solo addObject:key];
    }
    NSUInteger archived = openGroup ? 0 : [keys count]-openCount;
    BOOL separate = [groups count] || [needs count] || openGroup;
    CGFloat y = 0;
    NSMutableArray *rows = [NSMutableArray array];
    if ([needs count]) { [rows addObject:needsTitle]; [rows addObjectsFromArray:needs]; }
    if ([groups count]) { [rows addObject:groupsTitle]; [rows addObjectsFromArray:groups]; }
    if (openGroup && [self renameItemForButton:folderTitle]) [rows addObject:folderTitle];
    else if (openGroup || ([solo count] && separate)) [rows addObject:othersTitle];
    [rows addObjectsFromArray:solo];
    if (archived) {
        [rows addObject:archiveHeading];
        if (showingArchive) [rows addObjectsFromArray:[keys subarrayWithRange:NSMakeRange(openCount,archived)]];
    }
    CGFloat height = [rows count]*LMSizeRow + [groups count]*(2*size-LMSizeRow);
    CGFloat gap = archived && !showingArchive ? MAX(0,[pane contentSize].height-height) : 0;
    height += gap;
    [list setFrameSize:NSMakeSize(w,height)];
    CGFloat width = [pane contentSize].width;
    [list setFrameSize:NSMakeSize(width,height)]; [mark setFrame:[list bounds]];
    for (NSTextField *label in [NSArray arrayWithObjects:groupsTitle,needsTitle,othersTitle,nil])
        [label setHidden:![rows containsObject:label]];
    [folderTitle setHidden:![rows containsObject:folderTitle]];
    [archiveHeading setHidden:!archived];
    for (NSString *gid in groupHeadings) {
        [[groupHeadings objectForKey:gid] setHidden:openGroup != nil];
        [[shortcuts objectForKey:gid] setHidden:openGroup != nil];
    }
    NSMutableArray *navigation = [NSMutableArray array];
    NSRect active = NSZeroRect;
    NSNumber *current = [NSNumber numberWithInteger:selected];
    NSSet *visible = [NSSet setWithArray:rows];
    for (NSNumber *key in keys) {
        BOOL hidden = ![visible containsObject:key];
        [[buttons objectForKey:key] setHidden:hidden];
        if (hidden) [[closers objectForKey:key] setHidden:YES];
    }
    for (id row in rows) {
        NSRect frame = NSMakeRect(inset,y,width-2*inset,LMSizeRow);
        if ([row isKindOfClass:[NSTextField class]]) {
            NSString *title = row == needsTitle ? @"Needs you" : row == groupsTitle ? @"Groups" : @"Other chats";
            if (row == othersTitle && openGroup)
                title = [self groupTitle:openGroup fallback:[[members objectForKey:openGroup] firstObject]];
            [self placeSection:row title:title at:y+LMSpace3 width:width];
        } else if (row == folderTitle) {
            NSString *title = [self groupTitle:openGroup fallback:[[members objectForKey:openGroup] firstObject]];
            [folderTitle setFrame:frame];
            [(LMTabItem *)folderTitle showTitle:title icon:-1 detail:NO count:0 arrow:LMIconEdit];
            [folderTitle configure:[@"Rename Group, " stringByAppendingString:title] label:@"" selected:NO palette:p];
            [navigation addObject:folderTitle];
        } else if (row == archiveHeading) {
            y += gap; frame.origin.y = y;
            NSString *name = [NSString stringWithFormat:@"%@ Archived (%lu)",showingArchive ? @"Hide" : @"Show",(unsigned long)archived];
            [archiveHeading setFrame:frame];
            [(LMTabItem *)archiveHeading showTitle:@"Archived" icon:LMIconArchive detail:NO count:archived
                arrow:showingArchive ? LMIconChevronDown : LMIconChevron];
            [archiveHeading configure:name label:@"" selected:NO palette:p];
            [navigation addObject:archiveHeading];
        } else if ([row isKindOfClass:[NSString class]]) {
            NSArray *items = [members objectForKey:row];
            LMTabItem *heading = [groupHeadings objectForKey:row], *jump = [shortcuts objectForKey:row];
            if (!heading) {
                heading = (LMTabItem *)[self buttonIn:list action:@selector(toggleGroup:)];
                [heading setDrawsSelectedBackground:NO];
                jump = (LMTabItem *)[self buttonIn:list action:@selector(choose:)];
                [groupHeadings setObject:heading forKey:row]; [shortcuts setObject:jump forKey:row];
            }
            NSString *title = [self groupTitle:row fallback:[items firstObject]];
            BOOL chosen = [items containsObject:current] && ![needs containsObject:current];
            NSNumber *preview = chosen ? current : nil;
            if (!chosen) for (NSNumber *item in items) {
                // Waiting members already have a direct row at the top of the list.
                if ([needs containsObject:item]) continue;
                if ([owner tabActivityForID:[item integerValue]] == LMTabWorking) { preview = item; break; }
                if (!preview || [[names objectForKey:preview] isEqual:title]) preview = item;
            }
            if (!preview) preview = [items firstObject];
            LMTabActivity state = [owner tabActivityForID:[preview integerValue]];
            NSString *detail = [names objectForKey:preview];
            NSString *status = state == LMTabNeedsAttention ? @", needs you" : state == LMTabWorking ? @", working" : @"";
            frame.size.height = size;
            [heading setFrame:frame];
            [heading showTitle:title icon:LMIconFolder detail:NO count:[items count] arrow:LMIconChevron];
            [heading configure:[NSString stringWithFormat:@"Open %@, %lu %@", title,(unsigned long)[items count],
                [items count] == 1 ? @"chat" : @"chats"] label:@"" selected:chosen palette:p];
            [heading setDropTarget:dropTarget && [items containsObject:dropTarget]];
            [jump setFrame:NSOffsetRect(frame,0,size)]; [jump setTag:[preview integerValue]];
            [jump showTitle:detail icon:state == LMTabWorking ? LMIconClock : state == LMTabNeedsAttention ?
                LMIconWarning : -1 detail:YES count:0 arrow:-1];
            [jump configure:[NSString stringWithFormat:@"Go to %@%@",detail,status] label:@"" selected:NO palette:p];
            [navigation addObject:heading]; [navigation addObject:jump];
            if (chosen) active = NSUnionRect(frame,[jump frame]);
            y += 2*size; continue;
        } else {
            NSInteger key = [row integerValue];
            BOOL saved = archiveHeading && [owner isArchivedTabID:key], chosen = [row isEqual:current];
            LMTabActivity state = [owner tabActivityForID:key];
            LMTabItem *item = [buttons objectForKey:row];
            LMBarButton *close = [closers objectForKey:row];
            NSString *title = [names objectForKey:row];
            NSString *name = [NSString stringWithFormat:@"%@%@%@, %lu of %lu",saved ? @"Restore " : @"",title,
                state == LMTabWorking ? @", working" : state == LMTabNeedsAttention ? @", needs you" : @"",
                (unsigned long)[keys indexOfObject:row]+1,(unsigned long)[keys count]];
            BOOL reveal = !saved && (!archiveHeading || [owner canArchiveTabID:key]) && ([hoverKey isEqual:row] ||
                [[self window] firstResponder] == item || [[self window] firstResponder] == close);
            [close setHidden:!reveal];
            if (reveal) {
                [close setFrame:NSMakeRect(rtl ? inset : NSMaxX(frame)-size,y,size,LMSizeRow)];
                [close setIcon:LMIconArchive]; [close setEnabled:YES];
                [close configure:[@"Archive " stringByAppendingString:title] label:@"" selected:NO palette:p];
                frame.size.width -= size; if (rtl) frame.origin.x += size;
            }
            [item setFrame:frame]; [item setDropTarget:[dropTarget isEqual:row]];
            [item showTitle:title icon:state == LMTabWorking ? LMIconClock : state == LMTabNeedsAttention ?
                LMIconWarning : LMIconDocument detail:NO count:0 arrow:-1];
            [item configure:name label:@"" selected:chosen palette:p];
            if (!saved) [navigation addObject:item];
            if (chosen) active = frame;
        }
        y += LMSizeRow;
    }
    [self showMark:active key:selected changed:!folderNavigation palette:p];
    lmTabLastSearch = NO;
    [folderNavigation release]; folderNavigation = [navigation copy];
}
