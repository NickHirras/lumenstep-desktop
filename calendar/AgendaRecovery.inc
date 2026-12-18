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
    if (![menu numberOfItems]) [menu addItemWithTitle:entries?@"Trash is empty":@"Trash unavailable — check storage" action:NULL keyEquivalent:@""];
    [trashMenu setSubmenu:menu];
}
