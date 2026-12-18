// SPDX-License-Identifier: GPL-2.0-or-later
// Freeze libAddresses' mutable multi-values along with group membership.
- (NSDictionary *)localSnapshot:(ADPerson *)person {
    if (!person) return nil;
    NSMutableDictionary *record = [NSMutableDictionary dictionaryWithDictionary:[person contentDictionary]];
    [record removeObjectForKey:ADModificationDateProperty];
    // Merely reading an absent multi-value materializes an empty array.
    // Drawing a card must not look like a concurrent edit to history.
    for (NSString *key in [record allKeys]) {
        id value = [record objectForKey:key];
        if ([value isKindOfClass:[NSArray class]] && ![value count]) [record removeObjectForKey:key];
    }
    NSMutableArray *lists = [NSMutableArray array];
    for (ADGroup *item in [book groups])
        if ([[[item members] valueForKey:@"uniqueId"] containsObject:[person uniqueId]]) [lists addObject:[item uniqueId]];
    [lists sortUsingSelector:@selector(compare:)];
    return [NSDictionary dictionaryWithObjectsAndKeys:record,@"record",lists,@"lists",nil];
}

- (void)removeLocal:(ADPerson *)person {
    for (ADGroup *item in [book groups])
        if ([[[item members] valueForKey:@"uniqueId"] containsObject:[person uniqueId]]) [item removeMember:person];
    [book removeRecord:person];
}

- (ADPerson *)restoreLocal:(NSDictionary *)snapshot to:(ADPerson *)person {
    if (!snapshot) { if (person) [self removeLocal:person]; return nil; }
    NSDictionary *record = [snapshot objectForKey:@"record"];
    BOOL insert = !person;
    if (insert) person = [[[ADPerson alloc] init] autorelease];
    for (NSString *key in [[ADPerson properties] arrayByAddingObject:FavoriteProperty]) {
        if ([key isEqual:ADModificationDateProperty] || [key isEqual:ADUIDProperty]) continue;
        id value = [record objectForKey:key];
        if (!value) { [person removeValueForProperty:key]; continue; }
        ADPropertyType type = [ADPerson typeOfProperty:key];
        if (type & ADMultiValueMask) {
            ADMutableMultiValue *entries = [[[ADMutableMultiValue alloc] initWithType:type] autorelease];
            for (NSDictionary *entry in value)
                [entries addValue:[entry objectForKey:@"Value"] withLabel:[entry objectForKey:@"Label"]
                    identifier:[entry objectForKey:@"ID"]];
            value = entries;
        }
        [person setValue:value forProperty:key];
    }
    if (insert) {
        // libAddresses allocates a fresh UID on add. Keep the retired identity in Trash until save commits.
        if (![book addRecord:person]) return nil;
        person = (ADPerson *)[book recordForUniqueId:[person uniqueId]];
    }
    for (ADGroup *item in [book groups]) {
        BOOL wants = [[snapshot objectForKey:@"lists"] containsObject:[item uniqueId]];
        BOOL member = [[[item members] valueForKey:@"uniqueId"] containsObject:[person uniqueId]];
        if (wants && !member) [item addMember:person];
        if (!wants && member) [item removeMember:person];
    }
    return person;
}

- (void)remember:(NSDictionary *)prior current:(ADPerson *)person name:(NSString *)name {
    NSDictionary *current = [self localSnapshot:person];
    if ([prior isEqual:current]) return;
    [[history prepareWithInvocationTarget:self] applyHistory:prior expected:current name:name];
    [history setActionName:name];
}

- (void)applyHistory:(NSDictionary *)snapshot expected:(NSDictionary *)expected name:(NSString *)name {
    NSString *uid = [[(expected ?: snapshot) objectForKey:@"record"] objectForKey:ADUIDProperty];
    // recordForUniqueId: can return a cached, removed person until relaunch.
    // Only the current people collection can establish membership.
    NSArray *people = [book people];
    NSUInteger index = [[people valueForKey:@"uniqueId"] indexOfObject:uid];
    ADPerson *person = index==NSNotFound ? nil : [people objectAtIndex:index];
    if ((person && (![person isKindOfClass:[ADPerson class]] || [person readOnly])) ||
        (expected ? ![expected isEqual:[self localSnapshot:person]] : person!=nil)) {
        [self showNotice:@"The contact changed. Review it before editing." isError:YES isPositive:NO];
        return;
    }
    // Undoing a restore and redoing a delete are both new removals.
    // Publish the recovery copy before mutating libAddresses in either case.
    if (!snapshot && ![self preserveInTrash:expected name:personName(person)]) return;
    saving = YES;
    ADPerson *result = [self restoreLocal:snapshot to:person];
    if ((snapshot && !result) || ![book save]) {
        ADPerson *reverted = [self restoreLocal:expected to:result];
        // A compensating insertion gets a new UID. Make it durable before
        // dropping the backup or allowing a draft to refer to that identity.
        BOOL rolledBack = snapshot || (reverted && [book save]);
        saving = NO;
        if (!snapshot) {
            if (rolledBack) rolledBack = [self clearTrashSnapshot:expected];
            selection = reverted;
            [self reloadContacts];
        }
        [self showNotice:rolledBack ? @"Couldn’t save. Review the contact and try again." :
            @"Couldn’t confirm recovery. Check the contact and Trash." isError:YES isPositive:NO];
        return;
    }
    saving = NO;
    BOOL cleared = !snapshot || expected || [self clearTrashSnapshot:snapshot];
    [self remember:expected current:result name:name];
    [self switchToLocalGroup:nil favorites:NO];
    if (result) {
        NSUInteger i = [[visible valueForKey:@"uniqueId"] indexOfObject:[result uniqueId]];
        if (i!=NSNotFound) { [list lumenAccessibilityFocusAtIndex:i]; [self chooseRow:i]; }
    }
    if (cleared) [self showNotice:[history isUndoing] ? @"Change undone" : @"Change restored"];
    else [self showNotice:@"Restored. Couldn’t remove the backup from Trash." isError:YES isPositive:NO];
}

- (NSUndoManager *)currentHistory {
    id responder = [[self window] firstResponder];
    if ([responder isKindOfClass:[NSText class]]) return [responder undoManager];
    return [self canBrowse] && !activeOnlineSource ? history : nil;
}
- (void)undoContact:(id)sender { if ([[self currentHistory] canUndo]) [[self currentHistory] undo]; }
- (void)redoContact:(id)sender { if ([[self currentHistory] canRedo]) [[self currentHistory] redo]; }

- (NSDate *)expiration:(NSDictionary *)entry {
    return [[entry objectForKey:@"date"] dateByAddingTimeInterval:30*24*60*60];
}
- (void)expireTrash {
    NSArray *entries = [recovery objectForKey:@"trash"];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSDictionary *entry in entries)
        if ([[self expiration:entry] timeIntervalSinceNow]>0) [kept addObject:entry];
    if ([kept count] == [entries count]) return;
    [recovery setObject:[NSArray arrayWithArray:kept] forKey:@"trash"];
    if (![store flush:recovery])
        [self showNotice:@"Couldn’t remove expired Trash entries. Free space and reopen." isError:YES isPositive:NO];
}

- (BOOL)preserveInTrash:(NSDictionary *)snapshot name:(NSString *)name {
    [self expireTrash];
    NSArray *before = [recovery objectForKey:@"trash"] ?: [NSArray array];
    NSDictionary *entry = [NSDictionary dictionaryWithObjectsAndKeys:snapshot,@"snapshot",name,@"name",
        [NSDate date],@"date",nil];
    NSUInteger count = [before count];
    [recovery setObject:[before arrayByAddingObject:entry] forKey:@"trash"];
    if ([store flush:recovery]) return YES;
    [recovery setObject:[[recovery objectForKey:@"trash"] subarrayWithRange:NSMakeRange(0,count)] forKey:@"trash"];
    ContactLog(@"Removal blocked by unavailable Trash");
    [self showNotice:@"Trash unavailable. Free space before deleting." isError:YES isPositive:NO];
    return NO;
}

- (BOOL)clearTrashSnapshot:(NSDictionary *)snapshot {
    NSMutableArray *remaining = [NSMutableArray array];
    for (NSDictionary *entry in [recovery objectForKey:@"trash"])
        if (![[entry objectForKey:@"snapshot"] isEqual:snapshot]) [remaining addObject:entry];
    [recovery setObject:[NSArray arrayWithArray:remaining] forKey:@"trash"];
    return [store flush:recovery];
}

- (void)showTrash:(id)sender {
    if (![self canBrowse]) return;
    [self expireTrash];
    NSArray *entries = [recovery objectForKey:@"trash"];
    if (![entries count]) {
        [LMReview presentIn:[self window] header:ToolbarHeight title:@"Trash is empty"
            explanation:@"Deleted local contacts appear here." confirm:@"OK" target:self action:@selector(dismissTrash:)];
        return;
    }
    if (sender != self || trashIndex<0 || (NSUInteger)trashIndex>=[entries count]) trashIndex = [entries count]-1;
    [trashTarget release]; trashTarget = [[entries objectAtIndex:trashIndex] retain];
    NSString *message = [NSString stringWithFormat:@"%@\nLocal address book\nDeleted %@\nExpires %@\n%ld of %lu",
        [trashTarget objectForKey:@"name"],[trashTarget objectForKey:@"date"],[self expiration:trashTarget],(long)trashIndex+1,(unsigned long)[entries count]];
    LMReview *sheet = [LMReview presentIn:[self window] header:ToolbarHeight title:@"Trash"
        explanation:message confirm:@"Restore" target:self action:@selector(restoreFromTrash:)];
    if ([entries count]>1) [sheet offerSafeDefault:@"Next"];
}
- (void)dismissTrash:(id)sender {}
- (void)restoreFromTrash:(LMReview *)review {
    if ([review choseSave]) {
        if (--trashIndex<0) trashIndex = [[recovery objectForKey:@"trash"] count]-1;
        [self showTrash:self];
    } else if ([review confirmed]) {
        [self expireTrash];
        if (![[recovery objectForKey:@"trash"] containsObject:trashTarget]) {
            [self showNotice:@"This Trash entry expired."]; return;
        }
        NSDictionary *snapshot = [trashTarget objectForKey:@"snapshot"];
        [self applyHistory:snapshot expected:nil name:@"Restore Contact"];
    }
}
