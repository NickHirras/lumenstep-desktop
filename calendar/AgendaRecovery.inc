// SPDX-License-Identifier: GPL-2.0-or-later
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

- (NSArray *)trashEntries {
    NSData *data=[NSData dataWithContentsOfFile:calendarStatePath(@"Trash.plist")];
    if (!data) return [NSArray array];
    NSDictionary *saved=[NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    NSArray *rows=[saved isKindOfClass:[NSDictionary class]]?[saved objectForKey:@"items"]:nil;
    return [rows isKindOfClass:[NSArray class]]?rows:nil;
}

- (BOOL)saveTrash:(NSArray *)entries {
    LMCheckpoint *file=[[[LMCheckpoint alloc] initWithPath:calendarStatePath(@"Trash.plist") byteLimit:16*1024*1024] autorelease];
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
    [event retain];
    [store remove:event];
    [manager synchronise];
    if ([store modified]) {
        [store add:event];
        [event release];
        [self showToast:@"Calendar could not save the deletion. A copy remains in Trash." error:YES]; return NO;
    }
    [event release];
    [undoHistory addObject:entry]; [redoHistory removeAllObjects];
    [self showToast:@"Event moved to Trash. Undo with Ctrl+Z." error:NO];
    return YES;
}

- (BOOL)applyHistory:(NSDictionary *)change reverse:(BOOL)reverse {
    NSString *uid=[change objectForKey:@"uid"];
    id store=[manager storeForName:[change objectForKey:@"store"]];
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
    NSArray *entries=[self trashEntries];
    if (token && (!entries || (!reverse && ![self saveTrash:[entries arrayByAddingObject:change]]))) {
        [self showToast:@"Trash is unavailable. Check storage and try again." error:YES]; return NO;
    }
    [live retain];
    if (live) [store remove:live];
    if (restored) [store add:restored];
    [manager synchronise];
    if ([store modified]) {
        if (restored) [store remove:restored];
        if (live) [store add:live];
        [live release];
        [self showToast:@"Couldn’t save the change. Check storage before retrying." error:YES]; return NO;
    }
    [live release];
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
        if (!toastFailed) [self clearToast];
    }
}
- (void)undoEvent:(id)sender { [self historyBack:YES]; }
- (void)redoEvent:(id)sender { [self historyBack:NO]; }
- (void)restoreEvent:(NSMenuItem *)sender {
    NSString *token=[sender representedObject];
    for (NSDictionary *entry in [self trashEntries]) if ([[entry objectForKey:@"token"] isEqual:token]) {
        if ([self applyHistory:entry reverse:YES]) {
            [undoHistory removeObject:entry];
            [self updateTrash];
            [redoHistory removeAllObjects];
            [self showToast:@"Event restored on this device." error:NO];
        }
        return;
    }
}

- (void)updateTrash {
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Trash"] autorelease];
    for (NSDictionary *entry in [[self trashEntries] reverseObjectEnumerator]) {
        NSString *title=[NSString stringWithFormat:@"Restore %@ — %@ · %@",[entry objectForKey:@"title"],
            [entry objectForKey:@"store"],[NSDateFormatter localizedStringFromDate:[entry objectForKey:@"deleted"]
                dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle]];
        NSMenuItem *action=(id)[menu addItemWithTitle:title action:@selector(restoreEvent:) keyEquivalent:@""];
        [action setTarget:self]; [action setRepresentedObject:[entry objectForKey:@"token"]];
    }
    if (![menu numberOfItems]) [menu addItemWithTitle:@"Trash is empty" action:NULL keyEquivalent:@""];
    [trashMenu setSubmenu:menu];
}
