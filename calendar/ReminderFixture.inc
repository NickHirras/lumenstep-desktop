// SPDX-License-Identifier: GPL-2.0-or-later
// Runs inside the actual SimpleAgenda process, before external input.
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
}

// Deterministic stand-in for a trusted scheduler. Never exported, and
// never used for notification delivery in a regular build.
static NSArray *fixtureOccurrence(id event) {
    return [NSArray arrayWithObjects:[[event store] description],[event UID],
        isoMoment([[event startDate] calendarDate]),nil];
}

static NSTimeInterval fixtureDue(id event) {
    return [[[event startDate] calendarDate] timeIntervalSince1970]+[[[event alarms] firstObject] relativeTrigger];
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
    NSAssert([old isKindOfClass:NSClassFromString(@"Alarm")] && second,@"fixture requires SimpleAgenda alarms");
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
