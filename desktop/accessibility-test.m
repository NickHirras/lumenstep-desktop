// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>

// Exercise the shared field editor with a real secure cell.
@interface Fixture : NSObject <NSTextFieldDelegate>
@end
@implementation Fixture
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 360, 200)
        styleMask:NSTitledWindowMask | NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Secure fixture"];
    NSSecureTextField *password = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(16, 80, 300, 36)];
    [password setDelegate:self];
    [password setStringValue:@"private-fixture"];
    [password setToolTip:@"private-fixture"];
    [[window contentView] addSubview:password];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:password];
    [password release];
}
- (void)controlTextDidChange:(NSNotification *)notification {
    [[[notification object] window] setTitle:@"Input received"];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[Fixture new]];
    [NSApp run];
    [pool drain];
    return 0;
}
