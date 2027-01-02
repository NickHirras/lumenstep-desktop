// SPDX-License-Identifier: GPL-2.0-or-later
- (BOOL)canBrowse {
    return !editing && !merging && !onlineWriting && !LMWindowHasActiveSheet([self window]);
}

- (CGFloat)textScale {
    double raw = [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"];
    return raw > 0 ? MIN(2.0, MAX(1.0, raw)) : 1.0;
}

- (BOOL)isTouchInput {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenTouch"];
}

- (void)styleReview:(LMReview *)sheet {
    if (!sheet) return;
    [sheet setTextScale:[self textScale] touch:[self isTouchInput] rightToLeft:LMViewIsRTL(self)];
}

- (void)syncProgressIndicator {
    if (!progressBar) return;
    BOOL busy = onlineLoading || onlineLoadingMore || onlineWriting ||
                (onlineAvailable && !onlineSourcesLoaded && !sourcesError);
    if (!busy) {
        [progressBar setWorkingDelayed:NO];
        [busyLoader setWorkingDelayed:NO];
        return;
    }
    NSString *op = onlineWriting ? @"Saving contact" :
        onlineLoadingMore ? @"Loading more contacts" :
        onlineLoading ? @"Syncing contacts" : @"Loading address books";
    NSUInteger completedCount = 0, totalCount = 0;
    if (onlineLoadingMore && onlineTotal > 0) {
        completedCount = [onlineRows count];
        totalCount = (NSUInteger)onlineTotal;
    }
    if (totalCount > 0) {
        [busyLoader setWorkingDelayed:NO];
        [progressBar setWavy:YES];
        [progressBar setCompleted:completedCount total:totalCount label:op];
        [progressBar setWorkingDelayed:YES];
    } else {
        [progressBar setWorkingDelayed:NO];
        [busyLoader setLabel:op];
        [busyLoader setWorkingDelayed:YES];
    }
}

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress {
    if (change != detailTransition) return;
    detailTransitionProgress = progress;
    if (card && cardScroll) {
        CGFloat settle = round((1.0 - MIN(1.0, MAX(0.0, progress))) * LMSpace3);
        if (NSMinY([[cardScroll contentView] bounds]) <= 0.5)
            [card setBoundsOrigin:NSMakePoint(0, -settle)];
        else
            [card setBoundsOrigin:NSZeroPoint];
        [card setNeedsDisplay:YES];
    }
    [self setNeedsDisplay:YES];
}

- (void)triggerDetailTransition {
    if (!detailTransition) return;
    [detailTransition stop];
    if (LMReducedMotion() || ![[self window] isVisible]) {
        detailTransitionProgress = 1.0;
        [detailTransition seek:1.0];
        if (card) [card setBoundsOrigin:NSZeroPoint];
        return;
    }
    detailTransitionProgress = 0.0;
    [detailTransition seek:0.0];
    [detailTransition setExpanded:YES animated:YES];
}

- (NSRect)frameAt:(NSUInteger)i books:(BOOL)books {
    if (books) return [[[sidebarTargets objectAtIndex:i] objectForKey:@"rect"] rectValue];
    return NSMakeRect(9, [[rowPositions objectAtIndex:i] doubleValue], NSWidth([list bounds]) - 18, 47);
}

- (NSString *)nameAt:(NSUInteger)i {
    return [self isOnlineMode] ? onlineRowTitle([onlineRows objectAtIndex:i]) : personName([visible objectAtIndex:i]);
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

- (void)sidebarShowPage:(LMPane)pane {
    if (!editing && !merging && !creatingGroup) page = pane;
}

- (void)showPage:(LMPane)destination {
    LMPane prior = page;
    page = destination;
    [self layoutControls];
    if (prior != destination && NSIsEmptyRect(panes.list)) [self triggerDetailTransition];
    [self focusPage];
}

- (void)focusPage {
    NSView *focus = page == LMNavigation ? (NSView *)sidebarView : page == LMList ? (NSView *)list :
        (![edit isHidden] ? (NSView *)edit : ![exportButton isHidden] ? (NSView *)exportButton : (NSView *)back);
    if ([focus isHiddenOrHasHiddenAncestor]) focus = [keyOrder firstObject];
    [[self window] makeFirstResponder:focus];
}

- (NSArray *)navigationListKey {
    NSString *query = [NSString stringWithString:[search currentValue] ?: @""];
    return [NSArray arrayWithObjects:jsonString(activeOnlineSource, @"source"), [group uniqueId] ?: @"",
            [NSNumber numberWithBool:favoritesOnly], query, nil];
}

- (NSArray *)navigationDetailKey {
    NSString *identifier = activeOnlineSource ? jsonString([self currentOnlineContact], @"id") : [selection uniqueId];
    return [identifier length] ? [[self navigationListKey] arrayByAddingObject:identifier] : nil;
}

- (id)lumenNavigationIdentity {
    return [NSArray arrayWithObjects:[NSNumber numberWithInteger:page],
        [self navigationDetailKey] ?: [self navigationListKey], nil];
}

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (![self canBrowse] || creatingGroup) return nil;
    if (direction == -1) {
        if (page == LMDetail && !NSIsEmptyRect(panes.detail) && NSIsEmptyRect(panes.list)) return @"Contacts";
        if (page != LMNavigation && !NSIsEmptyRect(panes.list) && !SidebarWidth) return @"Contact Books";
    } else if (direction == 1) {
        if (page == LMNavigation && [navigationListVisit isEqual:[self navigationListKey]]) return @"Contacts";
        if (page == LMList && [navigationDetailVisit isEqual:[self navigationDetailKey]]) return @"Contact";
    }
    return nil;
}

- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction == -1 && NSIsEmptyRect(panes.list)) {
        [navigationDetailVisit release];
        navigationDetailVisit = [[self navigationDetailKey] copy];
        [self showPage:LMList];
    } else if (direction == -1) {
        [navigationListVisit release];
        navigationListVisit = [[self navigationListKey] copy];
        [self showPage:LMNavigation];
    } else {
        [self showPage:page == LMNavigation ? LMList : LMDetail];
    }
}

- (void)goBack:(id)sender {
    if (![self canBrowse] || creatingGroup) return;
    [back acknowledgePress];
    if ([self lumenNavigationTitle:LMNavigateBack at:NSZeroPoint])
        [self lumenNavigate:LMNavigateBack at:NSZeroPoint];
    else
        [self showPage:!NSIsEmptyRect(panes.list) && !SidebarWidth ? LMNavigation : LMList];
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
    if (control && ![control isHiddenOrHasHiddenAncestor] && [control isEnabled]) [keyOrder addObject:control];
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

- (void)copyValue:(LMContactBarButton *)sender {
    [sender acknowledgePress];
    if ((NSUInteger)[sender tag] >= [detailValues count]) return;
    NSString *value = [detailValues objectAtIndex:[sender tag]];
    if (!LMCopyPlainText(value,sender,[sender bounds]))
        [self showNotice:@"Could not copy. Try again." isError:YES isPositive:NO];
}

- (NSArray *)mergePreviewContent {
    NSMutableArray *values = [NSMutableArray array];
    NSString *primaryTitle = selection ? personName(selection) : @"Contact";
    [values addObject:[NSString stringWithFormat:@"Merge into %@", primaryTitle]];
    [values addObject:mergeDonor ? [NSString stringWithFormat:@"Absorbing %@ · duplicate moves to Trash",
        personName(mergeDonor)] : @"Choose a local contact to merge."];
    if (!selection || !mergeDonor) return values;

    BOOL combine = [mergeSegments selectedIndex] == 0;
    NSString *job = [property(selection, ADJobTitleProperty) length] ? property(selection, ADJobTitleProperty)
                                                                     : property(mergeDonor, ADJobTitleProperty);
    NSString *org = [property(selection, ADOrganizationProperty) length] ? property(selection, ADOrganizationProperty)
                                                                         : property(mergeDonor, ADOrganizationProperty);
    NSString *work = LMPersonDescription(job, org, nil);
    if ([work length] && ![work isEqual:@"Unnamed contact"]) {
        [values addObject:@"Work"];
        [values addObject:work];
    }

    for (NSUInteger m = 0; m < 2; m++) {
        NSString *prop = m ? ADPhoneProperty : ADEmailProperty;
        NSMutableArray *combined = [NSMutableArray arrayWithArray:multiEntries(selection, prop)];
        if (combine || ![combined count]) {
            for (NSString *v in multiEntries(mergeDonor, prop)) {
                BOOL exists = NO;
                for (NSString *cur in combined)
                    if ([[cur lowercaseString] isEqual:[v lowercaseString]]) { exists = YES; break; }
                if (!exists) {
                    [combined addObject:v];
                    if (!combine) break;
                }
            }
        }
        for (NSUInteger i = 0; i < [combined count]; i++) {
            [values addObject:LMPersonFieldLabel(m ? @"Phone" : @"Email", i)];
            [values addObject:[combined objectAtIndex:i]];
        }
    }

    NSString *pNote = property(selection, ADNoteProperty);
    NSString *dNote = property(mergeDonor, ADNoteProperty);
    NSString *note = ![pNote length] ? dNote :
        (combine && [dNote length] && [pNote rangeOfString:dNote].location == NSNotFound
            ? [NSString stringWithFormat:@"%@\n%@", pNote, dNote] : pNote);
    if ([note length]) {
        [values addObject:@"Notes"];
        [values addObject:note];
    }

    NSMutableArray *listNames = [NSMutableArray array];
    if (isFavorite(selection) || isFavorite(mergeDonor)) [listNames addObject:@"Favorite"];
    for (ADGroup *item in groups) {
        NSArray *uids = [[item members] valueForKey:@"uniqueId"];
        if ([uids containsObject:[selection uniqueId]] || [uids containsObject:[mergeDonor uniqueId]])
            [listNames addObject:property(item, ADGroupNameProperty)];
    }
    if ([listNames count]) {
        [values addObject:@"Resulting lists"];
        [values addObject:[listNames componentsJoinedByString:@" · "]];
    }
    return values;
}

- (NSArray *)cardContent {
    if (merging) return [self mergePreviewContent];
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
            [[search currentValue] length] ? @"No matches" : @"No contact selected"];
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
    BOOL rtl = LMViewIsRTL(self);
    BOOL online = [self isOnlineMode], small = cw < 460;
    BOOL present = online ? [self currentOnlineContact]!=nil : selection!=nil;
    BOOL writable = online ? [self onlineContactCanEdit:[self currentOnlineContact]] : present && ![selection readOnly];
    CGFloat scale = [self textScale];
    CGFloat w = LMFormWidth(cw, small ? LMLayoutCompactInset : LMSpace8);
    CGFloat x = floor((cw - w) / 2), end = x + w;
    NSRect area = NSMakeRect(0, 0, cw, 1000);
    BOOL browsingCard = !editing && !merging;

    [edit setHidden:!browsingCard || !writable];
    [edit setEnabled:store && !onlineWriting];
    [edit configure:@"Edit contact" label:@"Edit" selected:NO palette:p];
    [edit setFrame:LMLogicalRect(area, NSMakeRect(end - 76, 24, 76, LMSizeControl), rtl)];

    [exportButton setHidden:!browsingCard || !present];
    [exportButton configure:@"Export vCard" label:@"" selected:NO palette:p];
    [exportButton setFrame:LMLogicalRect(area, NSMakeRect(end - (writable ? 116 : 32), 24, 32, 32), rtl)];

    BOOL isFav = isFavorite(selection);
    [favoriteButton setEnabled:store != nil];
    [favoriteButton setHidden:!browsingCard || online || !writable];
    [favoriteButton setStarFilled:isFav];
    [favoriteButton configure:isFav ? @"Remove from Favorites" : @"Add to Favorites"
                        label:@"" selected:isFav palette:p];
    [favoriteButton setDrawsSelectedBackground:isFav];
    [favoriteButton setFrame:LMLogicalRect(area, NSMakeRect(end - 156, 24, 32, 32), rtl)];

    [deleteButton setHidden:!writable || !browsingCard];
    [deleteButton configure:online ? @"Delete contact…" : @"Move to Trash" label:@"" selected:NO palette:p];
    [deleteButton setEnabled:store && !onlineWriting && (!online || ![recovery objectForKey:@"deletion"])];
    [deleteButton setFrame:LMLogicalRect(area, NSMakeRect(end - (online ? 156 : 196), 24, 32, 32), rtl)];

    BOOL photo = [self editHasPhoto];
    [photoButton setHidden:!editing || online];
    [photoButton configure:@"Choose contact photo" label:@"Photo…" selected:NO palette:p];
    [editFavoriteButton setHidden:!editing || online];
    [clearPhotoButton setHidden:!editing || online || !photo];
    [clearPhotoButton configure:@"Clear photo" label:@"" selected:NO palette:p];
    [photoButton setFrame:LMLogicalRect(area, NSMakeRect(end - (photo ? 136 : 96), 24, 96, 32), rtl)];
    [clearPhotoButton setFrame:LMLogicalRect(area, NSMakeRect(end - 32, 24, 32, 32), rtl)];
    [editFavoriteButton setStarFilled:editFavorite];
    [editFavoriteButton configure:editFavorite ? @"Remove from Favorites" : @"Add to Favorites"
                            label:@"" selected:editFavorite palette:p];
    [editFavoriteButton setDrawsSelectedBackground:editFavorite];
    [editFavoriteButton setFrame:LMLogicalRect(area, NSMakeRect(end - (photo ? 176 : 136), 24, 32, 32), rtl)];

    NSString *queryText = [search currentValue];
    [emptyPrimaryButton setHidden:!browsingCard || present || !online || onlineLoading ||
        (!onlineError && ![queryText length] && [self onlineSourceIsReadOnly])];
    NSString *emptyPrimTitle = onlineError ? @"Retry" : [queryText length] ? @"Clear search" : @"New contact";
    [emptyPrimaryButton setIcon:onlineError ? LMIconRefresh : [queryText length] ? LMIconClose : LMIconPlus];
    [emptyPrimaryButton configure:emptyPrimTitle label:emptyPrimTitle selected:NO palette:p];
    [emptyPrimaryButton setFrame:LMLogicalRect(area, NSMakeRect(x, 202, 132, 32), rtl)];

    [emptySecondaryButton setHidden:!browsingCard || present || !online || onlineLoading || [queryText length]];
    [emptySecondaryButton configure:@"Online Accounts…" label:@"Online Accounts…" selected:NO palette:p];
    [emptySecondaryButton setFrame:LMLogicalRect(area, NSMakeRect(small ? x : x + 140, small ? 242 : 202, 180, 32), rtl)];

    [addWork setHidden:!editing || !editingOnline || [fields count] != 4 + extraEmailCount || !jsonBool(activeOnlineSource, @"workFields")];
    [addWork setEnabled:!onlineWriting && !uncertain];
    [addWork configure:@"Add work details" label:@"Add work details" selected:NO palette:p];

    [mergeTargetButton setHidden:!merging];
    [mergeSegments setHidden:!merging];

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
                LMContactBarButton *copy = contactBarButton(card, name, @"", LMIconCopy, ContactGlyphNone, NO, NO, @selector(copyValue:));
                [copy setTarget:self]; [copy setTag:i];
                [copyButtons addObject:copy];
            }
        }
    } else {
        for (LMContactBarButton *copy in copyButtons)
            [copy configure:[copy command] label:@"" selected:NO palette:p];
    }

    CGFloat d = (editing || merging) ? 40 : MIN(72, w - (online ? 164 : 204));
    NSRect rawAvatar = (editing || merging || present) ? NSMakeRect(x, (editing || merging) ? 16 : 24, d, d) : NSZeroRect;
    avatarFrame = NSIsEmptyRect(rawAvatar) ? NSZeroRect : LMLogicalRect(area, rawAvatar, rtl);
    BOOL stack = small || scale > 1 || (browsingCard && w < 500);
    CGFloat y = stack ? ((editing || merging) ? 64 : 108) : ((editing || merging) ? 6 : 22);
    CGFloat lead = stack || NSIsEmptyRect(avatarFrame) ? 0 : d + LMSpace4;

    if (merging) {
        for (NSUInteger i = 0; i < MIN((NSUInteger)2, [values count]); i++) {
            NSTextField *label = [detailLabels objectAtIndex:i];
            CGFloat size = i == 0 ? LMTypeHeadingSize : LMTypeLabelSize;
            [label setFont:LMFont(size * scale, i == 0)];
            [label setTextColor:LMRawColor(i == 0 ? p.ink : p.mutedStrong)];
            [label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
            NSRect slot = LMLogicalRect(area, NSMakeRect(x + lead, y, MAX(40, w - lead), ceil((size + 5) * scale)), rtl);
            y = LMPlaceLabel(label, NSMinX(slot), y, NSWidth(slot), ceil((size + 5) * scale), nil);
            y += i == 0 ? LMSpace1 : LMSpace4;
        }
        y = MAX(y, 68);
        NSString *donorLabel = mergeDonor ? [NSString stringWithFormat:@"Merge from: %@", personName(mergeDonor)]
                                          : @"No other contact available";
        [mergeTargetButton configure:@"Choose contact to merge" label:donorLabel selected:NO palette:p];
        [mergeTargetButton setEnabled:[mergeCandidates count] > 1];
        CGFloat ctrlH = MAX(LMSizeControl, ceil(LMTypeBodyHeight * scale));
        [mergeTargetButton setFrame:LMLogicalRect(area, NSMakeRect(x, y, w, ctrlH), rtl)];
        y += ctrlH + LMSpace3;
        [mergeSegments setSegmentFont:LMFont(LMTypeActionSize * scale, NO)];
        [mergeSegments setFrame:LMLogicalRect(area, NSMakeRect(x, y, MIN(w, 340 * scale), ctrlH), rtl)];
        y += ctrlH + LMSpace5;

        for (NSUInteger i = 2; i < [values count]; i++) {
            NSTextField *label = [detailLabels objectAtIndex:i];
            BOOL caption = (i % 2 == 0);
            CGFloat size = caption ? LMTypeCaptionSize : LMTypeBodySize;
            [label setFont:LMFont(size * scale, caption)];
            [label setTextColor:LMRawColor(caption ? p.mutedStrong : p.ink)];
            [label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
            NSRect slot = LMLogicalRect(area, NSMakeRect(x, y, MAX(40, w - 44), ceil((size + 5) * scale)), rtl);
            y = LMPlaceLabel(label, NSMinX(slot), y, NSWidth(slot), ceil((size + 5) * scale), nil);
            if (i >= 3 && (i % 2)) {
                LMContactBarButton *copy = [copyButtons objectAtIndex:(i - 3) / 2];
                [copy setHidden:YES];
                y += LMSpace4;
            } else {
                y += LMSpace1;
            }
        }
        return y + LMSpace6;
    }

    for (NSUInteger i=0;i<[values count];i++) {
        NSTextField *label = [detailLabels objectAtIndex:i];
        BOOL title = !i, caption = i==1 || i%2==0;
        CGFloat size = title ? (editing ? LMTypeHeadingSize : LMTypeTitleSize) :
            caption ? (i==1 ? LMTypeLabelSize : LMTypeCaptionSize) : LMTypeBodySize;
        [label setFont:LMFont(size*scale,title || !(i%2))];
        [label setTextColor:LMRawColor(title || !caption ? p.ink : p.mutedStrong)];
        [label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
        CGFloat indent = i<2 ? lead : 0;
        CGFloat reserve = i<2 ? (stack || (editing && online) ? 0 : (editing || online ? 186 : 206)) : 44;
        NSRect slot = LMLogicalRect(area, NSMakeRect(x + indent, y, MAX(20, w - indent - reserve), ceil((size + 5) * scale)), rtl);
        y = LMPlaceLabel(label, NSMinX(slot), y, NSWidth(slot), ceil((size + 5) * scale), nil);
        if (i==1) y = MAX(y+(editing ? 6 : LMSpace4),editing ? 60 : 124);
        else if (i>=3 && i%2) {
            LMContactBarButton *copy = [copyButtons objectAtIndex:(i-3)/2];
            [copy setHidden:editing];
            [copy setFrame:LMLogicalRect(area, NSMakeRect(end - 32, y - 32, 32, 32), rtl)];
            y += LMSpace6;
        } else y+=LMSpace1;
    }
    if (!editing) return MAX(y+LMSpace6,present ? 0 : 300);
    for (NSUInteger i=0;i<[fields count];i++) {
        LMLabeledField *field = [fields objectAtIndex:i];
        NSString *fname = [self fieldName:i];
        if (!field->fieldLabel) [field setFieldLabel:LMFormLabel(card,fname)];
        NSInteger ficon = -1;
        if ([fname isEqual:@"First name"]) ficon = LMIconPerson;
        else if ([fname isEqual:@"Company"]) ficon = LMIconBuilding;
        else if ([fname rangeOfString:@"email" options:NSCaseInsensitiveSearch].location != NSNotFound) ficon = LMIconMail;
        else if ([fname isEqual:@"Mobile"] || [fname isEqual:@"Phone"]) ficon = LMIconPhone;
        else if ([fname isEqual:@"Notes"]) ficon = LMIconDocument;
        [field setLeadingIcon:ficon];
        [field->fieldLabel setFont:LMFont(LMTypeCaptionSize*scale,YES)];
        [field->fieldLabel setTextColor:LMRawColor(p.mutedStrong)];
        [field->fieldLabel setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
        [field setFont:LMFont(LMTypeLabelSize*scale,NO)];
        [field setTextColor:LMRawColor(p.ink)];
        [field setBackgroundColor:LMRawColor(p.controlBg)];
        [field setEditable:!onlineWriting && !uncertain];
        NSRect lblSlot = LMLogicalRect(area, NSMakeRect(x, y, w, LMTypeCaptionHeight * scale), rtl);
        y = LMPlaceLabel(field->fieldLabel, NSMinX(lblSlot), y, NSWidth(lblSlot), LMTypeCaptionHeight*scale, nil)+LMSpace1;
        [field setFrame:LMLogicalRect(area, NSMakeRect(x, y, w, MAX(LMSizeControl, ceil(LMTypeBodyHeight*scale))), rtl)];
        y = NSMaxY([field frame])+LMSpace4;
    }
    if (![addWork isHidden]) {
        [addWork setFrame:LMLogicalRect(area, NSMakeRect(x, y, 180, 32), rtl)];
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
            CGFloat width = MIN(w,ceil([LMFont(14*scale,NO) widthOfString:[member title]])+44);
            if (left+width>end) { left=x; y+=40; }
            [member setFrame:LMLogicalRect(area, NSMakeRect(left, y, width, 32), rtl)];
            left+=width+8;
        }
        if ([members count]) y+=40;
    }
    return y+LMSpace4;
}

- (NSString *)statusText {
    if (!editing && !merging && [recovery objectForKey:@"deletion"]) return @"Deletion unconfirmed. Check the account.";
    NSString *text = notice;
    if (![text length] && merging) text = @"Duplicate moves to Trash · Undo with Ctrl+Z.";
    if (![text length] && editing) text = onlineWriting ? @"Saving…" :
        editingOnline ? @"Enter a name, email or mobile number." : @"Enter a name, company, email or mobile number.";
    if (![text length] && [self draftWaits]) text = jsonBool([recovery objectForKey:@"online"],@"unknown") ?
        @"Save unconfirmed. Its account is not available." : @"Draft kept on this computer. Its account is not available.";
    if (![text length] && activeOnlineSource) text = onlineError ?: onlineStatus;
    return text ?: @"";
}

- (BOOL)statusOffersRemedy {
    return (editingOnline && (uncertain || noticeIsError || disconnected)) ||
        (!editing && !merging && ([recovery objectForKey:@"deletion"] || [self draftWaits]));
}

- (CGFloat)controlHeight {
    return MAX([self isTouchInput] ? LMSizeTouchTarget : LMSizeControl,
               ceil(LMTypeActionHeight * [self textScale]) + LMSpace3);
}

- (CGFloat)editFormWidth {
    CGFloat dw = NSWidth(panes.detail);
    return LMFormWidth(dw, dw < 460 ? LMLayoutCompactInset : LMSpace8);
}

// An edit's status line sits between Cancel and Save where its words fit, and
// on rows of its own above the buttons where they do not, so it is never cut.
- (CGFloat)editStatusSpan {
    CGFloat scale = [self textScale];
    CGFloat span = [self editFormWidth] - ceil(228 * scale);
    return [self statusOffersRemedy] ? span - ceil(102 * scale) - LMSpace2 : span;
}

// The height of those rows, or 0 where the line fits between the buttons.
- (CGFloat)editStatusRows {
    if (!editing && !merging) return 0;
    NSString *text = [self statusText];
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:[feedback font] forKey:NSFontAttributeName];
    if (ceil([text sizeWithAttributes:attributes].width) + LMSpace2 <= [self editStatusSpan]) return 0;
    return MAX(20, LMTextHeight(text, [feedback font], [self editFormWidth]) + LMSpace1);
}

- (CGFloat)editFooterHeight {
    CGFloat rows = [self editStatusRows];
    return [self controlHeight] + 32 + (rows ? rows + LMSpace1 : 0);
}

- (void)updateStatus {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    NSString *text = [self statusText];
    [feedback setStringValue:text];
    [feedback setToolTip:text];
    [feedback setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [feedback setTextColor:LMRawColor(noticeIsError ? p.critical : noticeIsPositive ? p.success : p.mutedStrong)];
    BOOL check = [self statusOffersRemedy];
    [remedy setHidden:!check];
    CGFloat scale = [self textScale], ctrlH = [self controlHeight];
    CGFloat dx = NSMinX(panes.detail), dw = NSWidth(panes.detail), height = NSHeight([self bounds]);
    NSRect detailBand = NSMakeRect(dx, 0, dw, height);
    CGFloat remW = ceil(102 * scale), nudge = round(warningNudge.value);
    if (check) {
        NSString *remTitle = uncertain || !editing ? @"Review" : @"Account";
        [remedy configure:uncertain || (!editing && [recovery objectForKey:@"deletion"]) ? @"Review the unconfirmed change" :
                !editing ? @"Review the draft" : @"Check Online Accounts"
                    label:remTitle selected:NO palette:p];
    }
    if (editing || merging) {
        CGFloat formW = [self editFormWidth], formLead = floor((dw - formW) / 2.0);
        CGFloat btnY = height - ctrlH - 18;
        [remedy setFrame:LMLogicalRect(detailBand, NSMakeRect(
            dx + formLead + formW - ceil(116 * scale) - LMSpace2 - remW, btnY, remW, ctrlH), rtl)];
        CGFloat rows = [self editStatusRows];
        NSRect line = rows ? NSMakeRect(dx + formLead + nudge, btnY - 10 - rows, formW, rows) :
            NSMakeRect(dx + formLead + ceil(104 * scale) + nudge, btnY + 6, MAX(1, [self editStatusSpan]), 24);
        [feedback setFrame:LMLogicalRect(detailBand, line, rtl)];
    } else if (check) {
        CGFloat remY = height - ctrlH - 6;
        [remedy setFrame:LMLogicalRect(detailBand, NSMakeRect(dx + dw - remW - 20, remY, remW, ctrlH), rtl)];
        [feedback setFrame:LMLogicalRect(detailBand,
            NSMakeRect(dx + 20 + nudge, height - 34, MAX(1, dw - remW - 48), 24), rtl)];
    }
    [self syncProgressIndicator];
}

- (void)layoutControls {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    CGFloat scale = [self textScale];
    BOOL touch = [self isTouchInput];
    NSRect bounds = [self bounds];
    CGFloat width = NSWidth(bounds), height = NSHeight(bounds);
    CGFloat ctrlH = MAX(touch ? LMSizeTouchTarget : LMSizeControl, ceil(LMTypeActionHeight * scale) + LMSpace3);
    BOOL hasHeader = LMHeaderClass() != Nil;
    BOOL stacked = (ctrlH > LMSizeHeader - LMSpace2) ||
                   (hasHeader && width < 760) ||
                   (width < LMLayoutListMin + LMLayoutDetailMin);
    subBarHeight = stacked ? (ctrlH + 2 * LMSpace2) : 0;
    workTop = LMSizeHeader + subBarHeight;

    NSRect workArea = NSMakeRect(0, workTop, width, MAX(1, height - workTop));
    id focus = [[self window] firstResponder];
    if (focus == [search currentEditor]) focus = search;
    if (focus == [groupField currentEditor]) focus = groupField;
    panes = LMSidebarColumns(self, self, @selector(layoutControls), workArea, (LMColumnOptions){
        .hasNavigation = YES, .hasList = YES, .rtl = rtl,
        .page = page, .navigationWidth = 201, .listWidth = 284,
        .navigationMin = ceil(LMLayoutNavigationMin * scale),
        .listMin = ceil(LMLayoutListMin * scale),
        .detailMin = ceil(LMLayoutDetailMin * scale)
    });
    SidebarWidth = NSWidth(panes.navigation);
    if (navigationListVisit && (page != LMNavigation || ![navigationListVisit isEqual:[self navigationListKey]])) {
        [navigationListVisit release]; navigationListVisit = nil;
    }
    if (navigationDetailVisit && (page == LMDetail || ![navigationDetailVisit isEqual:[self navigationDetailKey]])) {
        [navigationDetailVisit release]; navigationDetailVisit = nil;
    }
    BOOL nav = SidebarWidth > 0, rows = NSWidth(panes.list) > 0, detail = NSWidth(panes.detail) > 0;
    BOOL compact = !nav && !rows, single = !detail || compact;
    CGFloat dx = NSMinX(panes.detail), dw = NSWidth(panes.detail);
    CGFloat lx = NSMinX(panes.list), lw = NSWidth(panes.list);
    CGFloat nx = NSMinX(panes.navigation);

    [self rebuildSidebarLayout];
    [sidebarScroll setHidden:!nav];
    [trash setHidden:!nav || editing || merging || creatingGroup];
    [newGroupButton setEnabled:store != nil];
    [trash setEnabled:store != nil];
    [newGroupButton setHidden:!nav || editing || merging || creatingGroup];
    [groupField setHidden:!nav || editing || merging || !creatingGroup];
    if (nav) {
        CGFloat avail = MAX(1, NSHeight(workArea) - SidebarFooterHeight);
        [sidebarScroll setFrame:NSMakeRect(nx, workTop, SidebarWidth - 1, avail)];
        [sidebarScroll setBackgroundColor:LMRawColor(p.sidebarBg)];
        [sidebarScroll setScrollTextScale:scale];
        [sidebarScroll setHasVerticalScroller:sidebarContentHeight > avail];
        [sidebarView setFrameSize:NSMakeSize(NSWidth([[sidebarScroll contentView] bounds]), MAX(avail, sidebarContentHeight))];
        NSRect navBand = NSMakeRect(nx, 0, SidebarWidth, height);
        [trash configure:@"Trash" label:@"" selected:NO palette:p];
        [trash setFrame:LMLogicalRect(navBand, NSMakeRect(nx + SidebarWidth - 46, height - 44, 32, 32), rtl)];
        [newGroupButton configure:@"New list" label:@"New List" selected:NO palette:p];
        [newGroupButton setFrame:LMLogicalRect(navBand, NSMakeRect(nx + 14, height - 44, SidebarWidth - 68, 32), rtl)];
        [groupField setFont:LMFont(LMTypeLabelSize * scale, NO)];
        [groupField setTextColor:LMRawColor(p.ink)];
        [groupField setBackgroundColor:LMRawColor(p.controlBg)];
        [groupField setFrame:LMLogicalRect(navBand, NSMakeRect(nx + 14, height - 44, SidebarWidth - 28, 32), rtl)];
    }

    // Header / Sub-bar action controls: strictly real NSView subviews above LumenHeader!
    // When integrated into y in [0, 48), respect LMHeaderLeadingInset() title clearance
    // and trailing reservation LMHeaderControlsInset() + LMSizeDragMin = 164.
    CGFloat barY = stacked ? (LMSizeHeader + LMSpace2) : floor((LMSizeHeader - ctrlH) / 2.0);
    CGFloat trailingReserve = (!stacked && hasHeader) ? (LMHeaderControlsInset() + LMSizeDragMin) : LMSpace4;
    CGFloat paneEnd = LMSidebarHeaderButtons(self,@"Contacts",@"Groups",@"Contact List");
    CGFloat leadingMin = !stacked ? MAX(paneEnd, LMHeaderLeadingInset() + 84) : LMSpace3;
    CGFloat rightCursor = width - trailingReserve;

    BOOL showBack = !editing && !merging && !(nav && rows);
    [back setHidden:!showBack];
    if (showBack) {
        NSString *backLabel = (nav || compact) ? @"Back" : @"Lists";
        [back setIcon:(nav || compact) ? LMIconBack : LMIconSidebarTrailing];
        [back configure:backLabel label:backLabel selected:NO palette:p];
        CGFloat backW = ceil(88 * scale);
        NSRect backLogical = (nav && !stacked)
            ? NSMakeRect(rightCursor - backW, barY, backW, ctrlH)
            : NSMakeRect(stacked ? LMSpace3 : leadingMin, barY, backW, ctrlH);
        [back setFrame:LMLogicalRect(bounds, backLogical, rtl)];
        if (nav && !stacked) rightCursor -= (backW + LMSpace2);
    }

    [listScroll setHidden:!rows];
    [search setHidden:!rows];
    NSString *liveQuery = [search currentValue];
    BOOL hasQuery = rows && [liveQuery length] > 0;
    [(LMContactSearchField *)search setShowsClearButton:hasQuery];
    [clearSearchButton setHidden:!hasQuery];

    CGFloat searchRightLogical = leadingMin;
    if (rows) {
        NSRect searchLogical;
        CGFloat listTop;
        if (stacked) {
            CGFloat leadUsed = showBack ? (LMSpace3 + ceil(88 * scale) + LMSpace2) : LMSpace3;
            CGFloat trailUsed = (rows && !editing && !merging) ? (MAX(36, ctrlH) + LMSpace3 + LMSpace2) : LMSpace3;
            CGFloat inlineSpan = width - leadUsed - trailUsed;
            if (compact && inlineSpan >= 132) {
                searchLogical = NSMakeRect(leadUsed, barY, inlineSpan, ctrlH);
                listTop = workTop + 54;
            } else {
                CGFloat searchRowY = workTop + LMSpace2;
                searchLogical = NSMakeRect(lx + LMSpace3, searchRowY, MAX(80, lw - 2 * LMSpace3), ctrlH);
                listTop = searchRowY + ctrlH + 54;
            }
        } else {
            CGFloat sLead = nav ? MAX(leadingMin, width - dw - lw + 12) : MAX(leadingMin + (showBack ? ceil(88 * scale) + LMSpace2 : 0), LMSpace3);
            CGFloat sWidth = nav ? (lw - 24) : MIN(260, MAX(120, lw - sLead - 12));
            searchLogical = NSMakeRect(sLead, barY, MAX(96, sWidth), ctrlH);
            listTop = workTop + 54; // 48 + 54 = 102
        }
        searchRightLogical = NSMaxX(searchLogical);
        NSRect searchActual = LMLogicalRect(bounds, searchLogical, rtl);
        [search setFrame:searchActual];
        [search setFont:LMFont(LMTypeLabelSize * scale, NO)];
        [search setTextColor:LMRawColor(p.ink)];
        [search setBackgroundColor:LMRawColor(p.controlBg)];
        [search setToolTip:@"Search contacts (Ctrl+F)"];
        [[search cell] setPlaceholderString:activeOnlineSource ? @"Search this book" : @"Search contacts"];
        if (hasQuery) {
            NSRect clearLogical = NSMakeRect(NSMaxX(searchLogical) - 32, NSMinY(searchLogical), 32, ctrlH);
            [clearSearchButton configure:@"Clear search" label:@"" selected:NO palette:p];
            [clearSearchButton setFrame:LMLogicalRect(bounds, clearLogical, rtl)];
        }
        [listScroll setFrame:NSMakeRect(lx + (nav && !rtl ? 1 : 0), listTop, MAX(1, lw - 1), MAX(1, height - listTop))];
        [listScroll setBackgroundColor:LMRawColor(p.windowBg)];
        [listScroll setScrollTextScale:scale];
        CGFloat doc = [self listDocumentHeight];
        [listScroll setHasVerticalScroller:doc > height - listTop];
        [list setFrameSize:NSMakeSize(NSWidth([[listScroll contentView] bounds]),
                                      MAX(NSHeight([[listScroll contentView] bounds]), doc))];
    }

    BOOL showAdd = rows && !editing && !merging;
    [add setHidden:!showAdd];
    if (showAdd) {
        BOOL ro = [self onlineSourceIsReadOnly];
        [add setEnabled:store && !creatingGroup && !onlineWriting && !ro];
        CGFloat addW = single ? MAX(36, ctrlH) : ceil(132 * scale);
        BOOL compactAdd = single || (!stacked && (rightCursor - addW < searchRightLogical + LMSpace3));
        if (compactAdd) addW = MAX(36, ctrlH);
        [add configure:ro ? @"Read-only address book" : @"New contact"
                 label:compactAdd ? @"" : @"New Contact" selected:NO palette:p];
        NSRect addLogical = NSMakeRect(rightCursor - addW, barY, addW, ctrlH);
        [add setFrame:LMLogicalRect(bounds, addLogical, rtl)];
        rightCursor -= (addW + LMSpace2);
    }

    CGFloat importW = ceil(92 * scale);
    BOOL showImport = rows && !editing && !merging && !single && !stacked &&
                      (rightCursor - importW >= searchRightLogical + LMSpace3);
    [importButton setHidden:!showImport];
    if (showImport) {
        [importButton setEnabled:store && !activeOnlineSource && !creatingGroup];
        [importButton configure:@"Import vCard" label:@"Import" selected:NO palette:p];
        NSRect impLogical = NSMakeRect(rightCursor - importW, barY, importW, ctrlH);
        [importButton setFrame:LMLogicalRect(bounds, impLogical, rtl)];
        rightCursor -= (importW + LMSpace2);
    }

    CGFloat mergeW = ceil(88 * scale);
    BOOL showMerge = rows && !editing && !merging && !single && !stacked && !activeOnlineSource &&
                     (rightCursor - mergeW >= searchRightLogical + LMSpace3);
    [mergeButton setHidden:!showMerge];
    if (showMerge) {
        BOOL canMerge = store && !creatingGroup && selection && ![selection readOnly] && [[book people] count] >= 2;
        [mergeButton setEnabled:canMerge];
        [mergeButton configure:@"Merge contacts" label:@"Merge" selected:NO palette:p];
        NSRect mrgLogical = NSMakeRect(rightCursor - mergeW, barY, mergeW, ctrlH);
        [mergeButton setFrame:LMLogicalRect(bounds, mrgLogical, rtl)];
        rightCursor -= (mergeW + LMSpace2);
    }

    [cardScroll setHidden:!detail];
    [feedback setHidden:!detail];
    [progressBar setHidden:!detail || [progressBar isHidden]];
    [busyLoader setHidden:!detail || [busyLoader isHidden]];
    BOOL inDraftOrMerge = editing || merging;
    [cancel setHidden:!inDraftOrMerge];
    [done setHidden:!inDraftOrMerge];
    [cancel setEnabled:!onlineWriting];
    NSString *cancelTitle = (editing && uncertain) ? @"Review" : @"Cancel";
    [cancel configure:cancelTitle label:cancelTitle selected:NO palette:p];
    if (merging) {
        [done setEnabled:store && mergeDonor != nil && selection != nil];
        [done configure:@"Merge contacts" label:@"Merge" selected:NO palette:p];
    } else {
        [done setEnabled:!onlineWriting && !uncertain && ![self workFieldsBlocked] && ![self onlineSourceIsReadOnly]];
        NSString *doneTitle = onlineWriting ? @"Saving…" : creating ? @"Create" : @"Save";
        [done configure:doneTitle label:doneTitle selected:NO palette:p];
    }
    if (detail) {
        NSRect detailBand = NSMakeRect(dx, 0, dw, height);
        CGFloat formW = [self editFormWidth];
        CGFloat formLead = floor((dw - formW) / 2.0);
        CGFloat btnY = height - ctrlH - 18;
        [cancel setFrame:LMLogicalRect(detailBand, NSMakeRect(dx + formLead, btnY, ceil(92 * scale), ctrlH), rtl)];
        [done setFrame:LMLogicalRect(detailBand, NSMakeRect(dx + formLead + formW - ceil(116 * scale), btnY, ceil(116 * scale), ctrlH), rtl)];

        CGFloat cardTop = (compact && inDraftOrMerge) ? LMSizeHeader : workTop;
        statusRows = [self editStatusRows];
        CGFloat footerH = inDraftOrMerge ? [self editFooterHeight] : 44;
        CGFloat avail = MAX(1, height - cardTop - footerH);
        [cardScroll setFrame:NSMakeRect(dx + ((!rtl && (rows || nav)) ? 1 : 0), cardTop,
                                        MAX(1, dw - ((rows || nav) ? 1 : 0)), avail)];
        [cardScroll setBackgroundColor:LMRawColor(p.canvas)];
        [cardScroll setScrollTextScale:scale];
        [cardScroll setHasVerticalScroller:NO];
        CGFloat doc = [self layoutCard:[cardScroll contentSize].width];
        if (doc > avail) {
            [cardScroll setHasVerticalScroller:YES];
            doc = [self layoutCard:[cardScroll contentSize].width];
        }
        [card setFrameSize:NSMakeSize([cardScroll contentSize].width, MAX(doc, avail))];
        CGFloat fbY = height - 34;
        // updateStatus places an edit's status line.
        if (!inDraftOrMerge) {
            CGFloat side = ![busyLoader isHidden] ? round(LMSizeLoading * scale) : 0;
            if (side > 0) {
                [busyLoader setFrame:LMLogicalRect(detailBand,
                    NSMakeRect(dx + 20, fbY + round((24 - side) * 0.5), side, side), rtl)];
            }
            CGFloat lead = side > 0 ? (side + LMSpace2) : 0;
            [feedback setFrame:LMLogicalRect(detailBand,
                NSMakeRect(dx + 20 + lead + round(warningNudge.value), fbY, MAX(1, dw - 40 - lead), 24), rtl)];
        }
        if (inDraftOrMerge && ![busyLoader isHidden]) {
            CGFloat side = round(LMSizeLoading * scale);
            [busyLoader setFrame:LMLogicalRect(detailBand,
                NSMakeRect(dx + formLead + formW - ceil(116 * scale) - LMSpace2 - side,
                           btnY + round((ctrlH - side) * 0.5), side, side), rtl)];
        }
        [progressBar setFrame:NSMakeRect(dx + 20, height - footerH + 2, MAX(1, dw - 40), LMSizeProgressHeight)];
    }

    [self updateStatus];
    [self publishCollections];
    [keyOrder removeAllObjects];
    if (!inDraftOrMerge) {
        [self tabStop:back];
        if (nav) [keyOrder addObject:sidebarView];
        [self tabStop:newGroupButton]; [self tabStop:trash]; [self tabStop:groupField];
        [self tabStop:search]; [self tabStop:clearSearchButton];
        if (rows) [keyOrder addObject:list];
        [self tabStop:mergeButton]; [self tabStop:importButton]; [self tabStop:add];
    }
    if (detail) {
        for (NSControl *control in [NSArray arrayWithObjects:favoriteButton,deleteButton,exportButton,edit,
                editFavoriteButton,photoButton,clearPhotoButton,emptyPrimaryButton,emptySecondaryButton,
                mergeTargetButton,nil])
            [self tabStop:control];
        if (merging && ![mergeSegments isHidden]) [self tabStop:[mergeSegments selectedButton]];
        for (NSControl *control in copyButtons) [self tabStop:control];
        for (NSControl *control in fields) [self tabStop:control];
        [self tabStop:addWork];
        for (NSControl *control in members) [self tabStop:control];
        [self tabStop:remedy]; [self tabStop:cancel]; [self tabStop:done];
    }
    if ([focus isKindOfClass:[NSView class]] && [focus isHiddenOrHasHiddenAncestor]) [self focusPage];
    [self setNeedsDisplay:YES]; [sidebarView setNeedsDisplay:YES];
    [list setNeedsDisplay:YES]; [card setNeedsDisplay:YES];
}
