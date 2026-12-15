// SPDX-License-Identifier: GPL-2.0-or-later
#import "FontViews.h"

@interface FontsAppDelegate : NSObject {
    LFFontsController *controller;
}
@end

@implementation FontsAppDelegate

- (void)dealloc {
    [controller release];
    [super dealloc];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    controller = [[LFFontsController alloc] init];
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
    FontsAppDelegate *delegate = [[FontsAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
