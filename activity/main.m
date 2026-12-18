// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"

@interface ActivityAppDelegate : NSObject
@end

@implementation ActivityAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    LAStartMonitor();
}

@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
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
