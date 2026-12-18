// SPDX-License-Identifier: GPL-2.0-or-later
// Freeze libAddresses' mutable multi-values along with group membership.
- (NSDictionary *)localSnapshot:(ADPerson *)person {
    if (!person) return nil;
    NSMutableDictionary *record = [NSMutableDictionary dictionaryWithDictionary:[person contentDictionary]];
    [record removeObjectForKey:ADModificationDateProperty];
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
    ADPerson *person = (ADPerson *)[book recordForUniqueId:uid];
    if ((person && (![person isKindOfClass:[ADPerson class]] || [person readOnly])) ||
        (expected ? ![expected isEqual:[self localSnapshot:person]] : person!=nil)) {
        [self showNotice:@"The contact changed. Review it before editing." isError:YES isPositive:NO];
        return;
    }
    saving = YES;
    ADPerson *result = [self restoreLocal:snapshot to:person];
    if ((snapshot && !result) || ![book save]) {
        [self restoreLocal:expected to:result];
        saving = NO;
        [self showNotice:@"Couldn’t save. The previous contact is unchanged." isError:YES isPositive:NO];
        return;
    }
    saving = NO;
    if (snapshot && !expected) [self clearTrashSnapshot:snapshot];
    [self remember:expected current:result name:name];
    [self switchToLocalGroup:nil favorites:NO];
    if (result) [self chooseRow:[visible indexOfObjectIdenticalTo:result]];
    [self showNotice:[history isUndoing] ? @"Change undone" : @"Change restored"];
}

- (NSUndoManager *)currentHistory {
    id responder = [[self window] firstResponder];
    if ([responder isKindOfClass:[NSText class]]) return [responder undoManager];
    return [self canBrowse] && !activeOnlineSource ? history : nil;
}
- (void)undoContact:(id)sender { if ([[self currentHistory] canUndo]) [[self currentHistory] undo]; }
- (void)redoContact:(id)sender { if ([[self currentHistory] canRedo]) [[self currentHistory] redo]; }

- (BOOL)preserveInTrash:(NSDictionary *)snapshot name:(NSString *)name {
    NSArray *before = [recovery objectForKey:@"trash"] ?: [NSArray array];
    NSDictionary *entry = [NSDictionary dictionaryWithObjectsAndKeys:snapshot,@"snapshot",name,@"name",
        [NSDate date],@"date",nil];
    NSUInteger count = [before count];
    [recovery setObject:[before arrayByAddingObject:entry] forKey:@"trash"];
    if ([store flush:recovery]) return YES;
    [recovery setObject:[[recovery objectForKey:@"trash"] subarrayWithRange:NSMakeRange(0,count)] forKey:@"trash"];
    [self showNotice:@"Trash unavailable. Free space before deleting." isError:YES isPositive:NO];
    return NO;
}

- (void)clearTrashSnapshot:(NSDictionary *)snapshot {
    NSMutableArray *remaining = [NSMutableArray array];
    for (NSDictionary *entry in [recovery objectForKey:@"trash"])
        if (![[entry objectForKey:@"snapshot"] isEqual:snapshot]) [remaining addObject:entry];
    [recovery setObject:[NSArray arrayWithArray:remaining] forKey:@"trash"];
    [store flush:recovery];
}

- (void)showTrash:(id)sender {
    if (![self canBrowse]) return;
    NSArray *entries = [recovery objectForKey:@"trash"];
    if (![entries count]) {
        [LMReview presentIn:[self window] header:ToolbarHeight title:@"Trash is empty"
            explanation:@"Deleted local contacts appear here." confirm:@"OK" target:self action:@selector(dismissTrash:)];
        return;
    }
    if (sender != self) trashIndex = [entries count]-1;
    [trashTarget release]; trashTarget = [[entries objectAtIndex:trashIndex] retain];
    NSString *message = [NSString stringWithFormat:@"%@\nLocal address book\nDeleted %@\n%ld of %lu",
        [trashTarget objectForKey:@"name"],[trashTarget objectForKey:@"date"],(long)trashIndex+1,(unsigned long)[entries count]];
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
        NSDictionary *snapshot = [trashTarget objectForKey:@"snapshot"];
        [self applyHistory:snapshot expected:nil name:@"Restore Contact"];
    }
}
