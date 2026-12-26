// SPDX-License-Identifier: LGPL-2.1-or-later
// An app that is running when its account's formats change follows them. The
// theme watches the two small files System Settings has the shell write: the
// country chosen under Formats and the clock chosen under Clock format. This
// test's files are in a folder of its own, so no account's are read or changed.
#import <AppKit/AppKit.h>
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenFormats.h>

@interface Listener : NSObject {
@public
    NSUInteger changes;
}
@end
@implementation Listener
- (void)formatsChanged:(NSNotification *)note { changes++; }
@end

// A view that writes a date when it is drawn, as most of an app does.
@interface Written : NSView {
@public
    NSString *shown;
    NSUInteger drawn;
}
@end
@implementation Written
- (void)drawRect:(NSRect)dirty {
    drawn++;
    [shown release];
    shown = [LMFormatDateTime([NSCalendarDate dateWithYear:2026 month:12 day:25 hour:14 minute:5 second:0
        timeZone:[NSTimeZone timeZoneWithName:@"UTC"]], nil, LMDateFigures) copy];
}
@end

static NSString *folder;

// As the shell writes them: a new file moved over the old.
static void keep(NSString *name, NSString *text) {
    NSString *path = [folder stringByAppendingPathComponent:name];
    if (text) NSCAssert([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"%@ written", name);
    else [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}
static void spin(NSTimeInterval seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    char made[] = "/tmp/lumen-formats-follow-XXXXXX";
    NSCAssert(mkdtemp(made), @"a private folder");
    folder = [NSString stringWithUTF8String:made];
    setenv("XDG_CONFIG_HOME", made, 1);
    unsetenv("LUMEN_FORMATS_FILE");
    unsetenv("LC_ALL");
    // The session was started with the United States' formats.
    setenv("LANG", "en_US.UTF-8", 1);
    setenv("LC_TIME", "en_US.UTF-8", 1);

    [NSApplication sharedApplication];
    Listener *listener = [[Listener new] autorelease];
    [[NSNotificationCenter defaultCenter] addObserver:listener selector:@selector(formatsChanged:)
        name:LMFormatsDidChangeNotification object:nil];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 320, 120)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    Written *view = [[[Written alloc] initWithFrame:NSMakeRect(0, 0, 320, 120)] autorelease];
    [window setContentView:view];
    [window orderFront:nil];
    spin(0.8);
    [view display];
    NSCAssert([view->shown isEqual:@"12/25/2026, 2:05 PM"], @"as the session started: %@", view->shown);
    NSCAssert(listener->changes == 0, @"nothing has changed yet: %lu", (unsigned long)listener->changes);

    // The person chooses the United Kingdom in System Settings while this app is open.
    NSUInteger before = view->drawn;
    keep(@"lumenstep-formats.conf", @"COUNTRY=GB\nLC_TIME=en_GB.UTF-8\nLC_NUMERIC=en_GB.UTF-8\n");
    spin(0.8);
    NSCAssert(listener->changes == 1, @"apps are told once: %lu", (unsigned long)listener->changes);
    NSCAssert(view->drawn > before, @"every window is drawn again");
    NSCAssert([view->shown isEqual:@"25/12/2026, 14:05"], @"the window follows without being asked: %@", view->shown);

    // Nothing written is no change.
    before = view->drawn;
    spin(0.8);
    NSCAssert(listener->changes == 1 && view->drawn == before, @"quiet while nothing changes");

    // Then a 12-hour clock, in the row above. Britain's date stays.
    keep(@"lumenstep-clock.json", @"{\"clock_format\": \"12h\"}\n");
    spin(0.8);
    NSCAssert(listener->changes == 2, @"the clock is a change too: %lu", (unsigned long)listener->changes);
    NSCAssert([view->shown isEqual:@"25/12/2026, 2:05 PM"], @"the chosen clock: %@", view->shown);

    // Both choices given up: the session's own again.
    keep(@"lumenstep-clock.json", nil);
    keep(@"lumenstep-formats.conf", nil);
    spin(0.8);
    NSCAssert(listener->changes == 3 || listener->changes == 4, @"told of the last change: %lu", (unsigned long)listener->changes);
    NSCAssert([view->shown isEqual:@"12/25/2026, 2:05 PM"], @"the session's formats again: %@", view->shown);

    [window close];
    [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
    printf("LumenKit formats: an open app follows a change passed\n");
    [pool release];
    return 0;
}
