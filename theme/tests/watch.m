// SPDX-License-Identifier: LGPL-2.1-or-later
// An app with nothing to do sleeps, and still follows the appearance at once:
// when the file is made, replaced, written in place or removed, when its folder
// comes later or is replaced, behind an alert, and by the app's own choice.
#import <AppKit/AppKit.h>
#include <sys/stat.h>
#include <unistd.h>

static void Require(BOOL yes, const char *what) {
    if (yes) return;
    fprintf(stderr, "watch: %s\n", what);
    exit(1);
}
static NSString *folder;
static BOOL dark(void) {
    return [[[NSColor windowBackgroundColor] colorUsingColorSpaceName:NSCalibratedRGBColorSpace] brightnessComponent] < .5;
}
static void spin(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSEvent *event = [NSApp nextEventMatchingMask:NSAnyEventMask untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [pool drain];
    }
}
static BOOL turns(BOOL wanted) {
    for (int i = 0; i < 20 && dark() != wanted; i++) spin(.05);
    return dark() == wanted;
}
static void say(const char *word, BOOL inPlace) {
    NSString *path = [folder stringByAppendingPathComponent:@"lumen-appearance"];
    NSString *line = [NSString stringWithFormat:@"%s 4263eb 0\n", word];
    Require([line writeToFile:path atomically:!inPlace encoding:NSUTF8StringEncoding error:NULL], "the file is not written");
}
// How often the kernel woke this thread because something it waited for happened.
static long woken(void) {
    FILE *f = fopen("/proc/thread-self/status", "r");
    char line[256];
    long count = 0;
    while (fgets(line, sizeof line, f)) sscanf(line, "voluntary_ctxt_switches: %ld", &count);
    fclose(f);
    return count;
}
@interface Alert : NSObject {
@public
    BOOL followed;
}
@end
@implementation Alert
- (void)change { say("dark", NO); }
- (void)look {
    followed = dark();
    [NSApp stopModal];
    // GNUstep sees the end of an alert after the next event, and a posted one does not wake it.
    [NSApp postEvent:[NSEvent otherEventWithType:NSApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
    [self performSelector:@selector(class) withObject:nil afterDelay:.05
        inModes:[NSArray arrayWithObject:NSModalPanelRunLoopMode]];
}
@end

// A view that a timer changes while nothing else goes on.
@interface Late : NSView { @public double asked, drawn; }
@end
@implementation Late
- (void)change { asked = [NSDate timeIntervalSinceReferenceDate]; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)rect { (void)rect; if (asked && !drawn) drawn = [NSDate timeIntervalSinceReferenceDate]; }
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    char made[] = "/tmp/lumen-watch-XXXXXX";
    Require(mkdtemp(made) != NULL, "no folder");
    NSString *root = [NSString stringWithUTF8String:made];
    folder = [root stringByAppendingPathComponent:@"run"];
    NSString *config = [root stringByAppendingPathComponent:@"config"];
    mkdir([config fileSystemRepresentation], 0700);
    setenv("XDG_CONFIG_HOME", [config fileSystemRepresentation], 1);
    setenv("XDG_RUNTIME_DIR", [folder fileSystemRepresentation], 1);
    [NSApplication sharedApplication];
    [NSApp finishLaunching];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 320, 120)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window makeKeyAndOrderFront:nil];
    spin(.6);
    Require(!dark(), "the app does not start in light");

    // The folder is not there yet, then it is, and then another takes its place.
    mkdir([folder fileSystemRepresentation], 0700);
    say("dark", NO);
    Require(turns(YES), "a folder made later is not noticed");
    spin(.5);
    say("light", NO);
    Require(turns(NO), "a replaced file is not noticed");
    say("dark", YES);
    Require(turns(YES), "a file written in place is not noticed");
    unlink([[folder stringByAppendingPathComponent:@"lumen-appearance"] fileSystemRepresentation]);
    Require(turns(NO), "a removed file is not noticed");
    rename([folder fileSystemRepresentation], [[root stringByAppendingPathComponent:@"old"] fileSystemRepresentation]);
    mkdir([folder fileSystemRepresentation], 0700);
    say("dark", NO);
    Require(turns(YES), "a folder that was replaced is not noticed");
    say("light", NO);
    Require(turns(NO), "the folder that replaced it is not watched");

    [[NSUserDefaults standardUserDefaults] setObject:@"Dark" forKey:@"LumenApplicationAppearance"];
    Require(turns(YES), "the app's own choice is not noticed");
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenApplicationAppearance"];
    Require(turns(NO), "taking the app's own choice back is not noticed");

    Alert *alert = [[Alert new] autorelease];
    NSArray *modal = [NSArray arrayWithObject:NSModalPanelRunLoopMode];
    [alert performSelector:@selector(change) withObject:nil afterDelay:.2 inModes:modal];
    [alert performSelector:@selector(look) withObject:nil afterDelay:.7 inModes:modal];
    [NSApp runModalForWindow:window];
    Require(alert->followed, "an open alert keeps its old colors");

    Late *late = [[[Late alloc] initWithFrame:NSMakeRect(0, 0, 40, 40)] autorelease];
    [[window contentView] addSubview:late];
    spin(1);
    [late performSelector:@selector(change) withObject:nil afterDelay:.3];
    spin(1.5);
    printf("a view changed by a timer was drawn after %.0f ms\n", (late->drawn - late->asked) * 1000);
    Require(late->drawn && late->drawn - late->asked < .1, "what a timer changes is drawn late");

    spin(1);
    long before = woken();
    spin(5);
    long count = woken() - before;
    printf("woken %ld times in five seconds\n", count);
    if (!getenv("LUMEN_WATCH_REPORT")) Require(count <= 5, "an app with nothing to do does not sleep");
    [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
    puts("The theme waits for changes and follows them");
    [pool drain];
    return 0;
}
