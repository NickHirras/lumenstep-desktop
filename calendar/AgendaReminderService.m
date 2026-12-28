// SPDX-License-Identifier: GPL-2.0-or-later
// Gives Calendar's reminders while its window is closed. The session starts this with no display
// and no Dock tile (desktop/calendar_reminders.py), and it ends with the session: when the pipe
// it was started with closes, or the session's bus does.
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#import "LumenFormats.h"
#import "LMAgendaStore.h"
#include "LMAgendaStore.inc"
#include "AgendaDates.inc"
#include "AgendaReminders.inc"

@interface AgendaReminderService : NSObject <AgendaRemindersTarget, RunLoopEvents> {
    AgendaReminders *reminders;
    int zones;
    NSString *zone;
}
- (void)start;
- (void)remindersLeftBus;
@end

@implementation AgendaReminderService
// A test or nested desktop names a stand-in for /etc/localtime, as theme/Lumen.m reads it.
static NSString *zoneLink(void) {
    const char *given=getenv("LUMEN_LOCALTIME");
    return given && *given?[NSString stringWithUTF8String:given]:@"/etc/localtime";
}
static NSString *zoneNow(void) {
    char target[256];
    ssize_t length=readlink([zoneLink() fileSystemRepresentation],target,sizeof target-1);
    if (length<=0) return nil;
    target[length]='\0';
    NSString *file=[NSString stringWithUTF8String:target];
    NSRange folder=[file rangeOfString:@"zoneinfo/" options:NSBackwardsSearch];
    return folder.length?[file substringFromIndex:NSMaxRange(folder)]:nil;
}

- (void)watch:(int)fd {
    [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)fd type:ET_RDESC
        watcher:self forMode:NSDefaultRunLoopMode];
}

- (void)start {
    zone=[zoneNow() copy];
    zones=inotify_init1(IN_NONBLOCK|IN_CLOEXEC);
    inotify_add_watch(zones,[[zoneLink() stringByDeletingLastPathComponent] fileSystemRepresentation],IN_CREATE|IN_MOVED_TO);
    [self watch:zones];
    struct stat input;
    if (fstat(0,&input)==0 && (S_ISFIFO(input.st_mode) || S_ISSOCK(input.st_mode))) [self watch:0];
    reminders=[[AgendaReminders alloc] initWithTarget:self];
    [reminders start];
}

- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    char bytes[4096];
    if (!data) {
        if (read(0,bytes,sizeof bytes)<=0) [self remindersLeftBus];
        return;
    }
    while (read(zones,bytes,sizeof bytes)>0) {}
    NSString *now=zoneNow();
    if (!now || [now isEqual:zone]) return;
    NSTimeZone *named=[NSTimeZone timeZoneWithName:now];
    if (!named) return;
    [zone release]; zone=[now copy];
    if (getenv("LUMEN_LOCALTIME")) {
        setenv("TZ",[now UTF8String],1);
        [NSTimeZone setDefaultTimeZone:named];
    }
    tzset();
    // Tells the reminders, through NSSystemTimeZoneDidChangeNotification.
    [NSTimeZone resetSystemTimeZone];
}

- (void)remindersLeftBus { exit(0); }
- (void)remindersChanged {}

// Through Calendar's own start script, which hands the event to a window that is already open.
- (void)openReminder:(NSDictionary *)alert {
    const char *script=getenv("LUMEN_CALENDAR_START");
    if (!script) return;
    NSString *day=isoDay([NSCalendarDate dateWithTimeIntervalSinceReferenceDate:
        [[alert objectForKey:@"start"] timeIntervalSinceReferenceDate]]);
    NSTask *task=[[NSTask new] autorelease];
    [task setLaunchPath:@"/bin/bash"];
    [task setArguments:[NSArray arrayWithObjects:[NSString stringWithUTF8String:script],
        @"-SelectEvent",[alert objectForKey:@"uid"],@"-SelectDate",day,nil]];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    @try { [task launch]; }
    @catch (NSException *error) { NSLog(@"Calendar could not be opened: %@",[error reason]); }
}
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    if (!getenv("DBUS_SESSION_BUS_ADDRESS")) {
        NSLog(@"Calendar reminders need a session bus");
        return 1;
    }
    AgendaReminderService *service=[AgendaReminderService new];
    [service start];
    [pool release];
    for (;;) {
        pool=[NSAutoreleasePool new];
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate distantFuture]];
        [pool release];
    }
}
