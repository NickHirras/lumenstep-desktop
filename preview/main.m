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
    [[LMLifetime shared] handleTerminationOnMainThread];
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    return [controller application:app openFile:filename];
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action;
    return controller ? [controller openURLs:urls recordRecent:![[options objectForKey:@"lumen-no-recent"] isEqual:@"yes"]
        guarded:[[options objectForKey:@"lumen-guarded"] isEqual:@"yes"]] : NO;
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    if (!controller) return NO;
    [controller activateWindow];
    return YES;
}

- (NSDictionary *)lumenMCPContext {
    return controller ? [controller lumenMCPContext] : nil;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    if (!controller) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            @"Preview controller is not initialized.", @"error",
            nil];
    }
    return [controller lumenMCPPerform:op arguments:args];
}

- (BOOL)lumenPrepareSessionExit {
    return controller ? [controller lumenPrepareSessionExit] : YES;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [controller canLeave] ? NSTerminateNow : NSTerminateCancel;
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
