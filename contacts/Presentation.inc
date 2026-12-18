// SPDX-License-Identifier: GPL-2.0-or-later
- (BOOL)canBrowse { return !editing && !onlineWriting && ![LMReview activeIn:[self window]]; }

- (NSRect)frameAt:(NSUInteger)i books:(BOOL)books {
    if (books) return [[[sidebarTargets objectAtIndex:i] objectForKey:@"rect"] rectValue];
    return NSMakeRect(9,[[rowPositions objectAtIndex:i] doubleValue],NSWidth([list bounds])-18,47);
}

- (NSString *)labelAt:(NSUInteger)i books:(BOOL)books {
    if (books) {
        NSDictionary *target = [sidebarTargets objectAtIndex:i], *src = [target objectForKey:@"source"];
        NSString *kind = [target objectForKey:@"kind"];
        if (src) return LMPersonDescription(jsonString(src,@"name"),jsonString(src,@"account"),
            jsonBool(src,@"readonly") ? @"Read-only" : nil);
        if ([kind isEqual:@"local"]) return [target objectForKey:@"group"] ?
            property([target objectForKey:@"group"], ADGroupNameProperty) : @"All Contacts";
        if ([kind isEqual:@"favorites"]) return @"Favorites";
        return [kind isEqual:@"settings"] ? @"Online Accounts" : @"Retry";
    }
    if ([self isOnlineMode]) {
        NSDictionary *row = [onlineRows objectAtIndex:i];
        return LMPersonDescription(onlineRowTitle(row), [onlineRowEmails(row) firstObject] ?:
            [onlineRowPhones(row) firstObject], jsonString(activeOnlineSource,@"account"));
    }
    ADPerson *person = [visible objectAtIndex:i];
    return LMPersonDescription(personName(person), [multiEntries(person,ADEmailProperty) firstObject] ?:
        primaryText(person, ADPhoneProperty), isFavorite(person) ? @"Local, favorite" : @"Local");
}

- (void)publishCollections {
    NSMutableArray *keys = [NSMutableArray array];
    NSUInteger current = NSNotFound;
    for (NSDictionary *target in sidebarTargets) {
        NSString *kind = [target objectForKey:@"kind"];
        ADGroup *item = [target objectForKey:@"group"];
        NSString *source = jsonString([target objectForKey:@"source"],@"source");
        if (([kind isEqual:@"local"] && !activeOnlineSource && !favoritesOnly && item == group) ||
            ([kind isEqual:@"favorites"] && favoritesOnly) ||
            ([source length] && [source isEqual:jsonString(activeOnlineSource,@"source")])) current = [keys count];
        NSString *key = [NSString stringWithFormat:@"%@/%@/%@",kind,[item uniqueId] ?: @"",source];
        if ([keys containsObject:key]) key = [key stringByAppendingFormat:@"/%lu",(unsigned long)[keys count]];
        [keys addObject:key];
    }
    [sidebarView publish:keys selected:current];
    NSUInteger index = activeOnlineSource ? [onlineRows indexOfObjectIdenticalTo:selectedOnlineRow] :
        [visible indexOfObjectIdenticalTo:selection];
    [list publish:rowKeys selected:index];
}

- (void)selectIndex:(NSUInteger)i books:(BOOL)books enter:(BOOL)enter {
    if (![self canBrowse]) return;
    if (books) {
        NSRect frame = [self frameAt:i books:YES];
        NSString *kind = [[sidebarTargets objectAtIndex:i] objectForKey:@"kind"];
        [self sidebarClick:NSMakePoint(NSMidX(frame),NSMidY(frame))];
        if (![kind isEqual:@"settings"] && ![kind isEqual:@"retry-sources"]) [self showPage:LMList];
    } else if (i == NSNotFound) {
        selection = nil;
        [selectedOnlineId release]; selectedOnlineId = nil;
        [selectedOnlineDetail release]; selectedOnlineDetail = nil;
        [selectedOnlineRow release]; selectedOnlineRow = nil;
        [self layoutControls];
    } else {
        [self chooseRow:i];
        if (enter) [self showPage:LMDetail];
    }
}

- (void)showPage:(LMPane)destination {
    page = destination;
    [self layoutControls];
    NSView *focus = page == LMNavigation ? (NSView *)sidebarView : page == LMList ? (NSView *)list :
        (![edit isHidden] ? edit : ![exportButton isHidden] ? exportButton : back);
    if (![focus isHiddenOrHasHiddenAncestor]) [[self window] makeFirstResponder:focus];
}

- (void)goBack:(id)sender {
    if (![self canBrowse]) return;
    [self showPage:page == LMList && !SidebarWidth ? LMNavigation : LMList];
}

- (void)focusControl:(NSView *)control {
    [[self window] makeFirstResponder:control];
    if ([control superview] == card)
        [card scrollRectToVisible:NSInsetRect([control frame],0,-LMTypeBodyHeight)];
}

- (void)advanceFocus:(BOOL)reverse {
    id current = [[self window] firstResponder];
    NSInteger i = 0;
    for (NSView *view in keyOrder) {
        if (current == view || ([view isKindOfClass:[NSTextField class]] &&
            [(NSTextField *)view currentEditor] == current)) break;
        i++;
    }
    NSInteger count = [keyOrder count];
    if (count) [self focusControl:[keyOrder objectAtIndex:(i+count+(reverse ? -1 : 1))%count]];
}

- (void)tabStop:(NSControl *)control {
    if (![control isHiddenOrHasHiddenAncestor] && [control isEnabled]) [keyOrder addObject:control];
}

- (NSString *)fieldName:(NSUInteger)i {
    NSString *local[] = {@"First name",@"Last name",@"Job title",@"Company",@"Email",@"Phone",@"Notes"};
    NSString *remote[] = {@"First name",@"Last name",@"Email",@"Mobile",@"Company",@"Job title"};
    if (!editingOnline) return local[i];
    if (i>=2 && i<=2+extraEmailCount) return LMPersonFieldLabel(@"Email",i-2);
    return remote[i<2 ? i : i-extraEmailCount];
}

- (void)toggleMembership:(NSButton *)sender {
    NSString *key = [[groups objectAtIndex:[sender tag]] uniqueId];
    if ([sender state]) [editGroupIDs addObject:key];
    else [editGroupIDs removeObject:key];
    [self checkpoint:NO];
}

- (void)copyValue:(NSButton *)sender {
    if ([sender tag] >= [detailValues count]) return;
    NSString *value = [detailValues objectAtIndex:[sender tag]];
    if (!LMCopyPlainText(value,sender,[sender bounds]))
        [self showNotice:@"Could not copy. Try again." isError:YES isPositive:NO];
}

- (NSArray *)cardContent {
    BOOL online = [self isOnlineMode];
    NSDictionary *row = [self currentOnlineContact];
    NSMutableArray *values = [NSMutableArray array];
    if (editing) {
        [values addObject:creating ? @"New contact" : @"Edit contact"];
        [values addObject:online ? LMPersonDescription(jsonString(activeOnlineSource,@"name"),
            nil,jsonString(activeOnlineSource,@"account")) : @"Local address book"];
        return values;
    }
    if (!(online ? (id)row : (id)selection)) {
        [values addObject:onlineLoading && online ? @"Loading contacts…" :
            online && onlineError ? @"Address book unavailable" :
            [[search stringValue] length] ? @"No matches" : @"No contact selected"];
        [values addObject:online && onlineError ? onlineError : @"Select a person to see their details."];
        return values;
    }
    [values addObject:online ? onlineRowTitle(row) : personName(selection)];
    [values addObject:LMPersonDescription(online ? jsonString(row,@"job") : property(selection,ADJobTitleProperty),
        online ? jsonString(row,@"company") : property(selection,ADOrganizationProperty),
        online ? jsonString(activeOnlineSource,@"account") : @"Local address book")];
    for (NSUInteger kind=0; kind<2; kind++) {
        NSArray *entries = online ? (kind ? onlineRowPhones(row) : onlineRowEmails(row)) :
            multiEntries(selection, kind ? ADPhoneProperty : ADEmailProperty);
        for (NSUInteger i=0; i<[entries count]; i++) {
            [values addObject:LMPersonFieldLabel(kind ? @"Phone" : @"Email",i)];
            [values addObject:[entries objectAtIndex:i]];
        }
    }
    if (!online) {
        for (NSDictionary *address in multiEntries(selection,ADAddressProperty)) {
            NSMutableArray *lines = [NSMutableArray array];
            for (NSString *key in [NSArray arrayWithObjects:ADAddressStreetKey, ADAddressCityKey,
                    ADAddressStateKey, ADAddressZIPKey, ADAddressCountryKey,nil])
                if ([jsonString(address,key) length]) [lines addObject:jsonString(address,key)];
            [values addObject:@"Address"];
            [values addObject:[lines componentsJoinedByString:@", "]];
        }
    }
    NSString *note = online ? jsonString(row,@"notes") : property(selection,ADNoteProperty);
    if ([note length]) { [values addObject:@"Notes"]; [values addObject:note]; }
    if (!online) {
        NSMutableArray *names = [NSMutableArray array];
        if (isFavorite(selection)) [names addObject:@"Favorite"];
        for (ADGroup *item in groups) if ([[[item members] valueForKey:@"uniqueId"] containsObject:[selection uniqueId]])
            [names addObject:property(item,ADGroupNameProperty)];
        if ([names count]) { [values addObject:@"Lists"]; [values addObject:[names componentsJoinedByString:@" · "]]; }
    } else if ([onlineStatus length]) { [values addObject:@"Account status"]; [values addObject:onlineStatus]; }
    return values;
}

// Reuse controls through appearance and width changes. No model changes or I/O here.
- (CGFloat)layoutCard:(CGFloat)cw {
    LMPalette p = LMPaletteCurrent();
    BOOL online = [self isOnlineMode], small = cw < 460;
    BOOL present = online ? [self currentOnlineContact]!=nil : selection!=nil;
    BOOL writable = online ? [self onlineContactCanEdit:[self currentOnlineContact]] : present && ![selection readOnly];
    CGFloat scale = MIN(2,MAX(1,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    CGFloat w = LMFormWidth(cw,small ? LMLayoutCompactInset : LMSpace8);
    CGFloat x = floor((cw-w)/2), end = x+w;
    [edit setHidden:editing || !writable];
    [edit setEnabled:store && !onlineWriting];
    [edit setFrame:NSMakeRect(end-76,24,76,LMSizeControl)];
    [exportButton setHidden:editing || !present];
    [exportButton setFrame:NSMakeRect(end-(writable ? 116 : 32),24,32,32)];
    [favoriteButton setEnabled:store!=nil];
    [favoriteButton setHidden:editing || online || !writable];
    [favoriteButton setFrame:NSMakeRect(end-156,24,32,32)];
    [favoriteButton setWarmActive:isFavorite(selection)];
    [favoriteButton setToolTip:isFavorite(selection) ? @"Remove from Favorites" : @"Add to Favorites"];
    [favoriteButton setIcon:isFavorite(selection) ? StarFilledIcon : StarIcon only:YES prominent:NO];
    [deleteButton setHidden:!writable || editing];
    [deleteButton setFrame:NSMakeRect(end-(online ? 156 : 196),24,32,32)];
    [deleteButton setIcon:TrashIcon only:YES prominent:NO];
    [deleteButton setToolTip:online ? @"Delete contact…" : @"Move to Trash"];
    [deleteButton setEnabled:store && !onlineWriting && (!online || ![recovery objectForKey:@"deletion"])];
    BOOL photo = [self editHasPhoto];
    [photoButton setHidden:!editing || online];
    [editFavoriteButton setHidden:!editing || online];
    [clearPhotoButton setHidden:!editing || online || !photo];
    [photoButton setFrame:NSMakeRect(end-(photo ? 136 : 96),24,96,32)];
    [clearPhotoButton setFrame:NSMakeRect(end-32,24,32,32)];
    [editFavoriteButton setFrame:NSMakeRect(end-(photo ? 176 : 136),24,32,32)];
    [editFavoriteButton setWarmActive:editFavorite];
    [editFavoriteButton setIcon:editFavorite ? StarFilledIcon : StarIcon only:YES prominent:NO];
    [editFavoriteButton setToolTip:editFavorite ? @"Remove from Favorites" : @"Add to Favorites"];
    [emptyPrimaryButton setHidden:editing || present || !online || onlineLoading ||
        (!onlineError && ![[search stringValue] length] && [self onlineSourceIsReadOnly])];
    [emptyPrimaryButton setTitle:onlineError ? @"Retry" : [[search stringValue] length] ? @"Clear search" : @"New contact"];
    [emptyPrimaryButton setToolTip:[emptyPrimaryButton title]];
    [emptyPrimaryButton setFrame:NSMakeRect(x,202,128,32)];
    [emptySecondaryButton setHidden:editing || present || !online || onlineLoading || [[search stringValue] length]];
    [emptySecondaryButton setFrame:NSMakeRect(small ? x : x+136,small ? 242 : 202,180,32)];
    [addWork setHidden:!editingOnline || [fields count]!=4+extraEmailCount || !jsonBool(activeOnlineSource,@"workFields")];
    [addWork setEnabled:!onlineWriting && !uncertain];

    NSArray *values = [self cardContent];
    if (![values isEqual:detailValues]) {
        [detailValues release]; detailValues = [values copy];
        for (NSView *v in detailLabels) [v removeFromSuperview];
        for (NSView *v in copyButtons) [v removeFromSuperview];
        [detailLabels removeAllObjects]; [copyButtons removeAllObjects];
        for (NSUInteger i=0;i<[values count];i++) {
            NSTextField *label = LMFormLabel(card,[values objectAtIndex:i]);
            [detailLabels addObject:label];
            if (i>=3 && i%2) {
                [label setSelectable:YES];
                NSString *name = [NSString stringWithFormat:@"Copy %@",[values objectAtIndex:i-1]];
                ContactButton *copy = button(card,name,CopyIcon,YES,NO,@selector(copyValue:));
                [copy setTarget:self]; [copy setTag:i];
                [copyButtons addObject:copy];
            }
        }
    }
    CGFloat d = editing ? 40 : MIN(72,w-(online ? 164 : 204));
    avatarFrame = (editing || present) ? NSMakeRect(x,editing ? 16 : 24,d,d) : NSZeroRect;
    BOOL stack = small || scale>1 || (!editing && w<500);
    CGFloat y = stack ? (editing ? 64 : 108) : (editing ? 6 : 22);
    CGFloat lead = stack || NSIsEmptyRect(avatarFrame) ? 0 : d+LMSpace4;
    for (NSUInteger i=0;i<[values count];i++) {
        NSTextField *label = [detailLabels objectAtIndex:i];
        BOOL title = !i, caption = i==1 || i%2==0;
        CGFloat size = title ? (editing ? LMTypeHeadingSize : LMTypeTitleSize) :
            caption ? (i==1 ? LMTypeLabelSize : LMTypeCaptionSize) : LMTypeBodySize;
        [label setFont:LMFont(size*scale,title || !(i%2))];
        [label setTextColor:LMRawColor(title || !caption ? p.ink : p.mutedStrong)];
        CGFloat indent = i<2 ? lead : 0;
        CGFloat reserve = i<2 ? (stack || (editing && online) ? 0 : (editing || online ? 186 : 206)) : 44;
        y = LMPlaceLabel(label,x+indent,y,w-indent-reserve,ceil((size+5)*scale),nil);
        if (i==1) y = MAX(y+(editing ? 6 : LMSpace4),editing ? 60 : 124);
        else if (i>=3 && i%2) {
            ContactButton *copy = [copyButtons objectAtIndex:(i-3)/2];
            [copy setFrame:NSMakeRect(end-32,y-32,32,32)];
            y += LMSpace6;
        } else y+=LMSpace1;
    }
    if (!editing) return MAX(y+LMSpace6,present ? 0 : 300);
    for (NSUInteger i=0;i<[fields count];i++) {
        LMLabeledField *field = [fields objectAtIndex:i];
        if (!field->fieldLabel) [field setFieldLabel:LMFormLabel(card,[self fieldName:i])];
        [field->fieldLabel setFont:LMFont(LMTypeCaptionSize*scale,YES)];
        [field->fieldLabel setTextColor:LMRawColor(p.mutedStrong)];
        [field setFont:LMFont(LMTypeLabelSize*scale,NO)];
        [field setEditable:!onlineWriting && !uncertain];
        y = LMPlaceLabel(field->fieldLabel,x,y,w,LMTypeCaptionHeight*scale,nil)+LMSpace1;
        [field setFrame:NSMakeRect(x,y,w,MAX(LMSizeControl,ceil(LMTypeBodyHeight*scale)))];
        y = NSMaxY([field frame])+LMSpace4;
    }
    if (![addWork isHidden]) {
        [addWork setFrame:NSMakeRect(x,y,180,32)];
        y+=40;
    }
    if (!online) {
        CGFloat left = x;
        for (NSUInteger i=0;i<[groups count];i++) {
            ADGroup *item = [groups objectAtIndex:i];
            if (i >= [members count]) {
                NSButton *member = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
                [member setButtonType:NSSwitchButton];
                [member setTitle:property(item,ADGroupNameProperty)];
                [member setTag:i]; [member setTarget:self]; [member setAction:@selector(toggleMembership:)];
                [members addObject:member]; [card addSubview:member];
            }
            NSButton *member = [members objectAtIndex:i];
            [member setState:[editGroupIDs containsObject:[item uniqueId]]];
            CGFloat width = MIN(w,ceil([LMFont(14,NO) widthOfString:[member title]])+44);
            if (left+width>end) { left=x; y+=40; }
            [member setFrame:NSMakeRect(left,y,width,32)];
            left+=width+8;
        }
        if ([members count]) y+=40;
    }
    return y+LMSpace4;
}

- (void)updateStatus {
    LMPalette p = LMPaletteCurrent();
    NSString *text = notice;
    if (![text length] && editing) text = onlineWriting ? @"Saving…" :
        editingOnline ? @"Enter a name, email or mobile number." : @"Enter a name or company.";
    if (![text length] && activeOnlineSource) text = onlineError ?: onlineStatus;
    [feedback setStringValue:text ?: @""];
    [feedback setToolTip:text];
    [feedback setTextColor:LMRawColor(noticeIsError ? p.critical : noticeIsPositive ? p.success : p.mutedStrong)];
    BOOL check = (editingOnline && (uncertain || noticeIsError || disconnected)) ||
        (!editing && ([recovery objectForKey:@"deletion"] || [recovery objectForKey:@"online"]));
    [remedy setHidden:!check];
    if (check) {
        NSRect slot = [feedback frame];
        slot.size.width = MAX(1,NSWidth(panes.detail)-146);
        [feedback setFrame:slot];
        [remedy setTitle:uncertain || !editing ? @"Review" : @"Account"];
        [remedy setToolTip:uncertain || !editing ? @"Review the unconfirmed change" : @"Check Online Accounts"];
        [remedy setFrame:NSMakeRect(NSWidth([self bounds])-122,NSMinY(slot),106,32)];
        if (!editing && [recovery objectForKey:@"deletion"])
            [feedback setStringValue:@"Deletion unconfirmed. Check the account."];
    }
}

- (void)layoutControls {
    CGFloat width = NSWidth([self bounds]), height = NSHeight([self bounds]);
    panes = LMColumns([self bounds], (LMColumnOptions){.hasNavigation=YES,.hasList=YES,
        .page=page,.navigationWidth=201,.listWidth=284});
    if (page == LMNavigation && NSIsEmptyRect(panes.navigation))
        panes = (LMLayout){.navigation=[self bounds]};
    SidebarWidth = NSWidth(panes.navigation);
    BOOL nav = SidebarWidth>0, rows = NSWidth(panes.list)>0, detail = NSWidth(panes.detail)>0;
    BOOL compact = !nav && !rows, single = !detail || compact;
    CGFloat dx = NSMinX(panes.detail), dw = NSWidth(panes.detail);
    [self rebuildSidebarLayout];
    [sidebarScroll setHidden:!nav];
    [trash setHidden:!nav || editing || creatingGroup];
    [newGroupButton setEnabled:store!=nil];
    [trash setEnabled:store!=nil];
    [newGroupButton setHidden:!nav || editing || creatingGroup];
    [groupField setHidden:!nav || editing || !creatingGroup];
    if (nav) {
        CGFloat avail = MAX(1,height-SidebarHeaderHeight-SidebarFooterHeight);
        [sidebarScroll setFrame:NSMakeRect(0,SidebarHeaderHeight,SidebarWidth,avail)];
        [sidebarScroll setHasVerticalScroller:sidebarContentHeight>avail];
        [sidebarView setFrameSize:NSMakeSize(NSWidth([[sidebarScroll contentView] bounds]),MAX(avail,sidebarContentHeight))];
        [trash setFrame:NSMakeRect(SidebarWidth-46,height-44,32,32)];
        [newGroupButton setFrame:NSMakeRect(14,height-44,SidebarWidth-68,32)];
        [groupField setFrame:NSMakeRect(14,height-44,SidebarWidth-28,32)];
    }
    [back setHidden:editing || (nav && rows)];
    [back setTitle:nav || compact ? @"Back" : @"Lists"];
    [back setToolTip:[back title]];
    [back setFrame:NSMakeRect(nav ? width-108 : 12,nav ? 16 : 74,92,32)];
    [listScroll setHidden:!rows];
    [search setHidden:!rows];
    if (rows) {
        CGFloat top = nav ? 118 : 174;
        CGFloat offset = nav && LMHeaderClass() ? 32 : 0;
        [search setFrame:NSMakeRect(SidebarWidth+15+offset,nav ? 16 : 124,[self contactListWidth]-30-offset,32)];
        [search setToolTip:@"Search contacts"];
        [[search cell] setPlaceholderString:activeOnlineSource ? @"Search this book" : @"Search contacts"];
        [listScroll setFrame:NSMakeRect(SidebarWidth+1,top,[self contactListWidth]-1,MAX(1,height-top))];
        CGFloat doc = [self listDocumentHeight];
        [listScroll setHasVerticalScroller:doc>height-top];
        [list setFrameSize:NSMakeSize(NSWidth([[listScroll contentView] bounds]),MAX(NSHeight([[listScroll contentView] bounds]),doc))];
    }
    [add setHidden:!rows || editing];
    [add setEnabled:store && !creatingGroup && !onlineWriting && ![self onlineSourceIsReadOnly]];
    [add setToolTip:[self onlineSourceIsReadOnly] ? @"Read-only address book" : @"New contact"];
    [add setIcon:Plus only:single prominent:YES];
    [add setFrame:single ? NSMakeRect(width-56,74,36,32) : NSMakeRect(width-145,16,124,32)];
    [importButton setHidden:!rows || editing || single];
    [importButton setEnabled:store && !activeOnlineSource && !creatingGroup];
    [importButton setFrame:NSMakeRect(width-243,16,90,32)];

    [cardScroll setHidden:!detail];
    [feedback setHidden:!detail];
    [cancel setHidden:!editing]; [done setHidden:!editing];
    [cancel setEnabled:!onlineWriting];
    [cancel setTitle:uncertain ? @"Review" : @"Cancel"];
    [cancel setToolTip:[cancel title]];
    [done setEnabled:!onlineWriting && !uncertain && ![self workFieldsBlocked] && ![self onlineSourceIsReadOnly]];
    [done setTitle:onlineWriting ? @"Saving…" : creating ? @"Create" : @"Save"];
    [done setToolTip:[done title]];
    [cancel setFrame:NSMakeRect(dx+(dw<460 ? 16 : 40),height-58,92,32)];
    [done setFrame:NSMakeRect(width-(dw<460 ? 132 : 156),height-58,116,32)];
    if (detail) {
        CGFloat top = compact ? 116 : ToolbarHeight;
        CGFloat avail = MAX(1,height-top-(editing ? 64 : 44));
        [cardScroll setFrame:NSMakeRect(dx+1,top,dw-1,avail)];
        [cardScroll setHasVerticalScroller:NO];
        CGFloat doc = [self layoutCard:[cardScroll contentSize].width];
        if (doc>avail) {
            [cardScroll setHasVerticalScroller:YES];
            doc = [self layoutCard:[cardScroll contentSize].width];
        }
        [card setFrameSize:NSMakeSize([cardScroll contentSize].width,MAX(doc,avail))];
        [feedback setFrame:NSMakeRect(dx+16,editing ? (compact ? 72 : 12) : height-40,dw-32,36)];
    }
    [self updateStatus];
    [self publishCollections];
    [keyOrder removeAllObjects];
    if (!editing) {
        [self tabStop:back];
        if (nav) [keyOrder addObject:sidebarView];
        [self tabStop:newGroupButton]; [self tabStop:trash]; [self tabStop:groupField];
        [self tabStop:search];
        if (rows) [keyOrder addObject:list];
        [self tabStop:importButton]; [self tabStop:add];
    }
    if (detail) {
        for (NSControl *control in [NSArray arrayWithObjects:favoriteButton,deleteButton,exportButton,edit,
                editFavoriteButton,photoButton,clearPhotoButton,emptyPrimaryButton,emptySecondaryButton,nil])
            [self tabStop:control];
        for (NSControl *control in copyButtons) [self tabStop:control];
        for (NSControl *control in fields) [self tabStop:control];
        [self tabStop:addWork];
        for (NSControl *control in members) [self tabStop:control];
        [self tabStop:remedy]; [self tabStop:cancel]; [self tabStop:done];
    }
    [self setNeedsDisplay:YES]; [sidebarView setNeedsDisplay:YES];
    [list setNeedsDisplay:YES]; [card setNeedsDisplay:YES];
}
