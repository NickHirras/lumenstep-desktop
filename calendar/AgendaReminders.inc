// SPDX-License-Identifier: GPL-2.0-or-later
// Calendar's reminders. One process gives them: the small windowless program the session starts
// (AgendaReminderService.m) or, where there is none, the window. It reads the saved calendars for
// itself, sleeps until the next alert, and keeps what it has said in Reminders.plist, so whoever
// comes next goes on from there. Every other process shows the same alerts and passes answers on.
#include <sys/inotify.h>
#include <sys/timerfd.h>
#include "AgendaNotify.inc"

// A reminder a day old, after a long sleep, is no longer news.
static const NSTimeInterval kReminderNews=86400, kReminderSnooze=300;
// Later than this it was missed, not given.
static const NSTimeInterval kReminderLate=120;

static NSDate *reminderNow(void) {
#ifdef CALENDAR_TEST_FIXTURES
    // A stand-in for a clock somebody sets, or a long sleep: a file with the seconds to add to this
    // computer's. Moving another one into its place sets it.
    const char *file=getenv("LUMEN_CALENDAR_CLOCK");
    if (file) return [NSDate dateWithTimeIntervalSinceNow:
        [[NSString stringWithContentsOfFile:[NSString stringWithUTF8String:file] encoding:NSUTF8StringEncoding error:NULL] doubleValue]];
#endif
    return [NSDate date];
}

// "9:00 – 10:00", with the day when that is not today.
static NSString *reminderTime(NSDictionary *alert) {
    NSCalendarDate *start=[NSCalendarDate dateWithTimeIntervalSinceReferenceDate:
        [[alert objectForKey:@"start"] timeIntervalSinceReferenceDate]];
    NSCalendarDate *now=[NSCalendarDate dateWithTimeIntervalSinceReferenceDate:[reminderNow() timeIntervalSinceReferenceDate]];
    NSString *time=timeRange(start,[[alert objectForKey:@"minutes"] intValue],[[alert objectForKey:@"allDay"] boolValue]);
    if (sameDay(start,now)) return time;
    return [NSString stringWithFormat:@"%@, %@",sameDay(start,shift(now,0,1))?@"Tomorrow":
        LMFormatDate(start,nil,LMDateWeekday),time];
}

// Heard on the main thread.
@protocol AgendaRemindersTarget
- (void)remindersChanged;
- (void)openReminder:(NSDictionary *)alert;     // only in the process that gives the alerts
@end

@interface AgendaReminders : NSObject <RunLoopEvents> {
    id<AgendaRemindersTarget> target;
    AgendaNotifier *notifier;
    BOOL decided, owner, late;
    NSMutableArray *calendars;      // name, events that have an alert, UIDs of dates changed on their own
    NSMutableArray *waiting, *snoozed;
    NSMutableDictionary *given;     // what has been said, and when it was due
    NSDate *readUntil;              // up to when the alerts have been given
    int clock, files;
}
- (id)initWithTarget:(id<AgendaRemindersTarget>)object;
- (void)start;
- (void)stop;
// Alerts nobody has answered, the earliest first: id, store, uid, title, place, start, minutes, allDay.
- (NSArray *)waiting;
- (void)answer:(NSDictionary *)alert action:(NSString *)action;
@end

@interface AgendaReminders (Alerts)
- (void)ownsReminders:(NSNumber *)mine;
- (void)takeOver;
- (void)readClock:(NSArray *)again;
- (void)sleepFrom:(NSDate *)now;
- (NSDictionary *)alert:(NSDictionary *)alert until:(NSDate *)date;
- (void)give:(NSArray *)due at:(NSDate *)now;
- (void)drop:(NSDictionary *)alert;
@end

@implementation AgendaReminders
- (id)initWithTarget:(id<AgendaRemindersTarget>)object {
    if ((self=[super init])) {
        target=object;
        calendars=[NSMutableArray new]; waiting=[NSMutableArray new]; snoozed=[NSMutableArray new];
        given=[NSMutableDictionary new];
        clock=files=-1;
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [calendars release]; [waiting release]; [snoozed release]; [given release]; [readUntil release];
    [super dealloc];
}
- (NSArray *)waiting { return waiting; }

- (void)start {
    if (getenv("DBUS_SESSION_BUS_ADDRESS")) notifier=[[AgendaNotifier alloc] initWithTarget:self];
    else [self ownsReminders:[NSNumber numberWithBool:YES]];
}

// Its thread and this object live as long as the process does.
- (void)stop {
    target=nil;
    if (!owner) return;
    [notifier withdrawAll];
}

- (void)remindersLeftBus {
    if ([(id)target respondsToSelector:_cmd]) [(id)target performSelector:_cmd];
}

- (void)ownsReminders:(NSNumber *)mine {
    if (!target || (decided && owner==[mine boolValue])) return;
    decided=YES; owner=[mine boolValue];
    CalendarLog(@"Calendar reminders are given by %@",owner?@"this process":@"another");
    if (owner) [self takeOver];
}

// ---- The alerts themselves ----

static NSString *reminderTrigger(LMCalAlarm *alarm) {
    return [alarm isAbsoluteTrigger]?[[alarm absoluteTrigger] icalTime]:[NSString stringWithFormat:@"%g",[alarm relativeTrigger]];
}

// What an alert says of its event, in the event's own local time. Once this changes, the alert no longer stands.
static NSString *reminderRevision(LMCalEvent *event) {
    NSMutableString *text=[NSMutableString stringWithFormat:@"%@\n%@\n%@\n%d\n%@",[event summary],[event location],
        [[event startDate] icalTime],[event duration],[[event rrule] icalString]];
    for (LMCalAlarm *alarm in [event alarms]) [text appendFormat:@"\n%@",reminderTrigger(alarm)];
    return text;
}

- (void)readCalendars {
    [calendars removeAllObjects];
    NSString *folder=lmCalendarStoresDir();
    for (NSString *file in [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL]
            sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *name=[file stringByDeletingPathExtension];
        if (![[file pathExtension] isEqual:@"ics"] || !lmValidStoreName(name)) continue;
        NSAutoreleasePool *pool=[NSAutoreleasePool new];
        LMLocalStore *store=[[LMLocalStore alloc] initWithName:name path:[folder stringByAppendingPathComponent:file]];
        NSMutableArray *events=[NSMutableArray array];
        NSMutableSet *changed=[NSMutableSet set];
        for (LMCalEvent *event in [store allEvents]) {
            if ([event hasAlarms] && [event startDate] && [event UID]) [events addObject:event];
            if ([[event UID] hasPrefix:@"LumenOccurrence-"]) [changed addObject:[event UID]];
        }
        [calendars addObject:[NSDictionary dictionaryWithObjectsAndKeys:name,@"name",events,@"events",changed,@"changed",nil]];
        [store release];
        [pool release];
    }
}

// Every alert due after one moment and up to another, the earliest first.
- (NSArray *)alertsAfter:(NSDate *)from until:(NSDate *)to {
    NSMutableArray *found=[NSMutableArray array];
    for (NSDictionary *calendar in calendars) for (LMCalEvent *event in [calendar objectForKey:@"events"]) {
        NSCalendarDate *start=[[event startDate] calendarDate];
        for (LMCalAlarm *alarm in [event alarms]) {
            NSTimeInterval lead=[alarm relativeTrigger];
            NSMutableArray *starts=[NSMutableArray array];
            if ([alarm isAbsoluteTrigger] || ![event rrule]) [starts addObject:start];
            else {
                NSCalendarDate *day=midnight([NSCalendarDate dateWithTimeIntervalSinceReferenceDate:
                    [from timeIntervalSinceReferenceDate]-lead]);
                NSDate *last=[to dateByAddingTimeInterval:-lead];
                for (;[day compare:last]!=NSOrderedDescending;day=shift(day,0,1))
                    // A date changed on its own is an event of its own, with its own alerts.
                    if ([[event rrule] occursOnDay:day fromStart:midnight(start) durationMinutes:1440 allDay:YES] &&
                        ![[calendar objectForKey:@"changed"] containsObject:occurrenceUID(event,day)])
                        [starts addObject:[NSCalendarDate dateWithYear:[day yearOfCommonEra] month:[day monthOfYear]
                            day:[day dayOfMonth] hour:[start hourOfDay] minute:[start minuteOfHour]
                            second:[start secondOfMinute] timeZone:[day timeZone]]];
            }
            for (NSCalendarDate *begins in starts) {
                NSDate *due=[alarm isAbsoluteTrigger]?[[alarm absoluteTrigger] calendarDate]:
                    [begins dateByAddingTimeInterval:lead];
                if (!due || [due compare:from]!=NSOrderedDescending || [due compare:to]==NSOrderedDescending) continue;
                NSString *date=[NSString stringWithFormat:@"%@\n%@\n%@ %02ld:%02ld:%02ld",[calendar objectForKey:@"name"],[event UID],
                    isoDay(begins),(long)[begins hourOfDay],(long)[begins minuteOfHour],(long)[begins secondOfMinute]];
                [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    [NSString stringWithFormat:@"%@\n%@",date,reminderTrigger(alarm)],@"id",date,@"event",
                    [calendar objectForKey:@"name"],@"store",[event UID],@"uid",[event summary]?:@"",@"title",
                    [event location]?:@"",@"place",[NSDate dateWithTimeIntervalSinceReferenceDate:[begins timeIntervalSinceReferenceDate]],@"start",
                    [NSNumber numberWithInt:[event duration]],@"minutes",[NSNumber numberWithBool:[event allDay]],@"allDay",
                    [NSDate dateWithTimeIntervalSinceReferenceDate:[due timeIntervalSinceReferenceDate]],@"due",
                    reminderRevision(event),@"revision",nil]];
            }
        }
    }
    [found sortUsingDescriptors:[NSArray arrayWithObject:
        [[[NSSortDescriptor alloc] initWithKey:@"due" ascending:YES] autorelease]]];
    return found;
}

// Whether the event an alert speaks of is still there, unchanged.
- (BOOL)stands:(NSDictionary *)alert {
    for (NSDictionary *calendar in calendars) {
        if (![[calendar objectForKey:@"name"] isEqual:[alert objectForKey:@"store"]]) continue;
        for (LMCalEvent *event in [calendar objectForKey:@"events"])
            if ([[event UID] isEqual:[alert objectForKey:@"uid"]])
                return [reminderRevision(event) isEqual:[alert objectForKey:@"revision"]] &&
                    ![[calendar objectForKey:@"changed"] containsObject:occurrenceUID(event,[NSCalendarDate
                        dateWithTimeIntervalSinceReferenceDate:[[alert objectForKey:@"start"] timeIntervalSinceReferenceDate]])];
    }
    return NO;
}

// ---- What has been said, kept across processes ----

static NSString *remindersPath(void) { return [lmCalendarRootDir() stringByAppendingPathComponent:@"Reminders.plist"]; }

// A property list as text carries a date without its zone here, and no part of a second. Numbers carry both.
static id remindersPacked(id value) {
    if ([value isKindOfClass:[NSDate class]]) return [NSNumber numberWithDouble:[value timeIntervalSinceReferenceDate]];
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *list=[NSMutableArray array];
        for (id item in value) [list addObject:remindersPacked(item)];
        return list;
    }
    if (![value isKindOfClass:[NSDictionary class]]) return value;
    NSMutableDictionary *packed=[NSMutableDictionary dictionary];
    for (NSString *key in value) [packed setObject:remindersPacked([value objectForKey:key]) forKey:key];
    return packed;
}
static NSData *remindersData(id value) {
    return [NSPropertyListSerialization dataWithPropertyList:remindersPacked(value) format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
}
static NSDate *savedDate(id number) {
    return [number isKindOfClass:[NSNumber class]]?[NSDate dateWithTimeIntervalSinceReferenceDate:[number doubleValue]]:nil;
}

- (NSArray *)savedAlerts:(id)list {
    NSMutableArray *found=[NSMutableArray array];
    if (![list isKindOfClass:[NSArray class]]) return found;
    for (NSDictionary *alert in list) {
        if (![alert isKindOfClass:[NSDictionary class]]) continue;
        BOOL whole=YES;
        for (NSString *key in [NSArray arrayWithObjects:@"id",@"event",@"store",@"uid",@"title",@"place",@"token",@"revision",nil])
            whole=whole && [[alert objectForKey:key] isKindOfClass:[NSString class]];
        NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithDictionary:alert];
        for (NSString *key in [NSArray arrayWithObjects:@"start",@"due",@"until",nil]) {
            NSDate *date=savedDate([alert objectForKey:key]);
            if (date) [entry setObject:date forKey:key]; else whole=NO;
        }
        for (NSString *key in [NSArray arrayWithObjects:@"minutes",@"allDay",nil])
            whole=whole && [[alert objectForKey:key] respondsToSelector:@selector(intValue)];
        if (whole) [found addObject:entry];
    }
    return found;
}

- (void)load {
    NSData *data=[NSData dataWithContentsOfFile:remindersPath()];
    NSDictionary *saved=data?[NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL]:nil;
    if (![saved isKindOfClass:[NSDictionary class]]) saved=nil;
    [readUntil release];
    readUntil=[(savedDate([saved objectForKey:@"read"])?:reminderNow()) retain];
    [waiting setArray:[self savedAlerts:[saved objectForKey:@"waiting"]]];
    [snoozed setArray:[self savedAlerts:[saved objectForKey:@"snoozed"]]];
    [given removeAllObjects];
    NSDictionary *said=[saved objectForKey:@"given"];
    if ([said isKindOfClass:[NSDictionary class]]) for (NSString *key in said)
        if (savedDate([said objectForKey:key])) [given setObject:savedDate([said objectForKey:key]) forKey:key];
}

- (void)save {
    NSDictionary *state=[NSDictionary dictionaryWithObjectsAndKeys:readUntil,@"read",waiting,@"waiting",snoozed,@"snoozed",given,@"given",nil];
    if (![remindersData(state) writeToFile:remindersPath() atomically:YES]) NSLog(@"Calendar could not keep its reminders");
}

- (void)changed {
    [self save];
    [notifier publish:[[[NSString alloc] initWithData:remindersData(waiting) encoding:NSUTF8StringEncoding] autorelease]];
    [target remindersChanged];
}

// ---- Time passing ----

- (void)takeOver {
    [self load];
    [self readCalendars];
    clock=timerfd_create(CLOCK_REALTIME,TFD_NONBLOCK|TFD_CLOEXEC);
    files=inotify_init1(IN_NONBLOCK|IN_CLOEXEC);
    inotify_add_watch(files,[lmCalendarStoresDir() fileSystemRepresentation],IN_CLOSE_WRITE|IN_MOVED_TO|IN_MOVED_FROM|IN_DELETE);
#ifdef CALENDAR_TEST_FIXTURES
    const char *setting=getenv("LUMEN_CALENDAR_CLOCK");
    if (setting) inotify_add_watch(files,[[[NSString stringWithUTF8String:setting] stringByDeletingLastPathComponent]
        fileSystemRepresentation],IN_MOVED_TO);
#endif
    NSRunLoop *loop=[NSRunLoop mainRunLoop];
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode,@"NSModalPanelRunLoopMode",nil]) {
        [loop addEvent:(void *)(intptr_t)clock type:ET_RDESC watcher:self forMode:mode];
        [loop addEvent:(void *)(intptr_t)files type:ET_RDESC watcher:self forMode:mode];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(calendarsChanged)
        name:NSSystemTimeZoneDidChangeNotification object:nil];
    // Unanswered in an earlier session: said again while it still helps, together with what came due since.
    NSArray *before=[NSArray arrayWithArray:waiting];
    [waiting removeAllObjects];
    NSMutableArray *again=[NSMutableArray array];
    for (NSDictionary *alert in before) {
        NSTimeInterval end=[[alert objectForKey:@"start"] timeIntervalSinceReferenceDate]+60*[[alert objectForKey:@"minutes"] intValue];
        if (end>[reminderNow() timeIntervalSinceReferenceDate] && [self stands:alert]) [again addObject:alert];
    }
    late=[again count]>0;
    [self readClock:again];
}

- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    int fd=(int)(intptr_t)data;
    if (fd==clock) {
        uint64_t times;
        // Due, or ECANCELED: somebody set the clock, or the computer woke up.
        if (read(fd,&times,sizeof times)<0 && errno==EAGAIN) return;
        [self readClock:nil];
        return;
    }
    union { struct inotify_event event; char bytes[4096]; } buffer;
    ssize_t length;
    BOOL calendar=NO;
    while ((length=read(files,&buffer,sizeof buffer))>0)
        for (char *at=buffer.bytes;at<buffer.bytes+length;) {
            struct inotify_event *event=(void *)at;
            const char *dot=event->len?strrchr(event->name,'.'):NULL;
            calendar=calendar || (event->mask & IN_Q_OVERFLOW) || (dot && !strcmp(dot,".ics"));
#ifdef CALENDAR_TEST_FIXTURES
            if (event->len && !strcmp(event->name,"clock")) [self readClock:nil];
#endif
            at+=sizeof *event+event->len;
        }
    if (!calendar) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(calendarsChanged) object:nil];
    [self performSelector:@selector(calendarsChanged) withObject:nil afterDelay:.1];
}

- (void)calendarsChanged {
    // First what the calendars held until now. A new alert whose time has already passed is not given.
    [self readClock:nil];
    [self readCalendars];
    NSUInteger before=[waiting count];
    for (NSDictionary *alert in [NSArray arrayWithArray:waiting]) if (![self stands:alert]) [self drop:alert];
    for (NSDictionary *alert in [NSArray arrayWithArray:snoozed]) if (![self stands:alert]) [snoozed removeObjectIdenticalTo:alert];
    if ([waiting count]!=before) [self changed]; else [self save];
    [self sleepFrom:reminderNow()];
}

- (void)readClock:(NSArray *)again {
    NSDate *now=reminderNow();
    if ([now compare:readUntil]==NSOrderedAscending) {
        // The clock was put back. What it said too early is said again at the right time. A second or two is only a correction.
        for (NSString *key in [given allKeys])
            if ([[given objectForKey:key] timeIntervalSinceDate:now]>60) [given removeObjectForKey:key];
        NSDate *latest=[now dateByAddingTimeInterval:kReminderSnooze];
        for (NSUInteger i=0;i<[snoozed count];i++)
            if ([[[snoozed objectAtIndex:i] objectForKey:@"until"] compare:latest]==NSOrderedDescending)
                [snoozed replaceObjectAtIndex:i withObject:[self alert:[snoozed objectAtIndex:i] until:latest]];
    }
    NSMutableArray *due=[NSMutableArray arrayWithArray:again?:[NSArray array]];
    NSDate *from=[[readUntil earlierDate:now] laterDate:[now dateByAddingTimeInterval:-kReminderNews]];
    for (NSDictionary *alert in [self alertsAfter:from until:now]) {
        if ([given objectForKey:[alert objectForKey:@"id"]]) continue;
        [given setObject:[alert objectForKey:@"due"] forKey:[alert objectForKey:@"id"]];
        [due addObject:alert];
        late=late || [now timeIntervalSinceDate:[alert objectForKey:@"due"]]>kReminderLate;
    }
    for (NSDictionary *alert in [NSArray arrayWithArray:snoozed]) if ([[alert objectForKey:@"until"] compare:now]!=NSOrderedDescending) {
        [due addObject:alert];
        late=late || [now timeIntervalSinceDate:[alert objectForKey:@"until"]]>kReminderLate;
        [snoozed removeObjectIdenticalTo:alert];
    }
    for (NSString *key in [given allKeys]) if ([now timeIntervalSinceDate:[given objectForKey:key]]>2*kReminderNews) [given removeObjectForKey:key];
    BOOL old=NO;
    for (NSDictionary *alert in [NSArray arrayWithArray:waiting])
        if ([now timeIntervalSinceDate:[alert objectForKey:@"until"]]>kReminderNews) { [self drop:alert]; old=YES; }
    [readUntil release]; readUntil=[now retain];
    [self give:due at:now];
    late=NO;
    if ([due count] || old || again) [self changed]; else [self save];
    [self sleepFrom:now];
}

- (NSDictionary *)alert:(NSDictionary *)alert until:(NSDate *)date {
    NSMutableDictionary *copy=[NSMutableDictionary dictionaryWithDictionary:alert];
    [copy setObject:date forKey:@"until"];
    return copy;
}

// Each alert is a notification of its own, but those a sleeping computer missed come as one.
- (void)give:(NSArray *)due at:(NSDate *)now {
    BOOL together=late && [due count]>1;
    NSString *token=[[NSUUID UUID] UUIDString];
    NSMutableArray *titles=[NSMutableArray array];
    for (NSDictionary *alert in due) {
        // A second alert for the same date takes the place of the first.
        for (NSDictionary *earlier in [NSArray arrayWithArray:waiting])
            if ([[earlier objectForKey:@"event"] isEqual:[alert objectForKey:@"event"]]) [self drop:earlier];
        NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithDictionary:[self alert:alert until:now]];
        [entry setObject:together?token:[[NSUUID UUID] UUIDString] forKey:@"token"];
        [waiting addObject:entry];
        [titles addObject:[alert objectForKey:@"title"]];
        CalendarLog(@"Calendar reminder given: %@",[alert objectForKey:@"title"]);
        if (together) continue;
        NSString *place=[alert objectForKey:@"place"], *time=reminderTime(alert);
        [notifier postToken:[entry objectForKey:@"token"] title:[alert objectForKey:@"title"]
            body:[place length]?[NSString stringWithFormat:@"%@ · %@",time,place]:time snooze:YES];
    }
    if (!together) return;
    NSUInteger shown=MIN(3,[titles count]);
    NSString *body=[[titles subarrayWithRange:NSMakeRange(0,shown)] componentsJoinedByString:@" · "];
    if ([titles count]>shown) body=[body stringByAppendingFormat:@" and %lu more",(unsigned long)([titles count]-shown)];
    [notifier postToken:token title:[NSString stringWithFormat:@"%lu reminders while you were away",(unsigned long)[titles count]]
        body:body snooze:NO];
}

// The clock is an absolute one: it runs while the computer sleeps, and says so when it is set.
- (void)sleepFrom:(NSDate *)now {
    NSCalendarDate *today=[NSCalendarDate dateWithTimeIntervalSinceReferenceDate:[now timeIntervalSinceReferenceDate]];
    NSDate *next=shift(midnight(today),0,1);
    NSDictionary *alert=[[self alertsAfter:now until:next] firstObject];
    if (alert) next=[alert objectForKey:@"due"];
    for (NSDictionary *later in snoozed) next=[next earlierDate:[later objectForKey:@"until"]];
    NSTimeInterval wait=MAX(.01,[next timeIntervalSinceDate:reminderNow()]);
    struct timespec real;
    clock_gettime(CLOCK_REALTIME,&real);
    double at=real.tv_sec+real.tv_nsec/1e9+wait;
    struct itimerspec timer={.it_value={(time_t)at,(long)((at-(time_t)at)*1e9)}};
    timerfd_settime(clock,TFD_TIMER_ABSTIME|TFD_TIMER_CANCEL_ON_SET,&timer,NULL);
}

// ---- Answers ----

// Takes back an alert, and its notification with the last one that notification speaks of.
- (void)drop:(NSDictionary *)alert {
    NSString *token=[[[alert objectForKey:@"token"] retain] autorelease];
    CalendarLog(@"Calendar reminder finished: %@",[alert objectForKey:@"title"]);
    [waiting removeObjectIdenticalTo:alert];
    for (NSDictionary *other in waiting) if ([[other objectForKey:@"token"] isEqual:token]) return;
    [notifier withdrawToken:token];
}

- (void)finish:(NSArray *)alerts action:(NSString *)action {
    if (![alerts count]) return;
    NSDictionary *first=[[[alerts objectAtIndex:0] retain] autorelease];
    for (NSDictionary *alert in alerts) {
        if ([action isEqual:@"snooze"])
            [snoozed addObject:[self alert:alert until:[reminderNow() dateByAddingTimeInterval:kReminderSnooze]]];
        [self drop:alert];
    }
    if ([action isEqual:@"snooze"]) CalendarLog(@"Calendar reminder snoozed 5m");
    [self changed];
    [self sleepFrom:reminderNow()];
    if ([action isEqual:@"open"]) [target openReminder:first];
}

// From the notification, for all it speaks of, or from another process's window, for one.
- (void)reminderAnswered:(NSDictionary *)answer {
    if (!owner) return;
    NSString *key=[answer objectForKey:@"token"]?@"token":@"id", *action=[answer objectForKey:@"action"];
    NSMutableArray *alerts=[NSMutableArray array];
    for (NSDictionary *alert in waiting)
        if ([[alert objectForKey:key] isEqual:[answer objectForKey:key]]) [alerts addObject:alert];
    if ([alerts count] && [key isEqual:@"token"]) CalendarLog(@"Calendar reminder answered from its notification: %@",action);
    [self finish:alerts action:action];
}

- (void)answer:(NSDictionary *)alert action:(NSString *)action {
    if (!alert) return;
    if (owner) { [self finish:[NSArray arrayWithObject:alert] action:action]; return; }
    // The other process answers in a moment. This one does not wait for it to look answered.
    [notifier answer:[alert objectForKey:@"id"] action:action];
    [[alert retain] autorelease];
    [waiting removeObjectIdenticalTo:alert];
    [target remindersChanged];
}

- (void)remindersWaiting:(NSString *)list {
    if (owner || !target) return;
    NSData *data=[list dataUsingEncoding:NSUTF8StringEncoding];
    [waiting setArray:[self savedAlerts:[data length]?[NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL]:nil]];
    [target remindersChanged];
}
@end
