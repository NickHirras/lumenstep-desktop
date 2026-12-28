// SPDX-License-Identifier: GPL-2.0-or-later
#include <sys/stat.h>

// LocalStore archives LMCalEvent with NSKeyedArchiver. Keep the complete
// model, including recurrence, notes and alarms, in private recovery storage.
// Never archive service objects or restore through a hub.
static NSString *calendarStatePath(NSString *name) {
    NSString *base=[NSHomeDirectory() stringByAppendingPathComponent:@"GNUstep/Library/LumenCalendar"];
    return [base stringByAppendingPathComponent:name];
}

static NSData *eventArchive(id event) {
    if (!event) return nil;
    @try { return [NSKeyedArchiver archivedDataWithRootObject:event]; }
    @catch (NSException *exception) { return nil; }
}

static id unarchiveEvent(NSData *data) {
    @try {
        id event=[NSKeyedUnarchiver unarchiveObjectWithData:data];
        if ([event isKindOfClass:[LMCalEvent class]]) return event;
    } @catch (NSException *exception) {}
    return nil;
}

// Both the original and its alarms remain intact until the candidate has
// been written. History and selection commit last.
- (BOOL)replaceLocal:(id)live with:(id)candidate inStore:(id)store {
    NSString *uid=[live UID]?:[candidate UID];
    if (![store isKindOfClass:[LMLocalStore class]] || ![store writable] || ![uid length] ||
        [store elementWithUID:uid]!=live || (candidate && ![[candidate UID] isEqual:uid])) return NO;
    [[live retain] autorelease];
    if (live) [store remove:live];
    if (candidate) [store add:candidate];
#ifdef CALENDAR_TEST_FIXTURES
    if (failNextSync) failNextSync=NO;
    else
#endif
    [manager synchronise];
    if ([store modified]) {
        if (candidate) [store remove:candidate];
        if (live) [store add:live];
        // LocalStore writes events before tasks. Repair a partial write too.
        [manager synchronise];
        if (live) [self selectDay:selectedDay event:[AgendaItem localEvent:live]];
        return NO;
    }
    if (live) {
        for (NSUInteger i=[reminderQueue count];i>0;i--)
            if ([[reminderQueue objectAtIndex:i-1] objectForKey:@"event"]==live)
                [self finishReminder:[reminderQueue objectAtIndex:i-1]];
        if ([activeReminderEvent event]==live) [self dismissReminderBanner];
        for (NSDictionary *request in [snoozes allValues]) if ([request objectForKey:@"event"]==live) {
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(retriggerReminder:) object:request];
            [snoozes removeObjectForKey:[request objectForKey:@"key"]];
        }
        for (id alarm in [live alarms]) [delivered removeObjectForKey:[self reminderKey:alarm event:live]];
    }
#ifdef CALENDAR_TEST_FIXTURES
    if (fixtureSchedule) [self fixtureReplaceAlarm:live with:candidate];
#endif
    return YES;
}

static const NSUInteger trashLimit=16*1024*1024;
static BOOL expiredEntry(NSDictionary *entry) {
    return [[entry objectForKey:@"deleted"] timeIntervalSinceNow]<=-30*24*60*60;
}

- (NSArray *)trashEntries {
    NSString *path=calendarStatePath(@"Trash.plist");
    struct stat info;
    if (lstat([path fileSystemRepresentation],&info)!=0) return errno==ENOENT?[NSArray array]:nil;
    if (!S_ISREG(info.st_mode) || info.st_size<=0 || info.st_size>trashLimit) return nil;
    NSData *data=[NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    NSDictionary *saved=[NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    NSArray *rows=[saved isKindOfClass:[NSDictionary class]]?[saved objectForKey:@"items"]:nil;
    if (![rows isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray *keep=[NSMutableArray array];
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:[NSDictionary class]] || ![[row objectForKey:@"deleted"] isKindOfClass:[NSDate class]] ||
            ![[row objectForKey:@"before"] isKindOfClass:[NSData class]] || ![[row objectForKey:@"after"] isKindOfClass:[NSData class]]) return nil;
        for (NSString *key in [NSArray arrayWithObjects:@"store",@"uid",@"title",@"name",@"token",nil])
            if (![[row objectForKey:key] isKindOfClass:[NSString class]]) return nil;
        if (!expiredEntry(row)) [keep addObject:row];
    }
    if ([keep count]!=[rows count] && ![self saveTrash:keep]) return nil;
    return keep;
}

- (BOOL)saveTrash:(NSArray *)entries {
#ifdef CALENDAR_TEST_FIXTURES
    if (failTrashCleanup) { failTrashCleanup=NO; return NO; }
#endif
    LMCheckpoint *file=[[[LMCheckpoint alloc] initWithPath:calendarStatePath(@"Trash.plist") byteLimit:trashLimit] autorelease];
    return [file flush:[NSDictionary dictionaryWithObject:entries forKey:@"items"]];
}

- (void)recordChange:(id)event previous:(NSData *)previous name:(NSString *)name {
    NSData *current=eventArchive(event);
    if (!current || [current isEqual:previous]) return;
    NSDictionary *record=[NSDictionary dictionaryWithObjectsAndKeys:current,@"after",previous?:[NSData data],@"before",
        [[event store] description],@"store",[event UID],@"uid",name,@"name",nil];
    [undoHistory addObject:record];
    [redoHistory removeAllObjects];
}

- (BOOL)trashEvent:(id)event {
    NSArray *old=[self trashEntries];
    NSData *archive=eventArchive(event);
    id store=[event store];
    if (![store isKindOfClass:[LMLocalStore class]] || ![store writable] ||
        [store elementWithUID:[event UID]]!=event || !old || !archive || !unarchiveEvent(archive)) {
        [self showToast:@"Can’t keep a restorable copy. The event was left in place." error:YES];
        return NO;
    }
    NSString *token=[[NSUUID UUID] UUIDString];
    NSDictionary *entry=[NSDictionary dictionaryWithObjectsAndKeys:archive,@"before",[NSData data],@"after",
        [store description],@"store",[event UID],@"uid",[NSDate date],@"deleted",
        token,@"token",[event summary]?:@"Event",@"title",@"Delete Event",@"name",nil];
    if (![self saveTrash:[old arrayByAddingObject:entry]]) {
        [self showToast:@"Couldn’t save to Trash. Check storage and try again." error:YES]; return NO;
    }
    if (![self replaceLocal:event with:nil inStore:store]) {
        [self showToast:@"Calendar could not save the deletion. A copy remains in Trash." error:YES]; return NO;
    }
    [undoHistory addObject:entry]; [redoHistory removeAllObjects];
    [self showToast:[event rrule]?@"Event moved to Trash with all its repeats. Undo with Ctrl+Z.":
        @"Event moved to Trash. Undo with Ctrl+Z." error:NO];
    return YES;
}

- (BOOL)applyHistory:(NSDictionary *)change reverse:(BOOL)reverse {
    NSString *uid=[change objectForKey:@"uid"];
    NSString *storeName=[change objectForKey:@"store"];
    id store=[manager storeForName:storeName];
    // The launcher omits empty stores. A calendar whose last event is in
    // Trash may need to be reopened, but never recreate a missing file.
    if (!store && reverse && [change objectForKey:@"token"] && [storeName length] &&
        [storeName isEqual:[storeName lastPathComponent]]) {
        NSString *path=[calendarStatePath(@"Stores")
            stringByAppendingPathComponent:[storeName stringByAppendingPathExtension:@"ics"]];
        struct stat info;
        if (lstat([path fileSystemRepresentation],&info)==0 && S_ISREG(info.st_mode) &&
            [[NSFileManager defaultManager] isReadableFileAtPath:path]) {
            [manager addStoreNamed:storeName];
            store=[manager storeForName:storeName];
        }
    }
    NSData *expected=[change objectForKey:reverse?@"after":@"before"];
    NSData *replacement=[change objectForKey:reverse?@"before":@"after"];
    id live=[store elementWithUID:uid];
    if (![store isKindOfClass:[LMLocalStore class]] || ![store writable] ||
        ([expected length]?![eventArchive(live) isEqual:expected]:live!=nil)) {
        [self showToast:@"The calendar or event changed. The current version was kept." error:YES]; return NO;
    }
    id restored=[replacement length]?unarchiveEvent(replacement):nil;
    if ([replacement length] && ![[restored UID] isEqual:uid]) {
        [self showToast:@"Couldn’t read the saved event. The original copy was kept." error:YES]; return NO;
    }
    NSString *token=[change objectForKey:@"token"];
    NSArray *entries=token?[self trashEntries]:nil;
    if (token && (expiredEntry(change) || (reverse && entries && ![entries containsObject:change]))) {
        [self showToast:@"This Trash copy expired or was removed." error:YES]; return NO;
    }
    if (token && (!entries || (!reverse && ![entries containsObject:change] && ![self saveTrash:[entries arrayByAddingObject:change]]))) {
        [self showToast:@"Trash is unavailable. Check storage and try again." error:YES]; return NO;
    }
    if (![self replaceLocal:live with:restored inStore:store]) {
        [self showToast:@"Couldn’t save the change. Check storage before retrying." error:YES]; return NO;
    }
    [self clearToast];
    if (token && reverse) {
        NSMutableArray *keep=[NSMutableArray array];
        for (NSDictionary *row in entries) if (![[row objectForKey:@"token"] isEqual:token]) [keep addObject:row];
        if (![self saveTrash:keep]) [self showToast:@"Event restored. Couldn’t remove its Trash copy." error:YES];
    }
    if (restored) {
        [store setDisplayed:YES];
        AgendaItem *item=[AgendaItem localEvent:restored];
        [self selectDay:midnight([item start]) event:item];
        [self scrollTimelineToSensibleHour];
    } else [self selectDay:selectedDay event:nil];
    CalendarLog(@"Calendar history %@ %@",reverse?@"undo":@"redo",[change objectForKey:@"name"]);
    return YES;
}

- (void)historyBack:(BOOL)reverse {
    NSMutableArray *from=reverse?undoHistory:redoHistory, *to=reverse?redoHistory:undoHistory;
    NSDictionary *change=[from lastObject];
    if (!change) return;
    if ([self applyHistory:change reverse:reverse]) {
        [self updateTrash];
        [to addObject:change]; [from removeLastObject];
    }
}
- (void)undoEvent:(id)sender {
    id fr=[[NSApp keyWindow] firstResponder];
    if ([fr isKindOfClass:[NSTextView class]]) {
        if ([fr respondsToSelector:@selector(undo:)]) [fr performSelector:@selector(undo:) withObject:sender];
        return;
    }
    [self historyBack:YES];
}
- (void)redoEvent:(id)sender {
    id fr=[[NSApp keyWindow] firstResponder];
    if ([fr isKindOfClass:[NSTextView class]]) {
        if ([fr respondsToSelector:@selector(redo:)]) [fr performSelector:@selector(redo:) withObject:sender];
        return;
    }
    [self historyBack:NO];
}
- (void)restoreEvent:(NSMenuItem *)sender {
    NSString *token=[sender representedObject];
    for (NSDictionary *entry in [self trashEntries]) if ([[entry objectForKey:@"token"] isEqual:token]) {
        if ([self applyHistory:entry reverse:YES]) {
            [undoHistory removeObject:entry];
            [self updateTrash];
            [redoHistory removeAllObjects];
            if (!toastFailed) [self showToast:@"Event restored on this device." error:NO];
        }
        return;
    }
    [self showToast:@"Trash copy unavailable. Check storage and reopen Trash." error:YES];
    [self updateTrash];
}

- (void)updateTrash {
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Trash"] autorelease];
    NSArray *entries=[self trashEntries];
    for (NSDictionary *entry in [entries reverseObjectEnumerator]) {
        NSString *title=[NSString stringWithFormat:@"Restore %@ — %@ · %@",[entry objectForKey:@"title"],
            [entry objectForKey:@"store"],LMFormatDateTime([entry objectForKey:@"deleted"],nil,LMDateFigures)];
        NSMenuItem *action=(id)[menu addItemWithTitle:title action:@selector(restoreEvent:) keyEquivalent:@""];
        [action setTarget:self]; [action setRepresentedObject:[entry objectForKey:@"token"]];
    }
    if ([entries count]) {
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *empty=(id)[menu addItemWithTitle:@"Empty Trash…" action:@selector(requestEmptyTrash:) keyEquivalent:@""];
        [empty setTarget:self];
    }
    if (![menu numberOfItems]) [menu addItemWithTitle:entries?@"Trash is empty":@"Trash unavailable — check storage" action:NULL keyEquivalent:@""];
    [trashMenu setSubmenu:menu];
}

- (void)requestEmptyTrash:(id)sender {
    if (![self window] || LMWindowHasActiveSheet([self window])) return;
    NSArray *entries=[self trashEntries];
    if (![entries count]) {
        [self showToast:entries?@"Trash is already empty.":@"Trash unavailable — check storage." error:!entries];
        return;
    }
    NSMutableSet *tokens=[NSMutableSet set];
    for (NSDictionary *entry in entries) {
        NSString *tok=[entry objectForKey:@"token"];
        if ([tok length]) [tokens addObject:tok];
    }
    [reviewedTrashTokens release];
    reviewedTrashTokens=[tokens copy];
    NSString *title=[entries count]==1
        ? [NSString stringWithFormat:@"Permanently delete “%@” from Trash?",[[entries lastObject] objectForKey:@"title"]]
        : [NSString stringWithFormat:@"Permanently delete %lu events from Trash?",(unsigned long)[entries count]];
    LMReview *sheet=[LMReview presentIn:[self window] header:LMSizeHeader title:title
        explanation:@"Events removed from Trash cannot be restored with Undo."
        confirm:@"Empty Trash" target:self action:@selector(confirmEmptyTrash:)];
    [sheet setTextScale:1 touch:NO rightToLeft:LMViewIsRTL(self)];
}

- (void)confirmEmptyTrash:(LMReview *)sheet {
    NSSet *tokens=[[reviewedTrashTokens retain] autorelease];
    [reviewedTrashTokens release]; reviewedTrashTokens=nil;
    if (![sheet confirmed] || ![tokens count]) return;
    NSArray *current=[self trashEntries];
    if (!current) {
        [self showToast:@"Trash unavailable — check storage and try again." error:YES];
        return;
    }
    NSMutableArray *remaining=[NSMutableArray array];
    NSUInteger removed=0;
    for (NSDictionary *entry in current) {
        if ([tokens containsObject:[entry objectForKey:@"token"]]) removed++;
        else [remaining addObject:entry];
    }
    if (!removed) return;
    if (![self saveTrash:remaining]) {
        [self showToast:@"Couldn’t empty Trash. Check storage and try again." error:YES];
        return;
    }
    for (NSUInteger i=[undoHistory count];i>0;i--) {
        NSString *tok=[[undoHistory objectAtIndex:i-1] objectForKey:@"token"];
        if (tok && [tokens containsObject:tok]) [undoHistory removeObjectAtIndex:i-1];
    }
    for (NSUInteger i=[redoHistory count];i>0;i--) {
        NSString *tok=[[redoHistory objectAtIndex:i-1] objectForKey:@"token"];
        if (tok && [tokens containsObject:tok]) [redoHistory removeObjectAtIndex:i-1];
    }
    [self updateTrash];
    [self showToast:removed==1?@"Deleted 1 event from Trash.":
        [NSString stringWithFormat:@"Deleted %lu events from Trash.",(unsigned long)removed] error:NO];
}

- (void)requestPermanentDeleteSelected:(id)sender {
    if (!selectedEvent || [selectedEvent isOnline] || ![self window] || LMWindowHasActiveSheet([self window])) return;
    id ev=[selectedEvent event];
    if ([ev rrule]) {
        [self showToast:@"This appointment repeats. Open the occurrence to change it." error:YES];
        return;
    }
    id store=[ev store];
    NSData *snapshot=eventArchive(ev);
    if (![store isKindOfClass:[LMLocalStore class]] || ![store writable] ||
        [store elementWithUID:[ev UID]]!=ev || !snapshot) {
        [self showToast:@"This event changed or is read only. Reopen it to check." error:YES];
        return;
    }
    [reviewedDeleteRecord release];
    reviewedDeleteRecord=[[NSDictionary alloc] initWithObjectsAndKeys:
        [ev UID],@"uid",[store description],@"store",snapshot,@"snapshot",
        [selectedEvent summary]?:@"Event",@"title",nil];
    NSString *heading=[NSString stringWithFormat:@"Permanently delete “%@”?",[selectedEvent summary]?:@"Event"];
    LMReview *sheet=[LMReview presentIn:[self window] header:LMSizeHeader title:heading
        explanation:@"This bypasses Trash and cannot be undone."
        confirm:@"Delete Permanently" target:self action:@selector(confirmPermanentDelete:)];
    [sheet setTextScale:1 touch:NO rightToLeft:LMViewIsRTL(self)];
}

- (void)confirmPermanentDelete:(LMReview *)sheet {
    NSDictionary *record=[[reviewedDeleteRecord retain] autorelease];
    [reviewedDeleteRecord release]; reviewedDeleteRecord=nil;
    if (![sheet confirmed] || !record) return;
    id store=[manager storeForName:[record objectForKey:@"store"]];
    id live=[store elementWithUID:[record objectForKey:@"uid"]];
    if (!live || ![eventArchive(live) isEqual:[record objectForKey:@"snapshot"]]) {
        [self showToast:@"The event changed before confirmation. Nothing was deleted." error:YES];
        return;
    }
    NSArray *siblings=[self eventsOn:selectedDay];
    NSUInteger index=[siblings indexOfObject:[AgendaItem localEvent:live]];
    if (![self replaceLocal:live with:nil inStore:store]) {
        [self showToast:@"Calendar could not delete the event. Check storage and try again." error:YES];
        return;
    }
    [self clearDraftForKey:[[AgendaItem localEvent:live] itemKey]];
    siblings=[self eventsOn:selectedDay];
    [self selectDay:selectedDay event:[siblings count]
        ?[siblings objectAtIndex:MIN(index==NSNotFound?0:index,[siblings count]-1)]:nil];
    NSString *title=[record objectForKey:@"title"];
    [self showToast:@"Event permanently deleted." error:NO];
    CalendarLog(@"Calendar event deleted: %@",title);
}

// ---- Private appointment draft recovery (Drafts.plist via LMCheckpoint) ----

static const NSUInteger draftsLimit=4*1024*1024;
static const NSUInteger maxDraftCount=32;

static BOOL validDraftString(NSDictionary *row, NSString *key, NSUInteger maxLen, BOOL required) {
    id val=[row objectForKey:key];
    if (!val) return !required;
    if (![val isKindOfClass:[NSString class]]) return NO;
    NSUInteger len=[(NSString *)val length];
    if (required && !len) return NO;
    return len<=maxLen;
}

static BOOL validDraftInt(NSDictionary *row, NSString *key, NSInteger low, NSInteger high) {
    id val=[row objectForKey:key];
    if (![val isKindOfClass:[NSNumber class]]) return NO;
    NSInteger v=[(NSNumber *)val integerValue];
    return v>=low && v<=high;
}

static BOOL validDraftEntry(NSDictionary *row) {
    if (![row isKindOfClass:[NSDictionary class]]) return NO;
    if (!validDraftString(row,@"draftKey",512,YES)) return NO;
    if (![[row objectForKey:@"updated"] isKindOfClass:[NSDate class]]) return NO;
    NSString *kind=[row objectForKey:@"kind"];
    if (![kind isKindOfClass:[NSString class]]) return NO;
    BOOL isNew=[kind isEqual:@"new"];
    BOOL isLocal=[kind isEqual:@"local"];
    BOOL isOccurrence=[kind isEqual:@"occurrence"];
    BOOL isOnline=[kind isEqual:@"online"];
    if (!isNew && !isLocal && !isOccurrence && !isOnline) return NO;
    if (!validDraftString(row,@"title",4096,NO) || !validDraftString(row,@"location",4096,NO) ||
        !validDraftString(row,@"notes",65536,NO) || !validDraftString(row,@"zone",256,NO) ||
        !validDraftString(row,@"startDay",64,NO) || !validDraftString(row,@"endDay",64,NO) ||
        !validDraftString(row,@"startFold",64,NO) || !validDraftString(row,@"endFold",64,NO) ||
        !validDraftString(row,@"recurrence",64,NO) || !validDraftString(row,@"focusedField",64,NO)) return NO;
    if (![[row objectForKey:@"allDay"] isKindOfClass:[NSNumber class]]) return NO;
    if (!validDraftInt(row,@"startHour",1,12) || !validDraftInt(row,@"startMinute",0,59) ||
        !validDraftInt(row,@"startPeriod",0,1) || !validDraftInt(row,@"endHour",1,12) ||
        !validDraftInt(row,@"endMinute",0,59) || !validDraftInt(row,@"endPeriod",0,1) ||
        !validDraftInt(row,@"alarmMinutes",-2,3660*1440) ||
        !validDraftInt(row,@"selectionLocation",0,65536) || !validDraftInt(row,@"selectionLength",0,65536)) return NO;
    if (isLocal || isOccurrence) {
        if (!validDraftString(row,@"store",256,YES) || !validDraftString(row,@"uid",512,YES)) return NO;
        NSString *storeName=[row objectForKey:@"store"];
        if (![storeName isEqual:[storeName lastPathComponent]] || [storeName isEqual:@".."] || [storeName isEqual:@"."]) return NO;
        if (isOccurrence) {
            if (!validDraftString(row,@"occurrenceDay",64,YES) || !parseDay([row objectForKey:@"occurrenceDay"])) return NO;
        }
    } else if (isOnline) {
        if (!validDraftString(row,@"calendarKey",512,YES) || !validDraftString(row,@"account",512,NO) ||
            !validDraftString(row,@"eventId",512,YES) || !validDraftString(row,@"eventVersion",512,NO) ||
            !validDraftString(row,@"eventDay",64,NO)) return NO;
    } else if (isNew) {
        if (!validDraftString(row,@"calendarKey",512,NO) || !validDraftString(row,@"seedDay",64,NO)) return NO;
        if (!validDraftInt(row,@"seedMinute",-1,1439)) return NO;
    }
    return YES;
}

static NSComparisonResult compareDraftRecords(NSDictionary *a, NSDictionary *b, void *context) {
    NSDate *da=[a objectForKey:@"updated"], *db=[b objectForKey:@"updated"];
    NSComparisonResult order=[da compare:db];
    if (order!=NSOrderedSame) return order;
    return [[a objectForKey:@"draftKey"] compare:[b objectForKey:@"draftKey"]];
}

- (NSDictionary *)loadDraftMap {
    NSString *path=calendarStatePath(@"Drafts.plist");
    struct stat info;
    if (lstat([path fileSystemRepresentation],&info)!=0)
        return errno==ENOENT?[NSDictionary dictionary]:nil;
    if (!S_ISREG(info.st_mode) || info.st_size<=0 || (NSUInteger)info.st_size>draftsLimit) return nil;
    NSData *data=[NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    id raw=[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL];
    if (![raw isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *saved=(NSDictionary *)raw;
    if (![saved count]) return [NSDictionary dictionary];
    id version=[saved objectForKey:@"version"];
    NSArray *rows=[saved objectForKey:@"drafts"];
    if (![version isKindOfClass:[NSNumber class]] || [version integerValue]!=1 ||
        ![rows isKindOfClass:[NSArray class]] || [rows count]>maxDraftCount) return nil;
    NSMutableDictionary *map=[NSMutableDictionary dictionary];
    for (id row in rows) {
        if (!validDraftEntry(row)) return nil;
        [map setObject:row forKey:[row objectForKey:@"draftKey"]];
    }
    return map;
}

- (NSDictionary *)draftPayloadForMap:(NSDictionary *)map {
    NSMutableArray *ordered=[NSMutableArray arrayWithArray:[map allValues]];
    [ordered sortUsingFunction:compareDraftRecords context:NULL];
    while ([ordered count]>maxDraftCount) [ordered removeObjectAtIndex:0];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInteger:1],@"version",ordered,@"drafts",nil];
}

- (BOOL)writeDraftMap:(NSDictionary *)next synchronous:(BOOL)sync {
#ifdef CALENDAR_TEST_FIXTURES
    if (failDraftSave) { failDraftSave=NO; return NO; }
#endif
    NSString *path=calendarStatePath(@"Drafts.plist");
    if (!draftCheckpoint) {
        draftCheckpoint=[[LMCheckpoint alloc] initWithPath:path byteLimit:draftsLimit];
    }
    if (![next count]) {
        if (sync) {
            if (![draftCheckpoint clear]) return NO;
            chmod([[path stringByDeletingLastPathComponent] fileSystemRepresentation],0700);
            [savedDrafts removeAllObjects];
            return YES;
        }
        [draftCheckpoint enqueue:[NSDictionary dictionary]];
        [savedDrafts removeAllObjects];
        return YES;
    }
    NSDictionary *payload=[self draftPayloadForMap:next];
    if (sync) {
        if (![draftCheckpoint flush:payload]) return NO;
        chmod([[path stringByDeletingLastPathComponent] fileSystemRepresentation],0700);
        [savedDrafts setDictionary:next];
        return YES;
    }
    [draftCheckpoint enqueue:payload];
    [savedDrafts setDictionary:next];
    return YES;
}

- (BOOL)hasSavedDraftForKey:(NSString *)key {
    return [key length] && [savedDrafts objectForKey:key]!=nil;
}

- (BOOL)saveDraftFromEditor:(AgendaEventEditor *)editor synchronous:(BOOL)sync {
    if (!editor || [editor isReadOnly]) return YES;
    NSString *key=[editor draftKey];
    NSDictionary *record=[editor draftRecord];
    if (![key length] || !record) return YES;
    NSMutableDictionary *next=[[savedDrafts mutableCopy] autorelease];
    [next setObject:record forKey:key];
    BOOL ok=[self writeDraftMap:next synchronous:sync];
    if (ok && sync) CalendarLog(@"Calendar draft saved: %@",key);
    return ok;
}

- (BOOL)clearDraftForKey:(NSString *)key {
    if (![key length]) return YES;
    for (NSUInteger i=[pendingOnlineDrafts count];i>0;i--) {
        if ([[[pendingOnlineDrafts objectAtIndex:i-1] objectForKey:@"draftKey"] isEqual:key])
            [pendingOnlineDrafts removeObjectAtIndex:i-1];
    }
    if (![savedDrafts objectForKey:key]) return YES;
    NSMutableDictionary *next=[[savedDrafts mutableCopy] autorelease];
    [next removeObjectForKey:key];
    BOOL ok=[self writeDraftMap:next synchronous:YES];
    if (ok) CalendarLog(@"Calendar draft cleared: %@",key);
    return ok;
}

- (BOOL)flushAllEditorDrafts {
    NSMutableDictionary *next=[[savedDrafts mutableCopy] autorelease];
    BOOL anyDirty=NO, changed=NO;
    for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) {
        if ([ed isReadOnly]) continue;
        NSString *key=[ed draftKey];
        if ([ed isDirty]) {
            NSDictionary *rec=[ed draftRecord];
            if (rec && [key length]) {
                [next setObject:rec forKey:key];
                anyDirty=YES;
                changed=YES;
            }
        } else if ([key length] && [next objectForKey:key]) {
            [next removeObjectForKey:key];
            changed=YES;
        }
    }
    if (!anyDirty && !changed) return YES;
    BOOL ok=[self writeDraftMap:next synchronous:YES];
    if (ok && anyDirty) CalendarLog(@"Calendar draft flush: %lu active",(unsigned long)[next count]);
    return ok;
}

- (BOOL)prepareSessionExit {
    if ([self window] && ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]])) return NO;
    for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) {
        if ([ed isSaving] || ([ed window] && [LMReview activeIn:[ed window]])) return NO;
    }
    return [self flushAllEditorDrafts];
}

- (BOOL)validateSessionExit {
    if ([self window] && ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]])) return NO;
    for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) {
        if ([ed isSaving] || ([ed window] && [LMReview activeIn:[ed window]])) return NO;
    }
    return YES;
}

- (void)forceDiscardRecoveryAndTerminate {
    discardRecoveryOnQuit=YES;
    [NSApp terminate:self];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (discardRecoveryOnQuit) return NSTerminateNow;
    if ([self window] && ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]])) return NSTerminateCancel;
    for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) {
        if ([ed isSaving] || ([ed window] && [LMReview activeIn:[ed window]])) return NSTerminateCancel;
    }
    if (![self flushAllEditorDrafts]) {
        for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) {
            if ([ed isDirty]) {
                [ed bringToFront];
                [ed presentCheckpointFailureTerminating:YES];
                return NSTerminateCancel;
            }
        }
    }
    return NSTerminateNow;
}

- (void)applicationWillTerminate {
    if (discardRecoveryOnQuit) return;
    [self flushAllEditorDrafts];
}

- (BOOL)prepareMainWindowClose {
    if (![eventEditors count]) return YES;
    for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) {
        if ([ed isSaving] || ([ed window] && [LMReview activeIn:[ed window]])) {
            [ed bringToFront];
            return NO;
        }
    }
    if (![self flushAllEditorDrafts]) {
        for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) {
            if ([ed isDirty]) {
                [ed bringToFront];
                [ed presentCheckpointFailureTerminating:YES];
                return NO;
            }
        }
    }
    closingMainWindow=YES;
    for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) {
        [ed closePreservingDraft];
    }
    for (id ed in [NSArray arrayWithArray:appointmentEditors]) {
        [ed close];
    }
    return YES;
}

- (AgendaEventEditor *)openEditorForDraft:(NSDictionary *)entry item:(AgendaItem *)item day:(NSCalendarDate *)day minute:(NSInteger)minute {
    NSString *key=[entry objectForKey:@"draftKey"];
    for (AgendaEventEditor *existing in eventEditors) {
        if ([[existing draftKey] isEqual:key]) {
            [existing bringToFront];
            return existing;
        }
    }
    AgendaEventEditor *editor=[[[AgendaEventEditor alloc] initWithSurface:self item:item day:day minute:minute draft:entry] autorelease];
    [eventEditors addObject:editor];
    [editor show];
    return editor;
}

// An edit whose event cannot take it any more is shown as a new event, never kept out of sight.
- (BOOL)openLostDraft:(NSDictionary *)entry because:(NSString *)reason {
    NSMutableDictionary *draft=[NSMutableDictionary dictionaryWithDictionary:entry];
    [draft setObject:reason forKey:@"notice"];
    [self openEditorForDraft:draft item:nil day:parseDay([entry objectForKey:@"startDay"])?:today minute:-1];
    CalendarLog(@"Calendar draft has lost its event: %@",reason);
    return YES;
}

- (BOOL)restoreDraftEntry:(NSDictionary *)entry allowOnlineDefer:(BOOL)deferOnline {
    NSString *kind=[entry objectForKey:@"kind"];
    NSString *key=[entry objectForKey:@"draftKey"];
    for (AgendaEventEditor *existing in eventEditors)
        if ([[existing draftKey] isEqual:key]) return YES;
    if ([kind isEqual:@"local"]) {
        id store=[manager storeForName:[entry objectForKey:@"store"]];
        id ev=[store elementWithUID:[entry objectForKey:@"uid"]];
        if (ev && [store writable] && ![ev rrule]) {
            AgendaItem *item=[AgendaItem localEvent:ev];
            [self openEditorForDraft:entry item:item day:midnight([item start]) minute:-1];
            return YES;
        }
        NSCalendarDate *fallbackDay=parseDay([entry objectForKey:@"startDay"])?:today;
        [self openEditorForDraft:entry item:nil day:fallbackDay minute:-1];
        return YES;
    }
    if ([kind isEqual:@"occurrence"]) {
        id store=[manager storeForName:[entry objectForKey:@"store"]];
        id ev=[store elementWithUID:[entry objectForKey:@"uid"]];
        NSCalendarDate *occDay=parseDay([entry objectForKey:@"occurrenceDay"]);
        if (ev && [store writable] && [ev rrule] && occDay) {
            for (AgendaItem *candidate in [self eventsOn:occDay]) {
                if ([candidate event]==ev && [[candidate itemKey] isEqual:key]) {
                    [self openEditorForDraft:entry item:candidate day:occDay minute:-1];
                    return YES;
                }
            }
        }
        NSCalendarDate *fallbackDay=occDay?:(parseDay([entry objectForKey:@"startDay"])?:today);
        [self openEditorForDraft:entry item:nil day:fallbackDay minute:-1];
        return YES;
    }
    if ([kind isEqual:@"new"]) {
        NSString *calKey=[entry objectForKey:@"calendarKey"];
        if (deferOnline && accounts && ![accounts loadedSources] && [calKey length] && ![calKey hasPrefix:@"local:"]) {
            [pendingOnlineDrafts addObject:entry];
            return NO;
        }
        NSCalendarDate *seed=parseDay([entry objectForKey:@"seedDay"])?:today;
        NSInteger minute=[[entry objectForKey:@"seedMinute"] integerValue];
        [self openEditorForDraft:entry item:nil day:seed minute:minute];
        return YES;
    }
    if ([kind isEqual:@"online"]) {
        if (!accounts) return NO;
        if (deferOnline) {
            [pendingOnlineDrafts addObject:entry];
            return [self restorePendingOnlineDrafts];
        }
        NSString *calKey=[entry objectForKey:@"calendarKey"];
        NSString *eventId=[entry objectForKey:@"eventId"];
        AgendaCalendar *targetCal=nil;
        for (AgendaCalendar *cal in [accounts calendars]) {
            if ([cal->key isEqual:calKey]) { targetCal=cal; break; }
        }
        if (!targetCal && [accounts loadedSources])
            return [self openLostDraft:entry because:@"This event’s calendar was removed. Choose another to save a new event, or Cancel to discard this draft."];
        if (!targetCal || !targetCal->loaded) return NO;
        for (NSArray *dayList in [targetCal->byDay allValues]) {
            for (AgendaItem *candidate in dayList) {
                if ([[candidate itemKey] isEqual:key] ||
                    [[[candidate row] objectForKey:@"id"] isEqual:eventId]) {
                    if ([candidate editable]) {
                        [self openEditorForDraft:entry item:candidate day:midnight([candidate start]) minute:-1];
                        return YES;
                    }
                    return [self openLostDraft:entry because:@"This event can no longer be changed. Choose a calendar to save a new event, or Cancel to discard this draft."];
                }
            }
        }
        NSCalendarDate *eventDay=parseDay([entry objectForKey:@"eventDay"]);
        NSTimeInterval ts=[eventDay timeIntervalSince1970];
        if (eventDay && (ts<targetCal->loadedStart || ts>=targetCal->loadedEnd)) {
            // One month at a time: the next draft asks for its own once this one is shown.
            if (!restoredOnlineRangeFetch) {
                restoredOnlineRangeFetch=YES;
                [self selectDay:eventDay event:nil];
            }
            return NO;
        }
        return [self openLostDraft:entry because:@"This event was deleted or moved elsewhere. Save it as a new event, or Cancel to discard this draft."];
    }
    return NO;
}

- (BOOL)restorePendingOnlineDrafts {
    if (![pendingOnlineDrafts count] || !accounts) return NO;
    BOOL restoredAny=NO;
    for (NSDictionary *entry in [NSArray arrayWithArray:pendingOnlineDrafts]) {
        NSString *kind=[entry objectForKey:@"kind"];
        if ([kind isEqual:@"new"] && ![accounts loadedSources]) continue;
        if ([self restoreDraftEntry:entry allowOnlineDefer:NO]) {
            [pendingOnlineDrafts removeObjectIdenticalTo:entry];
            restoredOnlineRangeFetch=NO;
            restoredAny=YES;
        }
    }
    return restoredAny;
}

- (void)restoreSavedDrafts {
    NSDictionary *loaded=[self loadDraftMap];
    if (!loaded) return;
    [savedDrafts setDictionary:loaded];
    if (![loaded count]) return;
    NSMutableArray *ordered=[NSMutableArray arrayWithArray:[loaded allValues]];
    [ordered sortUsingFunction:compareDraftRecords context:NULL];
    for (NSDictionary *entry in ordered) {
        [self restoreDraftEntry:entry allowOnlineDefer:YES];
    }
}
