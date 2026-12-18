// SPDX-License-Identifier: GPL-2.0-or-later
// Runs inside the actual SimpleAgenda process, before external input.
- (void)testReminders {
    AgendaItem *item=[[self eventsOn:today] firstObject];
    id event=[item event];
    id old=[[[[event alarms] firstObject] retain] autorelease];
    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    NSString *notification=@"SAEventReminderWillRun";
    NSAssert([old isKindOfClass:NSClassFromString(@"Alarm")],@"fixture requires SimpleAgenda alarm");
    [center postNotificationName:notification object:old];
    NSAssert([activeReminderEvent event]==event,@"expected linked event");
    [self snoozeReminderBanner];
    [center postNotificationName:notification object:old];
    NSAssert(!activeReminderEvent,@"duplicate interrupted snooze");
    [self applyReminderMinutes:30 toEvent:item];
    [self retriggerReminder:event];
    [center postNotificationName:notification object:old];
    NSAssert(!activeReminderEvent,@"stale snooze or notification");
    id replacement=[[event alarms] firstObject];
    [center postNotificationName:notification object:replacement];
    NSAssert([activeReminderEvent event]==event,@"replacement missing");
    [self snoozeReminderBanner];
    [self retriggerReminder:event];
    NSAssert([activeReminderEvent event]==event,@"snooze missing");
    [self dismissReminderBanner];
    [self retriggerReminder:event];
    [center postNotificationName:notification object:replacement];
    NSAssert(!activeReminderEvent,@"only one delivery per alarm");
    [self undoEvent:nil];
    NSAssert(eventReminderMinutes([[self eventsOn:today] firstObject])==15,@"alarm undo lost old offset");
    [self selectDay:today event:nil];
    CalendarLog(@"Verified reminder replacement, stale, duplicate, snooze and undo");
}
