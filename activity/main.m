// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"

@interface ActivityAppDelegate : NSObject {
    LAActivityController *controller;
}
@end

@implementation ActivityAppDelegate

- (void)dealloc {
    [controller release];
    [super dealloc];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    controller = [[LAActivityController alloc] init];
    [controller startApplication];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app {
    return YES;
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
