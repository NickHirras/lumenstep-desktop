// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
// A folder changes the scope of the list, never the selected document.
- (NSString *)openGroup { return openGroup; }
- (void)enterGroup:(NSString *)group {
    if (openGroup == group || [openGroup isEqual:group]) return;
    if (!openGroup) overviewScroll = [pane documentVisibleRect].origin;
    [openGroup release]; openGroup = [group copy];
    if (openGroup) { [forwardGroup release]; forwardGroup = nil; }
    [hoverKey release]; hoverKey = nil;
    lmTabLastKey = NSNotFound; lmTabLastY = -1;
}
- (void)allTabs:(id)sender {
    if (!openGroup) return;
    LMBarButton *from = [groupHeadings objectForKey:openGroup];
    BOOL restoreFocus = sender == self || [[self window] firstResponder] == back;
    [forwardGroup release]; forwardGroup = [openGroup copy];
    [self enterGroup:nil]; [self arrange];
    [list scrollPoint:overviewScroll];
    if (restoreFocus) [[self window] makeFirstResponder:from];
}
- (NSNumber *)forwardGroupMember {
    if (!forwardGroup) return nil;
    for (NSUInteger i = 0; i < openCount; i++) {
        NSNumber *key = [keys objectAtIndex:i];
        if ([[self groupID:key] isEqual:forwardGroup]) return key;
    }
    return nil;
}

- (id)lumenNavigationIdentity { return openGroup ?: forwardGroup; }
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (!folderNavigation || searching || [self isHiddenOrHasHiddenAncestor]) return nil;
    if (direction == -1 && openGroup) return @"All chats";
    if (direction != 1 || openGroup) return nil;
    NSNumber *member = [self forwardGroupMember];
    return member ? [self groupTitle:forwardGroup fallback:member] : nil;
}

- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    NSResponder *focus = [[self window] firstResponder];
    BOOL moveFocus = point.x < 0 || ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:self]);
    if (direction == -1) {
        [self allTabs:moveFocus ? self : nil];
    } else {
        LMBarButton *heading = [groupHeadings objectForKey:forwardGroup];
        [self toggleGroup:heading];
        if (moveFocus) [[self window] makeFirstResponder:back];
    }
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
    if ([self reports]) {
        CGFloat points = (label == collectionTitle ? LMTypeLabelSize : LMTypeCaptionSize)*[self textScale];
        // The header shares its line with three buttons: large text stops growing where it would be cut.
        if (label == collectionTitle)
            while (points > LMTypeLabelSize && [LMFont(points,YES) widthOfString:title] > width-2*LMSpace4-LMSpace1)
                points -= 1;
        [label setFont:LMFont(points,YES)];
    }
    [label setFrame:NSMakeRect(LMSpace4,y,MAX(0,width-2*LMSpace4),ceil(LMTypeLabelHeight*[self textScale]))];
    [label setToolTip:title];
}
- (void)arrangeFolders:(CGFloat)w palette:(LMPalette)p {
    CGFloat size = LMSizeTarget, inset = LMSpace2;
    CGFloat available = w-3*size-inset;
    if (openGroup) {
        CGFloat line = MAX(size,MIN(LMSizeHeader,ceil(LMTypeLabelHeight*[self textScale])));
        [back setFrame:NSMakeRect(rtl ? w-available : inset,(LMSizeHeader-line)/2,available-inset,line)];
        // Like the header beside it, Back stops growing where its word would be cut.
        CGFloat large = [self textScale];
        NSString *word = available < 3*size*large ? @"Back" : @"All chats";
        while (large > 1 && [LMFont(LMTypeLabelSize*large,NO) widthOfString:word]
                > available-inset-4*LMSpace2-ceil(LMTypeCaptionHeight*large)) large -= 0.1;
        [(LMTabItem *)back setScale:large];
        [(LMTabItem *)back showTitle:word icon:LMIconBack detail:NO count:0 arrow:-1];
        [back configure:@"All chats" label:@"" selected:NO palette:p];
    } else {
        [self placeSection:collectionTitle title:@"Chats"
            at:(LMSizeHeader-ceil(LMTypeLabelHeight*[self textScale]))/2 width:available];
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
    CGFloat scale = [self textScale], plain = [self plainRow], tall = [self stackedRow];
    CGFloat headingHeight = MAX(size,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    CGFloat jumpHeight = MAX(size,ceil(LMTypeCaptionHeight*scale)+LMSpace4);
    CGFloat sectionHeight = MAX(LMSizeRow,ceil(LMTypeCaptionHeight*scale)+LMSpace5);
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    CGFloat height = 0;
    for (id row in rows) height += [row isKindOfClass:[NSTextField class]] ? sectionHeight :
        [row isKindOfClass:[NSString class]] ? headingHeight+jumpHeight :
        [row isKindOfClass:[NSNumber class]] && [self status:row] ? tall : plain;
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
        CGFloat rowHeight = [row isKindOfClass:[NSTextField class]] ? sectionHeight : plain;
        NSRect frame = NSMakeRect(inset,y,width-2*inset,rowHeight);
        if ([row isKindOfClass:[NSTextField class]]) {
            NSString *title = row == needsTitle ? @"Needs you" : row == groupsTitle ? @"Groups" : @"Other chats";
            if (row == othersTitle && openGroup)
                title = [self groupTitle:openGroup fallback:[[members objectForKey:openGroup] firstObject]];
            [self placeSection:row title:title at:y+LMSpace3 width:width];
        } else if (row == folderTitle) {
            NSString *title = [self groupTitle:openGroup fallback:[[members objectForKey:openGroup] firstObject]];
            [folderTitle setFrame:frame];
            [(LMTabItem *)folderTitle setScale:scale];
            [(LMTabItem *)folderTitle showTitle:title icon:-1 detail:NO count:0 arrow:LMIconEdit];
            [folderTitle configure:[@"Rename Group, " stringByAppendingString:title] label:@"" selected:NO palette:p];
            [navigation addObject:folderTitle];
        } else if (row == archiveHeading) {
            y += gap; frame.origin.y = y;
            NSString *name = [NSString stringWithFormat:@"%@ Archived (%lu)",showingArchive ? @"Hide" : @"Show",(unsigned long)archived];
            [archiveHeading setFrame:frame];
            [(LMTabItem *)archiveHeading setScale:scale];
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
            int best = 0;
            if (!chosen) for (NSNumber *item in items) {
                // Waiting members already have a direct row at the top of the list.
                if ([needs containsObject:item]) continue;
                int urgency = [owner tabActivityForID:[item integerValue]] == LMTabWorking ?
                    LMRowUrgency(LMRowWorking) : LMRowUrgency([[self status:item] state]);
                if (urgency > best) { preview = item; best = urgency; }
                else if (!best && (!preview || [[names objectForKey:preview] isEqual:title])) preview = item;
            }
            if (!preview) preview = [items firstObject];
            LMTabActivity state = [owner tabActivityForID:[preview integerValue]];
            NSString *detail = [names objectForKey:preview];
            NSString *status = state == LMTabNeedsAttention ? @", needs you" : state == LMTabWorking ? @", working" : @"";
            frame.size.height = headingHeight;
            [heading setFrame:frame];
            [heading setScale:scale];
            [heading showTitle:title icon:LMIconFolder detail:NO count:[items count] arrow:LMIconChevron];
            // A closed folder still says that something in it is waiting, at work or unseen.
            NSMutableString *held = [NSMutableString string];
            LMRowState urgent = LMRowQuiet;
            LMRowState order[] = {LMRowNeedsYou,LMRowWorking,LMRowFailed,LMRowStopped,LMRowFinished};
            NSString *said[] = {@"needs you",@"working",@"failed",@"stopped",@"finished"};
            for (int k=0; k<5; ++k) {
                NSUInteger n = 0;
                for (NSNumber *item in items) if ([[self status:item] state] == order[k]) ++n;
                if (!n) continue;
                if (!urgent) urgent = order[k];
                [held appendFormat:@", %lu %@",(unsigned long)n,said[k]];
            }
            [heading setState:urgent];
            [heading placeMark];
            [heading configure:[NSString stringWithFormat:@"Open %@, %lu %@%@", title,(unsigned long)[items count],
                [items count] == 1 ? @"chat" : @"chats",held] label:@"" selected:chosen palette:p];
            [heading setDropTarget:dropTarget && [items containsObject:dropTarget]];
            [jump setFrame:NSMakeRect(NSMinX(frame),NSMaxY(frame),NSWidth(frame),jumpHeight)];
            [jump setTag:[preview integerValue]];
            [jump setScale:scale];
            LMRowStatus *report = [self status:preview];
            [jump showTitle:detail icon:report || state == LMTabIdle ? -1 : state == LMTabWorking ?
                LMIconClock : LMIconWarning detail:YES count:0 arrow:-1];
            if (report) {
                [jump setBadge:[report timeAt:now]];
                [jump showTime:report text:[report timeAt:now]];
                [timedRows addObject:jump];
                status = [@", " stringByAppendingString:[report spokenAt:now]];
            }
            [jump setState:[report state]];
            [jump placeMark];
            [jump configure:[NSString stringWithFormat:@"Go to %@%@",detail,status] label:@"" selected:NO palette:p];
            [jump tell:report before:[@"Go to " stringByAppendingString:detail] after:@""];
            [navigation addObject:heading]; [navigation addObject:jump];
            if (chosen) active = NSUnionRect(frame,[jump frame]);
            y += headingHeight+jumpHeight; continue;
        } else {
            NSInteger key = [row integerValue];
            BOOL saved = archiveHeading && [owner isArchivedTabID:key], chosen = [row isEqual:current];
            LMTabActivity state = [owner tabActivityForID:key];
            LMTabItem *item = [buttons objectForKey:row];
            LMBarButton *close = [closers objectForKey:row];
            NSString *title = [names objectForKey:row];
            LMRowStatus *report = saved ? nil : [self status:row];
            NSString *said = report ? [@", " stringByAppendingString:[report spokenAt:now]] :
                state == LMTabWorking ? @", working" : state == LMTabNeedsAttention ? @", needs you" : @"";
            NSString *name = [NSString stringWithFormat:@"%@%@%@, %lu of %lu",saved ? @"Restore " : @"",title,said,
                (unsigned long)[keys indexOfObject:row]+1,(unsigned long)[keys count]];
            if (report) rowHeight = frame.size.height = tall;
            BOOL reveal = !saved && (!archiveHeading || [owner canArchiveTabID:key]) && ([hoverKey isEqual:row] ||
                [[self window] firstResponder] == item || [[self window] firstResponder] == close);
            [close setHidden:!reveal];
            if (reveal) {
                [close setFrame:NSMakeRect(rtl ? inset : NSMaxX(frame)-size,y+(rowHeight-LMSizeRow)/2,size,LMSizeRow)];
                [close setIcon:LMIconArchive]; [close setEnabled:YES];
                [close configure:[@"Archive " stringByAppendingString:title] label:@"" selected:NO palette:p];
                frame.size.width -= size; if (rtl) frame.origin.x += size;
            }
            [item setFrame:frame]; [item setDropTarget:[dropTarget isEqual:row]];
            [item setScale:scale];
            if (report) {
                [item showStacked:title status:report time:[report timeAt:now]];
                [item showTime:report text:[report timeAt:now]];
                [timedRows addObject:item];
            } else {
                [item showTitle:title icon:state == LMTabWorking ? LMIconClock : state == LMTabNeedsAttention ?
                    LMIconWarning : LMIconDocument detail:NO count:0 arrow:-1];
                [item setState:LMRowQuiet];
            }
            [item placeMark];
            [item configure:name label:@"" selected:chosen palette:p];
            [item tell:report before:title after:[NSString stringWithFormat:@", %lu of %lu",
                (unsigned long)[keys indexOfObject:row]+1,(unsigned long)[keys count]]];
            if (!saved) [navigation addObject:item];
            if (chosen) active = frame;
        }
        y += rowHeight;
    }
    [self showMark:active key:selected changed:!folderNavigation palette:p];
    lmTabLastSearch = NO;
    [folderNavigation release]; folderNavigation = [navigation copy];
}
