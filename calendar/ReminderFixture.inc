// SPDX-License-Identifier: GPL-2.0-or-later
// Runs inside the LumenCalendar process, before external input.
- (void)testDraftRecovery {
    AgendaItem *item=[[self eventsOn:today] firstObject];
    id ev=[item event];
    id store=[ev store];
    NSString *origTitle=[[[ev summary] copy] autorelease];
    NSData *origArchive=eventArchive(ev);
    NSFileManager *files=[NSFileManager defaultManager];
    NSString *draftPath=calendarStatePath(@"Drafts.plist");
    [files removeItemAtPath:draftPath error:NULL];
    [savedDrafts removeAllObjects];

    // Open editor, mutate fields without saving, verify no store mutation & non-blocking session exit.
    [self presentEditorFor:item day:today minute:-1];
    NSAssert([eventEditors count]==1,@"draft test editor opened");
    AgendaEventEditor *ed=[eventEditors lastObject];
    NSTextField *title=[ed valueForKey:@"titleField"];
    NSTextField *loc=[ed valueForKey:@"locationField"];
    NSButton *allDay=[ed valueForKey:@"allDayButton"];
    [title setStringValue:@"Draft title unsaved"];
    [loc setStringValue:@"Draft room 9"];
    [allDay setState:NSOnState];
    [ed allDayChanged:allDay];
    [[ed window] makeFirstResponder:loc];
    NSAssert([ed isDirty],@"edited form must be dirty");
    NSAssert(![store modified] && [origArchive isEqual:eventArchive(ev)] && [[ev summary] isEqual:origTitle],
        @"editing draft must not mutate store");
    NSAssert([ed lumenPrepareSessionExit] && [self prepareSessionExit],
        @"open dirty event editor must not block session exit");
    struct stat st, dirSt;
    NSAssert(lstat([draftPath fileSystemRepresentation],&st)==0 && S_ISREG(st.st_mode) && (st.st_mode & 0777)==0600,
        @"Drafts.plist must be private 0600 regular file");
    NSAssert(lstat([[draftPath stringByDeletingLastPathComponent] fileSystemRepresentation],&dirSt)==0 &&
        (dirSt.st_mode & 0777)==0700,@"LumenCalendar dir must be 0700");
    NSDictionary *loaded=[self loadDraftMap];
    NSDictionary *entry=[loaded objectForKey:[item itemKey]];
    NSAssert(entry && [[entry objectForKey:@"title"] isEqual:@"Draft title unsaved"] &&
        [[entry objectForKey:@"location"] isEqual:@"Draft room 9"] &&
        [[entry objectForKey:@"allDay"] boolValue] &&
        [[entry objectForKey:@"focusedField"] isEqual:@"location"],@"serialized draft fields");

    // Simulate checkpoint failure: session exit returns NO, windowShouldClose presents LMReview.
    NSAssert([files removeItemAtPath:draftPath error:NULL] &&
        [files createDirectoryAtPath:draftPath withIntermediateDirectories:YES attributes:nil error:NULL],
        @"blocking Drafts.plist dir");
    NSAssert(![ed lumenPrepareSessionExit],@"checkpoint failure must hold session exit");
    NSAssert(![(id)ed windowShouldClose:[ed window]],@"checkpoint failure must hold close");
    NSAssert([LMReview activeIn:[ed window]]!=nil,@"checkpoint failure must present LMReview");
    NSAssert([LMReview cancelActiveIn:[ed window]],@"cancel checkpoint failure review");
    NSAssert([files removeItemAtPath:draftPath error:NULL],@"clear blocking dir");

    // Silent close-parks-draft: windowShouldClose returns YES with zero modal, store still untouched.
    NSAssert([(id)ed windowShouldClose:[ed window]] && ![LMReview activeIn:[ed window]],
        @"close must silently park draft with zero modal");
    [ed close];
    NSAssert([eventEditors count]==0,@"editor closed");
    NSAssert([origArchive isEqual:eventArchive(ev)] && [[ev summary] isEqual:origTitle],
        @"closing draft must not mutate store");
    NSAssert([[self loadDraftMap] count]==1,@"draft persisted on disk");

    // Restore on launch brings draft back with dirty baseline preserved across a second close.
    [savedDrafts removeAllObjects];
    [self restoreSavedDrafts];
    NSAssert([eventEditors count]==1,@"launch restore opened draft editor");
    AgendaEventEditor *restored=[eventEditors lastObject];
    NSDictionary *restoredRec=[restored draftRecord];
    NSAssert([restored isDirty] && [[restoredRec objectForKey:@"title"] isEqual:@"Draft title unsaved"] &&
        [[restoredRec objectForKey:@"location"] isEqual:@"Draft room 9"] &&
        [[restoredRec objectForKey:@"allDay"] boolValue] &&
        [[restoredRec objectForKey:@"focusedField"] isEqual:@"location"],@"restored draft state");
    NSAssert([(id)restored windowShouldClose:[restored window]],@"second close keeps draft parked");
    [restored close];
    NSAssert([[self loadDraftMap] count]==1,@"second close preserved draft");

    // Re-editing the same event resumes its parked draft; explicit Cancel discards it.
    [self presentEditorFor:item day:today minute:-1];
    NSAssert([eventEditors count]==1,@"re-edit opened editor");
    AgendaEventEditor *reopened=[eventEditors lastObject];
    NSAssert([reopened isDirty] && [[[reopened draftRecord] objectForKey:@"title"] isEqual:@"Draft title unsaved"],
        @"re-edit resumed parked draft");
    [(id)reopened cancel:nil];
    NSAssert([eventEditors count]==0 && [[self loadDraftMap] count]==0,@"explicit cancel cleared draft");
    NSAssert([origArchive isEqual:eventArchive(ev)],@"cancel left store untouched");

    // Clean untouched new-event close writes no draft.
    [self presentEditorFor:nil day:today minute:-1];
    AgendaEventEditor *cleanEd=[eventEditors lastObject];
    NSAssert(![cleanEd isDirty] && [(id)cleanEd windowShouldClose:[cleanEd window]],@"clean close");
    [cleanEd close];
    NSAssert([[self loadDraftMap] count]==0,@"clean editor leaves no draft");

    // Corrupt and symlink Drafts.plist must be rejected strictly on read.
    NSAssert([[@"not a plist" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:draftPath atomically:YES],@"corrupt write");
    NSAssert([self loadDraftMap]==nil,@"corrupt Drafts.plist rejected");
    NSAssert([files removeItemAtPath:draftPath error:NULL],@"remove corrupt");
    NSAssert(symlink("/etc/hosts",[draftPath fileSystemRepresentation])==0,@"symlink setup");
    NSAssert([self loadDraftMap]==nil,@"symlink Drafts.plist rejected");
    NSAssert([files removeItemAtPath:draftPath error:NULL],@"cleanup symlink");
    [savedDrafts removeAllObjects];
    CalendarLog(@"Verified draft persistence, non-blocking session exit, checkpoint failure review, restore and explicit cancel");
}

- (void)testRecovery {
    AgendaCalendar *target=[[self localCalendars] firstObject];
    id store=target->store;
    NSUInteger count=[[manager allEvents] count];
    NSUInteger history=[undoHistory count];
    failNextSync=YES;
    NSAssert(![self createLocalEventIn:target title:@"Retry" start:today minutes:60 allDay:NO location:@""],@"failed create");
    NSAssert([[manager allEvents] count]==count && [undoHistory count]==history,@"uncommitted create");
    NSAssert([self createLocalEventIn:target title:@"Retry" start:today minutes:60 allDay:NO location:@""],@"retry create");
    NSAssert([[manager allEvents] count]==count+1 && [undoHistory count]==history+1,@"duplicate create");
    id live=[selectedEvent event];
    NSData *base=eventArchive(live);
    id changed=unarchiveEvent(base);
    [changed setSummary:@"Retried"];
    failNextSync=YES;
    NSAssert(![self replaceLocal:live with:changed inStore:store],@"failed edit");
    NSAssert([store elementWithUID:[live UID]]==live && [base isEqual:eventArchive(live)],@"original changed");
    NSAssert([self replaceLocal:live with:changed inStore:store],@"retry edit");
    NSString *path=calendarStatePath(@"Trash.plist");
    NSFileManager *files=[NSFileManager defaultManager];
    NSAssert([files createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL],@"invalid Trash setup");
    NSAssert(![self trashEntries] && ![self trashEvent:changed] && [store elementWithUID:[changed UID]]==changed,@"unreadable Trash");
    NSAssert([files removeItemAtPath:path error:NULL] && [self trashEvent:changed],@"missing Trash");
    NSDictionary *entry=[[self trashEntries] firstObject];
    NSMenuItem *action=[[[NSMenuItem alloc] initWithTitle:@"Restore" action:NULL keyEquivalent:@""] autorelease];
    [action setRepresentedObject:[entry objectForKey:@"token"]];
    failTrashCleanup=YES;
    [self restoreEvent:action];
    id restored=[store elementWithUID:[changed UID]];
    NSAssert(restored && toastFailed && [[self trashEntries] count]==1,@"restore must expose cleanup error");
    NSMutableDictionary *expired=[[entry mutableCopy] autorelease];
    [expired setObject:[NSDate dateWithTimeIntervalSinceNow:-31*86400] forKey:@"deleted"];
    NSAssert([self saveTrash:[NSArray arrayWithObject:expired]] && [[self trashEntries] count]==0,@"30-day expiry");
    NSAssert([self replaceLocal:restored with:nil inStore:store],@"remove test event");
    [self restoreEvent:action];
    NSAssert(![store elementWithUID:[changed UID]],@"stale restore");
    [self clearToast]; [undoHistory removeAllObjects]; [redoHistory removeAllObjects];
    [self selectDay:today event:nil];
    CalendarLog(@"Verified retry after failed create and edit, unreadable Trash, cleanup failure and 30-day expiry");
    [self testDraftRecovery];
}

// Deterministic stand-in for a trusted scheduler. Never exported, and
// never used for notification delivery in a regular build.
static NSArray *fixtureOccurrence(id event) {
    return [NSArray arrayWithObjects:[[event store] description],[event UID],
        isoMoment([[(LMCalEvent *)event startDate] calendarDate]),nil];
}

static NSTimeInterval fixtureDue(id event) {
    return [[[(LMCalEvent *)event startDate] calendarDate] timeIntervalSince1970]+[[[event alarms] firstObject] relativeTrigger];
}

- (void)fixtureReplaceAlarm:(id)original with:(id)replacement {
    if (original) [fixtureSchedule removeObjectForKey:fixtureOccurrence(original)];
    if (replacement && [replacement hasAlarms])
        [fixtureSchedule setObject:[NSNumber numberWithDouble:fixtureDue(replacement)] forKey:fixtureOccurrence(replacement)];
}

- (BOOL)fixtureBypassFor:(NSArray *)occurrence due:(NSTimeInterval)due now:(NSTimeInterval)now {
    NSNumber *scheduled=[fixtureSchedule objectForKey:occurrence];
    if (!scheduled || [scheduled doubleValue]!=due || now<due || now-due>=30) return NO;
    [fixtureSchedule removeObjectForKey:occurrence];
    if (now-fixtureLastPriority<30) return NO;
    fixtureLastPriority=now;
    return YES;
}

- (void)testReminders {
    [self testRecovery];
    AgendaItem *item=[[self eventsOn:today] firstObject];
    id event=[item event], other=[[[self eventsOn:today] lastObject] event];
    id old=[[event alarms] firstObject], second=[[other alarms] firstObject];
    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    NSString *notification=@"SAEventReminderWillRun";
    NSAssert([old isKindOfClass:[LMCalAlarm class]] && second,@"fixture requires LMCalAlarm alarms");
    [center postNotificationName:notification object:old];
    NSAssert([activeReminderEvent event]==event,@"expected linked event");
    [center postNotificationName:notification object:second];
    [center postNotificationName:notification object:second];
    NSAssert([activeReminderEvent event]==event && [reminderQueue count]==1,@"second alert replaced first");
    [self snoozeReminderBanner];
    NSAssert([activeReminderEvent event]==other && [reminderQueue count]==0,@"next alert unavailable");
    NSDictionary *firstRequest=[snoozes objectForKey:[self reminderKey:old event:event]];
    [center postNotificationName:notification object:second];
    [self snoozeReminderBanner];
    NSDictionary *secondRequest=[snoozes objectForKey:[self reminderKey:second event:other]];
    NSAssert([snoozes count]==2,@"independent snoozes");
    [center postNotificationName:notification object:old];
    NSAssert(!activeReminderEvent,@"duplicate interrupted snooze");
    [self retriggerReminder:firstRequest];
    NSAssert([activeReminderEvent event]==event,@"first snooze lost");
    [self snoozeReminderBanner];
    NSDictionary *later=[snoozes objectForKey:[self reminderKey:old event:event]];
    [self retriggerReminder:firstRequest];
    NSAssert(!activeReminderEvent,@"superseded callback");
    [self retriggerReminder:secondRequest];
    NSAssert([activeReminderEvent event]==other,@"second snooze lost");
    [self retriggerReminder:later];
    NSAssert([activeReminderEvent event]==other && [reminderQueue count]==1,@"snoozes collided");
    fixtureSchedule=[NSMutableDictionary dictionary];
    [self fixtureReplaceAlarm:nil with:event];
    NSArray *occurrence=fixtureOccurrence(event);
    NSTimeInterval oldDue=fixtureDue(event);
    [self applyReminderMinutes:30 toEvent:item];
    NSAssert([activeReminderEvent event]==other && [reminderQueue count]==0,@"stale alert survived");
    [self dismissReminderBanner];
    [self retriggerReminder:later];
    [center postNotificationName:notification object:old];
    NSAssert(!activeReminderEvent && ![snoozes count],@"stale snooze or notification");
    id updated=[selectedEvent event];
    id replacement=[[updated alarms] firstObject];
    NSTimeInterval due=fixtureDue(updated), ordinaryCooldownUntil=due+10;
    NSAssert(oldDue!=due && due<ordinaryCooldownUntil,@"reschedule setup");
    NSAssert(![self fixtureBypassFor:occurrence due:oldDue now:oldDue],@"revoked reminder");
    NSAssert(![self fixtureBypassFor:fixtureOccurrence(other) due:due now:due],@"wrong occurrence");
    NSAssert(![self fixtureBypassFor:occurrence due:due now:due-1],@"early alert");
    NSAssert([self fixtureBypassFor:occurrence due:due now:due],@"new verified reminder");
    NSAssert(![self fixtureBypassFor:occurrence due:due now:due],@"duplicate priority");
    fixtureSchedule=nil;
    CalendarLog(@"Fixture-only scheduler verified replacement eligibility once during ordinary cooldown");
    [center postNotificationName:notification object:replacement];
    NSAssert([activeReminderEvent event]==updated && updated!=event,@"replacement missing");
    [self dismissReminderBanner];
    [center postNotificationName:notification object:replacement];
    NSAssert(!activeReminderEvent,@"only one delivery per alarm");
    [self undoEvent:nil];
    NSAssert(eventReminderMinutes([[self eventsOn:today] firstObject])==15,@"alarm undo lost old offset");
    [self selectDay:today event:nil];
    CalendarLog(@"Verified reminder replacement, stale, duplicate, two independent snoozes and undo");
}

// Alerts must come from the clock itself, once for an event and once for each day of a series.
- (void)testClock {
    id store=[manager defaultStore];
    NSDate *begin=[NSDate dateWithTimeIntervalSinceNow:902];
    NSMutableArray *added=[NSMutableArray array];
    for (int i=0;i<2;i++) {
        NSCalendarDate *start=[NSCalendarDate dateWithTimeIntervalSinceReferenceDate:floor([begin timeIntervalSinceReferenceDate])];
        if (i) start=shift(start,0,-9);
        LMCalEvent *ev=[[[LMCalEvent alloc] initWithStartDate:agendaDate(start,YES) duration:30
            title:i?@"Clock series":@"Clock single"] autorelease];
        LMCalAlarm *alarm=[LMCalAlarm alarm];
        [alarm setRelativeTrigger:-900]; [ev addAlarm:alarm];
        if (i) [ev setRRule:[[[LMCalRecurrenceRule alloc] initWithFrequency:3 count:0] autorelease]];
        [store add:ev]; [added addObject:ev];
    }
    NSDate *now=[NSDate date];
    NSAssert([[self remindersAfter:now until:[now dateByAddingTimeInterval:3*86400]] count]>=4,@"a series alerts each day");
    LMCalEvent *series=[added lastObject];
    NSCalendarDate *later=shift([NSCalendarDate calendarDate],0,2);
    NSUInteger before=[[self remindersAfter:now until:[now dateByAddingTimeInterval:4*86400]] count];
    LMCalEvent *changed=[[[LMCalEvent alloc] initWithStartDate:agendaDate(later,YES) duration:30 title:@"Changed"] autorelease];
    [changed setUID:occurrenceUID(series,later)];
    [store add:changed];
    NSAssert([[self remindersAfter:now until:[now dateByAddingTimeInterval:4*86400]] count]==before-1,@"a changed date alerted twice");
    [store remove:changed];
    today=[shift([today autorelease],0,-1) retain];
    [self startClock];
    NSAssert(sameDay(today,[NSCalendarDate calendarDate]),@"Today did not move on");
    NSAssert(!activeReminderEvent,@"alert before its time");
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3.5]];
    NSMutableSet *titles=[NSMutableSet set];
    while (activeReminderEvent) { [titles addObject:[activeReminderEvent summary]]; [self dismissReminderBanner]; }
    NSAssert([titles count]==2,@"alerts missing: %@",titles);
    [self clockReached:nil];
    NSAssert(!activeReminderEvent,@"alerted twice");
    for (id ev in added) [store remove:ev];
    CalendarLog(@"Verified clock, single and repeating alerts and Today");
}

- (void)testSeriesAlarm {
    id parent=[[manager defaultStore] elementWithUID:@"sample-series"];
    NSData *before=eventArchive(parent);
    AgendaItem *third=[[self eventsOn:today] firstObject];
    [self selectDay:today event:third];
    if ([third event]==parent) {
        [self applyReminderMinutes:30 toEvent:third];
        [self openCustomAlarmsForSelected:nil];
        NSAssert(toastFailed && [before isEqual:eventArchive(parent)],@"reminder changed series");
        [self clearToast];
    } else {
        [self applyReminderMinutes:30 toEvent:third];
        NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
        [center postNotificationName:@"SAEventReminderWillRun" object:[[parent alarms] firstObject]];
        NSAssert(!activeReminderEvent && [before isEqual:eventArchive(parent)],@"parent also alerted");
        id detached=[selectedEvent event];
        [center postNotificationName:@"SAEventReminderWillRun" object:[[detached alarms] firstObject]];
        NSAssert([activeReminderEvent event]==detached && eventReminderMinutes(selectedEvent)==30,@"exception missing");
        [self dismissReminderBanner];
        [self undoEvent:nil];
        CalendarLog(@"Verified detached alarm without parent delivery");
    }
    [self selectDay:today event:nil];
}
