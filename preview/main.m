// SPDX-License-Identifier: GPL-2.0-or-later
#import "LPViews.h"

@interface PreviewAppDelegate : NSObject {
    LPWindowController *controller;
}
@end

@implementation PreviewAppDelegate

- (void)dealloc {
    [controller release];
    [super dealloc];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    controller = [[LPWindowController alloc] init];
    [controller startApplication];
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    return [controller application:app openFile:filename];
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
    PreviewAppDelegate *delegate = [[PreviewAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
