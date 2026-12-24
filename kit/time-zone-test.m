// SPDX-License-Identifier: LGPL-2.1-or-later
// An app that is running when the time zone changes follows it. The theme
// watches the link that names the zone. This test gives it a stand-in for
// /etc/localtime, so no system's time zone is read or changed.
#import <AppKit/AppKit.h>
#import <LumenStep/LumenKit.h>
#include <time.h>

@interface Listener : NSObject {
@public
    NSUInteger changes;
}
@end
@implementation Listener
- (void)zoneChanged:(NSNotification *)note { changes++; }
@end

static NSString *folder;

// Point the stand-in at a zone the way timedated does: a new link moved over the old.
static void point(NSString *target) {
    NSString *link = [folder stringByAppendingPathComponent:@"localtime"];
    NSString *next = [folder stringByAppendingPathComponent:@"localtime.new"];
    unlink([next fileSystemRepresentation]);
    NSCAssert(!symlink([target fileSystemRepresentation], [next fileSystemRepresentation]), @"link made");
    NSCAssert(!rename([next fileSystemRepresentation], [link fileSystemRepresentation]), @"link moved into place");
}
static void spin(NSTimeInterval seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
// The hour on this process's own clock at an instant, from the C library and from Foundation.
static int libcHour(time_t instant) {
    struct tm local;
    localtime_r(&instant, &local);
    return local.tm_hour;
}
static int foundationHour(time_t instant) {
    return (int)[[NSCalendarDate dateWithTimeIntervalSince1970:instant] hourOfDay];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    char made[] = "/tmp/lumen-zone-XXXXXX";
    NSCAssert(mkdtemp(made), @"a private folder");
    folder = [NSString stringWithUTF8String:made];
    point(@"/usr/share/zoneinfo/America/Chicago");
    setenv("LUMEN_LOCALTIME", [[folder stringByAppendingPathComponent:@"localtime"] fileSystemRepresentation], 1);
    unsetenv("TZ");

    [NSApplication sharedApplication];
    Listener *listener = [[Listener new] autorelease];
    [[NSNotificationCenter defaultCenter] addObserver:listener selector:@selector(zoneChanged:)
        name:NSSystemTimeZoneDidChangeNotification object:nil];
    NSTimeZone *local = [NSTimeZone localTimeZone];    // kept, as an app keeps it
    time_t noon = 1767268800;                          // 2026-01-01 12:00 UTC

    // The stand-in's zone is this app's zone from its first moments.
    spin(0.8);
    NSCAssert(getenv("TZ") && !strcmp(getenv("TZ"), "America/Chicago"), @"the stand-in names the zone: %s", getenv("TZ"));
    NSCAssert([[[NSTimeZone defaultTimeZone] name] isEqual:@"America/Chicago"], @"Foundation: %@", [NSTimeZone defaultTimeZone]);
    NSCAssert(libcHour(noon) == 6 && foundationHour(noon) == 6, @"six in Chicago: %d %d", libcHour(noon), foundationHour(noon));
    NSUInteger before = listener->changes;

    // The zone changes while the app runs.
    point(@"/usr/share/zoneinfo/Europe/Berlin");
    spin(0.8);
    NSCAssert(listener->changes == before + 1, @"apps are told once: %lu", (unsigned long)(listener->changes - before));
    NSCAssert([[[NSTimeZone defaultTimeZone] name] isEqual:@"Europe/Berlin"], @"Foundation follows: %@", [NSTimeZone defaultTimeZone]);
    NSCAssert([local secondsFromGMTForDate:[NSDate dateWithTimeIntervalSince1970:noon]] == 3600, @"a kept local zone follows");
    NSCAssert(libcHour(noon) == 13 && foundationHour(noon) == 13, @"one in Berlin: %d %d", libcHour(noon), foundationHour(noon));

    // The same zone again is no change, and a link that names no zone is not believed.
    point(@"/usr/share/zoneinfo/Europe/Berlin");
    spin(0.6);
    for (NSString *bad in [NSArray arrayWithObjects:@"/etc/passwd", @"/usr/share/zoneinfo/../../etc/passwd",
            @"/usr/share/zoneinfo/Europe/Ber lin", @"/usr/share/zoneinfo/", nil]) {
        point(bad);
        spin(0.6);
    }
    unlink([[folder stringByAppendingPathComponent:@"localtime"] fileSystemRepresentation]);
    spin(0.6);
    NSCAssert(listener->changes == before + 1 && !strcmp(getenv("TZ"), "Europe/Berlin") && libcHour(noon) == 13,
        @"nothing else moved the clock: %lu %s", (unsigned long)(listener->changes - before), getenv("TZ"));

    // And it comes back when the link does.
    point(@"/usr/share/zoneinfo/America/Chicago");
    spin(0.8);
    NSCAssert(listener->changes == before + 2 && libcHour(noon) == 6 && foundationHour(noon) == 6, @"back in Chicago");

    [[NSNotificationCenter defaultCenter] removeObserver:listener];
    [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
    printf("LumenKit running apps follow a time zone change, through a stand-in link\n");
    [pool drain];
    return 0;
}
