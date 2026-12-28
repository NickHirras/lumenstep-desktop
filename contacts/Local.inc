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
    if (!snapshot) {
        NSInvocation *retry = [self retry:_cmd];
        [retry setArgument:&expected atIndex:3]; [retry setArgument:&name atIndex:4];
        [retry retainArguments];
        if (![self preserveInTrash:expected name:personName(person) retry:retry]) return;
    }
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

static NSUInteger storedSize(id value) {
    return [[NSPropertyListSerialization dataWithPropertyList:value format:NSPropertyListBinaryFormat_v1_0
        options:0 error:NULL] length];
}

// How many of the oldest in Trash have to go before what is to be kept fits. NSNotFound when that is not enough.
// Drafts and Trash share one store. The newest KEPT entries never go.
- (NSUInteger)oldestInTheWay:(NSUInteger)kept {
    NSArray *before = [[[recovery objectForKey:@"trash"] retain] autorelease] ?: [NSArray array];
    NSUInteger drop = 0, count = [before count], size;
    while ((size = storedSize(recovery)) > ContactRecoveryLimit && drop + kept < count) {
        for (NSUInteger over = size - ContactRecoveryLimit, freed = 0; drop + kept < count && freed < over; drop++)
            freed += storedSize([before objectAtIndex:drop]);
        [recovery setObject:[before subarrayWithRange:NSMakeRange(drop, count - drop)] forKey:@"trash"];
    }
    [recovery setObject:before forKey:@"trash"];
    return size <= ContactRecoveryLimit ? drop : NSNotFound;
}

- (BOOL)keepWithoutOldest:(NSUInteger)drop {
    NSArray *before = [[[recovery objectForKey:@"trash"] retain] autorelease];
    if (drop) [recovery setObject:[before subarrayWithRange:NSMakeRange(drop, [before count] - drop)] forKey:@"trash"];
    if ([store flush:recovery]) return YES;
    if (drop) [recovery setObject:before forKey:@"trash"];
    return NO;
}

// The person decides what gives way, and what was asked for then runs again.
- (void)offerRoom:(NSString *)need without:(NSUInteger)drop retry:(NSInvocation *)retry {
    NSArray *entries = [recovery objectForKey:@"trash"];
    NSMutableArray *names = [NSMutableArray array];
    for (NSUInteger i = 0; i < MIN(drop, 3); i++) [names addObject:[[entries objectAtIndex:i] objectForKey:@"name"]];
    if (drop > 3) [names addObject:[NSString stringWithFormat:@"%lu more", (unsigned long)drop - 3]];
    [self askAboutTrash:TrashMakeRoom title:@"Trash is full"
        message:[NSString stringWithFormat:@"%@ To make room, delete the oldest in Trash for good:\n\n%@\n\nThis can’t be undone.",
            need, [names componentsJoinedByString:@"\n"]]
        confirm:drop == 1 ? @"Delete Oldest" : [NSString stringWithFormat:@"Delete %lu Oldest", (unsigned long)drop] retry:retry];
}

- (void)askAboutTrash:(int)offer title:(NSString *)title message:(NSString *)message confirm:(NSString *)verb retry:(NSInvocation *)retry {
    [trashRetry release]; trashRetry = [retry retain];
    trashOffer = offer;
    [self styleReview:[LMReview presentIn:[self window] header:LMSizeHeader title:title explanation:message
        confirm:verb target:self action:@selector(answerFullTrash:)]];
}

// Every removal keeps a copy first.
- (BOOL)preserveInTrash:(NSDictionary *)snapshot name:(NSString *)name retry:(NSInvocation *)retry {
    if (trashAnswer == TrashSkip) return YES;
    [self expireTrash];
    NSArray *before = [[[recovery objectForKey:@"trash"] retain] autorelease] ?: [NSArray array];
    NSDictionary *entry = [NSDictionary dictionaryWithObjectsAndKeys:snapshot,@"snapshot",name,@"name",
        [NSDate date],@"date",nil];
    [recovery setObject:[before arrayByAddingObject:entry] forKey:@"trash"];
    NSUInteger drop = [self oldestInTheWay:1];
    BOOL fits = drop != NSNotFound;
    BOOL agreed = fits && (!drop || trashAnswer == TrashMakeRoom);
    if (agreed && [self keepWithoutOldest:drop]) return YES;
    [recovery setObject:before forKey:@"trash"];
    ContactLog(@"Removal blocked by unavailable Trash");
    if (agreed)
        [self showNotice:@"Couldn’t keep a copy in Trash, so nothing was deleted. Free disk space and try again." isError:YES isPositive:NO];
    else if (fits)
        [self offerRoom:[NSString stringWithFormat:@"There is no room to keep a copy of %@.", name] without:drop retry:retry];
    else
        [self askAboutTrash:TrashSkip title:[NSString stringWithFormat:@"Delete %@ without a copy?", name]
            message:@"This contact is too large for Trash, usually because of its photo. Undo can bring it back only until you close Contacts. To keep a copy, cancel and use Export first."
            confirm:@"Delete Without Copy" retry:retry];
    return NO;
}

// Keeps the open draft where the next step depends on it. Where Trash is in the way, that is asked first.
- (BOOL)keepDraft:(NSInvocation *)retry {
    if ([self checkpoint:YES]) return YES;
    NSUInteger drop = store ? [self oldestInTheWay:0] : 0;
    if (!drop || drop == NSNotFound) return NO;
    [self showNotice:nil];
    if (trashAnswer == TrashMakeRoom) {
        if ([self keepWithoutOldest:drop]) return YES;
        [self showNotice:@"Couldn’t keep this draft. Free disk space and try again." isError:YES isPositive:NO];
    } else [self offerRoom:@"There is no room to keep your edits." without:drop retry:retry];
    return NO;
}

- (void)answerFullTrash:(LMReview *)review {
    NSInvocation *retry = [trashRetry autorelease];
    trashRetry = nil;
    if (![review confirmed]) return;
    trashAnswer = trashOffer;
    [retry invoke];
    trashAnswer = TrashAsk;
}

- (NSInvocation *)retry:(SEL)selector {
    NSInvocation *call = [NSInvocation invocationWithMethodSignature:[self methodSignatureForSelector:selector]];
    [call setTarget:self]; [call setSelector:selector];
    return call;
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
    [trash acknowledgePress];
    [self expireTrash];
    NSArray *entries = [recovery objectForKey:@"trash"];
    if (![entries count]) {
        LMReview *empty = [LMReview presentIn:[self window] header:LMSizeHeader title:@"Trash is empty"
            explanation:@"Deleted local contacts appear here." confirm:@"OK" target:self action:@selector(dismissTrash:)];
        [empty setConstructive:YES];
        [self styleReview:empty];
        return;
    }
    if (sender != self || trashIndex<0 || (NSUInteger)trashIndex>=[entries count]) trashIndex = [entries count]-1;
    [trashTarget release]; trashTarget = [[entries objectAtIndex:trashIndex] retain];
    unsigned day = LMDateYear;
    NSString *message = [NSString stringWithFormat:@"%@\nLocal address book\nDeleted %@\nExpires %@\n%ld of %lu",
        [trashTarget objectForKey:@"name"],LMFormatDate([trashTarget objectForKey:@"date"],nil,day),
        LMFormatDate([self expiration:trashTarget],nil,day),(long)trashIndex+1,(unsigned long)[entries count]];
    LMReview *sheet = [LMReview presentIn:[self window] header:LMSizeHeader title:@"Trash"
        explanation:message confirm:@"Restore" target:self action:@selector(restoreFromTrash:)];
    if ([entries count]>1) [sheet offerSafeDefault:@"Next"];
    [sheet setConstructive:YES];
    [self styleReview:sheet];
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

- (BOOL)mergeDonor:(ADPerson *)donor intoPrimary:(ADPerson *)primary combineMultiValues:(BOOL)combine {
    if (!store || !donor || !primary || donor == primary || [donor readOnly] || [primary readOnly]) return NO;
    NSDictionary *primaryPrior = [self localSnapshot:primary];
    NSDictionary *donorPrior = [self localSnapshot:donor];
    NSString *donorName = [[personName(donor) copy] autorelease];
    if (![self preserveInTrash:donorPrior name:donorName retry:[self retry:@selector(commitEdits:)]]) return NO;

    saving = YES;
    NSString *scalarProps[] = {ADFirstNameProperty, ADLastNameProperty, ADJobTitleProperty, ADOrganizationProperty};
    for (NSUInteger i = 0; i < sizeof(scalarProps) / sizeof(*scalarProps); i++) {
        NSString *key = scalarProps[i];
        if (![property(primary, key) length] && [property(donor, key) length])
            [primary setValue:property(donor, key) forProperty:key];
    }
    if (isFavorite(donor) && !isFavorite(primary))
        [primary setValue:@"YES" forProperty:FavoriteProperty];
    if (!personPhoto(primary) && [[donor imageData] length]) {
        [primary setImageData:[donor imageData]];
        NSString *imgType = property(donor, ADImageTypeProperty);
        if ([imgType length]) [primary setValue:imgType forProperty:ADImageTypeProperty];
    }

    NSString *multiProps[] = {ADEmailProperty, ADPhoneProperty};
    NSString *defaultLabels[] = {ADEmailWorkLabel, ADPhoneMobileLabel};
    for (NSUInteger m = 0; m < 2; m++) {
        NSString *key = multiProps[m];
        ADMultiValue *existing = [primary valueForProperty:key];
        ADMultiValue *incoming = [donor valueForProperty:key];
        if (![incoming count]) continue;
        if (!combine && [existing count]) continue;
        ADMutableMultiValue *out = existing ? [[existing mutableCopy] autorelease] :
            [[[ADMutableMultiValue alloc] initWithType:ADMultiStringProperty] autorelease];
        NSMutableSet *seen = [NSMutableSet set];
        for (NSUInteger j = 0; j < [out count]; j++) {
            id val = [out valueAtIndex:j];
            if ([val isKindOfClass:[NSString class]]) [seen addObject:[val lowercaseString]];
        }
        for (NSUInteger j = 0; j < [incoming count]; j++) {
            id val = [incoming valueAtIndex:j];
            if (![val isKindOfClass:[NSString class]] || ![val length]) continue;
            if ([seen containsObject:[val lowercaseString]]) continue;
            [seen addObject:[val lowercaseString]];
            [out addValue:val withLabel:[incoming labelAtIndex:j] ?: defaultLabels[m]];
            if (!combine) break;
        }
        if ([out count]) [primary setValue:out forProperty:key];
    }

    NSString *primaryNote = property(primary, ADNoteProperty);
    NSString *donorNote = property(donor, ADNoteProperty);
    if ([donorNote length]) {
        if (![primaryNote length]) {
            [primary setValue:donorNote forProperty:ADNoteProperty];
        } else if (combine && [primaryNote rangeOfString:donorNote].location == NSNotFound) {
            [primary setValue:[NSString stringWithFormat:@"%@\n%@", primaryNote, donorNote] forProperty:ADNoteProperty];
        }
    }

    for (ADGroup *item in [book groups]) {
        NSArray *uids = [[item members] valueForKey:@"uniqueId"];
        if ([uids containsObject:[donor uniqueId]] && ![uids containsObject:[primary uniqueId]])
            [item addMember:primary];
    }
    [self removeLocal:donor];
    if (![book save]) {
        [self restoreLocal:primaryPrior to:primary];
        ADPerson *restoredDonor = [self restoreLocal:donorPrior to:nil];
        BOOL rolledBack = restoredDonor && [book save];
        saving = NO;
        if (rolledBack) [self clearTrashSnapshot:donorPrior];
        [self reloadContacts];
        [self showNotice:@"Couldn’t merge contacts. Try again." isError:YES isPositive:NO];
        return NO;
    }
    saving = NO;
    [history beginUndoGrouping];
    [[history prepareWithInvocationTarget:self] applyHistory:donorPrior expected:nil name:@"Merge Contacts"];
    [self remember:primaryPrior current:primary name:@"Merge Contacts"];
    [history endUndoGrouping];
    [history setActionName:@"Merge Contacts"];
    selection = primary;
    return YES;
}
