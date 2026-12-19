// SPDX-License-Identifier: GPL-2.0-or-later
#include <sys/stat.h>

// LocalStore already archives Event with NSKeyedArchiver. Keep the complete
// model, including recurrence, notes and alarms, outside SimpleAgenda's store
// discovery directory. Never archive service objects or restore through a hub.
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
        if ([event isKindOfClass:NSClassFromString(@"Event")]) return event;
    } @catch (NSException *exception) {}
    return nil;
}

// Both the original and its alarms remain intact until the candidate has
// been written. History, selection and manual alarm scheduling commit last.
- (BOOL)replaceLocal:(id)live with:(id)candidate inStore:(id)store {
    NSString *uid=[live UID]?:[candidate UID];
    if (![store isKindOfClass:NSClassFromString(@"LocalStore")] || ![store writable] || ![uid length] ||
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
            if ([[reminderQueue objectAtIndex:i-1] firstObject]==live) [reminderQueue removeObjectAtIndex:i-1];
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
    id scheduler=[NSClassFromString(@"AlarmManager") globalManager];
    if (scheduler && ![scheduler alarmsEnabled]) {
        [scheduler removeAlarmsforUID:uid];
        if (candidate && [candidate hasAlarms]) [scheduler setAlarmsForElement:candidate];
    }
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
    if (![store isKindOfClass:NSClassFromString(@"LocalStore")] || ![store writable] ||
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
    [self showToast:@"Event moved to Trash. Undo with Ctrl+Z." error:NO];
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
        NSDictionary *config=[[NSUserDefaults standardUserDefaults] dictionaryForKey:storeName];
        NSString *path=[[NSHomeDirectory() stringByAppendingPathComponent:@"GNUstep/Library/SimpleAgenda"]
            stringByAppendingPathComponent:storeName];
        struct stat info;
        if ([[config objectForKey:@"storeClass"] isEqual:@"LocalStore"] &&
            [[config objectForKey:@"storeFilename"] isEqual:storeName] &&
            lstat([path fileSystemRepresentation],&info)==0 && S_ISREG(info.st_mode) &&
            [[NSFileManager defaultManager] isReadableFileAtPath:path]) {
            [manager addStoreNamed:storeName];
            store=[manager storeForName:storeName];
        }
    }
    NSData *expected=[change objectForKey:reverse?@"after":@"before"];
    NSData *replacement=[change objectForKey:reverse?@"before":@"after"];
    id live=[store elementWithUID:uid];
    if (![store isKindOfClass:NSClassFromString(@"LocalStore")] || ![store writable] ||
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
    if (![[[NSApp keyWindow] firstResponder] isKindOfClass:[NSTextView class]]) [self historyBack:YES];
}
- (void)redoEvent:(id)sender {
    if (![[[NSApp keyWindow] firstResponder] isKindOfClass:[NSTextView class]]) [self historyBack:NO];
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
            [entry objectForKey:@"store"],[NSDateFormatter localizedStringFromDate:[entry objectForKey:@"deleted"]
                dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle]];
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
    if (![self window] || [LMReview activeIn:[self window]]) return;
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
    if (!selectedEvent || [selectedEvent isOnline] || ![self window] || [LMReview activeIn:[self window]]) return;
    id ev=[selectedEvent event];
    if ([ev rrule]) {
        [self showToast:@"This appointment repeats. Open the occurrence to change it." error:YES];
        return;
    }
    id store=[ev store];
    NSData *snapshot=eventArchive(ev);
    if (![store isKindOfClass:NSClassFromString(@"LocalStore")] || ![store writable] ||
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
    siblings=[self eventsOn:selectedDay];
    [self selectDay:selectedDay event:[siblings count]
        ?[siblings objectAtIndex:MIN(index==NSNotFound?0:index,[siblings count]-1)]:nil];
    NSString *title=[record objectForKey:@"title"];
    [self showToast:@"Event permanently deleted." error:NO];
    CalendarLog(@"Calendar event deleted: %@",title);
}
