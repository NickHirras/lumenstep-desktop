// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <malloc.h>
#include <stdlib.h>

static void loadLumenTheme(void) {
    if ([NSStringFromClass([[GSTheme theme] class]) isEqualToString:@"LumenTheme"]) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSString *grandParent = [bundleParent stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        [bundleParent stringByAppendingPathComponent:@"Lumen.theme"],
        [grandParent stringByAppendingPathComponent:@"Lumen.theme"],
        nil];
    for (NSString *path in candidates) {
        if (![path length] || ![fm fileExistsAtPath:path]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:path];
        if (t && [NSStringFromClass([t class]) isEqual:@"LumenTheme"]) {
            [[NSUserDefaults standardUserDefaults] registerDefaults:
                [NSDictionary dictionaryWithObject:path forKey:@"GSTheme"]];
            [GSTheme setTheme:[t retain]];
            break;
        }
    }
}

@interface ActivityAppDelegate : NSObject
@end

@implementation ActivityAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    loadLumenTheme();
    LAStartMonitor();
    [self performSelector:@selector(giveLaunchMemoryBack) withObject:nil afterDelay:10];
}
// What the start needed and nothing uses since lies in pieces between what is still in use, and the C library keeps
// those. Once is enough: what a reading needs again stays.
- (void)giveLaunchMemoryBack {
    malloc_trim(0);
}
- (NSDictionary *)lumenMCPContext {
    return LAMonitorContext();
}
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    return LAMonitorPerform(op,args);
}

@end

int main(int argc, const char *argv[]) {
    // A picture of the list is some megabytes, for a moment. Left to itself, the C library learns from the first
    // one to keep the room of the next ones for good.
    mallopt(M_MMAP_THRESHOLD,1 << 20);
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    // The desktop shell runs activity/start directly. LumenMenus needs the ID to export the bridge.
    setenv("LUMEN_APP_ID","org.lumenstep.activity",0);
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    ActivityAppDelegate *delegate = [[ActivityAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
