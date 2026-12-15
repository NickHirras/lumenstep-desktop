// SPDX-License-Identifier: GPL-2.0-or-later
// A separate AppKit process with no Gallery code or explicit theme loading.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    if (![NSStringFromClass([[GSTheme theme] class]) isEqual:@"LumenTheme"]) {
        NSLog(@"Unexpected theme %@", [GSTheme theme]);
        return 1;
    }
    NSForm *form=[[NSForm alloc] initWithFrame:NSMakeRect(0,0,280,76)];
    [[form addEntry:@"Name"] setStringValue:@"Native controls"];
    [form addEntry:@"Email"];
    [form setEntryWidth:270];
    NSImage *image=[[NSImage alloc] initWithSize:NSMakeSize(280,76)];
    [image lockFocus];
    [form drawRect:[form bounds]];
    [image unlockFocus];
    [form release]; [image release]; [pool drain];
    return 0;
}
