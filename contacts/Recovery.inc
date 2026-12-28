// SPDX-License-Identifier: GPL-2.0-or-later
// One active form. Keep an unavailable account's recovery entry separate
// so a local edit can never repurpose it or overwrite its destination.
- (NSDictionary *)draft {
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    NSMutableArray *values = [NSMutableArray array];
    NSUInteger index = 0;
    for (LMLabeledField *field in fields) {
        [values addObject:[NSString stringWithString:[field currentValue]]];
        if ([field currentEditor]) {
            focusField = index;
            focusRange = [[field currentEditor] selectedRange];
        }
        index++;
    }
    [record setObject:values forKey:@"values"];
    [record setObject:[NSNumber numberWithUnsignedInteger:focusField] forKey:@"focus"];
    [record setObject:NSStringFromRange(focusRange) forKey:@"range"];
    [record setObject:[NSNumber numberWithBool:creating] forKey:@"new"];
    [record setObject:[NSNumber numberWithBool:uncertain] forKey:@"unknown"];
    if (editingOnline) {
        [record setObject:jsonString(activeOnlineSource,@"source") forKey:@"source"];
        [record setObject:jsonString(activeOnlineSource,@"account") forKey:@"account"];
        if (editingRow) {
            NSMutableDictionary *base = [NSMutableDictionary dictionary];
            for (NSString *key in [NSArray arrayWithObjects:@"source",@"id",@"version",@"company",@"job",
                    @"title",@"values",@"emails",@"phones",@"restricted",nil]) {
                id value = [editingRow objectForKey:key];
                if (value && value != [NSNull null]) [base setObject:value forKey:key];
            }
            [record setObject:base forKey:@"base"];
        }
    } else {
        if (localBase) [record setObject:localBase forKey:@"base"];
        [record setObject:[NSNumber numberWithBool:editFavorite] forKey:@"favorite"];
        [record setObject:[editGroupIDs allObjects] forKey:@"lists"];
        [record setObject:[NSNumber numberWithBool:photoModified] forKey:@"changedPhoto"];
        if (pendingPhotoData) [record setObject:pendingPhotoData forKey:@"photo"];
        if (pendingPhotoType) [record setObject:pendingPhotoType forKey:@"type"];
    }
    return record;
}

- (BOOL)hasDirtyDraft {
    if (editing) return uncertain || photoModified || ![originalEdits isEqual:[self editValues]];
    if (creatingGroup) {
        NSString *trimmed = [[groupField currentValue] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return [trimmed length] > 0;
    }
    return NO;
}

- (void)clearGroupDraft {
    if (![recovery objectForKey:@"groupDraft"]) return;
    [recovery removeObjectForKey:@"groupDraft"];
    if (store) [store flush:recovery];
}

- (BOOL)checkpoint:(BOOL)sync {
    if ((!editing && !creatingGroup) || restoring) return YES;
    if (!store) return ![self hasDirtyDraft];
    if (editing) {
        BOOL dirty = uncertain || photoModified || ![originalEdits isEqual:[self editValues]];
        NSString *key = editingOnline ? @"online" : @"local";
        if (dirty) [recovery setObject:[self draft] forKey:key];
        else if ([recovery objectForKey:key]) [recovery removeObjectForKey:key];
        else return YES;
    } else if (creatingGroup) {
        NSString *raw = [groupField currentValue] ?: @"";
        NSString *trimmed = [raw stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([trimmed length]) [recovery setObject:raw forKey:@"groupDraft"];
        else if ([recovery objectForKey:@"groupDraft"]) [recovery removeObjectForKey:@"groupDraft"];
        else return YES;
    }
    if (!sync) { [store enqueue:[NSDictionary dictionaryWithDictionary:recovery]]; return YES; }
    if ([store flush:recovery]) return YES;
    [self showUnkeptDraft];
    return NO;
}
// While the person types this is all that is said. Leaving, or a save that needs the draft, asks (keepDraft:).
- (void)showUnkeptDraft {
    [self showNotice:[self oldestInTheWay:0] ? @"Trash is full, so your edits are kept only while this is open. Save when you’re done." :
        @"Your edits are kept only while this is open. Free disk space or save now." isError:YES isPositive:NO];
}

- (void)checkpointFinished:(NSNotification *)note {
    if ([store failed] && (editing || creatingGroup))
        [self showUnkeptDraft];
}
- (void)windowDidResignKey:(NSNotification *)note {
    [self checkpoint:YES];
    if (!store) ContactLog(@"Protected recovery remained read-only on focus loss");
    [self setNeedsDisplay:YES];
    [sidebarView setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
}
- (void)windowDidBecomeKey:(NSNotification *)note {
    [self setNeedsDisplay:YES];
    [sidebarView setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
}

- (BOOL)stringArray:(id)items {
    if (![items isKindOfClass:[NSArray class]]) return NO;
    for (id item in items) if (![item isKindOfClass:[NSString class]]) return NO;
    return YES;
}

// Validate before creating a writer. Even pruning an unrelated expired
// entry would overwrite the only copy of a malformed record.
- (BOOL)validContactValue:(id)value type:(ADPropertyType)type {
    switch (type & ~ADMultiValueMask) {
        case ADStringProperty: return [value isKindOfClass:[NSString class]];
        case ADIntegerProperty:
        case ADRealProperty: return [value isKindOfClass:[NSNumber class]];
        case ADDateProperty: return [value isKindOfClass:[NSDate class]];
        case ADArrayProperty: return [value isKindOfClass:[NSArray class]];
        case ADDictionaryProperty: return [value isKindOfClass:[NSDictionary class]];
        case ADDataProperty: return [value isKindOfClass:[NSData class]];
        default: return NO;
    }
}

- (BOOL)validSnapshot:(id)snapshot {
    if (![snapshot isKindOfClass:[NSDictionary class]] || ![self stringArray:[snapshot objectForKey:@"lists"]]) return NO;
    NSDictionary *record = [snapshot objectForKey:@"record"];
    if (![jsonString(record,ADUIDProperty) length]) return NO;
    id favorite = [record objectForKey:FavoriteProperty];
    if (favorite && ![favorite isKindOfClass:[NSString class]]) return NO;
    for (NSString *key in [ADPerson properties]) {
        id values = [record objectForKey:key];
        if (!values) continue;
        ADPropertyType type = [ADPerson typeOfProperty:key];
        if (!(type & ADMultiValueMask)) {
            if (![self validContactValue:values type:type]) return NO;
            continue;
        }
        if (![values isKindOfClass:[NSArray class]]) return NO;
        for (id pair in values)
            if (![pair isKindOfClass:[NSDictionary class]] ||
                ![self validContactValue:[pair objectForKey:@"Value"] type:type] ||
                ![[pair objectForKey:@"Label"] isKindOfClass:[NSString class]]) return NO;
    }
    return YES;
}

- (BOOL)validDraft:(id)item online:(BOOL)online {
    if (![item isKindOfClass:[NSDictionary class]]) return NO;
    NSArray *values = [item objectForKey:@"values"];
    id base = [item objectForKey:@"base"];
    BOOL fresh = jsonBool(item,@"new");
    if (![self stringArray:values] || (fresh ? base!=nil : ![base isKindOfClass:[NSDictionary class]])) return NO;
    for (NSString *key in [NSArray arrayWithObjects:@"new",@"unknown",@"focus",nil])
        if (![[item objectForKey:key] isKindOfClass:[NSNumber class]]) return NO;
    if (!online) return ![item objectForKey:@"source"] && [values count]==7 &&
        [self stringArray:[item objectForKey:@"lists"]] && (fresh || [self validSnapshot:base]);
    if (![jsonString(item,@"source") length] || ![[item objectForKey:@"account"] isKindOfClass:[NSString class]]) return NO;
    if (!fresh && (![jsonString(base,@"version") length] || ![jsonString(base,@"id") length] ||
        ![jsonString(base,@"source") isEqual:jsonString(item,@"source")])) return NO;
    for (NSString *key in [NSArray arrayWithObjects:@"emails",@"phones",@"values",nil])
        if ([base objectForKey:key] && ![self stringArray:[base objectForKey:key]]) return NO;
    NSUInteger emails = [jsonStringList(base,@"emails") count];
    NSUInteger count = 4 + (emails>1 ? MIN(3,emails-1) : 0);
    return [values count]==count || [values count]==count+2;
}

- (BOOL)validRecovery:(id)saved {
    if (![saved isKindOfClass:[NSDictionary class]] ||
        ![[saved objectForKey:@"schema"] isEqual:[NSNumber numberWithInt:1]]) return NO;
    if ([saved objectForKey:@"local"] && ![self validDraft:[saved objectForKey:@"local"] online:NO]) return NO;
    if ([saved objectForKey:@"online"] && ![self validDraft:[saved objectForKey:@"online"] online:YES]) return NO;
    id groupDraft = [saved objectForKey:@"groupDraft"];
    if (groupDraft && ![groupDraft isKindOfClass:[NSString class]]) return NO;
    id deletion = [saved objectForKey:@"deletion"];
    if (deletion && (![jsonString(deletion,@"source") length] || ![jsonString(deletion,@"id") length] ||
        ![jsonString(deletion,@"version") length])) return NO;
    id entries = [saved objectForKey:@"trash"];
    if (entries && ![entries isKindOfClass:[NSArray class]]) return NO;
    for (id entry in entries)
        if (![entry isKindOfClass:[NSDictionary class]] ||
            ![[entry objectForKey:@"date"] isKindOfClass:[NSDate class]] ||
            ![[entry objectForKey:@"name"] isKindOfClass:[NSString class]] ||
            ![self validSnapshot:[entry objectForKey:@"snapshot"]]) return NO;
    return YES;
}

- (void)explainRecovery {
    LMReview *sheet = [LMReview presentIn:[self window] header:LMSizeHeader title:@"Editing paused"
        explanation:@"Contacts can’t read its recovery file. It may come from a newer version. "
        @"You can still browse and export. Your recovery file will stay untouched.\n\n"
        @"Check permissions or reopen in a compatible version.\n~/.local/state/lumenstep/contacts/recovery.plist"
        confirm:@"Close Contacts" target:self action:@selector(finishExplanation:)];
    [sheet setConstructive:YES];
    [self styleReview:sheet];
}

- (void)finishExplanation:(LMReview *)review {
    if ([review confirmed]) [[self window] performClose:self];
}

- (BOOL)workFieldsBlocked {
    return editingOnline && [fields count]==6+extraEmailCount && !jsonBool(activeOnlineSource,@"workFields");
}

- (void)startRecovery {
    NSString *path = [LMAdHomeDirectory() stringByAppendingPathComponent:@".local/state/lumenstep/contacts/recovery.plist"];
    struct stat info;
    BOOL exists = lstat([path fileSystemRepresentation],&info)==0;
    BOOL missing = !exists && errno == ENOENT;
    id saved = nil;
    if (exists && S_ISREG(info.st_mode) && info.st_size>0 && info.st_size<=32*1024*1024) {
        NSData *data = [NSData dataWithContentsOfFile:path];
        if ([data length]) saved = [NSPropertyListSerialization propertyListWithData:data
            options:NSPropertyListImmutable format:NULL error:NULL];
    }
    if (!missing && ![self validRecovery:saved]) {
        // No writer for an unknown schema or an unreadable file, including on Close.
        [self showNotice:@"Recovery file unreadable or newer than Contacts. Editing paused." isError:YES isPositive:NO];
        ContactLog(@"Recovery file protected");
        [self performSelector:@selector(explainRecovery) withObject:nil afterDelay:0];
        [self layoutControls];
        return;
    }
    store = [[LMCheckpoint alloc] initWithPath:path byteLimit:ContactRecoveryLimit];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(checkpointFinished:)
        name:LMCheckpointDidFinish object:store];
    recovery = [saved isKindOfClass:[NSDictionary class]] ? [saved mutableCopy] : [NSMutableDictionary new];
    [recovery setObject:[NSNumber numberWithInt:1] forKey:@"schema"];
    [self expireTrash];
    [self restoreDraft];
    [self layoutControls];
}

// A draft for an online book that Contacts cannot open now, because its account
// has answered without that book or cannot answer at all.
- (BOOL)draftWaits {
    return !editing && !merging && [recovery objectForKey:@"online"] && (onlineSourcesLoaded || !onlineAvailable);
}

- (void)restoreDraft {
    if (editing || merging || onlineWriting || creatingGroup || [LMReview activeIn:[self window]]) return;
    NSDictionary *draft = [recovery objectForKey:@"local"] ?: [recovery objectForKey:@"online"];
    if (![draft isKindOfClass:[NSDictionary class]]) {
        NSString *groupDraft = [recovery objectForKey:@"groupDraft"];
        if ([groupDraft isKindOfClass:[NSString class]] &&
            [[groupDraft stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
            restoring = YES;
            creatingGroup = YES;
            page = LMNavigation;
            [groupField setStringValue:groupDraft];
            [self layoutControls];
            [self focusControl:groupField];
            LMSyncTextFieldEditor(groupField);
            NSText *editor = [groupField currentEditor];
            if (editor) [editor setSelectedRange:NSMakeRange([[groupField stringValue] length], 0)];
            restoring = NO;
            ContactLog(@"Recovered list draft: %@", groupDraft);
        }
        return;
    }
    NSString *source = jsonString(draft,@"source");
    BOOL online = [source length]>0, fresh = jsonBool(draft,@"new");
    NSArray *values = [draft objectForKey:@"values"];
    NSDictionary *base = [draft objectForKey:@"base"];
    if (![self validDraft:draft online:online]) return;
    if (online) {
        NSDictionary *match = nil;
        for (NSDictionary *bookInfo in onlineSources)
            if ([source isEqual:jsonString(bookInfo,@"source")] &&
                [jsonString(draft,@"account") isEqual:jsonString(bookInfo,@"account")]) match = bookInfo;
        if (!match) {
            // The status line and Review speak for it until the account returns.
            if ([self draftWaits] && !saidDraftWaits) {
                saidDraftWaits = YES;
                LMAnnounce(self,[self statusText]);
                ContactLog(@"Contact draft waits for %@",jsonString(draft,@"account"));
            }
            return;
        }
        [activeOnlineSource release]; activeOnlineSource = [match retain];
        [selectedOnlineId release]; selectedOnlineId = [jsonString(base,@"id") copy];
        [selectedOnlineDetail release]; selectedOnlineDetail = [base copy];
        [selectedOnlineRow release]; selectedOnlineRow = nil;
        [onlineRows removeAllObjects]; [onlineRowIds removeAllObjects];
        [onlineListSource release]; onlineListSource = nil;
        if (base) {
            [onlineRows addObject:base];
            [onlineRowIds addObject:selectedOnlineId];
            selectedOnlineRow = [base retain];
        }
        onlineMore = NO;
        onlineTotal = -1;
        onlineLoading = onlineLoadingMore = NO;
        [self rebuildRowPositions];
        deferredContactRefresh = YES;
    } else {
        if (activeOnlineSource) [self switchToLocalGroup:nil favorites:NO];
        if (!fresh) {
            ADRecord *person = [book recordForUniqueId:jsonString([base objectForKey:@"record"],ADUIDProperty)];
            if (![person isKindOfClass:[ADPerson class]]) {
                [self showNotice:@"Contact removed. Draft kept locally." isError:YES isPositive:NO];
                return;
            }
            selection = (ADPerson *)person;
        }
    }
    restoring = YES;
    creating = fresh;
    [self showEditForm];
    if (online && [fields count]<[values count]) {
        // The stored shape owns recovery, even if the provider now hides work fields.
        [self addWorkDetails:nil];
        NSMutableArray *original = [NSMutableArray arrayWithArray:originalEdits];
        [original replaceObjectAtIndex:4+extraEmailCount withObject:jsonString(base,@"company")];
        [original replaceObjectAtIndex:5+extraEmailCount withObject:jsonString(base,@"job")];
        [originalEdits release]; originalEdits = [original copy];
    }
    NSAssert([fields count]==[values count],@"Recovery must preserve every field");
    for (NSUInteger i=0;i<[values count];i++)
        [[fields objectAtIndex:i] setStringValue:[values objectAtIndex:i]];
    if (!online) {
        [localBase release]; localBase = [base copy];
        editFavorite = jsonBool(draft,@"favorite");
        [editGroupIDs setSet:[NSSet setWithArray:[draft objectForKey:@"lists"]]];
        photoModified = jsonBool(draft,@"changedPhoto");
        id photo = [draft objectForKey:@"photo"];
        if ([photo isKindOfClass:[NSData class]]) {
            pendingPhotoData = [photo copy];
            pendingPhotoType = [jsonString(draft,@"type") copy];
            pendingPhotoImage = [avatarPhoto(photo) retain];
        }
    }
    uncertain = jsonBool(draft,@"unknown");
    [self layoutControls];
    focusField = MIN([fields count]-1,(NSUInteger)jsonInt(draft,@"focus",0));
    NSTextField *field = [fields objectAtIndex:focusField];
    [self focusControl:field];
    focusRange = NSRangeFromString(jsonString(draft,@"range"));
    NSUInteger length = [[field stringValue] length];
    if (focusRange.location<=length && focusRange.length<=length-focusRange.location)
        [[field currentEditor] setSelectedRange:focusRange];
    restoring = NO;
    [self showNotice:uncertain ? @"Save unconfirmed. Check the account before discarding." :
        online ? @"Draft kept on this computer. Not in your account yet." :
        @"Draft kept on this computer. Not saved yet." isError:uncertain isPositive:NO];
    ContactLog(@"Recovered contact draft, unknown %d",uncertain);
    ContactLog(@"Draft status: %@",notice);
    if (!uncertain && [self workFieldsBlocked]) [self showNotice:@"Work fields unavailable. Copy your draft or check account access." isError:YES isPositive:NO];
}

- (void)reviewStatus:(id)sender {
    [remedy acknowledgePress];
    NSDictionary *waiting = [self draftWaits] ? [recovery objectForKey:@"online"] : nil;
    BOOL deletion = !editing && [recovery objectForKey:@"deletion"];
    // A save that was sent and never answered stays unconfirmed while its account is away.
    BOOL unconfirmed = uncertain || (!deletion && jsonBool(waiting,@"unknown"));
    if (unconfirmed || deletion) {
        NSDictionary *entry = [recovery objectForKey:unconfirmed ? @"online" : @"deletion"];
        NSString *name = unconfirmed ? [[entry objectForKey:@"values"] componentsJoinedByString:@"\n"] :
            jsonString(entry,@"name");
        NSString *message = [NSString stringWithFormat:@"%@\n%@\n\nCheck the original account independently. "
            @"Discard removes this local recovery copy only. It cannot reverse a change already received by the service.",
            jsonString(entry,@"account"),name];
        LMReview *review = [LMReview presentIn:[self window] header:LMSizeHeader
            title:unconfirmed ? @"Save unconfirmed" : @"Deletion unconfirmed" explanation:message
            confirm:@"Discard Copy" target:self action:@selector(finishReview:)];
        [review offerSave:@"Accounts…"];
        [self styleReview:review];
    } else if (waiting) {
        // Show what was typed, since no editor can open without the account.
        NSDictionary *entry = waiting;
        NSMutableArray *typed = [NSMutableArray array];
        for (NSString *value in [entry objectForKey:@"values"]) if ([value length]) [typed addObject:value];
        NSString *message = [NSString stringWithFormat:@"%@\n%@\n\nThis draft is kept on this computer and is not in "
            @"the account yet. When the account is available again, Contacts opens the draft so you can finish it.",
            jsonString(entry,@"account"),[typed componentsJoinedByString:@"\n"]];
        LMReview *review = [LMReview presentIn:[self window] header:LMSizeHeader
            title:@"Draft waiting for its account" explanation:message
            confirm:@"Discard Draft" target:self action:@selector(finishReview:)];
        [review offerSave:@"Accounts…"];
        [self styleReview:review];
        ContactLog(@"Waiting contact draft reviewed");
    } else if (editingOnline) {
        [self openOnlineSettings:sender];
    } else if (editing) [self commitEdits:sender];
    else [self requestOnlineSources];
}

- (void)finishReview:(LMReview *)review {
    if ([review choseSave]) { [self openOnlineSettings:nil]; return; }
    if (![review confirmed]) return;
    // The sheet was about a save, open or waiting for its account, else about the unconfirmed deletion.
    NSString *key = uncertain || ![recovery objectForKey:@"deletion"] ? @"online" : @"deletion";
    NSDictionary *entry = [[[recovery objectForKey:key] retain] autorelease];
    BOOL waiting = !uncertain && [key isEqual:@"online"] && !jsonBool(entry,@"unknown");
    [recovery removeObjectForKey:key];
    if (![store flush:recovery]) {
        [recovery setObject:entry forKey:key];
        [self showNotice:@"Couldn’t remove the recovery copy. Free space and retry." isError:YES isPositive:NO];
        return;
    }
    if (uncertain) [self closeEditForm];
    [self showNotice:waiting ? @"Draft discarded" : @"Local recovery copy discarded"];
    if (waiting) ContactLog(@"Waiting contact draft discarded");
    [self layoutControls];
}

- (void)stopChecking:(NSString *)message {
    onlineWriting = NO;
    [self syncProgressIndicator];
    [self showNotice:message isError:YES isPositive:NO];
    [self layoutControls];
    [self focusControl:[fields objectAtIndex:MIN(focusField,[fields count]-1)]];
    ContactLog(@"Save paused before dispatch: %@",message);
}

- (void)beginCheck {
    if (![self keepDraft:[self retry:_cmd]]) return;
    onlineWriting = YES;
    [self syncProgressIndicator];
    [self showNotice:@"Checking the address book…"];
    [self layoutControls];
    [accountClient request:[NSDictionary dictionaryWithObject:@"sources" forKey:@"op"] tag:@"verifyBook"];
}

- (void)checkReply:(NSDictionary *)reply book:(BOOL)checkingBook {
    if (!editingOnline || !onlineWriting || pendingWriteAction || uncertain) return;
    if ([jsonString(reply,@"error") length]) {
        [self stopChecking:@"Can’t check this book. Draft kept locally. Check the account or save later."];
        return;
    }
    NSString *source = jsonString(activeOnlineSource,@"source");
    if (checkingBook) {
        NSDictionary *match = nil;
        id items = [reply objectForKey:@"sources"];
        if ([items isKindOfClass:[NSArray class]]) for (NSDictionary *item in items)
            if ([source isEqual:jsonString(item,@"source")] &&
                [jsonString(activeOnlineSource,@"account") isEqual:jsonString(item,@"account")]) match = item;
        if (!match || jsonBool(match,@"readonly") || isWarningStatus(jsonString(match,@"status")) ||
            ([fields count]==6+extraEmailCount && !jsonBool(match,@"workFields"))) {
            [self stopChecking:@"Check access to the original address book. Draft kept locally."];
            return;
        }
        if (!creating) {
            [accountClient request:[NSDictionary dictionaryWithObjectsAndKeys:@"get",@"op",source,@"source",
                jsonString(editingRow,@"id"),@"id",[NSNumber numberWithBool:YES],@"refresh",nil] tag:@"verifyRow"];
            return;
        }
    } else {
        NSDictionary *row = [reply objectForKey:@"row"];
        if (![source isEqual:jsonString(row,@"source")] ||
            ![jsonString(editingRow,@"id") isEqual:jsonString(row,@"id")] || ![self onlineContactCanEdit:row]) {
            [self stopChecking:@"This contact is unavailable or read-only. Draft kept locally."];
            return;
        }
        if (![jsonString(editingRow,@"version") isEqual:jsonString(row,@"version")]) {
            [self compareRow:row];
            return;
        }
    }
    if (disconnected || [self onlineSourceIsReadOnly]) {
        [self stopChecking:@"Access changed. Check the original account."];
        return;
    }
    onlineWriting = NO;
    [self syncProgressIndicator];
    verified = YES;
    [self commitEdits:nil];
    verified = NO;
}

- (void)compareRow:(NSDictionary *)row {
    [self stopChecking:@"Review changes before saving. Your draft is still here."];
    NSArray *addresses = jsonStringList(row,@"emails");
    if ([addresses count]!=[jsonStringList(editingRow,@"emails") count]) {
        [self showNotice:@"Addresses were added or removed. Copy your edits before reopening." isError:YES isPositive:NO];
        return;
    }
    NSMutableArray *server = [NSMutableArray arrayWithArray:onlineEditorValues(row,YES)];
    for (NSUInteger i=0;i<extraEmailCount;i++) [server insertObject:[addresses objectAtIndex:i+1] atIndex:i+3];
    [reviewRow release]; reviewRow = [row copy];
    [merged release]; merged = [[self editValues] mutableCopy];
    [conflicts release]; conflicts = [NSMutableIndexSet new];
    [serverValues release]; serverValues = [server copy];
    for (NSUInteger i=0;i<[fields count];i++) {
        NSString *base = [originalEdits objectAtIndex:i], *mine = [merged objectAtIndex:i], *other = [server objectAtIndex:i];
        if ([mine isEqual:base]) [merged replaceObjectAtIndex:i withObject:other];
        else if (![base isEqual:other] && ![mine isEqual:other]) [conflicts addIndex:i];
    }
    [self nextConflict];
}

- (void)nextConflict {
    NSUInteger i = [conflicts firstIndex];
    if (i==NSNotFound) {
        [editingRow release]; editingRow = [reviewRow copy];
        [originalEdits release]; originalEdits = [serverValues copy];
        for (i=0;i<[fields count];i++) [[fields objectAtIndex:i] setStringValue:[merged objectAtIndex:i]];
        if (![self checkpoint:YES]) return;
        [self showNotice:@"Updated draft with server changes. Review the fields and save."];
        return;
    }
    NSString *explanation = [NSString stringWithFormat:@"%@\n%@\n\nOriginal\n%@\n\nYours\n%@\n\nOn server\n%@",
        onlineRowTitle(editingRow),jsonString(activeOnlineSource,@"account"),
        [originalEdits objectAtIndex:i],[merged objectAtIndex:i],[serverValues objectAtIndex:i]];
    LMReview *review = [LMReview presentIn:[self window] header:LMSizeHeader
        title:[NSString stringWithFormat:@"Review changes to %@",[self fieldName:i]]
        explanation:explanation confirm:@"Use Server" target:self action:@selector(resolveConflict:)];
    [review offerSafeDefault:@"Keep Mine"];
    // A choice between two kept versions, not a deletion.
    [review setConstructive:YES];
    [self styleReview:review];
    ContactLog(@"Review contact field %@",[self fieldName:i]);
}
- (void)resolveConflict:(LMReview *)review {
    if (![review choseSave] && ![review confirmed]) return;
    NSUInteger i = [conflicts firstIndex];
    if ([review confirmed] && ![review choseSave]) [merged replaceObjectAtIndex:i withObject:[serverValues objectAtIndex:i]];
    [conflicts removeIndex:i];
    [self nextConflict];
}
