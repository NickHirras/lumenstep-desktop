// SPDX-License-Identifier: GPL-2.0-or-later
#import "StoreViews.h"

@interface StoreAppDelegate : NSObject {
    StoreAppController *controller;
}
@end

@implementation StoreAppDelegate
- (void)dealloc {
    [controller release];
    [super dealloc];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    controller = [[StoreAppController alloc] init];
    [controller startApplication];
}
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    return [controller application:app openFile:filename];
}
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action; (void)options;
    return controller ? [controller openURLs:urls] : NO;
}
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    if (!controller) return NO;
    [controller reopen:nil];
    return YES;
}
- (NSDictionary *)lumenMCPContext {
    return [controller bridgeContext];
}
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    return [controller bridgePerform:op arguments:args];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [controller requestQuit];
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag {
    [controller reopen:nil];
    return YES;
}
@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    StoreAppDelegate *delegate = [[StoreAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
