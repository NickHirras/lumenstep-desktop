// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"
#include <stdlib.h>

@interface ActivityAppDelegate : NSObject
@end

@implementation ActivityAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)note {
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
