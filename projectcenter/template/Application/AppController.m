#import "AppController.h"
#import "CanvasView.h"

@implementation AppController

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 560, 380)
        styleMask:NSTitledWindowMask | NSClosableWindowMask |
            NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"PROJECTNAME"];
    [window setContentView:[[[CanvasView alloc] initWithFrame:NSMakeRect(0, 0, 560, 380)] autorelease]];
    [window center];
    [window makeKeyAndOrderFront:nil];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }

@end
