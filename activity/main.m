// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"
#import <GNUstepGUI/GSTheme.h>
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
}
- (NSDictionary *)lumenMCPContext {
    return LAMonitorContext();
}
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    return LAMonitorPerform(op,args);
}

@end

int main(int argc, const char *argv[]) {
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
