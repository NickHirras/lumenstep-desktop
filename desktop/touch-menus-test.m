// SPDX-License-Identifier: GPL-2.0-or-later
// A global menu and an in-window dropdown, each taller than its viewport.
#import <LumenStep/LumenChoice.h>

@interface TouchMenus : NSObject
@end

@implementation TouchMenus
- (void)choose:(id)sender {
    NSInteger index = [sender isKindOfClass:[LMChoice class]] ? [sender indexOfSelectedItem] : [sender tag];
    [[NSString stringWithFormat:@"%ld\n", (long)index] writeToFile:@"/out/selected"
        atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSMenu *main = [[NSMenu alloc] initWithTitle:@"Touch Menus"];
    NSMenu *list = [[NSMenu alloc] initWithTitle:@"Commands"];
    [main setSubmenu:list forItem:[main addItemWithTitle:@"Commands" action:NULL keyEquivalent:@""]];
    LMChoice *choice = [[LMChoice alloc] initWithFrame:NSMakeRect(24, 200, 240, 32) pullsDown:NO];
    [choice setTarget:self];
    [choice setAction:@selector(choose:)];
    [choice setToolTip:@"Sample choices"];
    for (NSInteger index = 0; index < 80; ++index) {
        NSString *title = [NSString stringWithFormat:@"Sample item %02ld", (long)index];
        [choice addItemWithTitle:title];
        NSMenuItem *item = [list addItemWithTitle:title action:@selector(choose:) keyEquivalent:@""];
        [item setTarget:self];
        [item setTag:index];
    }
    [choice selectItemAtIndex:0];
    [NSApp setMainMenu:main];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(400, 350, 480, 290)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Touch Menus"];
    [[window contentView] addSubview:choice];
    [window makeKeyAndOrderFront:nil];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[TouchMenus new]];
    [NSApp run];
    [pool drain];
    return 0;
}
